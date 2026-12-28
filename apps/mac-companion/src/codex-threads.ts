import path from "node:path";
import { stat } from "node:fs/promises";
import { githubRepository } from "./git-worktrees.js";
import { ServiceError } from "./errors.js";
import type { Logger } from "./logger.js";
import { validCodexThreadId } from "./session-service-protocol.js";
import { CodexConnection, type RpcObject } from "./codex-connection.js";
import { codexTitle, CodexNames } from "./codex-names.js";

const readerLimit = 4;

export type CodexThread = {
  id: string;
  title: string;
  cwd: string;
  updatedAt: number;
  available: boolean;
  repository?: string;
};

/** Metadata only. Codex owns its history format, indexing, and migrations. */
export class CodexThreads {
  readonly names = new CodexNames(this);
  private listing?: Promise<CodexThread[]>;
  private readonly children = new Set<CodexConnection>();
  private readonly historyWaiters = new Set<() => void>();
  private stopped = false;
  private idleHistory?: { connection: CodexConnection; timer: NodeJS.Timeout };

  constructor(
    private readonly logger: Logger,
    private readonly environment: NodeJS.ProcessEnv = process.env,
    private readonly timeoutMs = 20_000,
  ) {}

  list(): Promise<CodexThread[]> {
    return (this.listing ??= this.page(25)
      .then((page) => page.threads)
      .finally(() => {
        this.listing = undefined;
      }));
  }

  async page(limit: number, cursor?: string, query?: string) {
    const filters = {
      limit,
      cursor,
      sortKey: "updated_at",
      sortDirection: "desc",
      archived: false,
      sourceKinds: ["cli", "vscode", "appServer", "exec"],
    };
    const result = query
      ? await this.request("thread/search", { ...filters, searchTerm: query })
      : await this.request("thread/list", { ...filters, modelProviders: [] });
    if (!Array.isArray(result.data)) throw this.unavailable();
    const threads = await Promise.all(
      result.data.slice(0, limit).map(async (row) => {
        const thread = await this.summary(query ? row?.thread : row);
        return query
          ? { ...thread, snippet: String(row?.snippet ?? "").slice(0, 220) }
          : thread;
      }),
    );
    const unique = new Map(threads.map((thread) => [thread.id, thread]));
    this.logger.info("catalog.loaded", { count: unique.size });
    return {
      threads: [...unique.values()],
      nextCursor:
        typeof result.nextCursor === "string" ? result.nextCursor : undefined,
    };
  }

  async peek(id: string, cursor?: string) {
    if (!validCodexThreadId(id))
      throw new ServiceError("Invalid Codex thread ID", 400);
    const result = await this.request("thread/turns/list", {
      threadId: id,
      cursor,
      limit: 3,
      sortDirection: "desc",
      itemsView: "summary",
    });
    if (!Array.isArray(result.data)) throw this.unavailable();
    const turns = result.data.slice(0, 3).map((turn) => {
      if (!Array.isArray(turn?.items)) throw this.unavailable();
      let user = "",
        assistant = "";
      for (const item of turn.items) {
        if (item?.type === "userMessage" && Array.isArray(item.content)) {
          user = item.content
            .filter(
              (part: { type?: string; text?: string }) =>
                part?.type === "text" && typeof part.text === "string",
            )
            .map((part: { text: string }) => part.text)
            .join(" ")
            .slice(0, 280);
        } else if (
          item?.type === "agentMessage" &&
          typeof item.text === "string"
        )
          assistant = item.text.slice(0, 280);
      }
      return { user, assistant };
    });
    return {
      turns,
      nextCursor:
        typeof result.nextCursor === "string" ? result.nextCursor : undefined,
    };
  }

  async read(id: string): Promise<CodexThread> {
    if (!validCodexThreadId(id))
      throw new ServiceError("Invalid Codex thread ID", 400);
    const result = await this.request("thread/read", {
      threadId: id,
      includeTurns: false,
    });
    const thread = await this.summary(result.thread);
    if (thread.id !== id) throw this.unavailable();
    if (!thread.available)
      throw new ServiceError(
        "This thread’s folder is missing on the Mac.",
        409,
      );
    return thread;
  }

  stop(): void {
    this.stopped = true;
    for (const wake of this.historyWaiters) wake();
    for (const connection of this.children) connection.stop();
  }

  private unavailable(): ServiceError {
    return new ServiceError(
      "Codex threads are unavailable. Check the Codex installation and configuration on your Mac, then refresh.",
      503,
    );
  }

  private async summary(value: unknown): Promise<CodexThread> {
    const thread = value as
      | (Partial<CodexThread> & {
          name?: unknown;
          preview?: unknown;
          ephemeral?: unknown;
          gitInfo?: { originUrl?: unknown };
        })
      | null;
    if (
      !thread ||
      !validCodexThreadId(thread.id) ||
      typeof thread.cwd !== "string" ||
      !path.isAbsolute(thread.cwd) ||
      thread.cwd.includes("\0") ||
      typeof thread.updatedAt !== "number" ||
      !Number.isFinite(thread.updatedAt) ||
      thread.ephemeral === true
    )
      throw this.unavailable();
    const origin = thread.gitInfo?.originUrl;
    const repository = githubRepository(origin);
    return {
      id: thread.id,
      title: codexTitle(thread.name, thread.preview),
      cwd: thread.cwd,
      updatedAt: thread.updatedAt,
      ...(repository && { repository }),
      available: await stat(thread.cwd).then(
        (info) => info.isDirectory(),
        () => false,
      ),
    };
  }

  private openReader(experimental = false) {
    // An idle reader must never crowd out a foreground request.
    if (this.children.size >= readerLimit) this.idleHistory?.connection.stop();
    if (this.stopped || this.children.size >= readerLimit)
      throw this.unavailable();
    const connection = new CodexConnection(
      this.environment,
      experimental ? 3000 : this.timeoutMs,
      undefined,
      () => {
        this.children.delete(connection);
        if (this.idleHistory?.connection === connection) {
          clearTimeout(this.idleHistory.timer);
          this.idleHistory = undefined;
        }
        this.historyWaiters.values().next().value?.();
      },
      [],
      experimental,
    );
    this.children.add(connection);
    return connection;
  }

  // Only saved transcript reads may reuse this process. Never park a reader
  // that could own a fork or writer. Give concurrent reads separate RPC limits.
  async withHistoryReader<T>(
    operation: (connection: CodexConnection) => Promise<T>,
  ): Promise<T> {
    // Opening six saved chats together can fill every reader before the
    // first tab loads. Wait briefly for a parked reader or a free slot.
    const deadline = Date.now() + 3000;
    while (
      !this.stopped &&
      !this.idleHistory &&
      this.children.size >= readerLimit
    ) {
      const remaining = deadline - Date.now();
      if (remaining <= 0 || this.historyWaiters.size >= 8)
        throw this.unavailable();
      await new Promise<void>((resolve) => {
        const wake = () => {
          clearTimeout(timer);
          this.historyWaiters.delete(wake);
          resolve();
        };
        const timer = setTimeout(wake, remaining);
        this.historyWaiters.add(wake);
      });
    }
    const idle = this.idleHistory;
    this.idleHistory = undefined;
    if (idle) clearTimeout(idle.timer);
    const connection = idle?.connection ?? this.openReader();
    try {
      const result = await operation(connection);
      if (this.children.has(connection) && !this.idleHistory) {
        const timer = setTimeout(() => connection.stop(), 15_000);
        timer.unref();
        this.idleHistory = { connection, timer };
        this.historyWaiters.values().next().value?.();
      }
      return result;
    } finally {
      if (this.idleHistory?.connection !== connection) connection.stop();
    }
  }

  async withReader<T>(
    operation: (connection: CodexConnection) => Promise<T>,
    experimental = false,
  ): Promise<T> {
    const connection = this.openReader(experimental);
    try {
      return await operation(connection);
    } finally {
      connection.stop();
    }
  }

  private async request(method: string, params: RpcObject): Promise<RpcObject> {
    try {
      return await this.withReader((connection) =>
        connection.request(method, params),
      );
    } catch {
      this.logger.warn("catalog.failed", { method });
      throw this.unavailable();
    }
  }
}

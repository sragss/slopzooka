import { threadTitle } from "./codex-names.js";
import { historyStamp, SavedCodex } from "./saved-codex.js";
import { threadContext } from "./thread-context.js";
import {
  threadArtifact,
  threadPreviewCSP,
  viewedThreadImage,
  workspaceThreadImage,
} from "./thread-artifacts.js";
import { createHash, randomUUID } from "node:crypto";
import { realpath, stat } from "node:fs/promises";
import path from "node:path";
import express, { type Express, type Request } from "express";
import type { SDKSessionInfo } from "@anthropic-ai/claude-agent-sdk";
import { validId } from "../../../packages/protocol/src/index.js";
import {
  maxThreadImageBytes,
  validThreadImageId,
  validThreadId,
  validThreadIcon,
  type ThreadCatalog,
  type ThreadIdentity,
  type ThreadItem,
  type ThreadSnapshot,
  type ThreadSummary,
  type ThreadTurn,
  type ThreadUpdate,
} from "../../../packages/protocol/src/threads.js";
import { CodexThreads } from "./codex-threads.js";
import { checkoutRepository } from "./git-worktrees.js";
import {
  type CodexConnection,
  entries,
  object,
  string,
} from "./codex-connection.js";
import {
  boundedTurns,
  codexItem,
  codexSummary,
  projectBrowserCompletion,
  readCodexHistoryPage,
  readCodexTurns,
  threadTextLimit,
  unwrapImagePrompt,
} from "./thread-projection.js";
import { ServiceError } from "./errors.js";
import type { Logger } from "./logger.js";
import {
  parseThreadTurn,
  threadCapabilities,
} from "./session-service-protocol.js";
import type { SessionServiceClient } from "./session-service-client.js";
import type { WorkspaceService } from "./workspace.js";
import { ThreadImages } from "./thread-images.js";
import { workspaceImagePrefix } from "./thread-image-reference.js";
import type { headsetCodexLaunch } from "./preview-launch.js";
import { resumeThreadTerminal } from "./codex-http.js";
import { ThreadIconCache } from "./thread-icons.js";
import { pendingAsyncQuestions, validAnswers } from "./thread-questions.js";
import {
  visualizationMarker,
  visualizationSpec,
  workspaceVisualization,
  workspaceVisualizationPrefix,
} from "./thread-visualization.js";

const directoryExists = (cwd: string) =>
  stat(cwd).then(
    (s) => s.isDirectory(),
    () => false,
  );
const notFound = () =>
  new ServiceError("This thread is unavailable on the Mac.", 404);
const claudeSDK = () => import("@anthropic-ai/claude-agent-sdk");
const codexFilter = {
  archived: false,
  currentAccountOnly: true,
  modelProviders: [],
  sourceKinds: ["cli", "vscode", "appServer", "exec"],
};

function identity(req: Request): ThreadIdentity {
  const { provider, id } = req.params;
  if ((provider !== "codex" && provider !== "claude") || !validThreadId(id))
    throw notFound();
  return { provider, id };
}

class ThreadHistory {
  constructor(private readonly codex: CodexThreads) {}

  async listCodex(): Promise<ThreadSummary[]> {
    return this.codex.withReader(async (rpc) => {
      const recent = await rpc.request("thread/list", {
        ...codexFilter,
        limit: 25,
        sortKey: "updated_at",
      });
      const sections = await rpc
        .request("threadSection/list", {})
        .catch(() => ({}));
      const pinned = entries(object(sections).data).find(
        (section) => section.name === "Pinned",
      );
      const pins = pinned
        ? entries(
            (
              (await rpc
                .request("thread/list", {
                  ...codexFilter,
                  limit: 25,
                  sectionId: pinned.id,
                  sortKey: "section_position",
                })
                .catch(() => ({}))) as { data?: unknown }
            ).data,
          )
        : [];
      const pinnedIDs = new Set(pins.map((row) => row.id));
      const threads = new Map<string, ThreadSummary>();
      for (const row of [...pins, ...entries(recent.data)]) {
        const summary = codexSummary(row);
        if (summary && !threads.has(summary.id))
          threads.set(summary.id, {
            ...summary,
            pinned: pinnedIDs.has(summary.id),
          });
      }
      return [...threads.values()];
    });
  }

  async listClaude(): Promise<ThreadSummary[]> {
    const sdk = await claudeSDK();
    return (await sdk.listSessions({ limit: 30 })).flatMap(
      (row) => this.claudeSummary(row) ?? [],
    );
  }

  async claude(id: string): Promise<ThreadSummary> {
    const sdk = await claudeSDK();
    const row = await sdk.getSessionInfo(id);
    const summary = row && this.claudeSummary(row);
    if (!summary) throw notFound();
    return {
      ...summary,
      canResumeTerminal: await directoryExists(summary.cwd),
    };
  }

  private claudeSummary(row: SDKSessionInfo): ThreadSummary | undefined {
    if (
      !row ||
      !validThreadId(row.sessionId) ||
      !row.cwd ||
      !path.isAbsolute(row.cwd) ||
      row.cwd.includes("\0")
    )
      return;
    return {
      provider: "claude",
      id: row.sessionId,
      cwd: row.cwd,
      title: threadTitle(row.customTitle || row.summary, "Claude Code session"),
      updatedAt: row.lastModified,
      canResumeTerminal: false,
    };
  }

  private async metadata(rpc: CodexConnection, id: string) {
    const result = await rpc.request("thread/read", {
      threadId: id,
      includeTurns: false,
    });
    const row = object(result.thread);
    const summary = codexSummary(row);
    if (summary?.id !== id) throw notFound();
    const thread = {
      ...summary,
      updatedAt:
        typeof row.updatedAt === "number" && Number.isFinite(row.updatedAt)
          ? row.updatedAt * 1000
          : summary.updatedAt,
      canResumeTerminal: await directoryExists(summary.cwd),
    };
    return { thread, file: string(row.path) };
  }

  async codexSummary(id: string): Promise<ThreadSummary> {
    return this.codex.withReader(
      async (rpc) => (await this.metadata(rpc, id)).thread,
    );
  }

  async codexSnapshot(id: string, liveCapable = false, requiresAttach = false) {
    return this.codex.withHistoryReader(async (rpc) => {
      const { thread, file } = await this.metadata(rpc, id);
      const stamp = await historyStamp(file);
      const { turns, hasOlderTurns } = await readCodexTurns(this.codex, id, {
        reader: rpc,
        activeUntil: stamp?.activeUntil,
      });
      const snapshot: ThreadSnapshot = {
        thread,
        revision: "",
        turns: boundedTurns(turns),
        hasOlderTurns,
        approvals: [],
        questions: pendingAsyncQuestions(turns).reverse().slice(0, 6),
        canSend: liveCapable && !requiresAttach && thread.canResumeTerminal,
        canEnableWriting:
          liveCapable && requiresAttach && thread.canResumeTerminal,
        busy: false,
      };
      return { snapshot, stamp };
    });
  }

  async claudeSnapshot(
    target: ThreadIdentity,
    instance: string,
  ): Promise<ThreadSnapshot> {
    const thread = await this.claude(target.id);
    const sdk = await claudeSDK();
    const history = await sdk.getSessionMessages(target.id, {
      dir: thread.cwd,
    });
    const turns: ThreadTurn[] = [];
    let turn: ThreadTurn | undefined;
    for (const row of history.slice(-100)) {
      const message = object(row.message);
      const blocks =
        typeof message.content === "string"
          ? [{ type: "text", text: message.content }]
          : entries(message.content);
      // A killed Claude process can leave a final failed tool result with
      // no assistant answer. A later answer completes the same turn.
      if (
        turn &&
        blocks.some((b) => b.type === "tool_result" && b.is_error === true)
      )
        turn.state = "interrupted";
      const items = blocks.flatMap((part, i): ThreadItem[] => {
        const id = `${row.uuid}:${i}`;
        if (part.type === "text")
          return [
            {
              id,
              kind: row.type === "user" ? "prompt" : "answer",
              text: string(part.text).slice(0, threadTextLimit),
            },
          ];
        return part.type === "tool_use"
          ? [
              {
                id,
                kind: "activity",
                label: "Tool",
                text: string(part.name).slice(0, 160),
              },
            ]
          : [];
      });
      if (!items.length) continue;
      if (!turn || items.some((item) => item.kind === "prompt")) {
        turn = { id: row.uuid, state: "completed", items: [] };
        turns.push(turn);
      }
      if (items.some((item) => item.kind === "answer"))
        turn.state = "completed";
      turn.items.push(...items);
    }
    return {
      thread,
      revision: `history:${instance}`,
      turns: boundedTurns(turns),
      approvals: [],
      canSend: false,
      busy: false,
    };
  }
}

function publicUpdate(
  update: ThreadUpdate,
  supportsImages = false,
): ThreadUpdate {
  const { snapshot } = update;
  if (!snapshot) return update;
  return {
    snapshot: {
      ...snapshot,
      canAttachImages:
        supportsImages &&
        (snapshot.canSend || snapshot.canEnableWriting === true),
      turns: publicTurns(snapshot.turns, snapshot.thread.provider === "codex"),
    },
  };
}

function publicTurns(turns: ThreadTurn[], isCodex: boolean): ThreadTurn[] {
  return turns.map((turn) => ({
    ...turn,
    items: turn.items.flatMap((raw) => {
      const projected = isCodex
        ? projectBrowserCompletion(raw, turn.state === "running")
        : raw;
      if (!projected) return [];
      const { imagePath: _imagePath, sources, ...item } = projected;
      // Retained session services can still hold the old prompt projection.
      if (item.kind === "prompt" && sources)
        item.text = unwrapImagePrompt(item.text, sources);
      return [
        {
          ...item,
          ...(sources
            ? { sources: sources.map(({ id, name }) => ({ id, name })) }
            : {}),
        },
      ];
    }),
  }));
}

export function installThreadRoutes(
  app: Express,
  codex: CodexThreads,
  sessions: SessionServiceClient,
  workspaces: WorkspaceService,
  logger: Logger,
  {
    home,
    capabilities,
    bindPreview,
  }: {
    home: string;
    capabilities: () => string[] | undefined;
    bindPreview?: ReturnType<typeof headsetCodexLaunch>;
  },
): void {
  const supports = (feature: keyof typeof threadCapabilities) =>
    capabilities()?.includes(threadCapabilities[feature]) === true;
  const history = new ThreadHistory(codex);
  const saved = new SavedCodex();
  async function liveSnapshot(
    threadID: string,
  ): Promise<ThreadSnapshot | undefined> {
    return (await sessions.liveThread(threadID))?.snapshot;
  }
  const uploads = new ThreadImages(home);
  const icons = new ThreadIconCache(codex);
  app.get("/api/threads/models", async (_req, res) => {
    if (!supports("live") || !supports("models")) {
      res.json({ models: [] });
      return;
    }
    res.json(
      await sessions.request("/live-codex/models", "GET", undefined, 20_000),
    );
  });
  app.get("/api/threads/icon/:kind/:id", async (req, res) => {
    const { kind, id } = req.params;
    if (
      (kind !== "app" && kind !== "site" && kind !== "mcp") ||
      !validThreadIcon(kind, id)
    )
      throw notFound();
    res.set("Cache-Control", "no-store").json(await icons.get({ kind, id }));
  });
  const instance = randomUUID();
  let catalog: Promise<ThreadCatalog> | undefined;
  app.get("/api/threads", async (_req, res) => {
    catalog ??= loadCatalog().finally(() => {
      catalog = undefined;
    });
    res.json(await catalog);
  });
  async function loadCatalog(): Promise<ThreadCatalog> {
    const warnings: ThreadCatalog["warnings"] = {};
    const safe = (
      provider: ThreadIdentity["provider"],
      read: Promise<ThreadSummary[]>,
    ) =>
      read.catch(() => {
        logger.warn("catalog.unavailable", { provider });
        warnings[provider] =
          `${provider === "claude" ? "Claude Code" : "Codex"} history is unavailable on this Mac.`;
        return [];
      });
    const canStartCodex = supports("live");
    const [codexRows, claudeRows, projects, active] = await Promise.all([
      safe("codex", history.listCodex()),
      safe("claude", history.listClaude()),
      workspaces.listWorkspaces(30),
      canStartCodex
        ? sessions.request<{ threads: ThreadSummary[] }>("/live-codex")
        : { threads: [] },
    ]);
    const local = new Map(codexRows.map((thread) => [thread.id, thread]));
    const missing = await codex.names.lookup(
      active.threads.filter((t) => !local.has(t.id)).map((t) => t.id),
    );
    for (const thread of active.threads) {
      const saved = local.get(thread.id);
      const metadata = missing.get(thread.id);
      const title =
        saved?.title ?? (metadata?.named ? metadata.title : thread.title);
      local.set(thread.id, { ...saved, ...thread, title });
    }
    const rows = [...local.values(), ...claudeRows];
    const threads = await Promise.all(
      rows.map(async (thread) => ({
        ...thread,
        canResumeTerminal: await directoryExists(thread.cwd),
      })),
    );
    const directories = [
      ...new Set(
        threads
          .filter((thread) => thread.canResumeTerminal && !thread.repository)
          .map((thread) => thread.cwd),
      ),
    ];
    const repositories = new Map<string, string>();
    for (let offset = 0; offset < directories.length; offset += 8) {
      await Promise.all(
        directories.slice(offset, offset + 8).map(async (directory) => {
          const repository = await checkoutRepository(directory);
          if (repository) repositories.set(directory, repository);
        }),
      );
    }
    for (const thread of threads)
      thread.repository ??= repositories.get(thread.cwd);
    return {
      threads,
      warnings,
      canStartCodex,
      workspaces: projects
        .filter((project) => project.existsOnDisk)
        .map((project) => ({
          id: project.workspaceId,
          title: project.name ?? project.repo.name,
        })),
    };
  }

  app.post("/api/threads/codex", async (req, res) => {
    const { requestId, workspaceId } = req.body ?? {};
    if (!validId(requestId) || !validId(workspaceId))
      throw new ServiceError("Choose a project first.", 400);
    requireLive();
    const workspace = await workspaces.getWorkspace(workspaceId);
    const cwd = await realpath(workspace.worktreePath).catch(() => {
      throw new ServiceError("The project folder is missing.", 409);
    });
    res.status(201).json(
      await sessions.request("/live-codex", "POST", {
        requestId,
        cwd,
        projectId: await workspaces.projectForDirectory(cwd),
      }),
    );
  });

  app.post("/api/threads/codex/:id/rename", async (req, res) => {
    const title = await codex.names.rename(req.params.id, req.body?.name);
    res.json({ title });
  });

  const pending = new Set<AbortController>();
  let browserPolls = 0;
  app.get("/api/threads/:provider/:id", async (req, res) => {
    const target = identity(req);
    const revision = string(req.query.after).slice(0, 100);
    const viewer = req.query.viewer ?? "";
    if (viewer !== "" && !validThreadId(viewer))
      throw new ServiceError("Invalid thread viewer.", 400);
    // Renames made by Desktop need not change the transcript file or the
    // retained writer revision. Give each viewer an opaque title suffix so
    // even a metadata-only change returns a new snapshot to every viewer.
    const metadata =
      target.provider === "codex"
        ? (await codex.names.lookup([target.id])).get(target.id)
        : undefined;
    const name = metadata?.named ? metadata.title : undefined;
    const suffix = name
      ? "~" + createHash("sha256").update(name).digest("base64url").slice(0, 16)
      : "";
    const after = !suffix
      ? revision
      : revision.endsWith(suffix)
        ? revision.slice(0, -suffix.length)
        : "";
    const sendUpdate = (update: ThreadUpdate, live = false) => {
      const snapshot = update.snapshot;
      if (snapshot && suffix) {
        update = {
          ...update,
          snapshot: {
            ...snapshot,
            revision: snapshot.revision + suffix,
            thread:
              live && name
                ? { ...snapshot.thread, title: name }
                : snapshot.thread,
          },
        };
      }
      res.json(publicUpdate(update, supports("images")));
    };
    const canSend = target.provider === "codex" && supports("live");
    if (res.destroyed) return;
    if (canSend) {
      if (pending.size >= 64)
        throw new ServiceError("Too many viewers. Try again shortly.", 503);
      const controller = new AbortController();
      res.once("close", () => controller.abort());
      pending.add(controller);
      // Six tabs can occupy every HTTP/1.1 connection to localhost. Keep
      // room for sends, approvals and terminal loads. Native requests use
      // bearer auth and have their own connection pool.
      const browserPoll = !req.header("Authorization") && !!after;
      if (browserPoll) browserPolls++;
      try {
        const update = await sessions.liveThread(
          target.id,
          {
            after,
            viewer,
            ...(browserPoll && browserPolls > 3 && { wait: "0" as const }),
          },
          controller.signal,
        );
        if (res.destroyed) return;
        if (update) {
          sendUpdate(update, true);
          return;
        }
      } catch (error) {
        if (res.destroyed) return;
        throw error;
      } finally {
        if (browserPoll) browserPolls--;
        pending.delete(controller);
      }
    }
    const requiresAttach = canSend && supports("writeAttach");
    if (target.provider === "claude") {
      res.json(
        after === `history:${instance}`
          ? {}
          : publicUpdate({
              snapshot: await history.claudeSnapshot(target, instance),
            }),
      );
      return;
    }
    const images = supports("images");
    const key = `${target.id}:${canSend}:${requiresAttach}:${images}`;
    const update = await saved.update(key, after, () =>
      history.codexSnapshot(target.id, canSend, requiresAttach),
    );
    if (!res.destroyed) sendUpdate(update);
  });

  app.get("/api/threads/:provider/:id/history", async (req, res) => {
    const target = identity(req);
    if (target.provider !== "codex") throw notFound();
    const cursor = req.query.cursor;
    if (
      cursor !== undefined &&
      (typeof cursor !== "string" || cursor.length > 2048)
    )
      throw new ServiceError("Invalid history cursor.", 400);
    const page = await readCodexHistoryPage(
      codex,
      target.id,
      cursor || undefined,
    );
    res
      .set("Cache-Control", "no-store")
      .json({ ...page, turns: publicTurns(page.turns, true) });
  });

  app.post("/api/threads/:provider/:id/questions", async (req, res) => {
    const target = identity(req);
    if (target.provider !== "codex") throw notFound();
    const { questionId, answers, requestId, viewerId } = req.body ?? {};
    if (
      typeof questionId !== "string" ||
      !questionId ||
      questionId.length > 160 ||
      !validAnswers(answers) ||
      !validId(requestId) ||
      (viewerId !== undefined && !validThreadId(viewerId))
    )
      throw new ServiceError("Invalid question answer.", 400);
    requireLive();
    res.json(
      await sessions.request(
        `/live-codex/${target.id}/questions`,
        "POST",
        { questionId, answers, requestId, viewerId },
        35_000,
      ),
    );
  });

  app.get("/api/threads/:provider/:id/context", async (req, res) => {
    const target = identity(req);
    const owned =
      target.provider === "codex" && supports("live")
        ? await liveSnapshot(target.id)
        : undefined;
    const thread =
      owned?.thread ??
      (target.provider === "codex"
        ? await history.codexSummary(target.id)
        : await history.claude(target.id));
    res.set("Cache-Control", "no-store").json(await threadContext(thread.cwd));
  });

  app.post("/api/threads/:provider/:id/attach", async (req, res) => {
    const target = identity(req);
    const { viewerId } = req.body ?? {};
    if (target.provider !== "codex") throw notFound();
    if (viewerId !== undefined && !validThreadId(viewerId))
      throw new ServiceError("Invalid thread viewer.", 400);
    requireLive();
    if (!supports("writeAttach"))
      throw new ServiceError(
        "Restart the Mac session service to enable writing.",
        503,
      );
    const owned = await liveSnapshot(target.id);
    const thread = owned?.thread ?? (await history.codexSummary(target.id));
    if (!owned && !thread.canResumeTerminal)
      throw new ServiceError(
        "This thread’s folder is missing on the Mac.",
        409,
      );
    res.json(
      await sessions.request(
        `/live-codex/${target.id}/attach`,
        "POST",
        { thread, viewerId },
        30_000,
      ),
    );
  });
  app.post(
    [
      "/api/threads/:provider/:id/branch",
      "/api/threads/:provider/:id/branch-worktree",
    ],
    async (req, res) => {
      const target = identity(req);
      const { requestId } = req.body ?? {};
      if (target.provider !== "codex") throw notFound();
      if (!validId(requestId))
        throw new ServiceError("Invalid branch request.", 400);
      requireLive();
      if (!supports("branch"))
        throw new ServiceError(
          "Restart the Mac session service to branch chats.",
          503,
        );
      const source =
        (await liveSnapshot(target.id))?.thread ??
        (await history.codexSummary(target.id));
      if (!(await directoryExists(source.cwd)))
        throw new ServiceError(
          "This thread’s folder is missing on the Mac.",
          409,
        );
      const native = /\/branch-worktree\/?$/i.test(req.path);
      if (native && !supports("worktree"))
        throw new ServiceError(
          "Branching into a worktree requires an updated session service. Restart it when you are ready to end existing terminals.",
          503,
        );
      const result = await sessions.request(
        "/live-codex/" + target.id + (native ? "/branch-worktree" : "/branch"),
        "POST",
        { requestId },
        35_000,
      );
      if (native) workspaces.invalidateDiscovery();
      res.status(201).json(result);
    },
  );
  app.post("/api/threads/:provider/:id/viewer-close", async (req, res) => {
    const target = identity(req);
    const { viewerId } = req.body ?? {};
    if (target.provider !== "codex") throw notFound();
    if (!validThreadId(viewerId))
      throw new ServiceError("Invalid thread viewer.", 400);
    if (!supports("live") || !supports("viewerClose")) {
      res.json({ ok: true });
      return;
    }
    res.json(
      await sessions.request(`/live-codex/${target.id}/viewer-close`, "POST", {
        viewerId,
      }),
    );
  });

  app.post("/api/threads/:provider/:id/end", async (req, res) => {
    const target = identity(req);
    if (target.provider !== "codex") throw notFound();
    requireLive();
    if (!supports("end"))
      throw new ServiceError(
        "Restart the Mac session service to end Codex sessions here.",
        503,
      );
    res.json(
      await sessions.request(
        `/live-codex/${target.id}/end`,
        "POST",
        {},
        45_000,
      ),
    );
  });

  app.post(
    "/api/threads/:provider/:id/images",
    express.raw({
      type: "application/octet-stream",
      limit: maxThreadImageBytes,
    }),
    async (req, res) => {
      const target = identity(req);
      if (target.provider !== "codex") throw notFound();
      requireLive();
      if (!supports("images"))
        throw new ServiceError(
          "Restart the Mac session service to attach images.",
          503,
        );
      if (
        !(await liveSnapshot(target.id))?.canSend &&
        !(await history.codexSummary(target.id)).canResumeTerminal
      )
        throw new ServiceError(
          "This thread’s folder is missing on the Mac.",
          409,
        );
      if (!Buffer.isBuffer(req.body))
        throw new ServiceError("Invalid image.", 400);
      const id = await uploads.put(
        target.id,
        string(req.query.name).slice(0, 160),
        req.body,
      );
      res.status(201).json({ id });
    },
  );
  app.post("/api/threads/:provider/:id/turns", async (req, res) => {
    const thread = identity(req);
    const turn = parseThreadTurn(req.body, validThreadImageId);
    if (thread.provider !== "codex" || !turn)
      throw new ServiceError("Invalid message.", 400);
    const { images, model, effort, allowSteering } = turn;
    if (images.length && !supports("images"))
      throw new ServiceError(
        "Restart the Mac session service to attach images.",
        503,
      );
    if ((model || effort) && !supports("models"))
      throw new ServiceError(
        "Restart the Mac session service to change models.",
        503,
      );
    requireLive();
    const snapshot = await liveSnapshot(thread.id);
    const canSteer = allowSteering && supports("steering");
    if (allowSteering && snapshot?.busy && !canSteer)
      throw new ServiceError(
        "Restart the Mac session service to steer a running turn.",
        503,
      );
    const summary = snapshot?.thread ?? (await history.codexSummary(thread.id));
    res.json(
      await sessions.sendTurn(summary, {
        ...turn,
        allowSteering: canSteer || undefined,
        images: await Promise.all(
          images.map((id) => uploads.locate(thread.id, id)),
        ),
      }),
    );
  });

  app.post("/api/threads/:provider/:id/interrupt", async (req, res) => {
    const thread = identity(req);
    if (thread.provider !== "codex") throw notFound();
    const { turnId } = req.body ?? {};
    if (!validId(turnId)) throw new ServiceError("Invalid turn request.", 400);
    requireLive();
    res.json(
      await sessions.request(`/live-codex/${thread.id}/interrupt`, "POST", {
        turnId,
      }),
    );
  });

  app.post("/api/threads/:provider/:id/approvals", async (req, res) => {
    const thread = identity(req);
    if (thread.provider !== "codex") throw notFound();
    const { approvalId, decision } = req.body ?? {};
    requireLive();
    res.json(
      await sessions.request(`/live-codex/${thread.id}/approvals`, "POST", {
        approvalId,
        decision,
      }),
    );
  });

  const previewDocuments = new Map<string, { html: string; expires: number }>();
  app.get("/thread/preview/:token", (req, res) => {
    const preview = previewDocuments.get(req.params.token);
    if (!preview || preview.expires < Date.now()) throw notFound();
    res
      .set({
        "Cache-Control": "no-store",
        "Content-Security-Policy": threadPreviewCSP,
        "Referrer-Policy": "no-referrer",
        "X-Content-Type-Options": "nosniff",
      })
      .type("html")
      .send(preview.html);
  });

  app.post("/api/threads/:provider/:id/artifact", async (req, res) => {
    const target = identity(req);
    if (target.provider !== "codex") throw notFound();
    const owned = supports("live") ? await liveSnapshot(target.id) : undefined;
    const { reference, edits, turnId } = req.body ?? {};
    const viewed =
      typeof reference === "string"
        ? /^(viewed|viewed-thumbnail)\/(.+)$/.exec(reference)
        : null;
    if (viewed) {
      const itemId = viewed[2];
      if (!validId(itemId)) throw notFound();
      const snapshot =
        owned ?? (await history.codexSnapshot(target.id)).snapshot;
      const imageFor = (item: ThreadItem) =>
        item.id === itemId
          ? item.imagePath
          : item.sources?.find((entry) => entry.id === itemId)?.imagePath;
      let imagePath = snapshot.turns
        .flatMap((turn) => turn.items)
        .map(imageFor)
        .find(Boolean);
      if (!imagePath && validId(turnId)) {
        const parentId = itemId.replace(/:source:\d+$/, "");
        const result = await codex.withReader((rpc) =>
          rpc.request("thread/items/read", {
            threadId: target.id,
            turnId,
            itemIds: [parentId],
          }),
        );
        const item = codexItem(object(entries(result.data)[0]?.item));
        if (item) imagePath = imageFor(item);
      }
      if (!imagePath) throw notFound();
      res
        .set("Cache-Control", "no-store")
        .json(
          await viewedThreadImage(
            snapshot.thread,
            imagePath,
            viewed[1] === "viewed-thumbnail",
            uploads.root(target.id),
          ),
        );
      return;
    }
    const workspacePreview =
      typeof reference === "string" &&
      reference.length <= 400 &&
      reference.startsWith(workspaceVisualizationPrefix);
    const workspaceImage =
      typeof reference === "string" &&
      reference.length <= 400 &&
      reference.startsWith(workspaceImagePrefix);
    const snapshot =
      owned ??
      (workspacePreview || workspaceImage
        ? (await history.codexSnapshot(target.id)).snapshot
        : undefined);
    const thread = snapshot?.thread ?? (await history.codexSummary(target.id));
    if (workspaceImage && snapshot) {
      const { itemId } = req.body;
      const items = snapshot.turns
        .filter((turn) => !turnId || turn.id === turnId)
        .flatMap((turn) => turn.items)
        .filter((item) => !itemId || item.id === itemId);
      // History pages can outlive the bounded snapshot. Resolve only the
      // specified item in this thread, never accept client-provided Markdown.
      if (!items.length && validId(turnId) && validId(itemId)) {
        const result = await codex.withReader((rpc) =>
          rpc.request("thread/items/read", {
            threadId: target.id,
            turnId,
            itemIds: [itemId],
          }),
        );
        const item = codexItem(object(entries(result.data)[0]?.item));
        if (item?.id === itemId) items.push(item);
      }
      res
        .set("Cache-Control", "no-store")
        .json(await workspaceThreadImage(thread, reference, items));
      return;
    }
    if (workspacePreview) {
      // A workspace outside the generated Codex directories can serve only HTML
      // referenced by a visualization marker in this thread's assistant output.
      const marked = snapshot?.turns.some((turn) =>
        turn.items.some(
          (item) =>
            (item.kind === "answer" || item.kind === "commentary") &&
            item.text.split(/\r?\n/).some((line) => {
              const match = visualizationMarker.exec(line.trimStart());
              const spec = match && visualizationSpec(match[1]!);
              return (
                spec && workspaceVisualization(thread, spec.path) === reference
              );
            }),
        ),
      );
      if (!marked) throw notFound();
    }
    const artifact = await threadArtifact(
      thread,
      reference,
      edits,
      workspacePreview,
    );
    res.set("Cache-Control", "no-store");
    if (
      artifact.type !== "text/html" ||
      !artifact.text ||
      req.body?.native === true
    ) {
      res.json(artifact);
      return;
    }
    while (previewDocuments.size >= 24)
      previewDocuments.delete(previewDocuments.keys().next().value!);
    const token = randomUUID();
    previewDocuments.set(token, {
      html: artifact.text,
      expires: Date.now() + 5 * 60_000,
    });
    res.json({
      name: artifact.name,
      type: artifact.type,
      previewURL: "/thread/preview/" + token,
    });
  });

  app.post("/api/threads/:provider/:id/resume", async (req, res) => {
    const target = identity(req);
    const { sessionId } = req.body ?? {};
    if (!validId(sessionId))
      throw new ServiceError("Invalid terminal request.", 400);
    const thread =
      target.provider === "codex"
        ? await history.codexSummary(target.id)
        : await history.claude(target.id);
    const session = await resumeThreadTerminal(
      thread,
      target.provider,
      sessionId,
      sessions,
      workspaces,
      target.provider === "codex" && bindPreview
        ? () => bindPreview(req, sessionId)
        : undefined,
    );
    res.status(201).json({ session });
  });

  function requireLive(): void {
    if (!supports("live"))
      throw new ServiceError(
        "Restart the Mac session service to enable live Codex threads.",
        503,
      );
  }
}

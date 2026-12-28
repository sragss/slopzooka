import path from "node:path";
import { validThreadId } from "../../../packages/protocol/src/threads.js";
import type { CodexThreads } from "./codex-threads.js";
import { object, string, type CodexConnection } from "./codex-connection.js";
import { ServiceError } from "./errors.js";

export function threadTitle(value: string, fallback: string): string {
  const line = value
    .split(/\r?\n/, 1)[0]!
    .replace(/\p{Cc}/gu, " ")
    .trim();
  return Array.from(line).slice(0, 80).join("") || fallback;
}

// A prompt preview is a display fallback. Never persist it as a user name.
export function codexTitle(name: unknown, preview: unknown): string {
  const saved = string(name)
    .trim()
    .replace(/\p{Cc}/gu, " ");
  return saved || threadTitle(string(preview), "Codex thread");
}

type Metadata = { title: string; cwd: string; named: boolean };
type Entry = {
  expires: number;
  value?: Metadata | null;
  pending?: Promise<void>;
};

async function metadata(rpc: CodexConnection, id: string): Promise<Metadata> {
  const result = await rpc.request("thread/read", {
    threadId: id,
    includeTurns: false,
  });
  const row = object(result.thread);
  const cwd = string(row.cwd);
  if (
    row.id !== id ||
    row.ephemeral === true ||
    !path.isAbsolute(cwd) ||
    cwd.includes("\0")
  )
    throw new ServiceError("Could not verify the saved Codex thread.", 409);
  return {
    title: codexTitle(row.name, row.preview),
    cwd,
    named: !!string(row.name).trim(),
  };
}

// One bounded, viewer-driven metadata cache in the HTTP companion. It holds
// no subscriptions and never resumes a conversation. Null means a verified
// missing thread, undefined means we couldn't check.
export class CodexNames {
  private readonly entries = new Map<string, Entry>();
  constructor(
    private readonly threads: Pick<
      CodexThreads,
      "withHistoryReader" | "withReader"
    >,
  ) {}

  private put(id: string, value: Entry) {
    this.entries.delete(id);
    this.entries.set(id, value);
    if (this.entries.size > 256)
      this.entries.delete(this.entries.keys().next().value!);
  }

  async lookup(ids: (string | undefined)[], refresh = false) {
    const keys = [...new Set(ids.filter(validThreadId))];
    const batch = new Map<string, Entry>();
    const waits = new Set<Promise<void>>();
    for (const id of keys) {
      const existing = this.entries.get(id);
      if (existing?.pending) waits.add(existing.pending);
      else if (refresh || !existing || existing.expires <= Date.now()) {
        // A temporary reader failure must not bring a stale launch label
        // back. A forced check (menu handoff) requires positive verification.
        const entry: Entry = {
          expires: Date.now() + 5000,
          value: refresh ? undefined : (existing?.value ?? undefined),
        };
        this.put(id, entry);
        batch.set(id, entry);
      }
    }
    if (batch.size) {
      const read = this.threads
        .withHistoryReader(async (rpc) => {
          const timeout = setTimeout(() => rpc.stop(), 2000);
          try {
            const rows = [...batch];
            for (let i = 0; i < rows.length; i += 12) {
              await Promise.all(
                rows.slice(i, i + 12).map(async ([id, entry]) => {
                  try {
                    entry.value = await metadata(rpc, id);
                  } catch (error) {
                    if (
                      error instanceof ServiceError &&
                      error.statusCode === 404
                    )
                      entry.value = null;
                  }
                }),
              );
            }
          } finally {
            clearTimeout(timeout);
          }
        })
        .catch(() => undefined)
        .finally(() => {
          for (const entry of batch.values()) delete entry.pending;
        });
      for (const entry of batch.values()) entry.pending = read;
      waits.add(read);
    }
    await Promise.all(waits);
    return new Map(keys.map((id) => [id, this.entries.get(id)?.value]));
  }

  async rename(id: string, value: unknown) {
    const name = string(value).trim();
    if (
      !validThreadId(id) ||
      !name ||
      name.length > 120 ||
      /[\p{Cc}\u2028\u2029]/u.test(name)
    )
      throw new ServiceError(
        "Use a single line of 1–120 characters for the Codex name.",
        400,
      );
    return this.threads.withReader(async (rpc) => {
      try {
        await metadata(rpc, id);
      } catch (error) {
        if (error instanceof ServiceError && error.statusCode === 404)
          throw new ServiceError(
            "Codex can’t find this saved chat. For a new chat, send the first message before renaming it.",
            404,
          );
        throw error;
      }
      try {
        await rpc.request("thread/name/set", { threadId: id, name });
      } finally {
        this.entries.delete(id);
      }
      const current = await metadata(rpc, id);
      if (!current.named || current.title !== name)
        throw new ServiceError(
          "Couldn’t confirm this name in Codex. Check the thread before trying again.",
          409,
        );
      // Replace the entry so a metadata read already in flight cannot undo the rename.
      this.put(id, { value: current, expires: Date.now() + 5000 });
      return current.title;
    });
  }
}

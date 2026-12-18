import { createHash } from "node:crypto";
import { stat } from "node:fs/promises";
import path from "node:path";
import type {
  ThreadSnapshot,
  ThreadUpdate,
} from "../../../packages/protocol/src/threads.js";

// Codex owns the transcript format. Only use its reported path as an
// invalidation hint, sampled BEFORE turns/list so racing writes are not lost.
export async function historyStamp(file: string) {
  if (!path.isAbsolute(file)) return;
  const info = await stat(file).catch(() => undefined);
  if (!info?.isFile()) return;
  return {
    file,
    key: [info.dev, info.ino, info.size, info.mtimeMs, info.ctimeMs].join(":"),
    modified: info.mtimeMs,
  };
}

type Stamp = Awaited<ReturnType<typeof historyStamp>>;
type Load = () => Promise<{ snapshot: ThreadSnapshot; stamp: Stamp }>;
type Checkpoint = { stamp: Stamp; revision: string; expires: number };

// Viewer-driven only. Retain bounded metadata, never transcripts or watchers.
export class SavedCodex {
  private readonly checkpoints = new Map<string, Checkpoint>();
  private readonly pending = new Map<string, Promise<ThreadSnapshot>>();

  async update(key: string, after: string, load: Load): Promise<ThreadUpdate> {
    const previous = this.checkpoints.get(key);
    if (
      previous &&
      previous.revision === after &&
      Date.now() < previous.expires
    ) {
      const { stamp } = previous;
      if (!stamp || (await historyStamp(stamp.file))?.key === stamp.key)
        return {};
    }
    let read = this.pending.get(key);
    if (!read) {
      read = this.read(key, load).finally(() => this.pending.delete(key));
      this.pending.set(key, read);
    }
    const snapshot = await read;
    return after === snapshot.revision ? {} : { snapshot };
  }

  private async read(key: string, load: Load) {
    const { snapshot, stamp } = await load();
    // Recheck metadata-only changes and recover when a path moves or is unavailable.
    let expires = Date.now() + (stamp ? 60_000 : 10_000);
    const last = snapshot.turns.at(-1);
    // A separate App Server reconstructs unfinished turns as interrupted.
    // Bound the visual hint so a crash cannot leave activity animating forever.
    if (
      stamp &&
      last?.state === "interrupted" &&
      last.startedAt !== undefined &&
      last.durationMs === undefined &&
      !last.items.some((item) => item.kind === "answer") &&
      stamp.modified + 30_000 > Date.now()
    ) {
      last.state = "running";
      expires = Math.min(expires, stamp.modified + 30_000);
    }
    const revision =
      "history:" +
      createHash("sha256")
        .update(JSON.stringify([key, snapshot]))
        .digest("base64url");
    this.checkpoints.delete(key);
    if (this.checkpoints.size >= 64)
      this.checkpoints.delete(this.checkpoints.keys().next().value!);
    this.checkpoints.set(key, { stamp, revision, expires });
    return { ...snapshot, revision };
  }
}

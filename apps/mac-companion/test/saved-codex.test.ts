import assert from "node:assert/strict";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import type { ThreadSnapshot } from "../../../packages/protocol/src/threads.js";
import { codexTurn } from "../src/thread-projection.js";
import { historyStamp, SavedCodex } from "../src/saved-codex.js";

test("saved viewers converge through racing writes, replacement, read failure and idle expiry", async (t) => {
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), "slz-follow-"));
  t.after(() => fs.rm(dir, { recursive: true, force: true }));
  const file = path.join(dir, "rollout");
  await fs.writeFile(file, "a");
  const saved = new SavedCodex();
  let reads = 0;
  let version = 0;
  let now = Date.now();
  t.mock.method(Date, "now", () => now);
  const load = async () => {
    reads++;
    const stamp = await historyStamp(file);
    const snapshot: ThreadSnapshot = {
      revision: "",
      busy: false,
      canSend: false,
      approvals: [],
      thread: {
        id: "one",
        provider: "codex",
        title: "test",
        cwd: dir,
        updatedAt: 1,
        canResumeTerminal: true,
      },
      turns: [
        codexTurn(
          {
            id: "t",
            status: "interrupted",
            startedAt: 1,
            items: [
              {
                id: "i",
                type: "agentMessage",
                phase: "commentary",
                text: String(version),
              },
            ],
          },
          undefined,
          (stamp?.activeUntil ?? 0) > now,
        )!,
      ],
    };
    return { snapshot, stamp };
  };
  const poll = (after: string) => saved.update("one", after, load);
  const first = await saved.update("one", "", async () => {
    const result = await load();
    await fs.writeFile(file + ".tmp", "b");
    await fs.rename(file + ".tmp", file);
    version++;
    return result;
  });
  const viewers = await Promise.all(
    Array.from({ length: 64 }, () => poll(first.snapshot!.revision)),
  );
  const latest = viewers[0]!.snapshot!;
  assert.equal(latest.turns[0]?.items[0]?.text, "1");
  for (const viewer of viewers) assert.deepEqual(viewer.snapshot, latest);
  assert.equal(reads, 2);
  await fs.appendFile(file, "invisible metadata");
  assert.deepEqual(await poll(latest.revision), {});
  assert.equal(reads, 3);
  for (let i = 0; i < 512; i++)
    assert.deepEqual(await poll(latest.revision), {});
  assert.equal(reads, 3);
  // A capability change must invalidate even a byte-identical transcript.
  assert.ok((await saved.update("other-mode", latest.revision, load)).snapshot);
  now += 31_000;
  assert.equal(
    (await poll(latest.revision)).snapshot?.turns[0]?.state,
    "interrupted",
  );
  await fs.unlink(file);
  await assert.rejects(
    saved.update("one", "", async () => {
      throw new Error("offline");
    }),
    /offline/,
  );
  const fallback = (await poll("")).snapshot!;
  version++;
  assert.deepEqual(await poll(fallback.revision), {});
  now += 11_000;
  assert.equal(
    (await poll(fallback.revision)).snapshot?.turns[0]?.items[0]?.text,
    "2",
  );
});

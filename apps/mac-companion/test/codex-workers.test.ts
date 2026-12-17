import { DevRecovery } from "../src/dev-recovery.js";
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs/promises";
import path from "node:path";
import { randomUUID } from "node:crypto";
import { CodexWorkers, type WorkerLaunch } from "../src/codex-workers.js";
import { SessionManager } from "../src/sessions.js";
const log = { info() {}, warn() {}, error() {} };
const client = "11111111-1111-4111-8111-111111111111";
const until = async (run: () => Promise<boolean>) => {
  for (let i = 0; i < 100; i++) {
    if (await run()) return;
    await new Promise((r) => setTimeout(r, 30));
  }
  throw new Error("Condition timed out");
};
test(
  "owned workers bind one terminal, deduplicate delivery, recover uncertain replies, scope Stop, and preserve approvals",
  { timeout: 30000 },
  async () => {
    const home = await fs.mkdtemp("/tmp/slz-worker-test-");
    const manager = new SessionManager(log);
    const workers = new CodexWorkers(
      home,
      manager,
      log,
      undefined,
      async () => [],
    );
    const sessionId = randomUUID();
    const launch: WorkerLaunch = {
      nativeControl: true,
      session: {
        id: sessionId,
        workspaceId: "fixture",
        cwd: home,
        profile: "codex",
        environment: {
          HOME: process.env.HOME!,
          PATH: process.env.PATH!,
          SHELL: "/bin/sh",
          SLZ_FIXTURE_SOCKET_DELAY: "1",
          TERM_PROGRAM: "iTerm.app",
          ITERM_SESSION_ID: "unrelated-parent",
          TERM_SESSION_ID: "unrelated-parent",
        },
      },
      clientId: client,
      executable: path.resolve(
        import.meta.dirname,
        "fixtures/codex-worker.mjs",
      ),
      task: "hold initial",
      previewConfig: home + "/unused.json",
      previewCommand: process.execPath,
      previewArgs: [],
    };
    const rows = async () =>
      (await fs.readFile(home + "/effects.jsonl", "utf8"))
        .trim()
        .split("\n")
        .map((line) => JSON.parse(line));
    try {
      const [a, b] = await Promise.all([
        workers.start(launch),
        workers.start(launch),
      ]);
      assert.equal(a.threadId, b.threadId);
      const environment = (await rows()).find((x) => x.event === "environment");
      assert.equal(environment.terminalProgram, "SlopZooka");
      assert.equal(environment.inheritedTerminalIdentity, false);
      assert.equal(manager.summaries().length, 1);
      assert.equal(manager.summaries()[0]!.codexThreadId, a.threadId);
      assert.equal((await rows()).filter((x) => x.event === "start").length, 1);
      assert.deepEqual(await workers.list(randomUUID()), []);
      // Keep the first worker active while eight more bind their own terminals.
      const siblings = await Promise.all(
        Array.from({ length: 8 }, () =>
          workers.start({
            ...launch,
            session: { ...launch.session, id: randomUUID() },
          }),
        ),
      );
      const sessionIds = manager.summaries().map((s) => s.id);
      assert.equal(new Set(sessionIds).size, 9);
      assert.deepEqual(
        new Set([sessionId, ...siblings.map((w) => w.sessionId)]),
        new Set(sessionIds),
      );
      await Promise.all(siblings.map((w) => workers.end(w.sessionId)));
      await assert.rejects(
        workers.start({ ...launch, task: "another task" }),
        /another launch/,
      );
      const queued = {
        requestId: "queued-1",
        text: "queued",
        mode: "queue" as const,
      };
      await workers.submit(sessionId, queued);
      await workers.submit(sessionId, queued);
      assert.equal((await rows()).filter((x) => x.event === "queue").length, 1);
      await assert.rejects(
        workers.submit(sessionId, { ...queued, text: "different" }),
        /different input/,
      );
      await assert.rejects(
        workers.submit(sessionId, {
          requestId: "stale",
          text: "steer",
          mode: "steer",
          expectedTurnId: "wrong",
        }),
        /changed/,
      );
      await workers.submit(sessionId, {
        requestId: "steer",
        text: "steer",
        mode: "steer",
        expectedTurnId: a.turnId,
      });
      await assert.rejects(
        workers.submit(sessionId, {
          requestId: "lost",
          text: "lose-reply reject-next-resume",
          mode: "queue",
        }),
        /uncertain|disconnected/,
      );
      const failedResume = (await workers.list(client))[0]!;
      assert.equal(
        failedResume.status,
        "unavailable",
        "A rejected resume is not a usable connection",
      );
      assert.equal(
        (await rows()).filter((x) => x.event === "resume-rejected").length,
        1,
      );
      await until(
        async () => (await workers.list(client))[0]?.status === "running",
      );
      const recovered = (await workers.list(client))[0]!; // reconnect, never resubmit
      assert.equal(
        recovered.status,
        "running",
        "Reconnect must restore the UI's active-turn state",
      );
      await workers.submit(sessionId, {
        requestId: "lost",
        text: "lose-reply reject-next-resume",
        mode: "queue",
      });
      assert.equal(
        (await rows()).filter(
          (x) => x.event === "queue" && x.request === "lost",
        ).length,
        1,
      );
      await workers.stop(sessionId, ["lost"]);
      const afterQueueStop = (await workers.list(client))[0]!;
      assert.equal(afterQueueStop.turnId, recovered.turnId);
      assert.equal(afterQueueStop.status, "running");
      await workers.stop(sessionId, ["steer"]);
      await until(
        async () => (await workers.list(client))[0]?.status === "interrupted",
      );
      const stopped = (await workers.list(client))[0]!;
      assert.equal(
        stopped.deliveries.find((d) => d.requestId === "queued-1")?.status,
        "queued",
      );
      assert.equal(
        stopped.deliveries.find((d) => d.requestId === "lost")?.status,
        "interrupted",
        "A successfully removed queued task must not remain queued in the conversation",
      );
      assert.equal(manager.summaries()[0]!.status, "running");
      // Queue belongs to Codex and Stop did not clear an unrelated follow-up.
      await workers.submit(sessionId, {
        requestId: "approval",
        text: "approval",
        mode: "queue",
      });
      await until(async () =>
        Boolean((await workers.list(client))[0]?.question),
      );
      const question = (await workers.list(client))[0]!.question!;
      assert.equal(
        (await rows()).filter((x) => x.event === "approval").length,
        0,
      );
      await workers.answer(sessionId, question.id, false);
      assert.equal(
        (await rows()).filter(
          (x) => x.event === "approval" && x.decision === "accept",
        ).length,
        0,
      );
      await assert.rejects(
        workers.answer(sessionId, question.id, true),
        /no longer/,
      );
      // Finish while the notification socket is down. Status/result must come
      // from the existing thread, without launching or submitting again.
      await until(
        async () => (await workers.list(client))[0]?.status === "interrupted",
      );
      await workers.submit(sessionId, {
        requestId: "offline-finish",
        text: "finish-offline",
        mode: "queue",
      });
      await until(async () => {
        const worker = (await workers.list(client))[0]!;
        return (
          worker.status === "completed" &&
          worker.deliveries.find((d) => d.requestId === "offline-finish")
            ?.status === "completed"
        );
      });
      assert.match((await workers.list(client))[0]!.result!, /^DONE /);
      const longReply = {
        requestId: "long-reply",
        text: "long-result",
        mode: "queue" as const,
      };
      await workers.submit(sessionId, longReply);
      await until(
        async () =>
          (await workers.list(client))[0]!.deliveries.find(
            (d) => d.requestId === "long-reply",
          )?.status === "completed",
      );
      const liveResult = (await workers.list(client))[0]!.result!;
      assert.match(
        liveResult,
        /^Outcome: fixture passed\./,
        "Bounded results retain the outcome paragraph, not just the tail",
      );
      assert.ok(liveResult.length <= 6000);
      const reconciled = await workers.submit(sessionId, longReply); // Same ID: read thread, never dispatch again.
      assert.equal(
        reconciled.result,
        liveResult,
        "Recovered results use the final answer, not earlier progress messages",
      );
      assert.equal(
        (await rows()).filter(
          (x) => x.event === "queue" && x.request === "offline-finish",
        ).length,
        1,
      );
    } finally {
      await workers.close();
      await manager.stop();
      await fs.rm(home, { recursive: true, force: true });
    }
  },
);

test("service replacement rejoins the original worker without replaying either delivery", async () => {
  const home = await fs.mkdtemp("/tmp/slz-rejoin-");
  const first = new SessionManager(log),
    next = new SessionManager(log);
  const recovery = new DevRecovery(home);
  const store = recovery.bindings;
  const old = new CodexWorkers(home, first, log, recovery);
  const fresh = new CodexWorkers(home, next, log, recovery);
  const id = randomUUID();
  const launch: WorkerLaunch = {
    session: {
      id,
      workspaceId: "fixture",
      cwd: home,
      profile: "codex",
      environment: {
        HOME: process.env.HOME!,
        PATH: process.env.PATH!,
        SHELL: "/bin/sh",
        PRIVATE: "private-marker",
      },
    },
    executable: path.resolve(import.meta.dirname, "fixtures/codex-worker.mjs"),
    clientId: client,
    task: "hold initial",
    previewCommand: process.execPath,
    previewArgs: [],
    previewConfig: home + "/unused",
  };
  const queue = {
    requestId: randomUUID(),
    mode: "queue" as const,
    text: "queued text",
  };
  try {
    await old.restore();
    const original = await old.start(launch);
    await old.submit(id, queue);
    await first.stop();
    const [name] = await fs.readdir(store);
    const raw = await fs.readFile(path.join(store, name!), "utf8");
    assert.doesNotMatch(raw, /private-marker|hold initial|queued text/);
    // A reachable socket with a different thread is not a recovery target.
    const stale = new CodexWorkers(home, next, log, recovery);
    await fs.writeFile(
      path.join(store, name!),
      JSON.stringify({ ...JSON.parse(raw), threadId: randomUUID() }),
    );
    await stale.restore();
    assert.equal((await stale.start(launch)).status, "unavailable");
    await assert.rejects(stale.submit(id, queue), { statusCode: 409 });
    assert.equal(next.summaries().length, 0);
    await stale.end(id);
    await fs.writeFile(path.join(store, name!), raw);
    await fresh.restore();
    const restored = await fresh.start(launch);
    assert.equal(restored.threadId, original.threadId);
    assert.equal(restored.turnId, original.turnId);
    assert.deepEqual(
      restored.deliveries.map((d) => d.status),
      ["running", "queued"],
    );
    assert.equal(next.summaries().length, 1);
    await fresh.submit(id, queue);
    await assert.rejects(
      fresh.submit(id, { ...queue, text: "different" }),
      /different input/,
    );
    const events = (await fs.readFile(home + "/effects.jsonl", "utf8"))
      .trim()
      .split("\n")
      .map((line) => JSON.parse(line).event);
    for (const event of ["start", "queue"])
      assert.equal(events.filter((e) => e === event).length, 1);
  } finally {
    await fresh.close();
    await old.close();
    await next.stop();
    await first.stop();
    await fs.rm(home, { recursive: true, force: true });
  }
});

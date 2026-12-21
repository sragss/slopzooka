import assert from "node:assert/strict";
import test from "node:test";
import { WorktreeLauncher, type WorktreeMode } from "../src/worktree-launch.js";

for (const [mode, tool] of [
  ["open", ""],
  ["open", "claude"],
  ["open", "codex"],
  ["open", "thread"],
  ["open", "opencode"],
  ["open", "antigravity"],
  ["shared", "antigravity"],
  ["shared", "claude"],
  ["shared", "thread"],
  ["native", "claude"],
  ["native", "thread"],
] satisfies [WorktreeMode, string][]) {
  test(
    "dashboard retries " +
      mode +
      " with " +
      (tool || "terminal") +
      " using the same checkout and launch ID",
    async () => {
      const creates: string[] = [];
      const launches: string[] = [];
      const post = async <T>(url: string, payload: unknown): Promise<T> => {
        const body = payload as Record<string, string>;
        if (url.endsWith("/shared-worktree")) {
          assert.equal(url, "/api/workspaces/from/shared-worktree");
          creates.push(body.requestId!);
          return { workspaceId: "destination" } as T;
        }
        const workspace = mode === "shared" ? "destination" : "from";
        if (tool === "thread" && mode !== "native") {
          assert.equal(url, "/api/threads/codex");
          assert.equal(body.workspaceId, workspace);
        } else {
          assert.equal(
            url,
            "/api/workspaces/" +
              workspace +
              (mode === "native" ? "/codex-worktree" : "/sessions"),
          );
          assert.equal(
            body.profile,
            mode === "native" ? "codex" : tool || null,
          );
        }
        launches.push((body.requestId ?? body.sessionId)!);
        if (launches.length === 1) throw new Error("lost response");
        return { thread: { id: "thread" }, session: { id: "session" } } as T;
      };
      const launcher = new WorktreeLauncher(post);
      const attempt = () => launcher.launch("from", mode, tool);
      await assert.rejects(attempt(), /lost response/);
      await attempt();
      await attempt();
      assert.ok(launches[0]);
      assert.equal(launches[0], launches[1]);
      assert.notEqual(launches[1], launches[2]);
      assert.deepEqual(creates, mode === "shared" ? launches : []);
    },
  );
}

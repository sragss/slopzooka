// Minimal local Codex stand-in. Everything, including the Git repository
// and writer locks, lives under the test's temporary directory.
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import { join } from "node:path";
import readline from "node:readline";
import { randomUUID } from "node:crypto";
import assert from "node:assert/strict";

const {
  CODEX_HOME: home,
  TEST_REPO: repo,
  SLOPZOOKA_SESSION_ID: session,
} = process.env;
const args = process.argv.slice(2);
const reply = (value) => console.log(JSON.stringify(value));
const git = (...args) =>
  execFileSync("git", ["-C", repo, "-c", "core.hooksPath=/dev/null", ...args], {
    encoding: "utf8",
  }).trim();
if (args[0] === "app-server") {
  readline.createInterface({ input: process.stdin }).on("line", (line) => {
    const { id, method, params } = JSON.parse(line);
    if (id == null) return;
    let result = {};
    if (method === "thread/read") {
      const threadId = params.threadId;
      const record = join(home, threadId);
      const cwd = fs.existsSync(record)
        ? fs.readFileSync(record, "utf8")
        : repo;
      result = { thread: { id: threadId, cwd } };
    }
    if (method === "thread/start") {
      fs.writeFileSync(join(home, "project"), params.projectId);
      result = { thread: { id: randomUUID(), cwd: params.cwd } };
    }
    reply({ id, result });
  });
} else {
  if (session)
    assert.deepEqual(args, ["--worktree", "--no-daemon", "--cd", repo]);
  else
    assert.deepEqual(args, [
      "exec",
      "fork",
      process.env.SOURCE_THREAD,
      "--worktree",
      "--json",
    ]);
  const id = randomUUID();
  const cwd = join(home, "worktrees", session ?? id, "project");
  git("worktree", "add", "--detach", "-q", cwd, "HEAD");
  const admin = git("-C", cwd, "rev-parse", "--absolute-git-dir");
  fs.writeFileSync(
    join(admin, "codex-thread.json"),
    JSON.stringify({ version: 1, ownerThreadId: id }),
  );
  fs.writeFileSync(join(home, id), cwd);
  if (session) {
    const dir = join(home, "thread-writer-locks");
    fs.mkdirSync(dir, { recursive: true });
    fs.openSync(join(dir, id + ".lock"), "w");
    setInterval(() => {}, 1000);
  } else {
    reply({
      type: "thread.started",
      thread_id: process.env.BAD_OWNER ? randomUUID() : id,
    });
  }
}

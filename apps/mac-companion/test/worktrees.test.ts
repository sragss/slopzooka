import assert from "node:assert/strict";
import test, { type TestContext } from "node:test";
import fs from "node:fs/promises";
import path from "node:path";
import os from "node:os";
import { execFileSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { setTimeout as delay } from "node:timers/promises";
import type { Logger } from "../src/logger.js";
import {
  checkoutAt,
  checkoutId,
  gitEnvironment,
  gitWorktrees,
} from "../src/git-worktrees.js";
import { codexCheckoutHints, codexOwner } from "../src/codex-worktrees.js";
import { LiveCodex } from "../src/codex-live.js";
import { SessionManager } from "../src/sessions.js";

const logger = { info() {}, warn() {}, error() {} } as unknown as Logger;
async function fixture(t: TestContext) {
  const home = await fs.realpath(
    await fs.mkdtemp(path.join(os.tmpdir(), "slz-checkouts-")),
  );
  const repo = path.join(home, "repo with spaces");
  const codex = path.join(home, "codex");
  const gitEnv = gitEnvironment();
  const env = {
    ...gitEnv,
    CODEX_HOME: codex,
    TEST_REPO: repo,
    SOURCE_THREAD: randomUUID(),
    SHELL: "/bin/sh",
    SLOPZOOKA_CODEX_COMMAND:
      JSON.stringify(process.execPath) +
      " " +
      JSON.stringify(
        path.join(import.meta.dirname, "fixtures/worktree-codex.mjs"),
      ),
  };
  const git = (...args: string[]) =>
    execFileSync(
      "git",
      ["-C", repo, "-c", "core.hooksPath=/dev/null", ...args],
      { encoding: "utf8", env: gitEnv },
    ).trim();
  t.after(async () => {
    await fs.rm(home, { recursive: true, force: true });
  });
  await fs.mkdir(repo);
  await fs.mkdir(codex);
  git("init", "--template=", "-q", "-b", "main");
  git(
    "-c",
    "user.name=Fixture",
    "-c",
    "user.email=test@example.invalid",
    "commit",
    "--no-gpg-sign",
    "-qm",
    "initial",
    "--allow-empty",
  );
  return { repo, codex, home, env, git };
}

async function workspaceFixture(t: TestContext) {
  const data = await fixture(t);
  const { home } = data;
  const oldHome = process.env.SLOPZOOKA_HOME;
  process.env.SLOPZOOKA_HOME = home;
  t.after(() => {
    if (oldHome === undefined) delete process.env.SLOPZOOKA_HOME;
    else process.env.SLOPZOOKA_HOME = oldHome;
  });
  // Workspace paths are captured at module load. Keep each test's index isolated.
  const {
    WorkspaceService,
    workspacePaths,
  }: typeof import("../src/workspace.js") = await import(
    new URL("../src/workspace.ts?" + randomUUID(), import.meta.url).href
  );
  return {
    ...data,
    WorkspaceService,
    index: workspacePaths().workspaceIndexPath,
  };
}

test("a replaced managed checkout cannot inherit an ID, retry, frontend or launch", async (t) => {
  const { home, git, WorkspaceService, index } = await workspaceFixture(t);
  const registry = () => new WorkspaceService(logger, async () => []);
  const service = registry();
  const source = await service.createLocalRepo("primary", null);
  const request = randomUUID();
  const { worktreePath, workspaceId } = await service.createShared(
    source.workspaceId,
    request,
  );
  const before = await fs.readFile(index, "utf8");
  const moved = path.join(home, "moved");
  git("-C", source.worktreePath, "worktree", "move", worktreePath, moved);
  git("worktree", "add", "-q", "--detach", worktreePath, "HEAD");
  const marker = path.join(worktreePath, "untracked");
  await fs.writeFile(marker, "untouched");
  const inventory = () =>
    git("-C", source.worktreePath, "worktree", "list", "--porcelain", "-z");
  const initial = inventory();
  for (const instance of [service, registry()]) {
    const rows = await instance.listWorkspaces(null, false, true);
    assert.equal(
      rows.find((w) => w.workspaceId === workspaceId)?.existsOnDisk,
      false,
    );
    assert.ok(
      !(await instance.frontendWorkspaces()).some(
        (w) => w.workspaceId === workspaceId,
      ),
    );
    const stale = /changed|replaced|unavailable/;
    await assert.rejects(instance.getWorkspace(workspaceId), stale);
    await assert.rejects(instance.workspaceForDirectory(worktreePath), stale);
    await assert.rejects(
      instance.reopenWorkspace(workspaceId, "claude"),
      stale,
    );
    await assert.rejects(
      instance.createShared(workspaceId, randomUUID()),
      stale,
    );
    await assert.rejects(
      instance.createShared(source.workspaceId, request),
      stale,
    );
  }
  assert.equal(await fs.readFile(index, "utf8"), before);
  assert.equal(inventory(), initial);
  assert.equal(await fs.readFile(marker, "utf8"), "untouched");
  // A different registration of the SAME clone is a different worktree too.
  git("worktree", "move", worktreePath, path.join(home, "other"));
  git(
    "-C",
    source.worktreePath,
    "worktree",
    "add",
    "-q",
    "--detach",
    worktreePath,
    "HEAD",
  );
  await assert.rejects(
    registry().getWorkspace(workspaceId),
    /changed|replaced/,
  );
  // Older indexes have no persisted fingerprint. Validate their links against
  // the recorded clone even on a cold start, without rewriting the index.
  const legacy = JSON.parse(before).map(
    ({ checkoutIdentity: _, ...row }: Record<string, unknown>) => row,
  );
  await fs.writeFile(index, JSON.stringify(legacy));
  git(
    "-C",
    source.worktreePath,
    "worktree",
    "move",
    worktreePath,
    path.join(home, "third"),
  );
  git("worktree", "add", "-q", "--detach", worktreePath, "HEAD");
  await assert.rejects(
    registry().getWorkspace(workspaceId),
    /changed|replaced/,
  );
  assert.equal(await fs.readFile(index, "utf8"), JSON.stringify(legacy));
});

test("Git, native Codex and legacy records share one read-only catalog without adopting external checkouts", async (t) => {
  const { repo, home, git, WorkspaceService, index } =
    await workspaceFixture(t);
  const managed = path.join(home, "legacy");
  const archived = path.join(home, "hidden");
  const native = path.join(home, "custom", "abc", "project");
  const other = path.join(home, "claude worktree");
  for (const dir of [managed, archived, native, other])
    git("worktree", "add", "-q", "--detach", dir, "HEAD");
  git("worktree", "lock", "--reason", "in use", other);
  const owner = randomUUID();
  const metadata = path.join(
    git("-C", native, "rev-parse", "--absolute-git-dir"),
    "codex-thread.json",
  );
  const content = JSON.stringify({ version: 1, ownerThreadId: owner });
  await fs.writeFile(metadata, content);
  const dirty = path.join(native, "untracked.txt");
  await fs.writeFile(dirty, "retain");
  const nested = path.join(native, "subfolder");
  await fs.mkdir(nested);
  const alias = path.join(home, "alias");
  await fs.symlink(repo, alias);
  await fs.mkdir(path.dirname(index), { recursive: true });
  const now = new Date().toISOString();
  const record = {
    clusterId: "existing",
    repo: { name: "project", nameWithOwner: "org/project" },
    localCheckoutPath: repo,
    worktreePath: managed,
    branchName: "old",
    baseRef: "main",
    name: "My label",
    profile: "claude",
    createdAt: now,
    updatedAt: now,
  };
  const original = JSON.stringify([
    record,
    { ...record, clusterId: "hidden", archivedAt: now, worktreePath: archived },
  ]);
  await fs.writeFile(index, original);
  const hints = [
    { directory: alias, projectId: "proj" },
    { directory: nested },
    { directory: other },
  ];
  const service = new WorkspaceService(logger, async () => [...hints]);
  const inventory = () => git("worktree", "list", "--porcelain", "-z");
  const before = inventory();
  const rows = await service.listWorkspaces(100);
  assert.equal(rows.length, 4);
  assert.equal(rows.filter((row) => row.isPrimary).length, 1);
  assert.equal(
    rows.find((r) => r.workspaceId === "existing")?.name,
    "My label",
  );
  assert.equal(rows.find((r) => r.worktreePath === other)?.origin, "git");
  assert.equal((await service.listWorkspaces(100, true)).length, 5);
  const tree = rows.find((r) => r.codexThreadId === owner)!;
  assert.equal(tree.origin, "codex");
  assert.match(tree.branchName, /Detached HEAD/);
  assert.equal(
    (await service.workspaceForDirectory(nested))?.workspaceId,
    tree.workspaceId,
  );
  assert.equal(await service.projectForDirectory(nested), "proj");
  for (const profile of [
    "claude",
    "opencode",
    "antigravity",
    "codex",
    null,
  ] as const) {
    assert.equal(
      (await service.reopenWorkspace(tree.workspaceId, profile)).worktreePath,
      native,
    );
  }
  assert.equal((await service.frontendWorkspaces()).length, 4);
  await service.renameWorkspace(tree.workspaceId, "Local Name");
  await service.archiveWorkspace(tree.workspaceId);
  const restarted = new WorkspaceService(logger, async () => [...hints]);
  assert.equal((await restarted.listWorkspaces(100)).length, 3);
  assert.equal(
    (await restarted.getWorkspace(tree.workspaceId)).name,
    "Local-Name",
  );
  assert.equal(await fs.readFile(index, "utf8"), original);
  assert.equal(inventory(), before);
  assert.equal(await fs.readFile(metadata, "utf8"), content);
  assert.equal(await fs.readFile(dirty, "utf8"), "retain");
  hints.push({ directory: repo, projectId: "other" });
  await fs.writeFile(
    metadata,
    JSON.stringify({ version: 2, ownerThreadId: owner }),
  );
  const refreshed = await service.listWorkspaces(100, true, true);
  assert.equal(
    refreshed.find((r) => r.workspaceId === tree.workspaceId)?.origin,
    "git",
  );
  assert.equal(await service.projectForDirectory(nested), undefined);
  const moved = path.join(home, "moved");
  git("worktree", "move", native, moved);
  git("worktree", "add", "-q", "--detach", native, "HEAD");
  await assert.rejects(
    service.getWorkspace(tree.workspaceId),
    /changed|not found/,
  );
  assert.equal(
    await fs.readFile(path.join(moved, "untracked.txt"), "utf8"),
    "retain",
  );
  const id = randomUUID();
  const first = await service.createShared("existing", id);
  assert.deepEqual(
    await service.createShared("existing", id),
    first,
    "A retry must return the original launch response without private index fields",
  );
  assert.equal(
    git("-C", first.worktreePath, "rev-parse", "HEAD"),
    git("-C", managed, "rev-parse", "HEAD"),
  );
  assert.equal(
    (await service.listWorkspaces(100, false, true)).filter(
      (w) => w.worktreePath === first.worktreePath,
    ).length,
    1,
  );
});

test("a shared checkout of an external source persists only its own metadata", async (t) => {
  const { home, repo, git, WorkspaceService, index } =
    await workspaceFixture(t);
  const other = path.join(home, "external");
  git("worktree", "add", "-q", "--detach", other, "HEAD");
  const open = () =>
    new WorkspaceService(logger, async () => [{ directory: repo }]);
  const service = open();
  const source = (await service.listWorkspaces(null)).find(
    (row) => row.worktreePath === other,
  )!;
  const shared = await service.createShared(source.workspaceId, randomUUID());
  await service.renameWorkspace(shared.workspaceId, "From Git");
  const saved = JSON.parse(await fs.readFile(index, "utf8"));
  const restarted = open();
  assert.equal(
    saved.find(
      (row: { workspaceId: string }) => row.workspaceId === shared.workspaceId,
    )?.name,
    "From-Git",
  );
  assert.ok(
    !saved.some(
      (row: { workspaceId: string }) => row.workspaceId === source.workspaceId,
    ),
  );
  assert.equal(
    (await restarted.getWorkspace(shared.workspaceId)).name,
    "From-Git",
  );
});

test("a symlink replacing a legacy checkout cannot claim a sibling of the same clone", async (t) => {
  const { home, repo, git, WorkspaceService, index } =
    await workspaceFixture(t);
  const sibling = path.join(home, "older");
  const original = path.join(home, "original");
  for (const directory of [sibling, original])
    git("worktree", "add", "-q", "--detach", directory, "HEAD");
  const now = new Date().toISOString();
  await fs.mkdir(path.dirname(index), { recursive: true });
  const contents = JSON.stringify([
    {
      clusterId: "legacy",
      repo: { nameWithOwner: "org/project", name: "project" },
      worktreePath: original,
      localCheckoutPath: repo,
      branchName: "old",
      baseRef: "main",
      createdAt: now,
      updatedAt: now,
    },
  ]);
  await fs.writeFile(index, contents);
  git("worktree", "move", original, path.join(home, "moved"));
  await fs.symlink(sibling, original);
  const service = new WorkspaceService(logger);
  await assert.rejects(service.getWorkspace("legacy"), /changed/);
  const rows = await service.listWorkspaces(null);
  assert.equal(
    rows.find((row) => row.workspaceId === "legacy")?.existsOnDisk,
    false,
  );
  const actual = rows.find((row) => row.worktreePath === sibling);
  assert.ok(actual?.existsOnDisk);
  assert.equal(
    (await service.workspaceForDirectory(sibling))?.workspaceId,
    actual.workspaceId,
  );
  assert.equal(await fs.readFile(index, "utf8"), contents);
  assert.equal(await fs.readlink(original), sibling);
});

test("native forks verify the owner and clone, preserve request identity and never claim a writer", async (t) => {
  const { repo, env, codex, git } = await fixture(t);
  Object.assign(env, { GIT_DIR: path.join(codex, "unrelated.git") });
  const live = new LiveCodex(
    logger,
    { hasCodexTerminal: () => false, hasTerminalWriter: async () => false },
    env,
  );
  t.after(() => live.stop());
  const [a, b] = await Promise.all([
    live.branch(env.SOURCE_THREAD, "fork", true),
    live.branch(env.SOURCE_THREAD, "fork", true),
  ]);
  assert.equal(a.id, b.id);
  assert.equal(live.owns(a.id), false);
  assert.equal((await codexCheckoutHints(codex)).length, 1);
  const fork = (await gitWorktrees((await checkoutAt(repo))!)).find(
    (w) => w.root === a.cwd,
  )!;
  assert.equal(await codexOwner(fork.gitDir), a.id);
  await live.start(a.cwd, "new", "project-123");
  assert.equal(
    await fs.readFile(path.join(codex, "project"), "utf8"),
    "project-123",
  );
  Object.assign(env, { BAD_OWNER: "1" });
  await assert.rejects(live.branch(env.SOURCE_THREAD, "bad", true), /verify/);
  const after = git("worktree", "list", "--porcelain");
  await assert.rejects(live.branch(env.SOURCE_THREAD, "bad", true), /verify/);
  assert.equal(git("worktree", "list", "--porcelain"), after);
});

test(
  "simultaneous native PTYs bind only to their own registered checkout",
  { skip: process.platform !== "darwin" },
  async (t) => {
    const { repo, env, codex } = await fixture(t);
    Object.assign(env, { GIT_COMMON_DIR: path.join(codex, "unrelated.git") });
    const manager = new SessionManager();
    const launch = (id: string) =>
      manager.create(
        "source",
        repo,
        "codex",
        id,
        env,
        undefined,
        undefined,
        true,
      );
    try {
      for (const id of ["one", "two"])
        assert.match(launch(id).workspaceId, /^pending-/);
      for (
        let n = 0;
        n < 100 && manager.summaries().some((s) => !s.codexThreadId);
        n++
      )
        await delay(100);
      const sessions = manager.summaries();
      assert.equal(sessions.length, 2);
      for (const session of sessions) {
        assert.ok(
          session.codexThreadId,
          "Missing checkout binding for PTY " + session.id,
        );
        assert.equal(
          session.cwd,
          path.join(codex, "worktrees", session.id, "project"),
        );
        assert.equal(
          session.workspaceId,
          checkoutId((await checkoutAt(session.cwd))!),
        );
        assert.equal(launch(session.id).workspaceId, session.workspaceId);
        assert.throws(
          () => manager.create("source", repo, "codex", session.id, env),
          /already used/,
        );
      }
    } finally {
      await manager.stop();
    }
  },
);

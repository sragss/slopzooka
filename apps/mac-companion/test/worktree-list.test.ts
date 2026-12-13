import assert from "node:assert/strict";
import test from "node:test";
import {
  hasDuplicateWorktreeTitle,
  worktreeGroups,
  worktreeTitle,
  type Workspace,
} from "../src/worktree-list.js";

const first: Workspace = {
  workspaceId: "first",
  repo: { nameWithOwner: "org/editor" },
  branchName: "main",
  worktreePath: "/projects/one",
  origin: "git",
  name: "Main checkout",
  existsOnDisk: true,
};
const second: Workspace = {
  ...first,
  workspaceId: "second",
  worktreePath: "/projects/two",
  origin: "codex",
};
const other: Workspace = {
  ...first,
  workspaceId: "other",
  repo: { nameWithOwner: "org/archive" },
  branchName: "fix/styles",
  worktreePath: "/old folder",
  existsOnDisk: false,
};
const rows = [first, other, second];

test("repository groups retain catalog order, unavailable rows and distinct clones with the same label", () => {
  assert.deepEqual(
    [...worktreeGroups(rows, "   ")],
    [
      ["org/editor", [first, second]],
      ["org/archive", [other]],
    ],
  );
});

test("source details disambiguate identical titles even when search hides the other clone", () => {
  const result = worktreeGroups(rows, "two").get("org/editor");
  assert.deepEqual(result, [second]);
  assert.equal(hasDuplicateWorktreeTitle(second, rows), true);
  assert.equal(hasDuplicateWorktreeTitle(other, rows), false);
  assert.equal(hasDuplicateWorktreeTitle({ ...first }, [first]), false);
  const unnamed = { ...second, name: undefined };
  assert.equal(worktreeTitle(unnamed), "org/editor / main");
  assert.equal(hasDuplicateWorktreeTitle(unnamed, [first, unnamed]), false);
});

test("search matches words across fields of one checkout without changing the full list", () => {
  assert.deepEqual(
    [...worktreeGroups(rows, "  EDITOR  two MAIN codex ")],
    [["org/editor", [second]]],
  );
  assert.equal(worktreeGroups(rows, "one codex").size, 0);
  assert.deepEqual(
    [...worktreeGroups(rows, "styles old folder")],
    [["org/archive", [other]]],
  );
  assert.deepEqual(worktreeGroups(rows, "").get("org/editor"), [first, second]);
});

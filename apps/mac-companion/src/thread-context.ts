import { execFile } from "node:child_process";
import path from "node:path";
import { promisify } from "node:util";
import type { ThreadContext } from "../../../packages/protocol/src/threads.js";

const execute = promisify(execFile);
const pending = new Map<string, Promise<ThreadContext>>();

export async function threadContext(cwd: string): Promise<ThreadContext> {
  const existing = pending.get(cwd);
  if (existing) return existing;
  if (pending.size >= 12) return {};
  const result = readContext(cwd);
  pending.set(cwd, result);
  try {
    return await result;
  } finally {
    pending.delete(cwd);
  }
}

async function readContext(cwd: string): Promise<ThreadContext> {
  const git = (args: string[]) =>
    execute("git", ["-C", cwd, "-c", "core.fsmonitor=false", ...args], {
      timeout: 2600,
      maxBuffer: 512 * 1024,
      env: {
        ...process.env,
        GIT_DIR: undefined,
        GIT_WORK_TREE: undefined,
        GIT_INDEX_FILE: undefined,
        GIT_OPTIONAL_LOCKS: "0",
      },
    }).then(({ stdout }) => stdout);
  const [root, common] = (
    await git([
      "rev-parse",
      "--show-toplevel",
      "--path-format=absolute",
      "--git-common-dir",
    ]).catch(() => "")
  )
    .trimEnd()
    .split("\n");
  if (!root) return {};
  const flags = [
    "--numstat",
    "-z",
    "--no-ext-diff",
    "--no-textconv",
    "--no-renames",
  ];
  const [branch, diff] = await Promise.all([
    git(["symbolic-ref", "--short", "HEAD"])
      .then((value) => value.trim())
      .catch(() => "Detached HEAD"),
    git(["diff", ...flags, "HEAD", "--"]).catch(() => undefined),
  ]);
  const checkout =
    common && path.basename(common) === ".git" ? path.dirname(common) : root;
  const repository = { name: path.basename(checkout), branch };
  if (diff === undefined) return { repository };
  let added = 0;
  let removed = 0;
  let files = 0;
  for (const record of diff.split("\0")) {
    const match = /^(\d+|-)\t(\d+|-)\t/.exec(record);
    if (!match) continue;
    files++;
    if (match[1] !== "-") added += Number(match[1]);
    if (match[2] !== "-") removed += Number(match[2]);
  }
  return { repository: { ...repository, changes: { added, removed, files } } };
}

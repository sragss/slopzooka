import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs/promises";
import path from "node:path";
import { promisify } from "node:util";

const run = promisify(execFile);

export function githubRepository(origin: unknown): string | undefined {
  return typeof origin === "string"
    ? /^(?:https:\/\/github\.com\/|ssh:\/\/git@github\.com\/|git@github\.com:)([a-z\d-]+\/[a-z\d_.-]+?)\/?$/i
        .exec(origin)?.[1]
        ?.replace(/\.git$/i, "")
    : undefined;
}

export async function checkoutRepository(
  directory: string,
): Promise<string | undefined> {
  const origin = await inspect(
    directory,
    "config",
    "--local",
    "--get",
    "remote.origin.url",
  ).catch(() => undefined);
  return githubRepository(origin?.trim());
}

export type Checkout = {
  root: string;
  common: string;
  gitDir: string;
  registration: string;
  created: number;
};

export type GitWorktree = Checkout & {
  id: string;
  primary: string;
  branch: string;
  head: string;
};

export type RepoHint = { directory: string; projectId?: string };

// Run reads and writes against the selected clone even when a parent
// shell or Git hook supplied its own repository or index.
export function gitEnvironment(
  environment: NodeJS.ProcessEnv = process.env,
): NodeJS.ProcessEnv {
  // node-pty serializes undefined values as the literal string "undefined".
  const env = { ...environment };
  delete env.GIT_DIR;
  delete env.GIT_COMMON_DIR;
  delete env.GIT_WORK_TREE;
  delete env.GIT_INDEX_FILE;
  return env;
}

async function inspect(directory: string, ...args: string[]) {
  const { stdout } = await run(
    "git",
    ["-C", directory, "-c", "core.fsmonitor=false", ...args],
    {
      timeout: 2500,
      maxBuffer: 1024 * 1024,
      env: {
        ...gitEnvironment(),
        GIT_OPTIONAL_LOCKS: "0",
      },
    },
  );
  return stdout;
}

async function identify(
  root: string,
  common: string,
  gitDir: string,
): Promise<Checkout> {
  // A new registration may reuse a removed tree's path and Git admin name.
  const stat = await fs.stat(gitDir);
  return {
    root,
    common,
    gitDir,
    registration: stat.ino + "-" + stat.birthtimeMs,
    created: stat.birthtimeMs,
  };
}

export async function checkoutAt(
  directory: string,
): Promise<Checkout | undefined> {
  try {
    const result = await inspect(
      directory,
      "rev-parse",
      "--path-format=absolute",
      "--show-toplevel",
      "--git-common-dir",
      "--absolute-git-dir",
    );
    const [root, common, gitDir, ...tail] = result.slice(0, -1).split("\n");
    if (!root || !common || !gitDir || tail.length) return;
    return await identify(
      await fs.realpath(root),
      await fs.realpath(common),
      await fs.realpath(gitDir),
    );
  } catch {
    return;
  }
}

export function checkoutId(checkout: Checkout): string {
  return (
    "git-" +
    createHash("sha256")
      .update(
        JSON.stringify([
          checkout.common,
          checkout.gitDir,
          checkout.root,
          checkout.registration,
        ]),
      )
      .digest("hex")
      .slice(0, 32)
  );
}

async function readGitLink(file: string): Promise<string> {
  return (await fs.readFile(file, "utf8")).replace(/\r?\n$/, "");
}

// Validate both directions of the registration. A stale Git entry can point
// at an unrelated checkout that has since occupied the same folder.
export async function registeredCheckout(
  root: string,
  common: string,
): Promise<Checkout | undefined> {
  try {
    if ((await fs.realpath(root)) !== root) return;
    const dotGit = path.join(root, ".git");
    const stat = await fs.lstat(dotGit);
    if (stat.isDirectory() && dotGit === common)
      return await identify(root, common, common);
    if (!stat.isFile() || stat.size > 8192) return;
    const link = await readGitLink(dotGit);
    if (!link.startsWith("gitdir: ")) return;
    const gitDir = await fs.realpath(path.resolve(root, link.slice(8)));
    if (path.dirname(gitDir) !== path.join(common, "worktrees")) return;
    const back = await readGitLink(path.join(gitDir, "gitdir"));
    if (path.resolve(gitDir, back) !== dotGit) return;
    const commonDir = await readGitLink(path.join(gitDir, "commondir"));
    if ((await fs.realpath(path.resolve(gitDir, commonDir))) !== common) return;
    return await identify(root, common, gitDir);
  } catch {
    return;
  }
}

export async function gitWorktrees(source: Checkout): Promise<GitWorktree[]> {
  const listing = await inspect(
    source.root,
    "worktree",
    "list",
    "--porcelain",
    "-z",
  );
  const rows = listing.split("\0\0");
  const primary = rows[0]?.split("\0")[0]?.slice(9);
  if (!primary || !path.isAbsolute(primary)) return [];
  const result: GitWorktree[] = [];
  for (const row of rows) {
    const fields = row.split("\0");
    const root = fields[0]?.slice(9);
    if (
      !root ||
      fields.includes("bare") ||
      fields.some((f) => f.startsWith("prunable"))
    )
      continue;
    const checkout = await registeredCheckout(root, source.common);
    if (!checkout) continue;
    const head = fields.find((f) => f.startsWith("HEAD "))?.slice(5);
    if (!head || /^0+$/.test(head)) continue;
    const ref = fields.find((f) => f.startsWith("branch refs/heads/"));
    result.push({
      ...checkout,
      primary,
      id: checkoutId(checkout),
      head,
      branch:
        ref?.slice("branch refs/heads/".length) ??
        "Detached HEAD · " + head.slice(0, 8),
    });
  }
  return result;
}

export async function discoverWorktrees(hints: RepoHint[]) {
  const projects = new Map<string, Set<string>>();
  const sources = new Map<string, Checkout>();
  const byDirectory = new Map<string, Set<string>>();
  for (const { directory, projectId } of hints) {
    const ids = byDirectory.get(directory) ?? new Set<string>();
    if (projectId) ids.add(projectId);
    byDirectory.set(directory, ids);
  }
  const directories = [...byDirectory];
  for (let offset = 0; offset < directories.length; offset += 6) {
    const batch = directories.slice(offset, offset + 6);
    const checkouts = await Promise.all(
      batch.map(([directory]) => checkoutAt(directory)),
    );
    for (const [i, checkout] of checkouts.entries()) {
      if (!checkout) continue;
      sources.set(checkout.common, checkout);
      const [, projectIds] = batch[i]!;
      if (!projectIds.size) continue;
      const ids = projects.get(checkout.common) ?? new Set<string>();
      for (const id of projectIds) ids.add(id);
      projects.set(checkout.common, ids);
    }
  }
  const trees = new Map<string, GitWorktree>();
  const repos = [...sources.values()];
  for (let offset = 0; offset < repos.length; offset += 4) {
    const results = await Promise.allSettled(
      repos.slice(offset, offset + 4).map(gitWorktrees),
    );
    for (const result of results) {
      if (result.status === "fulfilled")
        for (const tree of result.value) trees.set(tree.root, tree);
    }
  }
  return { trees, projects };
}

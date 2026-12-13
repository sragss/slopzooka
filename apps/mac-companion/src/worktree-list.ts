export type Workspace = {
  workspaceId: string;
  repo: { nameWithOwner: string };
  branchName: string;
  worktreePath: string;
  origin?: "codex" | "git" | "slopzooka";
  codexThreadId?: string;
  name?: string;
  existsOnDisk: boolean;
};

export function worktreeTitle(w: Workspace) {
  return [w.repo.nameWithOwner, w.name ?? w.branchName].join(" / ");
}

export function hasDuplicateWorktreeTitle(
  source: Workspace,
  catalog: Workspace[],
) {
  const title = worktreeTitle(source);
  return catalog.some(
    (w) => w.workspaceId !== source.workspaceId && worktreeTitle(w) === title,
  );
}

export function worktreeOrigin(w: Workspace) {
  return w.origin === "codex"
    ? "Codex"
    : w.origin === "git"
      ? "Git"
      : "SlopZooka";
}

// Keep the catalog's recency order, including within each repository.
// The group is for display only. Two clones may share a name and branch.
export function worktreeGroups(workspaces: Workspace[], query: string) {
  const terms = query.toLowerCase().split(/\s+/).filter(Boolean);
  const groups = new Map<string, Workspace[]>();
  for (const w of workspaces) {
    const repo = w.repo.nameWithOwner;
    if (terms.length) {
      const text = [
        repo,
        w.name,
        worktreeOrigin(w),
        w.branchName,
        w.worktreePath,
      ]
        .join(" ")
        .toLowerCase();
      if (!terms.every((term) => text.includes(term))) continue;
    }
    const group = groups.get(repo);
    if (group) group.push(w);
    else groups.set(repo, [w]);
  }
  return groups;
}

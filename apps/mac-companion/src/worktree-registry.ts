import { writeAtomicJSON } from "./storage.js";
import fs from "node:fs/promises";
import path from "node:path";
import { ServiceError } from "./errors.js";
import { codexOwner } from "./codex-worktrees.js";
import {
  checkoutAt,
  checkoutId,
  checkoutRepository,
  discoverWorktrees,
  registeredCheckout,
  type GitWorktree,
  type RepoHint,
} from "./git-worktrees.js";
import type {
  DiscoveredRepo,
  WorkspaceRecord,
  WorkspaceSummary,
  WorkspacePaths,
} from "./workspace.js";

type Catalog = {
  trees: Map<string, GitWorktree>;
  owners: Map<string, string>;
  external: Map<string, WorkspaceSummary>;
  projects: Map<string, Set<string>>;
};

const changed = () =>
  new ServiceError(
    "This checkout changed or disappeared. Refresh Worktrees.",
    409,
  );

// Persistence follows the lookup source, independent of the origin shown in the UI.
type Entry =
  | { managed: true; record: WorkspaceRecord }
  | { managed: false; record: WorkspaceSummary };

// Allow aliases in parent directories (such as /var on macOS), but a
// checkout replaced by a symlink cannot stand in for its target.
async function checkoutRoot(directory: string): Promise<string | undefined> {
  try {
    if (!(await fs.lstat(directory)).isDirectory()) return;
    return await fs.realpath(directory);
  } catch {
    return;
  }
}

// Persist new registrations at creation, never as a side effect of discovery.
export async function checkoutIdentity(directory: string) {
  const root = await checkoutRoot(directory);
  if (!root) throw changed();
  const checkout = await checkoutAt(root);
  if (
    !checkout ||
    checkout.root !== root ||
    !(await registeredCheckout(root, checkout.common))
  )
    throw changed();
  return checkoutId(checkout);
}

// The index owns managed IDs and UI metadata. Git owns checkout identity.
// A catalog snapshot helps locate a row but never authorizes a launch.
export class WorktreeRegistry {
  private catalog?: Catalog;
  private pending?: Promise<Catalog>;
  private refreshedAt = 0;
  private readonly displayPath: string;
  private readonly observed = new Map<string, string>();

  constructor(
    private readonly paths: WorkspacePaths,
    private readonly readIndex: () => Promise<WorkspaceRecord[]>,
    private readonly repoHints: () => Promise<RepoHint[]> = async () => [],
  ) {
    this.displayPath = path.join(paths.workspacesRoot, "external-display.json");
  }
  invalidate() {
    this.refreshedAt = 0;
    this.pending = undefined;
  }
  cachedExternal(id: string) {
    return this.catalog?.external.get(id);
  }

  private async snapshot(
    records: WorkspaceRecord[],
    force = false,
  ): Promise<Catalog> {
    if (!force && this.catalog && Date.now() - this.refreshedAt < 15000)
      return this.catalog;
    const read = (this.pending ??= this.scan(records));
    try {
      const result = await read;
      if (this.pending === read) {
        this.catalog = result;
        this.refreshedAt = Date.now();
      }
      return result;
    } finally {
      if (this.pending === read) this.pending = undefined;
    }
  }

  private async scan(records: WorkspaceRecord[]): Promise<Catalog> {
    const hints = [...(await this.repoHints())];
    const known = new Set<string>();
    const reposRoot = await fs
      .realpath(this.paths.reposRoot)
      .catch(() => this.paths.reposRoot);
    const internal = new Set<string>();
    for (const record of records) {
      const root = await checkoutRoot(record.worktreePath);
      if (root) known.add(root);
      const source = await fs
        .realpath(record.localCheckoutPath)
        .catch(() => undefined);
      if (source && source.startsWith(reposRoot + path.sep))
        internal.add(source);
      const directory = source ?? root;
      if (directory) hints.push({ directory });
    }
    const [{ trees, projects }, display] = await Promise.all([
      discoverWorktrees(hints),
      readDisplay(this.displayPath),
    ]);
    const owners = new Map<string, string>();
    const found = new Map<string, WorkspaceSummary>();
    const repos = new Map<string, DiscoveredRepo>();
    for (const tree of trees.values()) {
      const owner =
        tree.common === tree.gitDir ? undefined : await codexOwner(tree.gitDir);
      if (owner) owners.set(tree.root, owner);
      if (known.has(tree.root)) continue; // Includes archived rows.
      if (internal.has(tree.root) && tree.root === tree.primary) continue;
      let repo = repos.get(tree.common);
      if (!repo) {
        const remote = await checkoutRepository(tree.root);
        const name = remote?.split("/")[1] ?? path.basename(tree.primary);
        repo = {
          source: "external",
          name,
          nameWithOwner: remote ?? "Local/" + name,
          isPrivate: true,
          defaultBranch: null,
          owner: {
            login: remote?.split("/")[0] ?? "Local",
            name: null,
            avatarUrl: "",
          },
        };
        repos.set(tree.common, repo);
      }
      const row = externalSummary(tree, repo, owner);
      found.set(row.workspaceId, { ...row, ...display.get(row.workspaceId) });
    }

    return { trees, owners, external: found, projects };
  }
  async projectForDirectory(cwd: string) {
    const catalog = await this.snapshot(await this.readIndex());
    const checkout = await checkoutAt(cwd);
    const ids = checkout && catalog.projects.get(checkout.common);
    return ids?.size === 1 ? [...ids][0] : undefined;
  }

  // Even a still-valid Git registration can belong to another checkout.
  // Recheck both links on disk, and compare the registration with the
  // persisted identity (or the original clone for pre-identity records).
  private async available(
    record: WorkspaceRecord,
    root: string,
    { tree, requireGit = false }: { tree?: GitWorktree; requireGit?: boolean },
  ): Promise<boolean> {
    const expected = record.checkoutIdentity;
    const legacyPrimary =
      !expected && record.localCheckoutPath === record.worktreePath;
    const current = tree ?? (await checkoutAt(root));
    const checkout =
      current?.root === root &&
      (await registeredCheckout(root, current.common));
    if (!checkout) {
      // Early folder-only projects have no .git at all. Never use that
      // compatibility path for linked or previously verified checkouts.
      return (
        legacyPrimary &&
        !requireGit &&
        !this.observed.has(record.workspaceId) &&
        !("source" in record.repo && record.repo.source === "local") &&
        (await fs.lstat(path.join(root, ".git")).then(
          () => false,
          (e: NodeJS.ErrnoException) => e.code === "ENOENT",
        ))
      );
    }
    const identity = checkoutId(checkout);
    if (expected) return identity === expected;
    const source = await fs
      .realpath(record.localCheckoutPath)
      .catch(() => undefined);
    if (
      !source ||
      checkout.common !== path.join(source, ".git") ||
      (root === source) !== legacyPrimary
    )
      return false;
    // On macOS a replacement Git admin folder created after the saved
    // workspace cannot be the original registration. Dates are stored in ms.
    if (
      checkout.created > 0 &&
      Math.floor(checkout.created) > Date.parse(record.createdAt)
    )
      return false;
    const previous = this.observed.get(record.workspaceId);
    if (previous) return previous === identity;
    this.observed.set(record.workspaceId, identity);
    return true;
  }

  // Hiding still needs access to a missing managed record. All launch
  // and retry paths go through resolve instead.
  async metadata(id: string): Promise<Entry> {
    const records = await this.readIndex();
    const managed = records.find((r) => r.workspaceId === id);
    if (managed) return { managed: true, record: managed };
    if (id.startsWith("git-")) {
      const catalog = await this.snapshot(records, !this.cachedExternal(id));
      const row = catalog.external.get(id);
      if (row) return { managed: false, record: row };
    }
    throw new ServiceError("Worktree not found: " + id, 404);
  }

  async resolve(id: string, requireGit = false): Promise<Entry> {
    const entry = await this.metadata(id);
    await this.verify(entry.record, requireGit);
    return entry;
  }

  private async verify(record: WorkspaceRecord, requireGit = false) {
    const root = await checkoutRoot(record.worktreePath);
    if (!root || !(await this.available(record, root, { requireGit }))) {
      this.invalidate();
      throw changed();
    }
    return record;
  }

  async workspaceForDirectory(
    cwd: string,
  ): Promise<WorkspaceRecord | undefined> {
    const records = await this.readIndex();
    const checkout = await checkoutAt(cwd);
    for (const record of records) {
      const directory = await checkoutRoot(record.worktreePath);
      if (directory && (directory === cwd || directory === checkout?.root))
        return this.verify(record);
    }
    if (!checkout) return;
    const id = checkoutId(checkout);
    const catalog = await this.snapshot(records, !this.cachedExternal(id));
    const row = catalog.external.get(id);
    return row && this.verify(row);
  }

  async list(
    limit: number | null,
    includeArchived = false,
    refresh = false,
  ): Promise<WorkspaceSummary[]> {
    const records = await this.readIndex();
    const catalog = await this.snapshot(records, refresh);
    const entries: Entry[] = records.map((record) => ({
      managed: true,
      record,
    }));
    for (const record of catalog.external.values())
      entries.push({ managed: false, record });
    const rows = entries
      .filter(({ record }) => includeArchived || !record.archivedAt)
      .sort((a, b) => b.record.updatedAt.localeCompare(a.record.updatedAt));
    const selected =
      limit === null ? rows : rows.slice(0, Math.max(1, Math.min(limit, 100)));
    return Promise.all(selected.map((entry) => this.summary(entry, catalog)));
  }

  async summary(
    { record, managed }: Entry,
    catalog = this.catalog,
  ): Promise<WorkspaceSummary> {
    const root = await checkoutRoot(record.worktreePath);
    const tree = root ? catalog?.trees.get(root) : undefined;
    const valid = !!root && (await this.available(record, root, { tree }));
    const owner = valid ? catalog?.owners.get(root) : undefined;
    return {
      ...publicWorkspace(record),
      name: workspaceName(record),
      existsOnDisk: valid,
      origin: managed ? "slopzooka" : owner ? "codex" : "git",
      branchName: valid && tree ? tree.branch : record.branchName,
      codexThreadId: owner,
    };
  }

  // Store only explicit user preferences separately. Scanning, opening and
  // removing external checkouts never add records to the managed index.
  async saveDisplay(record: WorkspaceSummary, change: Display) {
    const prefs = await readDisplay(this.displayPath);
    const next = { ...prefs.get(record.workspaceId), ...change };
    prefs.set(record.workspaceId, next);
    await fs.mkdir(this.paths.workspacesRoot, { recursive: true });
    await writeAtomicJSON(this.displayPath, Object.fromEntries(prefs));
    const row = this.catalog?.external.get(record.workspaceId);
    if (row) Object.assign(row, next);
    this.invalidate();
  }
}
type Display = Pick<WorkspaceRecord, "name" | "archivedAt">;
async function readDisplay(file: string): Promise<Map<string, Display>> {
  try {
    const data = JSON.parse(await fs.readFile(file, "utf8"));
    const rows = new Map<string, Display>();
    for (const [id, entry] of Object.entries(data as Record<string, Display>)) {
      const display: Display = {};
      if (typeof entry?.name === "string") display.name = entry.name;
      if (typeof entry?.archivedAt === "string")
        display.archivedAt = entry.archivedAt;
      rows.set(id, display);
    }
    return rows;
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return new Map();
    throw error;
  }
}

function externalSummary(
  tree: GitWorktree,
  repo: DiscoveredRepo,
  owner?: string,
): WorkspaceSummary {
  const primary = tree.root === tree.primary;
  const label = primary
    ? "Main checkout"
    : owner
      ? path.basename(path.dirname(tree.root))
      : path.basename(tree.root);
  const timestamp = new Date(tree.created).toISOString();
  return {
    workspaceId: tree.id,
    checkoutIdentity: tree.id,
    repo,
    profile: null,
    localCheckoutPath: tree.primary,
    worktreePath: tree.root,
    name: label,
    branchName: tree.branch,
    baseRef: tree.head,
    createdAt: timestamp,
    updatedAt: timestamp,
    existsOnDisk: true,
    origin: owner ? "codex" : "git",
    codexThreadId: owner,
    isPrimary: primary,
  };
}

export function publicWorkspace({
  preparation: _preparation,
  ...record
}: WorkspaceRecord) {
  return record;
}

export function workspaceName(record: WorkspaceRecord): string {
  if (record.name) return record.name;
  const date = new Date(record.createdAt);
  if (Number.isNaN(date.getTime())) return record.branchName.toLowerCase();
  const month = [
    "Jan",
    "Feb",
    "Mar",
    "Apr",
    "May",
    "Jun",
    "Jul",
    "Aug",
    "Sep",
    "Oct",
    "Nov",
    "Dec",
  ][date.getUTCMonth()];
  const stamp = record.createdAt
    .slice(8, 16)
    .replace("T", "-")
    .replace(":", "");
  return `${month}-${stamp}`.toLowerCase();
}

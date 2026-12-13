import { serialQueue, writeAtomicJSON } from "./storage.js";
import { ServiceError } from "./errors.js";
import { execFile } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { promisify } from "node:util";

import type { Logger } from "./logger.js";
import type { RecentRepo } from "./github.js";
import {
  validId,
  type SessionSummary,
  type TuiProfile,
} from "../../../packages/protocol/src/index.js";
import {
  WorktreeRegistry,
  checkoutIdentity,
  workspaceName,
  publicWorkspace,
} from "./worktree-registry.js";
import {
  gitEnvironment,
  githubRepository,
  type RepoHint,
} from "./git-worktrees.js";
import { normalizedName } from "./names.js";

const execFileAsync = promisify(execFile);
const SLOPZOOKA_HOME =
  process.env.SLOPZOOKA_HOME?.trim() || path.join(os.homedir(), ".slopzooka");
const WORKSPACES_ROOT = path.join(SLOPZOOKA_HOME, "workspaces");
const REPOS_ROOT = path.join(WORKSPACES_ROOT, "repos");
const WORKTREES_ROOT = path.join(WORKSPACES_ROOT, "worktrees");
const WORKSPACE_INDEX_PATH = path.join(WORKSPACES_ROOT, "index.json");

type LocalRepo = Pick<
  RecentRepo,
  "name" | "nameWithOwner" | "defaultBranch" | "owner" | "isPrivate"
> & {
  source: "local";
};
type TrackedRepo = RecentRepo | LocalRepo;
export type DiscoveredRepo = Omit<LocalRepo, "source"> & { source: "external" };

export type LaunchWorkspaceRequest = {
  nameWithOwner: string;
  profile: TuiProfile | null;
  baseRef?: string;
  requestId?: string;
  createVisibility?: "private" | "public";
};

type CheckoutLocation = {
  repo: TrackedRepo | DiscoveredRepo;
  localCheckoutPath: string;
  worktreePath: string;
  branchName: string;
  baseRef: string;
  workspaceId: string;
};

export type LaunchWorkspaceResult = CheckoutLocation & { wasCloned: boolean };

export type WorkspacePaths = {
  slopzookaHome: string;
  workspacesRoot: string;
  reposRoot: string;
  worktreesRoot: string;
  workspaceIndexPath: string;
};

type Preparation = { id: string; signature: string };

export type WorkspaceRecord = CheckoutLocation & {
  preparation?: Preparation & { wasCloned: boolean };
  name?: string;
  windowNames?: Record<string, string>;
  sourceWorkspaceId?: string;
  checkoutIdentity?: string;
  profile: TuiProfile | null;
  createdAt: string;
  updatedAt: string;
  archivedAt?: string | null;
};

export type WorkspaceSummary = Omit<WorkspaceRecord, "preparation"> & {
  existsOnDisk: boolean;
  origin?: "codex" | "git" | "slopzooka";
  codexThreadId?: string;
  isPrimary?: boolean;
};

// Git operations serialize with one another. They only enter the index queue
// to commit the new workspace against the latest names and archive state.
const runGit = serialQueue();
const mutate = serialQueue();

export class WorkspaceService {
  private readonly registry: WorktreeRegistry;
  constructor(
    private readonly logger: Logger,
    repoHints?: () => Promise<RepoHint[]>,
  ) {
    this.registry = new WorktreeRegistry(
      workspacePaths(),
      readWorkspaceIndex,
      repoHints,
    );
  }
  invalidateDiscovery() {
    this.registry.invalidate();
  }
  projectForDirectory(cwd: string) {
    return this.registry.projectForDirectory(cwd);
  }
  workspaceForDirectory(cwd: string) {
    return this.registry.workspaceForDirectory(cwd);
  }

  renameWorkspace(
    workspaceId: string,
    name: unknown,
  ): Promise<WorkspaceSummary> {
    const normalized = normalizedName(name);
    return mutate(async () => {
      const { managed, record } = await this.registry.resolve(workspaceId);
      if (managed) await upsertWorkspaceRecord({ ...record, name: normalized });
      else await this.registry.saveDisplay(record, { name: normalized });
      return this.getWorkspace(workspaceId);
    });
  }

  // Durable labels are workspace metadata, independent of PTY and viewer lifetime.
  // Backfill older service sessions in creation order without restarting the service.
  async describeSessions(
    sessions: SessionSummary[],
  ): Promise<SessionSummary[]> {
    if (!sessions.length) return [];
    const snapshot = describe(
      sessions,
      await readWorkspaceIndex(),
      this.registry,
    );
    if (!snapshot.changed) return snapshot.sessions;
    return mutate(async () => {
      const records = await readWorkspaceIndex();
      const latest = describe(sessions, records, this.registry);
      if (latest.changed) await writeWorkspaceIndex(records);
      return latest.sessions;
    });
  }

  async localRepos(): Promise<LocalRepo[]> {
    const repos = new Map<string, LocalRepo>();
    for (const { repo } of await readWorkspaceIndex()) {
      if ("source" in repo && repo.source === "local")
        repos.set(repo.nameWithOwner, repo as LocalRepo);
    }
    return [...repos.values()];
  }

  // Check and commit under the same Git queue. A retry can arrive while
  // the original is still running, or after the companion has restarted.
  private prepare(
    requestId: unknown,
    fields: (string | null | undefined)[],
    create: (preparation?: Preparation) => Promise<LaunchWorkspaceResult>,
  ) {
    return runGit(async () => {
      if (requestId === undefined) return create();
      if (!validId(requestId)) throw new ServiceError("Invalid requestId", 400);
      const signature = JSON.stringify(fields);
      const previous = (await readWorkspaceIndex()).find(
        (record) => record.preparation?.id === requestId,
      );
      if (!previous?.preparation) return create({ id: requestId, signature });
      if (previous.preparation.signature !== signature)
        throw new ServiceError(
          "Launch requestId already used for a different request",
          409,
        );
      const { record } = await this.registry.resolve(
        previous.workspaceId,
        true,
      );
      return launchResult(record, previous.preparation.wasCloned);
    });
  }

  createLocalRepo(
    name: string,
    profile: TuiProfile | null,
    requestId?: string,
  ): Promise<LaunchWorkspaceResult> {
    if (!/^[a-z0-9][a-z0-9-]{0,79}$/.test(name))
      throw new ServiceError(
        "Use a repo name of up to 80 letters, digits or dashes.",
        400,
      );
    const fields = ["local", name, profile];
    return this.prepare(requestId, fields, async (preparation) => {
      // The prefix cannot be a GitHub owner and is reserved for Mac-local repos.
      const repo: LocalRepo = {
        source: "local",
        name,
        nameWithOwner: `~local/${name}`,
        defaultBranch: "main",
        isPrivate: true,
        owner: { login: "~local", name: "On this Mac", avatarUrl: "" },
      };
      const directory = repoCheckoutPath(repo);
      if (
        (await this.localRepos()).some(
          (r) => r.nameWithOwner === repo.nameWithOwner,
        )
      )
        throw new ServiceError(
          "A local repo with this name already exists.",
          409,
        );
      await fs.mkdir(path.dirname(directory), { recursive: true });
      try {
        await fs.mkdir(directory, { mode: 0o700 });
      } catch (error) {
        if ((error as NodeJS.ErrnoException).code === "EEXIST")
          throw new ServiceError("This repo folder already exists.", 409);
        throw error;
      }
      try {
        await git(["init", "--template=", "-b", "main", directory]);
        await git([
          "-C",
          directory,
          "-c",
          "user.name=SlopZooka",
          "-c",
          "user.email=slopzooka@localhost",
          "-c",
          "core.hooksPath=/dev/null",
          "commit",
          "--no-gpg-sign",
          "--allow-empty",
          "-m",
          "Initialize local repo",
        ]);
        return await this.registerCheckout(
          {
            workspaceId: crypto.randomUUID(),
            repo,
            localCheckoutPath: directory,
            worktreePath: directory,
            baseRef: "main",
            branchName: "main",
          },
          { name, profile },
          false,
          preparation,
        );
      } catch (error) {
        // Only this call could have reserved the directory. Keep any concurrent user files.
        await fs.rm(path.join(directory, ".git"), {
          recursive: true,
          force: true,
        });
        await fs.rmdir(directory).catch(() => undefined);
        throw error;
      }
    });
  }

  // Explicitly create from the selected clone's committed HEAD. No fetching,
  // switching branches, moving local edits or running post-checkout hooks.
  createShared(
    sourceId: string,
    requestId: string,
  ): Promise<LaunchWorkspaceResult> {
    return runGit(async () => {
      if (
        !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(
          requestId,
        )
      )
        throw new ServiceError("Invalid shared worktree request.", 400);
      const workspaceId = "shared-" + requestId.toLowerCase();
      const previous = (await readWorkspaceIndex()).find(
        (row) => row.workspaceId === workspaceId,
      );
      if (previous) {
        if (previous.sourceWorkspaceId !== sourceId)
          throw new ServiceError("Worktree request already used.", 409);
        const { record } = await this.registry.resolve(workspaceId, true);
        return launchResult(record);
      }
      const { record: source } = await this.registry.resolve(sourceId, true);
      const root = source.worktreePath;
      const baseRef = (
        await git(["-C", root, "rev-parse", "--verify", "HEAD^{commit}"])
      ).stdout.trim();
      const worktreePath = path.join(WORKTREES_ROOT, "shared", workspaceId);
      const branchName = "slz/" + workspaceId;
      await fs.mkdir(path.dirname(worktreePath), { recursive: true });
      if (await pathExists(worktreePath))
        throw new ServiceError(
          "Worktree path already exists. Refresh Worktrees.",
          409,
        );
      await git([
        "-C",
        root,
        "-c",
        "core.hooksPath=/dev/null",
        "worktree",
        "add",
        "-b",
        branchName,
        worktreePath,
        baseRef,
      ]);
      return this.registerCheckout(
        {
          repo: source.repo,
          localCheckoutPath: source.localCheckoutPath,
          worktreePath,
          workspaceId,
          branchName,
          baseRef,
        },
        { sourceWorkspaceId: sourceId, profile: null },
      );
    });
  }

  launchWorkspace(
    input: LaunchWorkspaceRequest,
    resolveRepo: () => Promise<TrackedRepo>,
  ): Promise<LaunchWorkspaceResult> {
    const { requestId, nameWithOwner, profile, baseRef, createVisibility } =
      input;
    return this.prepare(
      requestId,
      ["launch", nameWithOwner, profile, baseRef, createVisibility],
      async (preparation) =>
        this.launch(input, await resolveRepo(), preparation),
    );
  }

  private async launch(
    input: LaunchWorkspaceRequest,
    repo: TrackedRepo,
    preparation?: Preparation,
  ): Promise<LaunchWorkspaceResult> {
    const localCheckoutPath = repoCheckoutPath(repo);
    let wasCloned = false;
    if ("source" in repo) {
      if (!(await pathExists(path.join(localCheckoutPath, ".git"))))
        throw new ServiceError("Local repo is missing on this Mac.", 404);
    } else {
      ({ wasCloned } = await ensureLocalCheckout(
        localCheckoutPath,
        repo,
        this.logger,
      ));
      await git(["-C", localCheckoutPath, "fetch", "origin", "--prune"]);
    }

    const baseRef = await resolveBaseRef(
      localCheckoutPath,
      repo,
      input.baseRef,
    );
    const branchName = makeBranchName(input.profile);
    const workspaceId = crypto.randomUUID();
    const worktreePath = await reserveWorktreePath(repo, branchName);

    await git([
      "-C",
      localCheckoutPath,
      "worktree",
      "add",
      "-b",
      branchName,
      worktreePath,
      baseRef,
    ]);

    this.logger.info("Worktree launched", {
      repo: repo.nameWithOwner,
      localCheckoutPath,
      worktreePath,
      branchName,
      baseRef,
      profile: input.profile ?? "terminal",
      wasCloned,
    });

    return this.registerCheckout(
      {
        repo,
        localCheckoutPath,
        worktreePath,
        branchName,
        baseRef,
        workspaceId,
      },
      { profile: input.profile ?? null },
      wasCloned,
      preparation,
    );
  }

  // Only explicit creation writes a new identity. Never adopt a discovered
  // checkout, even when it shares the same repository as a managed one.
  private async registerCheckout(
    location: CheckoutLocation,
    metadata: Pick<WorkspaceRecord, "profile" | "name" | "sourceWorkspaceId">,
    wasCloned = false,
    preparation?: Preparation,
  ): Promise<LaunchWorkspaceResult> {
    const now = new Date().toISOString();
    const identity = await checkoutIdentity(location.worktreePath);
    await mutate(() =>
      upsertWorkspaceRecord({
        ...location,
        ...metadata,
        checkoutIdentity: identity,
        preparation: preparation && { ...preparation, wasCloned },
        createdAt: now,
        updatedAt: now,
      }),
    );
    this.invalidateDiscovery();
    return { ...location, wasCloned };
  }

  async frontendWorkspaces() {
    return (await this.registry.list(null))
      .filter((row) => row.existsOnDisk)
      .map((row) => ({
        workspaceId: row.workspaceId,
        worktreePath: row.worktreePath,
        worktreeLabel: { repo: row.repo.name, worktree: workspaceName(row) },
      }));
  }
  listWorkspaces(
    limit: number | null,
    includeArchived = false,
    refresh = false,
  ) {
    return this.registry.list(limit, includeArchived, refresh);
  }

  reopenWorkspace(
    workspaceId: string,
    profileOverride?: TuiProfile | null,
  ): Promise<LaunchWorkspaceResult> {
    return mutate(() => this.reopen(workspaceId, profileOverride));
  }
  private async reopen(
    workspaceId: string,
    profileOverride?: TuiProfile | null,
  ): Promise<LaunchWorkspaceResult> {
    const { managed, record } = await this.registry.resolve(workspaceId);
    const nextProfile =
      profileOverride === undefined ? record.profile : profileOverride;
    const updatedRecord: WorkspaceRecord = {
      ...record,
      profile: nextProfile ?? null,
      updatedAt: new Date().toISOString(),
      archivedAt: null,
    };
    if (managed) await upsertWorkspaceRecord(updatedRecord);
    else if (record.archivedAt)
      await this.registry.saveDisplay(record, { archivedAt: null });

    this.logger.info("Worktree reopened", {
      repo: record.repo.nameWithOwner,
      workspaceId,
      worktreePath: record.worktreePath,
      profile: nextProfile ?? "terminal",
    });

    return launchResult(record);
  }

  archiveWorkspace(workspaceId: string): Promise<WorkspaceSummary> {
    return mutate(() => this.archive(workspaceId));
  }
  private async archive(workspaceId: string): Promise<WorkspaceSummary> {
    const entry = await this.registry.metadata(workspaceId);
    const { record } = entry;
    const now = new Date().toISOString();
    if (entry.managed)
      await upsertWorkspaceRecord({
        ...record,
        archivedAt: now,
        updatedAt: now,
      });
    else await this.registry.saveDisplay(entry.record, { archivedAt: now });

    this.logger.info("Worktree archived", {
      workspaceId,
      repo: record.repo.nameWithOwner,
      worktreePath: record.worktreePath,
    });

    return {
      ...(await this.registry.summary(entry)),
      archivedAt: now,
      updatedAt: now,
    };
  }

  pruneMissingWorkspaces(): Promise<{ archivedCount: number }> {
    return mutate(() => this.pruneMissing());
  }
  private async pruneMissing(): Promise<{ archivedCount: number }> {
    const records = await readWorkspaceIndex();
    let archivedCount = 0;
    let mutated = false;
    const now = new Date().toISOString();
    const nextRecords: WorkspaceRecord[] = [];

    for (const record of records) {
      const existsOnDisk = await pathExists(record.worktreePath);
      if (!existsOnDisk && !record.archivedAt) {
        archivedCount += 1;
        mutated = true;
        nextRecords.push({
          ...record,
          archivedAt: now,
          updatedAt: now,
        });
        continue;
      }

      nextRecords.push(record);
    }

    if (mutated) {
      await writeWorkspaceIndex(nextRecords);
      this.logger.info("Pruned missing worktrees", {
        archivedCount,
      });
    }

    return { archivedCount };
  }

  async getWorkspace(
    workspaceId: string,
    requireGit = false,
  ): Promise<WorkspaceSummary> {
    const { record } = await this.registry.resolve(workspaceId, requireGit);
    return {
      ...publicWorkspace(record),
      name: workspaceName(record),
      existsOnDisk: true,
    };
  }
}

// Keep first launches, reopened checkouts and retries on the same public shape.
function launchResult(
  {
    workspaceId,
    repo,
    localCheckoutPath,
    worktreePath,
    branchName,
    baseRef,
  }: WorkspaceRecord,
  wasCloned = false,
): LaunchWorkspaceResult {
  return {
    workspaceId,
    repo,
    localCheckoutPath,
    worktreePath,
    branchName,
    baseRef,
    wasCloned,
  };
}

// Assign missing labels only on the supplied snapshot. Concurrent writers
// repeat this projection against the latest index inside the mutation queue.
function describe(
  sessions: SessionSummary[],
  records: WorkspaceRecord[],
  registry: WorktreeRegistry,
) {
  const byId = new Map(records.map((record) => [record.workspaceId, record]));
  let changed = false;
  const described = sessions.map((session) => {
    const record = byId.get(session.workspaceId);
    if (!record) {
      const row = registry.cachedExternal(session.workspaceId);
      return row
        ? { ...session, projectName: row.repo.name, workspaceName: row.name }
        : session;
    }
    let title = session.title;
    if (!session.codexThreadId && !session.claudeThreadId) {
      const names = record.windowNames ?? {};
      if (Object.hasOwn(names, session.id)) title = names[session.id]!;
      else {
        const tool = session.profile ?? "terminal";
        const used = new Set(Object.values(names));
        let ordinal = 1;
        title = tool;
        while (used.has(title)) title = tool + ++ordinal;
        // Computed keys keep even "__proto__" a normal session ID.
        record.windowNames = { ...names, [session.id]: title };
        changed = true;
      }
    }
    return {
      ...session,
      title,
      projectName: record.repo.name,
      workspaceName: workspaceName(record),
    };
  });
  return { sessions: described, changed };
}

export function workspacePaths(): WorkspacePaths {
  return {
    slopzookaHome: SLOPZOOKA_HOME,
    workspacesRoot: WORKSPACES_ROOT,
    reposRoot: REPOS_ROOT,
    worktreesRoot: WORKTREES_ROOT,
    workspaceIndexPath: WORKSPACE_INDEX_PATH,
  };
}

async function readWorkspaceIndex(): Promise<WorkspaceRecord[]> {
  try {
    const data = await fs.readFile(WORKSPACE_INDEX_PATH, "utf8");
    const payload = JSON.parse(data) as unknown;
    if (!Array.isArray(payload)) throw new Error("Invalid worktree index");

    const records = payload.map((value) => {
      if (!value || typeof value !== "object") return value;
      const { clusterId, ...record } = value;
      return { ...record, workspaceId: record.workspaceId ?? clusterId };
    });
    if (!records.every(isWorkspaceRecord))
      throw new Error(
        "Worktree index contains invalid records; restore it from backup before writing",
      );
    return records;
  } catch (error) {
    const err = error as NodeJS.ErrnoException;
    if (err.code === "ENOENT") {
      return [];
    }

    throw error;
  }
}

async function upsertWorkspaceRecord(record: WorkspaceRecord): Promise<void> {
  const existing = await readWorkspaceIndex();
  const next = existing.filter(
    (candidate) => candidate.workspaceId !== record.workspaceId,
  );
  next.push(record);
  next.sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));

  await writeWorkspaceIndex(next);
}

async function writeWorkspaceIndex(records: WorkspaceRecord[]): Promise<void> {
  await fs.mkdir(WORKSPACES_ROOT, { recursive: true });
  if (!records.every(isWorkspaceRecord))
    throw new Error("Invalid worktree index");
  await writeAtomicJSON(WORKSPACE_INDEX_PATH, records, "pretty-newline");
}

async function ensureLocalCheckout(
  localCheckoutPath: string,
  repo: RecentRepo,
  logger: Logger,
): Promise<{ wasCloned: boolean }> {
  const exists = await pathExists(localCheckoutPath);
  if (!exists) {
    await fs.mkdir(path.dirname(localCheckoutPath), { recursive: true });
    logger.info("Cloning repository", {
      repo: repo.nameWithOwner,
      localCheckoutPath,
    });
    await git(["clone", repo.sshUrl, localCheckoutPath]);
    return { wasCloned: true };
  }

  await assertRepoMatches(localCheckoutPath, repo);
  return { wasCloned: false };
}

async function assertRepoMatches(
  localCheckoutPath: string,
  repo: RecentRepo,
): Promise<void> {
  try {
    await git(["-C", localCheckoutPath, "rev-parse", "--show-toplevel"]);
  } catch {
    throw new ServiceError(
      `Target path exists but is not a git repository: ${localCheckoutPath}`,
      409,
    );
  }

  const { stdout } = await git([
    "-C",
    localCheckoutPath,
    "config",
    "--get",
    "remote.origin.url",
  ]);
  const actual = githubRepository(stdout.trim());
  const expected = githubRepository(repo.sshUrl);

  if (!actual || !expected || actual !== expected) {
    throw new ServiceError(
      `Target path already exists for a different repository: ${localCheckoutPath} (expected ${repo.nameWithOwner})`,
      409,
    );
  }
}

export async function resolveBaseRef(
  localCheckoutPath: string,
  repo: TrackedRepo,
  requestedBaseRef?: string,
): Promise<string> {
  if (requestedBaseRef?.trim()) {
    const ref = requestedBaseRef.trim();
    for (const [full, short] of [
      [`refs/remotes/origin/${ref}`, `origin/${ref}`],
      [`refs/heads/${ref}`, ref],
    ] as const) {
      if (await refExists(localCheckoutPath, full)) return short;
    }
    throw new ServiceError(`Requested branch does not exist: ${ref}`, 422);
  }
  const originHead = await symbolicOriginHead(localCheckoutPath);
  const orderedCandidates = unique([
    repo.defaultBranch ?? undefined,
    "main",
    "master",
  ]);
  if (!repo.defaultBranch && originHead) return originHead;

  for (const candidate of orderedCandidates) {
    const remoteRef = `refs/remotes/origin/${candidate}`;
    if (await refExists(localCheckoutPath, remoteRef)) {
      return `origin/${candidate}`;
    }

    const localRef = `refs/heads/${candidate}`;
    if (await refExists(localCheckoutPath, localRef)) {
      return candidate;
    }
  }

  if (originHead) {
    return originHead;
  }

  throw new ServiceError(
    `Unable to resolve a base branch for ${repo.nameWithOwner}.`,
    422,
  );
}

async function symbolicOriginHead(
  localCheckoutPath: string,
): Promise<string | null> {
  try {
    const { stdout } = await git([
      "-C",
      localCheckoutPath,
      "symbolic-ref",
      "--short",
      "refs/remotes/origin/HEAD",
    ]);
    const value = stdout.trim();
    return value || null;
  } catch {
    return null;
  }
}

async function refExists(
  localCheckoutPath: string,
  ref: string,
): Promise<boolean> {
  try {
    await git([
      "-C",
      localCheckoutPath,
      "show-ref",
      "--verify",
      "--quiet",
      ref,
    ]);
    return true;
  } catch {
    return false;
  }
}

async function reserveWorktreePath(
  repo: TrackedRepo,
  branchName: string,
): Promise<string> {
  const baseRoot = path.join(WORKTREES_ROOT, repo.owner.login, repo.name);
  await fs.mkdir(baseRoot, { recursive: true });

  for (let attempt = 0; attempt < 8; attempt += 1) {
    const suffix = attempt === 0 ? "" : `-${attempt + 1}`;
    const candidate = path.join(baseRoot, `${slugify(branchName)}${suffix}`);
    if (!(await pathExists(candidate))) {
      return candidate;
    }
  }

  throw new ServiceError(
    `Unable to reserve a unique worktree path for ${repo.nameWithOwner}.`,
    409,
  );
}

async function git(
  args: string[],
): Promise<{ stdout: string; stderr: string }> {
  return execFileAsync("git", args, {
    env: gitEnvironment(),
    timeout: 120_000,
    maxBuffer: 16 * 1024 * 1024,
  });
}

function makeBranchName(profile: TuiProfile | null): string {
  const timestamp = new Date()
    .toISOString()
    .replaceAll(":", "")
    .replaceAll(".", "")
    .replace("T", "-")
    .replace("Z", "");
  const shortId = crypto.randomBytes(3).toString("hex");
  const prefix = profile ?? "terminal";
  return `slz/${prefix}-${timestamp}-${shortId}`;
}

function repoCheckoutPath(repo: TrackedRepo): string {
  return path.join(REPOS_ROOT, repo.owner.login, repo.name);
}

function slugify(value: string): string {
  return value
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/(^-|-$)/g, "");
}

async function pathExists(candidate: string): Promise<boolean> {
  try {
    await fs.access(candidate);
    return true;
  } catch {
    return false;
  }
}

function unique(values: Array<string | undefined>): string[] {
  return Array.from(
    new Set(values.filter((value): value is string => Boolean(value))),
  );
}

function isWorkspaceRecord(value: unknown): value is WorkspaceRecord {
  if (typeof value !== "object" || value === null) {
    return false;
  }

  const candidate = value as Partial<WorkspaceRecord>;
  return (
    (candidate.preparation === undefined ||
      (validId(candidate.preparation?.id) &&
        typeof candidate.preparation.signature === "string" &&
        typeof candidate.preparation.wasCloned === "boolean")) &&
    typeof candidate.workspaceId === "string" &&
    typeof candidate.localCheckoutPath === "string" &&
    typeof candidate.worktreePath === "string" &&
    typeof candidate.branchName === "string" &&
    typeof candidate.baseRef === "string" &&
    typeof candidate.createdAt === "string" &&
    typeof candidate.updatedAt === "string" &&
    typeof candidate.repo?.nameWithOwner === "string"
  );
}

import { execFile } from "node:child_process";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { promisify } from "node:util";
import { validThreadId } from "../../../packages/protocol/src/threads.js";
import {
  AGENT_EXEC,
  type CodexConnection,
  entries,
  object,
  string,
} from "./codex-connection.js";
import type { CodexThreads } from "./codex-threads.js";
import { ServiceError } from "./errors.js";
import {
  checkoutAt,
  gitEnvironment,
  gitWorktrees,
  registeredCheckout,
  type RepoHint,
} from "./git-worktrees.js";
import { fileOpenInProcessTree } from "./process-tree.js";

// Codex owns this versioned record. Unknown formats are ordinary external
// checkouts. Never infer ownership from the folder name or the current branch.
export async function codexOwner(gitDir: string): Promise<string | undefined> {
  try {
    const file = path.join(gitDir, "codex-thread.json");
    const stat = await fs.lstat(file);
    if (!stat.isFile() || stat.size > 4096) return;
    const record = JSON.parse(await fs.readFile(file, "utf8"));
    if (record?.version === 1 && validThreadId(record.ownerThreadId))
      return record.ownerThreadId;
  } catch {
    /* Optional metadata. */
  }
  return;
}

// The desktop default is only a discovery hint. Custom locations are
// covered by project roots, saved chats and Git's own registration list.
export async function codexCheckoutHints(home: string): Promise<RepoHint[]> {
  const root = path.join(home, "worktrees");
  const children = async (folder: string) =>
    (await fs.readdir(folder, { withFileTypes: true }).catch(() => []))
      .filter((entry) => entry.isDirectory())
      .map((entry) => path.join(folder, entry.name));
  const hints: RepoHint[] = [];
  for (const group of (await children(root)).slice(0, 256)) {
    for (const directory of (await children(group)).slice(0, 8)) {
      if (
        await fs.lstat(path.join(directory, ".git")).then(
          (s) => s.isFile(),
          () => false,
        )
      )
        hints.push({ directory });
    }
  }
  return hints;
}

// Read only roots and working directories. A CLI without project support
// can still identify repositories through its saved local chats.
export async function codexProjectHints(
  threads: CodexThreads,
): Promise<RepoHint[]> {
  return threads.withReader(async (rpc) => {
    const [projects, recent] = await Promise.allSettled([
      rpc.request("project/list", { limit: 100 }),
      rpc.request("thread/list", {
        limit: 50,
        archived: false,
        currentAccountOnly: true,
        sortKey: "updated_at",
        modelProviders: [],
        sourceKinds: ["cli", "vscode", "appServer", "exec"],
      }),
    ]);
    const hints: RepoHint[] = [];
    if (projects.status === "fulfilled") {
      for (const project of entries(projects.value.data).slice(0, 100)) {
        if (typeof project.id !== "string" || !project.id) continue;
        for (const root of entries(project.roots).slice(0, 10)) {
          if (typeof root.path === "string" && path.isAbsolute(root.path))
            hints.push({ directory: root.path, projectId: project.id });
        }
      }
    }
    if (recent.status === "fulfilled") {
      for (const row of entries(recent.value.data).slice(0, 50)) {
        if (typeof row.cwd === "string" && path.isAbsolute(row.cwd))
          hints.push({ directory: row.cwd });
      }
    }
    return hints;
  }, true);
}

export function codexWorktreeArgs(cwd: string) {
  return ["--worktree", "--no-daemon", "--cd", cwd];
}

export function codexWriterInProcesses(
  environment: NodeJS.ProcessEnv,
  threadId: string,
  roots: ReadonlySet<number>,
) {
  if (!validThreadId(threadId)) return Promise.resolve(false);
  const home =
    environment.CODEX_HOME ??
    path.join(environment.HOME ?? os.homedir(), ".codex");
  return fileOpenInProcessTree(
    path.resolve(home, "thread-writer-locks", threadId.toLowerCase() + ".lock"),
    roots,
  );
}

// A recent timestamp limits which locks we inspect. The owner and PTY
// process tree must agree before we associate a checkout with a terminal.
export async function findCodexWorktree(
  environment: NodeJS.ProcessEnv,
  cwd: string,
  pid: number,
  active: () => boolean,
) {
  const started = Date.now();
  const source = await checkoutAt(cwd);
  if (!source) return;
  const roots = new Set([pid]);
  let wait = 250;
  while (active() && Date.now() - started < 120_000) {
    await delay(wait, undefined, { ref: false });
    if (!active()) return;
    wait = Math.min(wait * 2, 3000);
    for (const tree of await gitWorktrees(source)) {
      if (
        tree.gitDir === tree.common ||
        tree.root === source.root ||
        tree.created < started - 2000
      )
        continue;
      const owner = await codexOwner(tree.gitDir);
      if (!owner || !(await codexWriterInProcesses(environment, owner, roots)))
        continue;
      return {
        workspaceId: tree.id,
        cwd: tree.root,
        codexThreadId: owner,
        projectName: path.basename(tree.primary),
        workspaceName: path.basename(path.dirname(tree.root)),
      };
    }
  }
  return;
}

// The app server has no worktree creation method. A promptless CLI fork
// owns creation and registration, then exits without starting a model turn.
export async function forkCodexWorktree(
  connection: CodexConnection,
  threadId: string,
  environment: NodeJS.ProcessEnv,
) {
  const read = async (id: string) =>
    object(
      (
        await connection.request("thread/read", {
          threadId: id,
          includeTurns: false,
        })
      ).thread,
    );
  const source = await read(threadId);
  const cwd = string(source.cwd);
  const checkout = cwd.startsWith("/") && (await checkoutAt(cwd));
  if (!checkout || source.id !== threadId)
    throw new ServiceError("This chat needs an existing Git checkout.", 409);
  try {
    const command = promisify(execFile)(
      environment.SHELL ?? "/bin/zsh",
      [
        "-lic",
        AGENT_EXEC,
        "slopzooka-codex",
        environment.SLOPZOOKA_CODEX_COMMAND ?? "codex",
        "exec",
        "fork",
        threadId,
        "--worktree",
        "--json",
      ],
      {
        cwd,
        env: gitEnvironment(environment),
        timeout: 25_000,
        maxBuffer: 256 * 1024,
      },
    );
    command.child.stdin?.end();
    const { stdout } = await command;
    const events = stdout.split("\n").flatMap((line) => {
      try {
        const event = object(JSON.parse(line));
        return event.type === "thread.started" && validThreadId(event.thread_id)
          ? [event.thread_id]
          : [];
      } catch {
        return [];
      }
    });
    const id = events[0];
    if (events.length === 1 && id && id !== threadId) {
      const thread = await read(id);
      const target =
        string(thread.cwd).startsWith("/") &&
        (await checkoutAt(string(thread.cwd)));
      if (
        thread.id === id &&
        target &&
        target.common === checkout.common &&
        target.root !== checkout.root &&
        target.gitDir !== target.common &&
        (await registeredCheckout(target.root, target.common)) &&
        (await codexOwner(target.gitDir)) === id
      )
        return { thread };
    }
  } catch {
    // The CLI may have created a checkout before a timeout. Never delete
    // it or retry with a same-directory fork. Keep this request ID cached.
  }
  throw new ServiceError(
    "Could not verify the new Codex worktree. Refresh Worktrees and check that Codex CLI supports exec fork --worktree.",
    503,
  );
}

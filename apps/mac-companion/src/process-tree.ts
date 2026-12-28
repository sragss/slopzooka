import { execFile } from "node:child_process";
import { realpath } from "node:fs/promises";
import path from "node:path";
import { promisify } from "node:util";
import { validThreadId } from "../../../packages/protocol/src/threads.js";

type ProcessRecord = { pid: number; parent: number; started: string };
const run = promisify(execFile);
async function processes(): Promise<ProcessRecord[]> {
  const { stdout } = await run("/bin/ps", ["-axo", "pid=,ppid=,lstart="], {
    encoding: "utf8",
    timeout: 2000,
  });
  return stdout.split("\n").flatMap((line) => {
    const match = line.match(/^\s*(\d+)\s+(\d+)\s+(.+)$/);
    return match
      ? [
          {
            pid: Number(match[1]),
            parent: Number(match[2]),
            started: match[3]!,
          },
        ]
      : [];
  });
}

// A fresh interactive CLI can have no launch thread ID, or several writers
// (e.g. subagents). Require one ID in this terminal’s Codex home.
// Never use this observation to start a writer or change session ownership.
export async function terminalThreadHints(
  roots: Map<number, { id: string; home: string }>,
) {
  const hints = new Map<string, string>();
  if (!roots.size || process.platform !== "darwin") return hints;
  try {
    const owners = new Map(roots);
    const directories = new Map<string, string>();
    await Promise.all(
      [...new Set([...roots.values()].map((r) => r.home))].map(async (home) => {
        const dir = await realpath(
          path.resolve(home, "thread-writer-locks"),
        ).catch(() => undefined);
        if (dir) directories.set(home, dir);
      }),
    );
    if (!directories.size) return hints;
    const snapshot = await processes();
    for (let depth = 0; depth < 12; depth++) {
      const before = owners.size;
      for (const { pid, parent } of snapshot) {
        const id = owners.get(parent);
        if (id && !owners.has(pid)) owners.set(pid, id);
      }
      if (before === owners.size) break;
    }
    if (owners.size > 512) return hints;
    const { stdout } = await run(
      "/usr/sbin/lsof",
      ["-XnP", "-a", "-p", [...owners.keys()].join(","), "-Fpn"],
      { timeout: 1000, maxBuffer: 2 * 1024 * 1024 },
    );
    const found = new Map<string, Set<string>>();
    let owner: { id: string; home: string } | undefined;
    for (const line of stdout.split("\n")) {
      if (line.startsWith("p")) owner = owners.get(Number(line.slice(1)));
      if (!owner || !line.startsWith("n")) continue;
      const file = line.slice(1);
      if (
        !file.endsWith(".lock") ||
        path.dirname(file) !== directories.get(owner.home)
      )
        continue;
      const thread = path.basename(file, ".lock");
      if (!validThreadId(thread)) continue;
      const ids = found.get(owner.id) ?? new Set<string>();
      ids.add(thread);
      found.set(owner.id, ids);
    }
    for (const [id, threads] of found)
      if (threads.size === 1) hints.set(id, [...threads][0]!);
  } catch {
    // A shared daemon, unavailable descriptors or exit race leaves a PTY link.
  }
  return hints;
}

/** Check writer identity without taking, modifying or releasing its lock. */
export async function fileOpenInProcessTree(
  file: string,
  roots: ReadonlySet<number>,
): Promise<boolean> {
  if (!roots.size || process.platform !== "darwin") return false;
  try {
    // On macOS -X checks open descriptors without scanning every process's memory mappings.
    const { stdout } = await run("/usr/sbin/lsof", ["-XnP", "-Fp", file], {
      timeout: 1000,
      maxBuffer: 4096,
    });
    const pids = stdout.match(/^p\d+$/gm);
    // A file descriptor is evidence only when there is one unambiguous process.
    if (pids?.length !== 1) return false;
    const parents = new Map((await processes()).map((p) => [p.pid, p.parent]));
    let pid = Number(pids[0]!.slice(1));
    while (pid > 1) {
      if (roots.has(pid)) return true;
      pid = parents.get(pid) ?? 0;
    }
    return false;
  } catch {
    // A disappearing writer, unavailable lsof, or timeout leaves it unidentified.
    return false;
  }
}
function signal(pid: number, name: NodeJS.Signals): void {
  try {
    process.kill(pid, name);
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "ESRCH") throw error;
  }
}
/** Terminate only descendants of this PTY, checking start times before delayed escalation. */
export async function stopProcessTree(
  pid: number,
  stopTerminal: () => void,
): Promise<void> {
  const snapshot = await processes();
  const owned = new Set([pid]);
  let grew = true;
  while (grew) {
    grew = false;
    for (const record of snapshot)
      if (owned.has(record.parent) && !owned.has(record.pid)) {
        owned.add(record.pid);
        grew = true;
      }
  }
  const targets = snapshot.filter((p) => owned.has(p.pid));
  for (const record of targets.filter((p) => p.pid !== pid).reverse())
    signal(record.pid, "SIGTERM");
  stopTerminal();
  await new Promise((resolve) => setTimeout(resolve, 500));
  const current = new Map((await processes()).map((p) => [p.pid, p.started]));
  for (const record of targets)
    if (current.get(record.pid) === record.started)
      signal(record.pid, "SIGKILL");
}

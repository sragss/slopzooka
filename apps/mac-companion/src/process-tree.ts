import { execFile } from "node:child_process";
import { promisify } from "node:util";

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

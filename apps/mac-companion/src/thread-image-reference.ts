import type { ThreadSummary } from "../../../packages/protocol/src/threads.js";

// Shared by the renderer and the Mac's check against an assistant message.
// A reference describes a generated image, never an arbitrary file to read.
export const workspaceImagePrefix = "workspace-image/";

export function isWorkspaceImagePath(relative: string): boolean {
  const parts = relative.split("/");
  return (
    workspaceImagePrefix.length + relative.length <= 400 &&
    (parts[0] === ".build" || parts[0] === "outputs") &&
    parts.every(
      (part) =>
        part !== "." && part !== ".." && /^[\p{L}\p{N}_. -]+$/u.test(part),
    ) &&
    /\.(?:png|jpe?g|gif|webp)$/i.test(relative)
  );
}

export function workspaceImageReference(
  thread: Pick<ThreadSummary, "cwd" | "provider">,
  url: string,
): string | undefined {
  const cwd = thread.cwd.replace(/\/$/, "");
  if (thread.provider !== "codex" || !cwd.startsWith("/")) return;
  let path: string;
  try {
    path = decodeURIComponent(url);
  } catch {
    return;
  }
  const relative = path.startsWith(cwd + "/")
    ? path.slice(cwd.length + 1)
    : path.replace(/^\.\//, "");
  if (isWorkspaceImagePath(relative)) return workspaceImagePrefix + relative;
}

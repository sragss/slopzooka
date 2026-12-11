import type { ThreadSummary } from "../../../packages/protocol/src/threads.js";

export const visualizationMarker = /^\uE200visualize\uE202(.{1,1500})\uE201$/;
export const workspaceVisualizationPrefix = "workspace-visualization/";

export function isWorkspaceVisualizationPath(relative: string): boolean {
  return (
    /^(?:work|outputs?)\/(?:[\p{L}\p{N}_. -]+\/){0,3}[\p{L}\p{N}_. -]+$/u.test(
      relative,
    ) &&
    relative.toLowerCase().endsWith(".html") &&
    !relative.split("/").some((part) => part === "." || part === "..")
  );
}

export function visualizationSpec(
  content: string,
): { path: string; wide: boolean } | undefined {
  try {
    const spec = JSON.parse(content) as {
      path?: unknown;
      mode?: unknown;
    } | null;
    if (typeof spec?.path === "string")
      return { path: spec.path, wide: spec.mode === "wide" };
  } catch {
    // Incomplete or malformed markers have no preview.
  }
}

export function workspaceVisualization(
  thread: ThreadSummary,
  file: string,
): string | undefined {
  if (thread.provider !== "codex" || !thread.cwd.startsWith("/")) return;
  const cwd = thread.cwd.replace(/\/$/, "");
  if (!cwd || !file.startsWith(cwd + "/")) return;
  const relative = file.slice(cwd.length + 1);
  if (!isWorkspaceVisualizationPath(relative)) return;
  const reference = workspaceVisualizationPrefix + relative;
  if (reference.length <= 400) return reference;
}

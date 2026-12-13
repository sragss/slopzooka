import {
  validProfile,
  type TuiProfile,
} from "../../../packages/protocol/src/index.js";

export type WorktreeMode = "open" | "shared" | "native";
type Tool = TuiProfile | null | "thread";
type Post = <T>(url: string, body: unknown) => Promise<T>;

function workspaceRoute(workspaceId: string, action: string) {
  return "/api/workspaces/" + encodeURIComponent(workspaceId) + "/" + action;
}

// Each browser instance talks to one companion. Carry a single retry ID
// through checkout creation and launch, even if the second reply is lost.
export class WorktreeLauncher {
  private readonly pending = new Map<string, string>();
  constructor(private readonly post: Post) {}

  async launch(
    source: string,
    mode: WorktreeMode,
    selection: string,
  ): Promise<string> {
    const tool = mode === "native" ? "codex" : selection || null;
    if (tool !== "thread" && !validProfile(tool))
      throw new Error("Unknown worktree tool.");
    const key = JSON.stringify([source, mode, tool]);
    const requestId = this.pending.get(key) ?? crypto.randomUUID();
    this.pending.set(key, requestId);
    let workspaceId = source;
    if (mode === "shared") {
      const created = await this.post<{ workspaceId: string }>(
        workspaceRoute(source, "shared-worktree"),
        { requestId },
      );
      workspaceId = created.workspaceId;
    }
    const url = await this.open(
      workspaceId,
      tool,
      mode === "native",
      requestId,
    );
    // A late reply must never retire a newer launch for the same row.
    if (this.pending.get(key) === requestId) this.pending.delete(key);
    return url;
  }

  private async open(
    workspaceId: string,
    tool: Tool,
    native: boolean,
    requestId: string,
  ) {
    if (tool === "thread") {
      const { thread } = await this.post<{ thread: { id: string } }>(
        "/api/threads/codex",
        { workspaceId, requestId },
      );
      return "/thread/?thread=codex/" + encodeURIComponent(thread.id);
    }
    const { session } = await this.post<{ session: { id: string } }>(
      workspaceRoute(workspaceId, native ? "codex-worktree" : "sessions"),
      { sessionId: requestId, profile: tool },
    );
    return "/terminal?sessionId=" + encodeURIComponent(session.id);
  }
}

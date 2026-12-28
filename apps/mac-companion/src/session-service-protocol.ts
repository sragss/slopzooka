import {
  validThreadId,
  validThreadModelOption,
  maxThreadImages,
  type ThreadTurnOptions,
  type ThreadSummary,
} from "../../../packages/protocol/src/threads.js";
import {
  validId,
  type SessionSummary,
  type TuiProfile,
} from "../../../packages/protocol/src/index.js";

// Private local control API. Terminal streams use the existing public messages.
export const SESSION_SERVICE_VERSION = 1;
export const SESSION_SERVICE_MAX_RESPONSE_BYTES = 256 * 1024;
export const threadCapabilities = {
  live: "live-codex-v1",
  images: "codex-turn-images-v1",
  models: "codex-turn-model-v1",
  writeAttach: "codex-write-attach-v1",
  viewerClose: "codex-viewer-close-v1",
  branch: "codex-branch-v1",
  worktree: "codex-worktree-v1",
  end: "codex-end-v1",
  steering: "codex-steer-v1",
} as const;

export type ThreadTurnRequest = ThreadTurnOptions & {
  requestId: string;
  text: string;
  viewerId?: string;
  images: string[];
  allowSteering?: boolean;
};

// The public route accepts upload IDs. Only the private service accepts paths.
// Reconstruct the allowed fields so the browser cannot supply a thread or cwd.
export function parseThreadTurn(
  value: unknown,
  validImage: (value: unknown) => boolean,
): ThreadTurnRequest | undefined {
  if (!value || typeof value !== "object") return;
  const {
    requestId,
    text,
    model,
    effort,
    viewerId,
    images = [],
    allowSteering = false,
  } = value as Partial<ThreadTurnRequest>;
  if (
    !validId(requestId) ||
    (viewerId !== undefined && !validThreadId(viewerId)) ||
    typeof text !== "string" ||
    text.length > 16_000 ||
    !Array.isArray(images) ||
    images.length > maxThreadImages ||
    !images.every(validImage) ||
    (!text.trim() && !images.length) ||
    typeof allowSteering !== "boolean" ||
    (allowSteering &&
      (images.length > 0 || model !== undefined || effort !== undefined)) ||
    (model !== undefined && !validThreadModelOption(model)) ||
    (effort !== undefined && !validThreadModelOption(effort))
  )
    return;
  return { requestId, text, model, effort, viewerId, images, allowSteering };
}

export type ServiceInfo = {
  version: number;
  instanceId: string;
  runtimeId: string;
  pid: number;
  sessions: SessionSummary[];
  codexWriters?: ThreadSummary[];
  // Private, on-demand metadata for session lists and Mac handoff.
  handoffTerminals?: { sessionId: string; threadId?: string }[];
  desktopOffers?: Record<string, string>;
  handoffAttention?: Record<string, "approval" | "question">;
  capabilities?: string[];
  /** The retained process owns its writer, even after companion configuration changes. */
  logFilePath?: string;
};
export type SessionLaunch = {
  workspaceId: string;
  cwd: string;
  profile: TuiProfile | null;
  id: string;
  environment: Record<string, string>;
  codexWorktree?: boolean;
  previewMcp?: { command: string; args: string[] };
  codexResume?: ThreadResume;
  claudeResume?: ThreadResume;
};

export type ThreadResume = { threadId: string; title: string };

export function codexPreviewOverrides(
  mcp: NonNullable<SessionLaunch["previewMcp"]>,
): string[] {
  return [
    "-c",
    `mcp_servers.slopzooka-previews.command=${JSON.stringify(mcp.command)}`,
    "-c",
    `mcp_servers.slopzooka-previews.args=${JSON.stringify(mcp.args)}`,
  ];
}

export const ANTIGRAVITY_COMMAND =
  "agy --no-server --model gemini-4-neon-xhigh";
export const ANTIGRAVITY_CAPABILITY = "antigravity-cli-v1";
export const PREVIEW_ROUTE_CAPABILITY = "codex-preview-route-v1";
export const CODEX_RESUME_CAPABILITY = "codex-resume-v1";
export const CLAUDE_RESUME_CAPABILITY = "claude-resume-v1";
export const validCodexThreadId = validThreadId;
export function validThreadResume(value: unknown): value is ThreadResume {
  const resume = value as Partial<ThreadResume> | undefined;
  return (
    !!resume &&
    validThreadId(resume.threadId) &&
    typeof resume.title === "string" &&
    resume.title.length > 0 &&
    resume.title.length <= 160 &&
    !/\p{Cc}/u.test(resume.title)
  );
}

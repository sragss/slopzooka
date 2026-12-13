import {
  validThreadId,
  type ThreadSummary,
} from "../../../packages/protocol/src/threads.js";
import type {
  SessionSummary,
  TuiProfile,
} from "../../../packages/protocol/src/index.js";

// Private local control API. Terminal streams use the existing public messages.
export const SESSION_SERVICE_VERSION = 1;
export type ServiceInfo = {
  version: number;
  instanceId: string;
  runtimeId: string;
  pid: number;
  sessions: SessionSummary[];
  codexWriters?: ThreadSummary[];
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

export const PREVIEW_ROUTE_CAPABILITY = "codex-preview-route-v1";
export const CODEX_WORKTREE_CAPABILITY = "codex-worktree-v1";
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

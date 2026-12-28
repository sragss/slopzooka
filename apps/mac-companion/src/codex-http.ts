import { createHash } from "node:crypto";
import { realpath, stat } from "node:fs/promises";
import type { headsetCodexLaunch } from "./preview-launch.js";
import type { Express } from "express";
import { validId } from "../../../packages/protocol/src/index.js";
import { CodexThreads } from "./codex-threads.js";
import { ServiceError } from "./errors.js";
import type { SessionServiceClient } from "./session-service-client.js";
import type { WorkspaceService } from "./workspace.js";

export function installCodexThreadRoutes(
  app: Express,
  codex: CodexThreads,
  sessions: SessionServiceClient,
  workspaces: WorkspaceService,
  bindPreview: ReturnType<typeof headsetCodexLaunch>,
): void {
  app.get("/api/codex/threads", async (_req, res, next) => {
    try {
      res.json({ threads: await codex.list() });
    } catch (error) {
      next(error);
    }
  });
  app.post("/api/codex/threads/:threadId/resume", async (req, res, next) => {
    try {
      if (!validId(req.body?.sessionId))
        throw new ServiceError("Valid sessionId required", 400);
      const thread = await codex.read(req.params.threadId!);
      const described = await resumeThreadTerminal(
        thread,
        "codex",
        req.body.sessionId,
        sessions,
        workspaces,
        () => bindPreview(req, req.body.sessionId),
      );
      res.status(201).json({ session: described });
    } catch (error) {
      next(error);
    }
  });
}

export async function resumeThreadTerminal(
  thread: { id: string; cwd: string; title: string },
  provider: "codex" | "claude",
  sessionId: string,
  sessions: SessionServiceClient,
  workspaces: WorkspaceService,
  bindPreview?: () => ReturnType<ReturnType<typeof headsetCodexLaunch>>,
) {
  const folderMissing = () =>
    new ServiceError("This thread’s folder is missing on the Mac.", 409);
  const cwd = await realpath(thread.cwd).catch(() => {
    throw folderMissing();
  });
  if (
    !(await stat(cwd).then(
      (info) => info.isDirectory(),
      () => false,
    ))
  )
    throw folderMissing();
  const workspace = await workspaces.workspaceForDirectory(cwd);
  const workspaceId =
    workspace?.workspaceId ??
    `${provider}-${createHash("sha256").update(cwd).digest("hex").slice(0, 24)}`;
  // Retained session services have a smaller limit on the launch fallback.
  const resume = {
    threadId: thread.id,
    title: thread.title.slice(0, 160).replace(/[\uD800-\uDBFF]$/, ""),
  };
  const session = await sessions.create({
    id: sessionId,
    workspaceId,
    cwd,
    profile: provider,
    previewMcp: await bindPreview?.(),
    ...(provider === "codex"
      ? { codexResume: resume }
      : { claudeResume: resume }),
    environment: Object.fromEntries(
      Object.entries(process.env).filter(
        (entry): entry is [string, string] => entry[1] !== undefined,
      ),
    ),
  });
  const [described] = await workspaces.describeSessions([session]);
  return provider === "codex"
    ? { ...described!, title: thread.title, name: thread.title }
    : described!;
}

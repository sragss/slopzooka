import { headsetCodexLaunch } from "./preview-launch.js";
import { Coordinator, coordinatorConfigFile } from "./coordinator.js";
import { WORKER_CAPABILITY } from "./codex-workers.js";
import { installCoordinatorRoutes } from "./coordinator-http.js";
import { CompanionTransport, connectionMethod } from "./companion-transport.js";
import { WindowPreviews, windowPresentation } from "./window-previews.js";
import { webPresentation } from "./presentation.js";
import { logError } from "../../../packages/protocol/src/diagnostics.js";
import { ServiceError } from "./errors.js";
import { randomUUID } from "node:crypto";
import { codexCheckoutHints, codexProjectHints } from "./codex-worktrees.js";
import { mkdir, stat } from "node:fs/promises";
import { execFileSync } from "node:child_process";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { monitorEventLoopDelay } from "node:perf_hooks";

import express from "express";
import { WebSocketServer, type WebSocket } from "ws";

import { SLOPZOOKA_BONJOUR_TYPE, startBonjourAdvertiser } from "./bonjour.js";
import { installBugReportRoutes } from "./bug-report-http.js";
import { GitHubClient } from "./github.js";
import { createDiagnostics } from "./logger.js";
import { installDiagnosticsRoutes, logRequests } from "./diagnostics-http.js";
import { FrontendService } from "./frontends.js";
import {
  WorkspaceService,
  workspacePaths,
  type LaunchWorkspaceRequest,
} from "./workspace.js";
import {
  PROTOCOL_VERSION,
  validId,
  validProfile,
  type TuiProfile,
} from "../../../packages/protocol/src/index.js";
import { SessionServiceClient } from "./session-service-client.js";
import { type ServiceInfo } from "./session-service-protocol.js";
import { Pairing } from "./auth.js";
import { loadDesktopPath } from "./desktop.js";
import { DashboardAddress } from "./dashboard-address.js";
import { HeadsetHandoff } from "./headset-handoff.js";
import { CodexThreads } from "./codex-threads.js";
import { installCodexThreadRoutes } from "./codex-http.js";
import { installThreadRoutes } from "./thread-http.js";
import {
  installWindowLayoutRoutes,
  WindowLayoutStore,
} from "./window-layout.js";
import { PRODUCT_VERSION } from "./product.js";

await loadDesktopPath();

const PORT = Number(process.env.SLOPZOOKA_PORT ?? "7777");
const HOST = process.env.SLOPZOOKA_HOST ?? "::";
const LOCAL_HOST_NAME = localHostName();
const CONTROL_HOST = `${LOCAL_HOST_NAME}.local:${PORT}`;
const CONTROL_ORIGIN = `http://${CONTROL_HOST}`;
const BONJOUR_SERVICE_NAME = advertisedServiceName();
// A Bonjour TXT entry holds at most 255 bytes, including its key.
const COMPUTER_NAME = Array.from(
  (macNameSetting("ComputerName") ?? LOCAL_HOST_NAME)
    .replace(/\p{Cc}/gu, " ")
    .trim() || LOCAL_HOST_NAME,
)
  .slice(0, 60)
  .join("");
const DEFAULT_CWD = path.resolve(import.meta.dirname, "../../..");
await mkdir(workspacePaths().slopzookaHome, { recursive: true, mode: 0o700 });
const companionInstanceId = randomUUID();
const diagnostics = createDiagnostics("mac-companion", {
  home: workspacePaths().slopzookaHome,
  instanceId: companionInstanceId,
});
const logger = diagnostics.logger("companion");
const gitHubClient = new GitHubClient();
const codexThreads = new CodexThreads(diagnostics.logger("codex-threads"));
const workspaceService = new WorkspaceService(
  diagnostics.logger("workspaces"),
  async () => {
    const [codex, claude, local] = await Promise.allSettled([
      codexProjectHints(codexThreads),
      import("@anthropic-ai/claude-agent-sdk").then((sdk) =>
        sdk.listSessions({ limit: 30 }),
      ),
      codexCheckoutHints(
        process.env.CODEX_HOME ?? path.join(os.homedir(), ".codex"),
      ),
    ]);
    return [
      ...(process.env.SLOPZOOKA_REPO_ROOTS ?? "")
        .split(path.delimiter)
        .filter((directory) => path.isAbsolute(directory))
        .map((directory) => ({ directory })),
      ...(codex.status === "fulfilled" ? codex.value : []),
      ...(local.status === "fulfilled" ? local.value : []),
      ...(claude.status === "fulfilled"
        ? claude.value.flatMap((row) =>
            row.cwd && path.isAbsolute(row.cwd) ? [{ directory: row.cwd }] : [],
          )
        : []),
    ];
  },
);

const sessionService = await SessionServiceClient.forHome(
  workspacePaths().slopzookaHome,
  diagnostics.logger("session-service-client"),
);
let sessionStatus: ServiceInfo | undefined;
let sessionServiceAvailable = false;
let admissionReady = false;
let changingService = false;
let serviceGeneration = 0;
const pairing: Pairing = new Pairing(
  workspacePaths().slopzookaHome,
  () => dashboardAddress.proxyOrigin,
);
const dashboardAddress = new DashboardAddress(
  PORT,
  pairing.hostId,
  diagnostics.logger("dashboard"),
);
const frontendService = new FrontendService(diagnostics.logger("frontends"), {
  dashboardOrigin: () => dashboardAddress.proxyOrigin,
  workspaces: () => workspaceService.frontendWorkspaces(),
});
const windowPreviews = new WindowPreviews(
  diagnostics.logger("window-previews"),
);
const previewRuntime = {
  previewCommand: process.execPath,
  previewArgs: import.meta.url.endsWith(".ts")
    ? [
        path.join(import.meta.dirname, "../node_modules/tsx/dist/cli.mjs"),
        path.join(import.meta.dirname, "preview-mcp.ts"),
      ]
    : [path.join(import.meta.dirname, "preview-mcp.mjs")],
};
const bindPreview = headsetCodexLaunch({
  ...previewRuntime,
  home: workspacePaths().slopzookaHome,
  origin: `http://127.0.0.1:${PORT}`,
  hostId: pairing.hostId,
  logger: diagnostics.logger("preview-routing"),
});
const coordinator = new Coordinator({
  threads: codexThreads,
  home: workspacePaths().slopzookaHome,
  configFile: await coordinatorConfigFile(
    workspacePaths().slopzookaHome,
    process.env.SLOPZOOKA_COORDINATOR_CONFIG,
    process.env.SLOPZOOKA_DEV_BUILD ? os.homedir() : undefined,
  ),
  service: sessionService,
  logger: diagnostics.logger("coordinator"),
  ...previewRuntime,
});

const devAskConfigured = process.env.SLOPZOOKA_DEV_BUILD
  ? await coordinator.configured()
  : undefined;

// Pairing codes are intentionally printed only to the local console, never the log file.
let displayedPairingCode = pairing.code;
console.log(`SlopZooka pairing code: ${displayedPairingCode}`);

let frontendCount = 0;
let pollingSessions = false;
const catalogTimer = setInterval(() => {
  if (pairing.code !== displayedPairingCode) {
    displayedPairingCode = pairing.code;
    console.log(`SlopZooka pairing code: ${displayedPairingCode}`);
  }
  void frontendService.getCatalog().then((catalog) => {
    frontendCount = catalog.frontends.filter(
      (frontend) =>
        frontend.status !== "stopped" && frontend.category !== "service",
    ).length;
  });
  if (changingService || pollingSessions) return;
  pollingSessions = true;
  const generation = serviceGeneration;
  void sessionService
    .info()
    .then((info) => {
      if (generation !== serviceGeneration) return;
      sessionStatus = info;
      sessionServiceAvailable = true;
    })
    .catch(() => {
      if (generation !== serviceGeneration) return;
      sessionServiceAvailable = false;
    })
    .finally(() => {
      pollingSessions = false;
      publishDesktopStatus();
    });
}, 2000);
catalogTimer.unref();

const app = express();
app.use(
  logRequests(diagnostics, (req) => ({
    connectionMethod: connectionMethod(req),
    hostId: pairing.hostId,
  })),
);
app.use(express.json({ limit: "128kb" }));
app.use((req, res, next) => {
  if (shuttingDown || !admissionReady) {
    res.status(503).json({
      error: shuttingDown
        ? "Companion is shutting down"
        : "Companion is starting",
    });
    return;
  }
  res.setHeader("Cache-Control", "no-store");
  res.setHeader("X-Content-Type-Options", "nosniff");
  if (req.body?.profile !== undefined && !validProfile(req.body.profile)) {
    res.status(400).json({ error: "Unknown terminal profile" });
    return;
  }
  next();
});
pairing.install(app);
const windowLayouts = new WindowLayoutStore(
  workspacePaths().slopzookaHome,
  async () =>
    new Set(
      (await sessionService.info()).sessions
        .filter((s) => s.status === "running" && !s.ending)
        .map((s) => s.id),
    ),
);
// Successful headset actions also update recency on older headsets. Neither
// browser input nor background transcript polls should reorder this list.
app.post(
  ["/api/threads/codex/:threadId/:action", "/api/sessions/:sessionId/input"],
  (req, res, next) => {
    const client = req.header("X-SlopZooka-Client-ID");
    const { threadId, sessionId, action } = req.params;
    const terminal = typeof sessionId === "string" ? sessionId : undefined;
    if (
      client &&
      req.header("Authorization")?.startsWith("Bearer ") &&
      (terminal ||
        (typeof action === "string" &&
          [
            "turns",
            "questions",
            "attach",
            "approvals",
            "interrupt",
            "rename",
          ].includes(action)))
    ) {
      res.once("finish", () => {
        if (res.statusCode >= 200 && res.statusCode < 300)
          void windowLayouts
            .touch(
              client.toLowerCase(),
              terminal ?? "codex:" + threadId,
              terminal ? "terminal" : "thread",
            )
            .catch(() => logger.warn("handoff.touch.failed"));
      });
    }
    next();
  },
);
installCoordinatorRoutes(
  app,
  coordinator,
  pairing.hostId,
  `http://127.0.0.1:${PORT}`,
);
installCodexThreadRoutes(
  app,
  codexThreads,
  sessionService,
  workspaceService,
  bindPreview,
);
installThreadRoutes(
  app,
  codexThreads,
  sessionService,
  workspaceService,
  diagnostics.logger("threads"),
  {
    home: workspacePaths().slopzookaHome,
    capabilities: () =>
      sessionServiceAvailable ? sessionStatus?.capabilities : undefined,
    bindPreview,
  },
);
installBugReportRoutes(app, diagnostics.store.directory, gitHubClient);
installDiagnosticsRoutes(app, diagnostics, pairing.hostId, () =>
  sessionService.flushLogs(),
);
app.get("/api/window-layout", (req, _res, next) => {
  bindPreview.register(req);
  next();
});
installWindowLayoutRoutes(app, windowLayouts);
const publicRoot = path.join(import.meta.dirname, "..", "public");
app.use(express.static(publicRoot));

app.get("/report-bug", (_req, res) => {
  res.sendFile("bug-report.html", { root: publicRoot });
});

app.get("/dashboard", async (_req, res) => {
  res.redirect(302, await dashboardAddress.destination());
});

app.get("/terminal", (_req, res) => {
  res.sendFile("terminal.html", { root: publicRoot });
});

app.get("/health", (_req, res) => {
  const paths = workspacePaths();
  res.json({
    ok: true,
    hostId: pairing.hostId,
    companionInstanceId,
    sessionServiceAvailable,
    runtime: import.meta.url.endsWith(".ts") ? "development" : "packaged",
    paired: pairing.authorized(_req),
    transport: {
      ...transport.health,
      connectionMethod: connectionMethod(_req),
    },
    protocolVersion: PROTOCOL_VERSION,
    name: "slopzooka-mac-companion",
    devBuild: process.env.SLOPZOOKA_DEV_BUILD,
    devAsk:
      devAskConfigured === undefined
        ? undefined
        : !devAskConfigured
          ? "unconfigured"
          : sessionServiceAvailable &&
              sessionStatus?.capabilities?.includes(WORKER_CAPABILITY)
            ? "configured"
            : "service-unavailable",
    serviceInstanceId: sessionStatus?.instanceId,
    version: PRODUCT_VERSION,
    hostname: os.hostname(),
    localHostName: LOCAL_HOST_NAME,
    controlOrigin: CONTROL_ORIGIN,
    bonjourServiceName: BONJOUR_SERVICE_NAME,
    computerName: COMPUTER_NAME,
    bonjourServiceType: `_${SLOPZOOKA_BONJOUR_TYPE}._tcp`,
    cwd: DEFAULT_CWD,
    logFilePath: diagnostics.store.file,
    diagnosticsVersion: 1,
    workspacePaths: paths,
  });
});

// Resolve titles at the HTTP boundary so retained services and restored
// terminals cannot shadow a Desktop rename with an old local nickname.
async function sessionCatalog() {
  const info = await sessionService.info("names");
  const hints = new Map(
    info.handoffTerminals?.map((t) => [t.sessionId, t.threadId]),
  );
  const writers = info.codexWriters ?? [];
  const sessions = info.sessions.map((s) => {
    const codexThreadId = hints.get(s.id) ?? s.codexThreadId;
    return codexThreadId ? { ...s, codexThreadId } : s;
  });
  const names = await codexThreads.names.lookup([
    ...sessions.map((s) => s.codexThreadId),
    ...writers.map((w) => w.id),
  ]);
  return {
    sessions: await workspaceService.describeSessions(
      sessions.map((s) => {
        if (!s.codexThreadId) return s;
        const title = names.get(s.codexThreadId)?.title ?? s.title;
        return { ...s, title, name: title };
      }),
    ),
    codexWriters: info.codexWriters?.map((w) => ({
      ...w,
      title: names.get(w.id)?.title ?? w.title,
    })),
    companionInstanceId,
    serviceInstanceId: info.instanceId,
  };
}

app.get("/api/sessions", async (_req, res) => {
  try {
    res.json(await sessionCatalog());
  } catch (error) {
    sendWorkspaceError(res, error, "Session service unavailable");
  }
});
app.post(
  [
    "/api/workspaces/:workspaceId/sessions",
    "/api/workspaces/:workspaceId/codex-worktree",
  ],
  async (req, res) => {
    try {
      const native = /\/codex-worktree\/?$/i.test(req.path);
      if (native && req.body?.profile !== "codex")
        throw new ServiceError("Choose Codex for a native worktree.", 400);
      if (
        !validId(req.params.workspaceId) ||
        !validProfile(req.body?.profile ?? null) ||
        !validId(req.body?.sessionId)
      )
        throw new ServiceError(
          "Valid workspaceId, sessionId and profile required",
          400,
        );
      const workspace = await workspaceService
        .getWorkspace(req.params.workspaceId, native)
        .catch(async (error: unknown) => {
          // A resumed thread can live in a local folder outside the workspace index.
          // Only an existing service-owned terminal can authorize a shell there.
          if (
            !(error instanceof ServiceError) ||
            error.statusCode !== 404 ||
            req.body.profile != null ||
            !/^(codex|claude)-[0-9a-f]{24}$/.test(
              String(req.params.workspaceId),
            )
          )
            throw error;
          const source = (await sessionService.info()).sessions.find(
            (session) => session.workspaceId === req.params.workspaceId,
          );
          if (!source) throw error;
          return {
            workspaceId: source.workspaceId,
            worktreePath: source.cwd,
            existsOnDisk: await stat(source.cwd).then(
              (info) => info.isDirectory(),
              () => false,
            ),
          };
        });
      if (!workspace.existsOnDisk)
        throw new ServiceError("Worktree directory is missing", 409);
      if (native) workspaceService.invalidateDiscovery();
      const session = await sessionService.create({
        codexWorktree: native || undefined,
        workspaceId: workspace.workspaceId,
        cwd: workspace.worktreePath,
        profile: req.body.profile ?? null,
        id: req.body.sessionId,
        previewMcp:
          req.body.profile === "codex"
            ? await bindPreview(req, req.body.sessionId)
            : undefined,
        environment: Object.fromEntries(
          Object.entries(process.env).filter(
            (entry): entry is [string, string] => entry[1] !== undefined,
          ),
        ),
      });
      const { sessions } = await sessionCatalog();
      res.status(201).json({
        session: sessions.find((candidate) => candidate.id === session.id),
      });
    } catch (error) {
      sendWorkspaceError(res, error, "Could not create session");
    }
  },
);
app.patch("/api/sessions/:sessionId", async (req, res) => {
  try {
    if (!validId(req.params.sessionId))
      throw new ServiceError("Valid sessionId required", 400);
    const id = req.params.sessionId;
    const info = await sessionService.info(true);
    const current = info.sessions.find((s) => s.id === id);
    if (!current || current.ending)
      throw new ServiceError("Session unavailable.", 404);
    const threadId =
      info.handoffTerminals?.find((t) => t.sessionId === id)?.threadId ??
      current.codexThreadId;
    if (
      req.body?.codexThreadId !== undefined &&
      req.body.codexThreadId !== (threadId ?? null)
    )
      throw new ServiceError(
        "The terminal changed threads. Refresh and try again.",
        409,
      );
    let session;
    if (threadId) {
      const title = await codexThreads.names.rename(threadId, req.body?.name);
      session = { ...current, codexThreadId: threadId, name: title, title };
    } else {
      session = await sessionService.rename(id, req.body?.name);
    }
    const [described] = await workspaceService.describeSessions([session]);
    res.json({ session: described });
  } catch (error) {
    sendWorkspaceError(res, error, "Could not rename session");
  }
});
app.delete("/api/sessions/:sessionId", async (req, res) => {
  try {
    await sessionService.end(req.params.sessionId);
    await windowLayouts.closeSessionPreviews(req.params.sessionId);
    res.json({ ok: true });
  } catch (error) {
    sendWorkspaceError(res, error, "Could not terminate session");
  }
});

app.get("/api/repos/recent", async (req, res) => {
  const limit = normalizeLimit(req.query.limit);

  try {
    const local = await workspaceService.localRepos();
    let githubUnavailable = false;
    const result = await gitHubClient
      .listRecentRepos(limit)
      .catch((error: unknown) => {
        githubUnavailable = true;
        logger.warn("Remote repo catalog unavailable", {
          error: logError(error),
        });
        return { viewerLogin: null, repos: [] };
      });
    res.json({
      viewerLogin: result.viewerLogin,
      repos: [...local, ...result.repos].slice(0, limit),
      githubUnavailable,
    });
  } catch (error) {
    logger.error("Failed to load recent repositories", {
      error: error instanceof Error ? error.message : String(error),
    });
    res.status(500).json({
      error:
        error instanceof Error
          ? error.message
          : "Failed to load recent repositories.",
    });
  }
});

app.get("/api/owners", async (_req, res) => {
  try {
    const result = await gitHubClient.listAvailableOwners();
    res.json(result);
  } catch (error) {
    logger.error("Failed to load available owners", {
      error: logError(error),
    });
    res.status(503).json({
      error: "GitHub owners are unavailable on your Mac.",
    });
  }
});

app.get("/api/repo-avatar", async (req, res, next) => {
  try {
    const { image, contentType } = await gitHubClient.ownerAvatar(
      req.query.owner,
    );
    if (req.query.format === "image") {
      res
        .type(contentType)
        .set("Cache-Control", "private, max-age=3600")
        .send(image);
    } else {
      res.json({ image: image.toString("base64") });
    }
  } catch (error) {
    next(error);
  }
});

app.get("/api/workspaces", async (req, res) => {
  const limit = normalizeLimit(req.query.limit);
  const includeArchived =
    req.query.includeArchived === "1" || req.query.includeArchived === "true";

  try {
    const workspaces = await workspaceService.listWorkspaces(
      req.query.all === "1" ? null : limit,
      includeArchived,
      req.query.refresh === "1",
    );
    res.json({
      workspaces,
    });
  } catch (error) {
    logger.error("Failed to load worktrees", {
      error: error instanceof Error ? error.message : String(error),
    });
    sendWorkspaceError(res, error, "Failed to load worktrees.");
  }
});

app.post("/api/workspaces/launch", async (req, res) => {
  const body = req.body as Partial<LaunchWorkspaceRequest> | undefined;
  const nameWithOwner =
    typeof body?.nameWithOwner === "string" ? body.nameWithOwner.trim() : "";
  const profile = normalizeProfile(body?.profile);
  const baseRef =
    typeof body?.baseRef === "string"
      ? body.baseRef.trim() || undefined
      : undefined;

  if (!nameWithOwner) {
    res.status(400).json({
      error: "nameWithOwner is required.",
    });
    return;
  }

  try {
    const result = await workspaceService.launchWorkspace(
      { nameWithOwner, profile, baseRef, requestId: body?.requestId },
      async () => {
        if (!nameWithOwner.startsWith("~local/"))
          return gitHubClient.getRepo(nameWithOwner);
        const repo = (await workspaceService.localRepos()).find(
          (r) => r.nameWithOwner === nameWithOwner,
        );
        if (!repo) throw new ServiceError("Local repo not found", 404);
        return repo;
      },
    );

    res.status(201).json(result);
  } catch (error) {
    logger.error("Failed to launch worktree", {
      repo: nameWithOwner,
      profile: profile ?? "terminal",
      error: error instanceof Error ? error.message : String(error),
    });
    sendWorkspaceError(res, error, "Failed to launch worktree.");
  }
});

app.post("/api/repos/local", async (req, res) => {
  try {
    const name = normalizeRepoName(req.body?.repoName);
    if (!name) throw new ServiceError("A repo name is required.", 400);
    res
      .status(201)
      .json(
        await workspaceService.createLocalRepo(
          name,
          normalizeProfile(req.body?.profile),
          req.body?.requestId,
        ),
      );
  } catch (error) {
    sendWorkspaceError(res, error, "Could not create local repo.");
  }
});

app.post("/api/repos/create-and-launch", async (req, res) => {
  const body = req.body as
    | Partial<{
        owner: string;
        repoName: string;
        requestId: string;
        visibility: "private" | "public";
        profile: TuiProfile | null;
      }>
    | undefined;

  const owner = typeof body?.owner === "string" ? body.owner.trim() : "";
  const repoName = normalizeRepoName(body?.repoName);
  const visibility = body?.visibility === "public" ? "public" : "private";
  const profile = normalizeProfile(body?.profile);

  if (!owner) {
    res.status(400).json({
      error: "owner is required.",
    });
    return;
  }

  if (!repoName) {
    res.status(400).json({
      error: "repoName is required.",
    });
    return;
  }

  try {
    const result = await workspaceService.launchWorkspace(
      {
        nameWithOwner: owner + "/" + repoName,
        profile,
        requestId: body?.requestId,
        createVisibility: visibility,
      },
      () =>
        gitHubClient.createRepo({
          owner,
          repoName,
          visibility,
          addReadme: true,
        }),
    );

    res.status(201).json(result);
  } catch (error) {
    logger.error("Failed to create and launch repository", {
      owner,
      repoName,
      visibility,
      profile: profile ?? "terminal",
      error: error instanceof Error ? error.message : String(error),
    });
    sendWorkspaceError(res, error, "Failed to create and launch repository.");
  }
});

app.patch("/api/workspaces/:workspaceId", async (req, res) => {
  try {
    const workspace = await workspaceService.renameWorkspace(
      req.params.workspaceId,
      req.body?.name,
    );
    res.json({ workspace });
  } catch (error) {
    sendWorkspaceError(res, error, "Could not rename worktree");
  }
});

app.post("/api/workspaces/:workspaceId/shared-worktree", async (req, res) => {
  try {
    if (
      !validId(req.params.workspaceId) ||
      typeof req.body?.requestId !== "string"
    )
      throw new ServiceError("Invalid worktree request.", 400);
    res
      .status(201)
      .json(
        await workspaceService.createShared(
          req.params.workspaceId,
          req.body.requestId,
        ),
      );
  } catch (error) {
    sendWorkspaceError(res, error, "Could not create a shared worktree.");
  }
});

app.post("/api/workspaces/:workspaceId/reopen", async (req, res) => {
  const workspaceId = req.params.workspaceId?.trim();
  const body = req.body as Partial<{ profile: TuiProfile | null }> | undefined;
  const profile = normalizeProfile(body?.profile);

  if (!workspaceId) {
    res.status(400).json({
      error: "workspaceId is required.",
    });
    return;
  }

  try {
    const result = await workspaceService.reopenWorkspace(
      workspaceId,
      body?.profile === undefined ? undefined : profile,
    );
    res.status(200).json(result);
  } catch (error) {
    logger.error("Failed to reopen worktree", {
      workspaceId,
      profile: profile ?? "terminal",
      error: error instanceof Error ? error.message : String(error),
    });
    sendWorkspaceError(res, error, "Failed to reopen worktree.");
  }
});

app.post("/api/workspaces/:workspaceId/archive", async (req, res) => {
  const workspaceId = req.params.workspaceId?.trim();

  if (!workspaceId) {
    res.status(400).json({
      error: "workspaceId is required.",
    });
    return;
  }

  try {
    const workspace = await workspaceService.archiveWorkspace(workspaceId);
    res.status(200).json({
      workspace,
    });
  } catch (error) {
    logger.error("Failed to archive worktree", {
      workspaceId,
      error: error instanceof Error ? error.message : String(error),
    });
    sendWorkspaceError(res, error, "Failed to archive worktree.");
  }
});

app.post("/api/workspaces/prune-missing", async (_req, res) => {
  try {
    const result = await workspaceService.pruneMissingWorkspaces();
    res.status(200).json(result);
  } catch (error) {
    logger.error("Failed to prune missing worktrees", {
      error: error instanceof Error ? error.message : String(error),
    });
    sendWorkspaceError(res, error, "Failed to prune missing worktrees.");
  }
});

app.get("/api/frontends", async (req, res) => {
  const [catalog, windows] = await Promise.all([
    frontendService.getCatalog(),
    windowPreviews.catalog(),
  ]);
  res.json({
    ...catalog,
    windows: { ...windows, presentation: windowPresentation(windows) },
    frontends: catalog.frontends.map((frontend) => ({
      ...frontend,
      presentation: webPresentation(req, frontend),
    })),
  });
});
app.post("/api/window-previews/open", async (req, res) => {
  try {
    if (typeof req.body?.id !== "string")
      throw new ServiceError("Window source required", 400);
    res.json({ source: await windowPreviews.resolve(req.body.id) });
  } catch (error) {
    sendWorkspaceError(res, error, "Could not open Mac window");
  }
});
app.post("/api/window-previews/permission", async (req, res) => {
  try {
    const status = await windowPreviews.permission(req.body?.settings === true);
    res.json({ ok: true, status });
  } catch (error) {
    sendWorkspaceError(res, error, "Could not open Mac permissions");
  }
});
app.post("/api/frontends", async (req, res) => {
  try {
    if (typeof req.body?.url !== "string")
      throw new ServiceError("Frontend URL required", 400);
    res
      .status(201)
      .json({ frontend: await frontendService.addURL(req.body.url) });
  } catch (error) {
    sendWorkspaceError(res, error, "Could not save frontend URL");
  }
});
app.delete("/api/frontends/:id", async (req, res) => {
  try {
    await frontendService.removeURL(req.params.id);
    res.json({ ok: true });
  } catch (error) {
    sendWorkspaceError(res, error, "Could not remove frontend URL");
  }
});
app.post("/api/frontends/open", async (req, res) => {
  try {
    if (typeof req.body?.id !== "string")
      throw new ServiceError("Frontend id required", 400);
    const frontend = (await frontendService.getCatalog()).frontends.find(
      (item) => item.id === req.body.id,
    );
    if (!frontend) throw new ServiceError("Frontend not found", 404);
    const presentation = webPresentation(req, frontend);
    if (!presentation.available) {
      res.status(409).json({ error: presentation.message, presentation });
      return;
    }
    const hostname = new URL(
      `http://${typeof req.body.gatewayHostname === "string" ? req.body.gatewayHostname : req.headers.host}`,
    ).hostname;
    res.json(await frontendService.openFrontend(req.body.id, hostname));
  } catch (error) {
    sendWorkspaceError(res, error, "Could not open frontend");
  }
});

app.post("/api/sessions/:sessionId/input", async (req, res) => {
  try {
    const { text, commandId, sendReturn } = req.body ?? {};
    if (
      !validId(commandId) ||
      typeof text !== "string" ||
      text.length === 0 ||
      text.length > 65536 ||
      typeof sendReturn !== "boolean"
    )
      throw new ServiceError(
        "Valid commandId, text and sendReturn required",
        400,
      );
    await sessionService.paste(
      req.params.sessionId,
      commandId,
      text,
      sendReturn,
    );
    res.json({ ok: true, commandId });
  } catch (error) {
    sendWorkspaceError(res, error, "Could not submit input");
  }
});

app.use(
  (
    error: Error & { status?: number; statusCode?: number },
    _req: express.Request,
    res: express.Response,
    _next: express.NextFunction,
  ) => {
    res.status(error.statusCode ?? error.status ?? 500).json({
      error: error.status === 400 ? "Invalid JSON request" : error.message,
    });
  },
);
const server = http.createServer(app);
const wss = new WebSocketServer({ noServer: true, maxPayload: 128 * 1024 });

const upgrade: import("./companion-transport.js").Upgrade = (
  request,
  socket,
  head,
) => {
  if (
    !shuttingDown &&
    admissionReady &&
    request.url?.startsWith("/api/window-stream/") &&
    pairing.sameOrigin(request) &&
    pairing.authorized(request)
  ) {
    void windowPreviews.upgrade(request, socket, head);
    return;
  }
  if (
    shuttingDown ||
    request.url !== "/ws" ||
    !pairing.sameOrigin(request) ||
    !pairing.authorized(request)
  ) {
    socket.write("HTTP/1.1 401 Unauthorized\r\nConnection: close\r\n\r\n");
    socket.destroy();
    return;
  }
  wss.handleUpgrade(request, socket, head, (ws) =>
    wss.emit("connection", ws, request),
  );
};
server.on("upgrade", upgrade);
const transport = new CompanionTransport(
  app,
  upgrade,
  workspacePaths().slopzookaHome,
  pairing.hostId,
  diagnostics.logger("transport", { hostId: pairing.hostId }),
);
const alive = new Set<WebSocket>();
const eventLoop = monitorEventLoopDelay({ resolution: 20 });
eventLoop.enable();
const heartbeat = setInterval(() => {
  if (wss.clients.size)
    logger.info("event-loop.summary", {
      delayMaxMs: Math.round(eventLoop.max / 1e6),
      delayMeanMs: Math.round(eventLoop.mean / 1e6),
    });
  eventLoop.reset();
  for (const ws of wss.clients) {
    if (!alive.delete(ws)) {
      ws.terminate();
      continue;
    }
    ws.ping();
  }
}, 15_000);
heartbeat.unref();
wss.on("connection", (ws, request) => {
  const connectionId = randomUUID();
  const log = diagnostics.logger("terminal-relay", {
    connectionId,
    hostId: pairing.hostId,
    connectionMethod: connectionMethod(request),
  });
  log.info("connection.opened");
  alive.add(ws);
  ws.on("pong", () => alive.add(ws));
  void sessionService
    .relay(ws, {
      type: "hello",
      version: PROTOCOL_VERSION,
      hostId: pairing.hostId,
      connectionId,
    })
    .catch((error) => {
      log.warn("relay.unavailable", { error: logError(error) });
      ws.close(1013, "Session service unavailable; retry from the Mac menu");
    });
  ws.on("error", (error) => log.warn("socket.failed", { error }));
  ws.on("close", () => {
    log.info("connection.closed");
    alive.delete(ws);
  });
});

// A warm rollout must not turn a missing owner into an empty workspace.
const expectedOwner =
  process.env.SLOPZOOKA_DEV_BUILD && process.env.SLOPZOOKA_EXPECT_SERVICE;
if (expectedOwner)
  sessionStatus = await sessionService.connectOrStart(expectedOwner);
server.listen(
  {
    port: PORT,
    host: HOST,
    ipv6Only: false,
  },
  // eslint-disable-next-line @typescript-eslint/no-misused-promises -- Startup failures use the process-wide fatal rejection handler.
  async () => {
    try {
      sessionStatus ??= await sessionService.connectOrStart();
      sessionServiceAvailable = true;
    } catch (error) {
      logger.error("Session service startup failed", { error: String(error) });
      // Keep management and diagnostics available; an unavailable/incompatible
      // service is never reported as an empty session catalog.
      sessionServiceAvailable = false;
    }
    admissionReady = true;
    dashboardAddress.start();
    void transport.start();
    publishDesktopStatus();
    logger.info("Companion listening", {
      controlOrigin: CONTROL_ORIGIN,
      bindHost: HOST,
      defaultCwd: DEFAULT_CWD,
      logFilePath: diagnostics.store.file,
      home: workspacePaths().slopzookaHome,
      companionInstanceId,
    });
    bonjourAdvertiser = startBonjourAdvertiser({
      logger,
      name: BONJOUR_SERVICE_NAME,
      computerName: COMPUTER_NAME,
      port: PORT,
      hostId: pairing.hostId,
    });
  },
);

let bonjourAdvertiser: { stop: () => Promise<void> } | null = null;

function sendWorkspaceError(
  res: express.Response,
  error: unknown,
  fallbackMessage: string,
): void {
  if (error instanceof ServiceError) {
    res.status(error.statusCode).json({
      error: error.message,
    });
    return;
  }

  res.status(500).json({
    error: error instanceof Error ? error.message : fallbackMessage,
  });
}

function normalizeLimit(value: unknown): number {
  if (typeof value !== "string") {
    return 30;
  }

  const parsed = Number(value);
  if (!Number.isFinite(parsed)) {
    return 30;
  }

  return Math.max(1, Math.min(Math.floor(parsed), 100));
}

function normalizeRepoName(value: unknown): string | null {
  if (typeof value !== "string") {
    return null;
  }

  const normalized = value
    .trim()
    .toLowerCase()
    .replace(/[\s_]+/g, "-")
    .replace(/[^a-z0-9-]+/g, "")
    .replace(/-+/g, "-")
    .replace(/^-|-$/g, "");

  return normalized || null;
}

function normalizeProfile(value: unknown): TuiProfile | null {
  return validProfile(value) ? value : null;
}

function localHostName(): string {
  if (process.env.SLOPZOOKA_LOCAL_HOSTNAME) {
    return process.env.SLOPZOOKA_LOCAL_HOSTNAME;
  }

  return (
    macNameSetting("LocalHostName") ?? os.hostname().replace(/\.local$/, "")
  );
}

function macNameSetting(
  key: "ComputerName" | "LocalHostName",
): string | undefined {
  try {
    return (
      execFileSync("scutil", ["--get", key], {
        encoding: "utf8",
        stdio: ["ignore", "pipe", "ignore"],
      }).trim() || undefined
    );
  } catch {
    return undefined;
  }
}

function advertisedServiceName(): string {
  if (process.env.SLOPZOOKA_BONJOUR_NAME) {
    return process.env.SLOPZOOKA_BONJOUR_NAME;
  }

  return `SlopZooka-${LOCAL_HOST_NAME}-${PORT}`;
}

process.on("uncaughtException", (error) => {
  logger.error("process.uncaught-exception", { error: logError(error) });
  void shutdown("fatal", 1);
});
process.on("unhandledRejection", (error) => {
  logger.error("process.unhandled-rejection", { error: logError(error) });
  void shutdown("fatal", 1);
});

for (const signal of ["SIGINT", "SIGTERM"] as const) {
  process.on(signal, () => {
    void shutdown(signal);
  });
}

let shuttingDown = false;

// Private parent/child pipe, never an unauthenticated HTTP endpoint or log file.
function publishDesktopStatus(): void {
  if (
    process.env.SLOPZOOKA_DESKTOP !== "1" ||
    !admissionReady ||
    !server.listening ||
    shuttingDown
  )
    return;
  console.log(
    "SLZ_DESKTOP " +
      JSON.stringify({
        code: pairing.code,
        pairingDisplayUntil: pairing.displayUntil,
        sessions:
          sessionStatus?.sessions.filter(
            (session) => session.status === "running",
          ).length ?? 0,
        sessionServiceAvailable,
        sessionSocketPath: sessionService.socketPath,
        sessionLogPath: sessionService.logPath,
        viewers: wss.clients.size,
        frontends: frontendCount,
      }),
  );
}
if (process.env.SLOPZOOKA_DESKTOP === "1") {
  const handoff = new HeadsetHandoff(
    windowLayouts,
    sessionService,
    codexThreads,
    () => dashboardAddress.destination(),
    pairing,
  );
  // An app crash closes this pipe too: do not orphan a hidden companion.
  let desktopInput = "";
  process.stdin.setEncoding("utf8");
  process.stdin.on("data", (chunk: string) => {
    desktopInput += chunk;
    if (desktopInput.length > 16 * 1024) {
      desktopInput = "";
      return;
    }
    let newline: number;
    while ((newline = desktopInput.indexOf("\n")) !== -1) {
      const line = desktopInput.slice(0, newline);
      desktopInput = desktopInput.slice(newline + 1);
      try {
        const command = JSON.parse(line);
        if (!validId(command.requestId)) continue;
        if (
          command.type === "list-handoff" ||
          command.type === "open-handoff"
        ) {
          const reply = (data: object) => {
            if (!shuttingDown)
              console.log(
                "SLZ_HANDOFF " +
                  JSON.stringify({ requestId: command.requestId, ...data }),
              );
          };
          void (
            command.type === "list-handoff"
              ? handoff.list()
              : handoff.open(command)
          ).then(reply, () => reply({ unavailable: true }));
          continue;
        }
        if (
          command.type === "restart-session-service" ||
          command.type === "stop-session-service"
        ) {
          if (changingService) {
            console.log(
              "SLZ_SERVICE " +
                JSON.stringify({
                  requestId: command.requestId,
                  error: "A session service operation is already in progress",
                }),
            );
            continue;
          }
          changingService = true;
          serviceGeneration++;
          void (async () => {
            try {
              try {
                await sessionService.stop();
              } catch (error) {
                if (
                  !["ENOENT", "ECONNREFUSED"].includes(
                    (error as NodeJS.ErrnoException).code ?? "",
                  )
                )
                  throw error;
              }
              sessionServiceAvailable = false;
              sessionStatus = undefined;
              if (command.type === "restart-session-service") {
                sessionStatus = await sessionService.connectOrStart();
                sessionServiceAvailable = true;
              }
              console.log(
                "SLZ_SERVICE " +
                  JSON.stringify({ requestId: command.requestId }),
              );
            } catch (error) {
              console.log(
                "SLZ_SERVICE " +
                  JSON.stringify({
                    requestId: command.requestId,
                    error: String(error),
                  }),
              );
            }
            changingService = false;
            publishDesktopStatus();
          })();
          continue;
        }
        if (command.type !== "open-dashboard") continue;
        void dashboardAddress.destination().then((destination) => {
          if (shuttingDown) return;
          console.log(
            "SLZ_DASHBOARD " +
              JSON.stringify({
                requestId: command.requestId,
                url: pairing.dashboardLink(
                  command.reportBug === true
                    ? new URL("/report-bug", destination).href
                    : destination,
                ),
              }),
          );
        });
      } catch {
        // Ignore malformed private commands; never print their contents.
      }
    }
  });
  process.stdin.resume();
  process.stdin.once("end", () => {
    void shutdown("desktop-disconnected");
  });
}

async function shutdown(signal: string, exitCode = 0): Promise<void> {
  if (shuttingDown) return;
  shuttingDown = true;
  logger.info("Shutdown requested", { signal });
  const deadline = setTimeout(() => process.exit(exitCode || 1), 3000);
  deadline.unref();
  clearInterval(heartbeat);
  eventLoop.disable();
  clearInterval(catalogTimer);
  for (const ws of wss.clients) ws.terminate();
  // Stop admission immediately, then wait for owned processes and upgraded sockets.
  const httpClosed = new Promise<void>((resolve) =>
    server.close(() => resolve()),
  );
  coordinator.close();
  windowPreviews.stop();
  codexThreads.stop();
  await Promise.allSettled([
    transport.stop(),
    frontendService.stop(),
    dashboardAddress.stop(),
    bonjourAdvertiser?.stop(),
  ]);
  server.closeAllConnections();
  await httpClosed;
  await diagnostics.store.flush();
  process.exit(exitCode);
}

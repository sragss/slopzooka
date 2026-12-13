import assert from "node:assert/strict";
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { z } from "zod";
import { checkModel, traceTuples } from "./model-check.js";
import { withSessionService } from "./session-replay.js";

export async function replayLaunch(scratch: string, jar: string) {
  const module = fileURLToPath(
    new URL("../../../verification/launch/LaunchRetry.tla", import.meta.url),
  );
  const step = z
    .tuple([
      z.enum(["a", "b"]),
      z.enum(["loseWorkspace", "loseSession", "ok"]),
      z.number(),
      z.number(),
      z.number(),
      z.number(),
    ])
    .transform(([repo, outcome, requests, worktrees, sessions, opened]) => ({
      repo,
      outcome,
      requests,
      worktrees,
      sessions,
      opened,
    }));
  const row = z.tuple([z.literal("LAUNCH_REPLAY"), z.array(step)]);
  const log = checkModel(jar, scratch, module, "LaunchRetry");
  const schedules = traceTuples(log, "LAUNCH_REPLAY").map(
    (value) => row.parse(value)[1],
  );
  const signature = (steps: z.infer<typeof step>[]) =>
    steps.map((s) => s.repo + ":" + s.outcome).join(" ");
  assert.equal(
    new Set(schedules.map(signature)).size,
    362,
    "Unexpected launch coverage",
  );
  // Replay both kinds of loss together against real Git and PTYs as well.
  const live = schedules.find(
    (steps) => signature(steps) === "a:loseSession b:loseWorkspace b:ok a:ok",
  );
  assert.ok(live, "Missing interleaved launch regression");
  const trace = path.join(scratch, "launch.json");
  await fs.writeFile(trace, JSON.stringify({ schedules, live }));

  return async (binary: string) => {
    const home = await fs.mkdtemp(path.join(scratch, "launch-home-"));
    const { WorkspaceService, workspacePaths } = await isolatedWorkspaces(home);
    assert.equal(workspacePaths().slopzookaHome, home);
    const workspaces = new WorkspaceService({
      info() {},
      warn() {},
      error() {},
    });
    await withSessionService(home, async (app, service, replay) => {
      for (const repo of new Set(live.map((step) => step.repo)))
        await workspaces.createLocalRepo(repo, null);
      app.post("/api/workspaces/launch", async (req, res) => {
        const { nameWithOwner, requestId } = z
          .object({
            nameWithOwner: z.string(),
            requestId: z.string().optional(),
          })
          .parse(req.body);
        const repo = (await workspaces.localRepos()).find(
          (r) => r.nameWithOwner === nameWithOwner,
        );
        assert.ok(repo);
        const input = { nameWithOwner, requestId, profile: null };
        res
          .status(201)
          .json(await workspaces.launchWorkspace(input, async () => repo));
      });
      app.post("/api/workspaces/:id/sessions", async (req, res) => {
        const { sessionId } = z
          .object({ sessionId: z.string() })
          .parse(req.body);
        const { worktreePath, workspaceId } = await workspaces.getWorkspace(
          req.params.id,
        );
        const session = await service.create({
          id: sessionId,
          workspaceId,
          cwd: worktreePath,
          profile: null,
          environment: {
            PATH: process.env.PATH ?? "/usr/bin:/bin",
            SHELL: "/bin/sh",
          },
        });
        res.status(201).json({ session });
      });
      app.get("/effects/:repo", async (req, res) => {
        const ids = (await workspaces.listWorkspaces(100))
          .filter(
            (w) =>
              w.repo.name === req.params.repo &&
              w.localCheckoutPath !== w.worktreePath &&
              w.existsOnDisk,
          )
          .map((w) => w.workspaceId);
        const sessions = (await service.info()).sessions
          .filter((s) => ids.includes(s.workspaceId))
          .map((s) => s.id);
        res.json({ worktrees: ids.length, sessions });
      });
      await replay(binary, "--launch-replay", trace);
    });
  };
}

// Workspace storage paths bind at module load. Each binary gets an empty index.
async function isolatedWorkspaces(
  home: string,
): Promise<typeof import("../src/workspace.js")> {
  const previous = process.env.SLOPZOOKA_HOME;
  try {
    process.env.SLOPZOOKA_HOME = home;
    const module = new URL("../src/workspace.ts", import.meta.url);
    module.searchParams.set("replay", path.basename(home));
    return await import(module.href);
  } finally {
    if (previous === undefined) delete process.env.SLOPZOOKA_HOME;
    else process.env.SLOPZOOKA_HOME = previous;
  }
}

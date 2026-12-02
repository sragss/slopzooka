import { execFile, execFileSync } from "node:child_process";
import { once } from "node:events";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";
import express from "express";
import { z } from "zod";
import { checkModel, resolveTlc, traceTuples } from "./model-check.js";
import {
  installWindowLayoutRoutes,
  WindowLayoutStore,
} from "../src/window-layout.js";

import { replayTerminal } from "./terminal-command-replay.js";

const spec = fileURLToPath(
  new URL("../../../verification/window-layout/", import.meta.url),
);
const traceRow = z.tuple([
  z.literal("LAYOUT_REPLAY"),
  z.string(),
  z.number().int().nonnegative(),
  z.string(),
  z.number().int().nonnegative(),
  z.array(z.string()),
  z.enum(["none", "open", "close"]),
  z.array(z.string()),
  z.enum(["idle", "request", "reply"]),
  z.number().int().nonnegative(),
  z.array(z.string()),
  z.number().int().nonnegative(),
]);

function traces(log: string) {
  const plans = new Map<string, object[]>();
  for (const tuple of traceTuples(log, "LAYOUT_REPLAY")) {
    const [
      ,
      name,
      step,
      event,
      revision,
      windows,
      pending,
      effective,
      phase,
      requestRevision,
      requestWindows,
      status,
    ] = traceRow.parse(tuple);
    const steps = plans.get(name) ?? [];
    if (step !== steps.length)
      throw new Error(`Out of order trace for ${name}`);
    steps.push({
      step,
      event,
      revision,
      windows,
      pending,
      effective,
      phase,
      requestRevision,
      requestWindows,
      status,
    });
    plans.set(name, steps);
  }
  if (!plans.size) throw new Error("TLC emitted no replay traces");
  return [...plans].map(([name, steps]) => ({ name, steps }));
}

async function replayLayout(binary: string, scratch: string, jar: string) {
  const module = path.join(spec, "LayoutSync.tla");
  checkModel(jar, scratch, module, "LayoutSync");
  const replay = path.join(scratch, "trace.json");
  await fs.writeFile(
    replay,
    JSON.stringify(traces(checkModel(jar, scratch, module, "LayoutReplay"))),
  );
  const app = express();
  app.use(express.json());
  installWindowLayoutRoutes(app, new WindowLayoutStore(scratch));
  const server = app.listen(0, "127.0.0.1");
  try {
    await once(server, "listening");
    const address = server.address();
    if (!address || typeof address === "string")
      throw new Error("Expected a loopback port");
    const result = await promisify(execFile)(
      binary,
      ["--window-layout-replay", replay, `http://127.0.0.1:${address.port}`],
      { timeout: 15_000 },
    );
    process.stdout.write(result.stdout);
  } catch (error) {
    if (error && typeof error === "object" && "stderr" in error)
      console.error(error.stderr);
    throw error;
  } finally {
    server.closeAllConnections();
    await new Promise<void>((resolve) => server.close(() => resolve()));
  }
}

async function replayRoute(binary: string, scratch: string, jar: string) {
  const module = path.resolve(spec, "../window-route/WindowRoute.tla");
  checkModel(jar, scratch, module, "WindowRoute");
  const row = z.tuple([
    z.literal("ROUTE_REPLAY"),
    z.number(),
    z.string(),
    z.number(),
    z.number(),
    z.string(),
  ]);
  const steps = traceTuples(
    checkModel(jar, scratch, module, "RouteReplay"),
    "ROUTE_REPLAY",
  ).map((value, index) => {
    const [, step, event, route, document, result] = row.parse(value);
    if (step !== index) throw new Error("Out of order window route trace");
    return { step, event, route, document, result };
  });
  const replay = path.join(scratch, "routes.json");
  await fs.writeFile(replay, JSON.stringify(steps));
  const output = execFileSync(binary, ["--window-route-replay", replay], {
    encoding: "utf8",
    timeout: 15_000,
  });
  process.stdout.write(output);
}

const binary = process.argv[2];
if (!binary)
  throw new Error("Expected the compiled WindowGatewayChecks binary");
const scratch = await fs.mkdtemp(path.join(os.tmpdir(), "slz-window-model-"));
try {
  const start = performance.now();
  const jar = await resolveTlc(scratch);
  const only = process.argv[3];
  if (!only || only === "--layout-only")
    await replayLayout(binary, scratch, jar);
  if (!only || only === "--route-only") await replayRoute(binary, scratch, jar);
  if (!only || only === "--terminal-only")
    await replayTerminal(binary, scratch, jar);
  console.log(
    `Model checks and replays took ${((performance.now() - start) / 1000).toFixed(2)}s`,
  );
} finally {
  await fs.rm(scratch, { recursive: true, force: true });
}

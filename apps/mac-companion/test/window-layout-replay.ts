import assert from "node:assert/strict";
import { execFile } from "node:child_process";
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

import { replayLaunch } from "./launch-replay.js";
import { replayTerminal } from "./terminal-command-replay.js";

const spec = fileURLToPath(
  new URL("../../../verification/window-layout/", import.meta.url),
);
const eventRow = z.tuple([z.string(), z.string()]);
const intent = z.enum(["none", "open", "close"]);
const observationRow = z.tuple([
  z.number().int().nonnegative(),
  z.array(z.string()),
  z.tuple([intent, intent]),
  z.array(z.string()),
  z.enum(["idle", "request", "reply"]),
  z.number().int().nonnegative(),
  z.array(z.string()),
  z.number().int().nonnegative(),
]);
const traceRow = z.tuple([
  z.literal("LAYOUT_REPLAY"),
  z.string(),
  z.number().int().nonnegative(),
  eventRow,
  observationRow,
]);
type Event = z.infer<typeof eventRow>;
type Observation = z.infer<typeof observationRow>;
type Edge = { event: Event; to: string; observed: Observation };

function replayStep(
  step: number,
  [event, window]: Event,
  observed: Observation,
) {
  const [
    revision,
    windows,
    pending,
    effective,
    phase,
    requestRevision,
    requestWindows,
    status,
  ] = observed;
  return {
    step,
    event,
    window,
    revision,
    windows,
    pending,
    effective,
    phase,
    requestRevision,
    requestWindows,
    status,
  };
}

function traces(log: string) {
  const plans = new Map<string, ReturnType<typeof replayStep>[]>();
  for (const tuple of traceTuples(log, "LAYOUT_REPLAY")) {
    const [, name, step, event, observed] = traceRow.parse(tuple);
    const steps = plans.get(name) ?? [];
    if (step !== steps.length)
      throw new Error(`Out of order trace for ${name}`);
    steps.push(replayStep(step, event, observed));
    plans.set(name, steps);
  }
  return [...plans].map(([name, steps]) => ({ name, steps }));
}

function eventLabel([event, window]: Event) {
  return window ? `${event}(${window})` : event;
}

function generatedTraces(log: string, wide: boolean) {
  const [[, root, initial]] = z
    .tuple([z.tuple([z.literal("LAYOUT_ROOT"), z.string(), observationRow])])
    .parse(traceTuples(log, "LAYOUT_ROOT"));
  const edgeRow = z.tuple([
    z.literal("LAYOUT_EDGE"),
    z.string(),
    z.string(),
    eventRow,
    observationRow,
  ]);
  const graph = new Map<string, Map<string, Edge>>();
  for (const row of traceTuples(log, "LAYOUT_EDGE")) {
    const [, from, to, event, observed] = edgeRow.parse(row);
    const outgoing = graph.get(from) ?? new Map<string, Edge>();
    outgoing.set(JSON.stringify([eventLabel(event), to]), {
      event,
      to,
      observed,
    });
    graph.set(from, outgoing);
  }
  const sorted = new Map(
    [...graph].map(([from, outgoing]) => [
      from,
      [...outgoing]
        .sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
        .map(([, edge]) => edge),
    ]),
  );

  const depth = wide ? 8 : 6;
  const budget = wide ? 192 : 24;
  const witnesses = new Map<string, { edges: Edge[]; coverage: string[] }>();
  const edges: Edge[] = [];
  const visited = new Set([root]);
  let complete = 0;

  function explore(
    from: string,
    before: Observation,
    coverage: string[],
    remoteOpens: string[],
  ) {
    if (edges.length === depth) return;
    for (const edge of sorted.get(from) ?? []) {
      if (visited.has(edge.to)) continue;
      const [action, window] = edge.event;
      const event = eventLabel(edge.event);
      const previous = edges.at(-1);
      const order =
        action === "remoteOpen" ? [...remoteOpens, window] : remoteOpens;
      const features = [...coverage, event];
      if (previous) features.push(`${eventLabel(previous.event)} → ${event}`);
      if (action === "commit") {
        const outcome =
          edge.observed[7] === 409
            ? "conflict"
            : before[0] === edge.observed[0]
              ? "no-op"
              : "write";
        features.push(
          `commit:${outcome}`,
          `commit:${outcome} after remote opens ${order.join(",")}`,
        );
      }

      edges.push(edge);
      visited.add(edge.to);
      // Every selected trace releases its request and reply gates before the next trace.
      if (edge.observed[4] === "idle") {
        complete++;
        const distinct = [...new Set(features)].sort();
        const key = distinct.join("|");
        const prior = witnesses.get(key);
        if (!prior || edges.length < prior.edges.length)
          witnesses.set(key, { edges: [...edges], coverage: distinct });
      }
      explore(edge.to, edge.observed, features, order);
      visited.delete(edge.to);
      edges.pop();
    }
  }
  explore(root, initial, [], []);

  const candidates = [...witnesses.values()].sort(
    (a, b) => a.edges.length - b.edges.length,
  );
  const covered = new Set<string>();
  const plans = [];
  const features = new Set(candidates.flatMap(({ coverage }) => coverage));
  while (plans.length < budget && candidates.length) {
    let best = candidates.length - 1;
    let score = 0;
    for (const [index, candidate] of candidates.entries()) {
      if (covered.size === features.size) break;
      const gain = candidate.coverage.reduce(
        (total, feature) =>
          total +
          (covered.has(feature) ? 0 : feature.startsWith("commit:") ? 5 : 1),
        0,
      );
      if (gain > score) {
        score = gain;
        best = index;
      }
    }
    if (!score && !wide) break;
    const [candidate] = candidates.splice(best, 1);
    assert.ok(candidate, "Missing selected layout trace");
    for (const feature of candidate.coverage) covered.add(feature);
    plans.push({
      name: `generated ${candidate.edges.map(({ event }) => eventLabel(event)).join(" → ")}`,
      steps: [
        replayStep(0, ["init", ""], initial),
        ...candidate.edges.map(({ event, observed }, index) =>
          replayStep(index + 1, event, observed),
        ),
      ],
    });
  }
  if (!plans.length)
    throw new Error("TLC graph produced no complete replay schedules");
  console.log(
    `TLC graph: ${complete} completed paths through depth ${depth}; replaying ${plans.length} (${covered.size}/${features.size} coverage features)`,
  );
  return plans;
}

async function replayLayout(scratch: string, jar: string) {
  const module = path.join(spec, "LayoutSync.tla");
  const graph = checkModel(
    jar,
    scratch,
    module,
    "LayoutSync",
    16 * 1024 * 1024,
  );
  const plans = [
    ...traces(checkModel(jar, scratch, module, "LayoutReplay")),
    ...generatedTraces(graph, process.env.SLOPZOOKA_LAYOUT_EXPLORE === "wide"),
  ];
  return async (binary: string) => {
    // Use a fresh store for each batch to respect the Mac's client partition limit.
    for (let i = 0; i < plans.length; i += 48) {
      const batch = await fs.mkdtemp(path.join(scratch, "layout-"));
      const replay = path.join(batch, "trace.json");
      await fs.writeFile(replay, JSON.stringify(plans.slice(i, i + 48)));
      await replayLayoutBatch(binary, batch, replay);
    }
  };
}

async function replayLayoutBatch(
  binary: string,
  scratch: string,
  replay: string,
) {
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
    if (error && typeof error === "object" && "stderr" in error && error.stderr)
      throw new Error(String(error.stderr).trim());
    throw error;
  } finally {
    server.closeAllConnections();
    await new Promise<void>((resolve) => server.close(() => resolve()));
  }
}

async function replayRoute(scratch: string, jar: string) {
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
  return async (binary: string) => {
    const output = await promisify(execFile)(
      binary,
      ["--window-route-replay", replay],
      { timeout: 15_000 },
    );
    process.stdout.write(output.stdout);
  };
}

const binary = process.argv[2];
if (!binary)
  throw new Error("Expected the compiled WindowGatewayChecks binary");
const scratch = await fs.mkdtemp(path.join(os.tmpdir(), "slz-window-model-"));
try {
  const start = performance.now();
  const jar = await resolveTlc(scratch);
  const [only, faulty] = process.argv.slice(3);
  const checks = [
    [
      "layout",
      replayLayout,
      /newer_close step 5 .*effective headset windows expected/,
    ],
    ["route", replayRoute, /reply expected cancelled, got accepted/],
    ["terminal", replayTerminal, /retry changed command identity/],
    [
      "launch",
      replayLaunch,
      /loseWorkspace .*ok .*\[requests, worktrees, sessions, opens\] \[2, 2,/,
    ],
  ] as const;
  for (const [name, prepare, failure] of checks) {
    if (only && only !== "--all" && only !== "--" + name + "-only") continue;
    const run = await prepare(scratch, jar);
    await run(binary);
    if (faulty) {
      await assert.rejects(run(faulty), failure);
      console.log("PASS: " + name + " replay rejected its injected regression");
    }
  }
  console.log(
    `Model checks and replays took ${((performance.now() - start) / 1000).toFixed(2)}s`,
  );
} finally {
  await fs.rm(scratch, { recursive: true, force: true });
}

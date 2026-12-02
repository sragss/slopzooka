import { createHash } from "node:crypto";
import { execFile, execFileSync } from "node:child_process";
import { once } from "node:events";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";
import express from "express";
import { z } from "zod";
import {
  installWindowLayoutRoutes,
  WindowLayoutStore,
} from "../src/window-layout.js";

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

async function resolveTlc(folder: string) {
  if (process.env.TLA2TOOLS_JAR) return path.resolve(process.env.TLA2TOOLS_JAR);
  const release =
    "https://github.com/tlaplus/tlaplus/releases/download/v1.7.4/tla2tools.jar";
  const response = await fetch(release, {
    signal: AbortSignal.timeout(30_000),
  });
  if (!response.ok) throw new Error(`TLC download failed (${response.status})`);
  const bytes = Buffer.from(await response.arrayBuffer());
  const checksum = createHash("sha256").update(bytes).digest("hex");
  if (
    checksum !==
    "936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88"
  )
    throw new Error("TLC jar failed SHA-256 verification");
  const jar = path.join(folder, "tla2tools.jar");
  await fs.writeFile(jar, bytes);
  return jar;
}

function check(jar: string, scratch: string, config: string) {
  try {
    const log = execFileSync(
      "java",
      [
        "-Xmx256m",
        "-cp",
        jar,
        "tlc2.TLC",
        "-workers",
        "1",
        "-metadir",
        path.join(scratch, config),
        "-config",
        path.join(spec, config + ".cfg"),
        path.join(spec, "LayoutSync.tla"),
      ],
      { encoding: "utf8", timeout: 30_000 },
    );
    console.log(
      log.split("\n").find((line) => line.includes("distinct states found")),
    );
    return log;
  } catch (error) {
    if (error && typeof error === "object" && "stdout" in error)
      console.error(error.stdout);
    throw error;
  }
}

function traces(log: string) {
  const plans = new Map<string, object[]>();
  for (const line of log.split("\n")) {
    if (!line.startsWith('"<<\\"LAYOUT_REPLAY\\"')) continue;
    // TLC emits a quoted sequence of names, integers, and nested sequences.
    const tuple = z.string().parse(JSON.parse(line));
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
    ] = traceRow.parse(
      JSON.parse(tuple.replaceAll("<<", "[").replaceAll(">>", "]")),
    );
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

async function main(binary: string, scratch: string) {
  const jar = await resolveTlc(scratch);
  check(jar, scratch, "LayoutSync");
  const replay = path.join(scratch, "trace.json");
  await fs.writeFile(
    replay,
    JSON.stringify(traces(check(jar, scratch, "LayoutReplay"))),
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

const binary = process.argv[2];
if (!binary)
  throw new Error("Expected the compiled WindowGatewayChecks binary");
const scratch = await fs.mkdtemp(path.join(os.tmpdir(), "slz-window-model-"));
try {
  const start = performance.now();
  await main(binary, scratch);
  console.log(
    `Window layout model and replay took ${((performance.now() - start) / 1000).toFixed(2)}s`,
  );
} finally {
  await fs.rm(scratch, { recursive: true, force: true });
}

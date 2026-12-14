import { execFile } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import fs from "node:fs/promises";
import path from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { promisify } from "node:util";
import { nativeBuild, reloadPlan } from "./lab-reload.mjs";
import { terminalLayout } from "./lab-native-layout.mjs";
import { assertNoDelivery, assessTap, driveSpatialInput, probePoint, probePoints } from "./lab-probe.mjs";
import { launcherLayout, launcherScenarios } from "./lab-launcher.mjs";

export const nativeScenarios = [
  "terminal.voice-long",
  "terminal.voice-medium",
  "terminal.voice-countdown",
  "terminal.voice-submit",
  "codex.voice-submit",
  "terminal.voice-partial",
  "terminal.voice-listening",
  "terminal.voice-preparing",
  "terminal.voice-denied",
  "terminal.voice-idle",
  "terminal.connecting",
  "terminal.disconnected",
  "terminal.recovery",
  "terminal.pairing",
  ...launcherScenarios,
];
const reloadWait = { "terminal.voice-long": 100, "launcher.repos": 0 };
export const benchScenarios = Object.keys(reloadWait);
export const nativeSizes = ["compact", "production", "expanded"];

const bundle = "com.samragsdale.SlopZooka.TerminalLab";
const uuid = /^[a-f\d]{8}-(?:[a-f\d]{4}-){3}[a-f\d]{12}$/i;
const exec = promisify(execFile);
const elapsed = (start) => Math.round(performance.now() - start);
async function command(tool, args, timeout = 30_000) {
  try {
    const result = await exec(tool, args, {
      timeout,
      maxBuffer: 8 * 1024 * 1024,
    });
    return result.stdout.trim();
  } catch (error) {
    // xcodebuild sends some compiler diagnostics to stdout.
    if (error.stdout) error.message += "\n" + error.stdout.slice(-4000);
    throw error;
  }
}
const sim = (...args) => command("xcrun", ["simctl", ...args], args[0] === "bootstatus" ? 120_000 : 30_000);

async function read(file) {
  try {
    return JSON.parse(await fs.readFile(file, "utf8"));
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
  }
}

async function write(file, data) {
  const tmp = file + "." + randomUUID();
  await fs.writeFile(tmp, JSON.stringify(data), { mode: 0o600 });
  await fs.rename(tmp, file);
}

// The cache belongs to a single worktree. Even when comparing two source
// roots, use the same room and camera. Never select a device by name alone.
async function device(cache, create) {
  const file = path.join(cache, "native-device.json");
  let lease = await read(file);
  if (!lease && !create) return;
  const owner = createHash("sha256")
    .update(await fs.realpath(cache))
    .digest("hex")
    .slice(0, 12);
  const name = (key) => `SlopZooka Lab ${owner} ${key}`;
  async function find() {
    if (!uuid.test(lease.udid) || !uuid.test(lease.key) || lease.name !== name(lease.key))
      throw new Error("Invalid or foreign Terminal Lab simulator lease");
    const { devices } = JSON.parse(await sim("list", "devices", "--json"));
    const found = Object.values(devices)
      .flat()
      .find((d) => d.udid === lease.udid);
    if (found && (found.name !== lease.name || !devices[lease.runtime]?.includes(found)))
      throw new Error(`Refusing to manage simulator ${lease.udid} because its name or runtime changed`);
    return found;
  }
  let current = lease && (await find());
  if (lease && !current) {
    // The device was removed outside the lab, for instance by Xcode.
    await fs.unlink(file);
    if (!create) return;
  }
  if (!current) {
    const { runtimes } = JSON.parse(await sim("list", "runtimes", "--json"));
    const runtime = runtimes
      .filter(
        (r) =>
          r.isAvailable &&
          r.platform === "xrOS" &&
          r.version.localeCompare("26.2", "en", { numeric: true }) >= 0,
      )
      .sort((a, b) => b.version.localeCompare(a.version, "en", { numeric: true }))[0];
    const type = runtime?.supportedDeviceTypes?.find((t) => t.productFamily === "Apple Vision");
    if (!type) throw new Error("Install a visionOS 26.2 or newer Simulator runtime in Xcode");
    const key = randomUUID();
    const udid = await sim("create", name(key), type.identifier, runtime.identifier);
    if (!uuid.test(udid)) throw new Error("Simulator creation returned an invalid device ID");
    lease = { name: name(key), key, udid, runtime: runtime.identifier };
    // Record ownership before boot or build. A failed run can be resumed or stopped.
    await write(file, lease);
    current = await find();
    if (!current) throw new Error(`Simulator ${udid} disappeared after creation`);
  }
  return { lease, file, current };
}

export async function stopNative({ cache }) {
  const owned = await device(cache, false);
  if (!owned) return { stopped: false };
  const {
    lease: { udid },
    current,
    file,
  } = owned;
  if (current.state !== "Shutdown") await sim("shutdown", udid);
  await sim("delete", udid);
  await fs.unlink(file);
  return { stopped: true, udid };
}

class MissingReply extends Error {}

async function request(dir, nonce, payload, timeout = 6500) {
  const id = randomUUID();
  await write(path.join(dir, "lab-request.json"), { nonce, id, ...payload });
  const start = performance.now();
  while (elapsed(start) < timeout) {
    const reply = await read(path.join(dir, "lab-response.json"));
    if (reply?.nonce === nonce && reply.id === id) {
      if (!reply.ok && payload.action === "cancel" && reply.error?.startsWith("Timed out")) {
        const cause =
          reply.state?.activatedCancel === id
            ? "Cancel fired but the draft did not settle in the idle state"
            : "The mounted Cancel button did not fire. Check visibility, enabled state and action wiring";
        throw new Error(`Terminal Lab: ${cause}.`);
      }
      if (!reply.ok) throw new Error(`Terminal Lab: ${reply.error} ${JSON.stringify(reply.state ?? {})}`);
      return reply;
    }
    await sleep(25);
  }
  throw new MissingReply(
    `Terminal Lab did not acknowledge ${payload.scenario ?? payload.action} in ${timeout} ms`,
  );
}

async function measure(timings, key, task) {
  const start = performance.now();
  const result = await task();
  timings[key] = elapsed(start);
  return result;
}

// The last successful capture alone is insufficient. A failed or interrupted
// request may have changed the scene since then.
async function sameFixture(dir, lease, { action, scenario, sizes, fixtureHash }) {
  if (action || lease.last?.scenario !== scenario || lease.last.size !== sizes[0]) return false;
  if (lease.last.fixtureHash !== fixtureHash) return false;
  const prior = await read(path.join(dir, "lab-response.json"));
  return prior?.ok === true && prior.nonce === lease.nonce && prior.id === lease.last.id;
}

async function replay({ lease, documents, seed, setup }, options) {
  const attempt = performance.now();
  try {
    const dir = await documents();
    const repeat = await sameFixture(dir, lease, options);
    return { dir, repeat, first: await seed(dir, lease.nonce) };
  } catch (error) {
    // Recover a closed or uninstalled app once. Never replay a user action.
    if (!(error instanceof MissingReply) && error.code !== "ENOENT" && typeof error.code !== "number")
      throw error;
    setup.recoveryMs = elapsed(attempt);
  }
}

async function reload(
  { lease, file, documents, build, seed, setup },
  { reuse, eraseTypes, factoryKey },
  options,
) {
  const nonce = randomUUID();
  let dir, staged;
  try {
    if (reuse) {
      dir = await documents();
      setup.moduleCacheHit = true;
      setup.moduleBuildMs = 0;
    } else {
      ({ dir, staged } = await build.stage(nonce, eraseTypes, documents));
    }
  } catch {
    // Xcode handles missing intermediates, unsupported flags and timeouts.
    setup.reloadFallback = "build unavailable";
    return;
  }
  try {
    await build.verify();
    const repeat = await sameFixture(dir, lease, options);
    // The handoff can outlive a cancelled runner. Trust neither revision
    // until the new one acknowledges the request with settled geometry.
    await write(file, { ...lease, nonce: undefined });
    const first = await seed(dir, nonce, { reloadFrom: lease.nonce, reuse });
    if (!reuse) {
      lease.factories[factoryKey] = nonce;
      lease.reloads++;
    }
    lease.revision++;
    lease.factoryKey = factoryKey;
    return { dir, first, repeat };
  } catch (error) {
    if (!(error instanceof MissingReply)) throw error;
    setup.reloadFallback = "no reply";
  } finally {
    if (staged) await fs.rm(staged, { force: true });
  }
}

async function launch({ lease, documents, build, seed, timed, setup }, { launcher, codex, baseline, sizes }) {
  const { udid } = lease;
  const app = await build.app(udid);
  await timed("installMs", () => sim("install", udid, app));
  const nonce = randomUUID();
  const size = sizes[0];
  const launched = performance.now();
  const args = ["--lab-control", nonce, "--size", size[0].toUpperCase() + size.slice(1)];
  if (launcher) args.push("--launcher");
  if (codex) args.push("--codex-window");
  await timed("launchMs", () => sim("launch", "--terminate-running-process", udid, bundle, ...args));
  const dir = await documents();
  const first = await seed(dir, nonce, {}, 30_000);
  if (first.startup) {
    // Subtract Swift durations rather than comparing wall clocks.
    const { initToServeMs, serveToRequestMs, applyMs, layoutMs } = first.startup;
    const appMs = initToServeMs + serveToRequestMs + applyMs + layoutMs;
    setup.startup = { ...first.startup, estimatedLaunchToInitMs: Math.max(0, elapsed(launched) - appMs) };
  }
  Object.assign(lease, {
    factoryKey: build.sourceHash,
    codex,
    hostHash: baseline ? undefined : build.hostHash,
    factories: build.builtins,
    reloads: 0,
    revision: 0,
  });
  return { dir, first };
}

async function openSurface(options, setup) {
  const { cache, output, scenario, sizes, target } = options;
  const timed = (key, task) => measure(setup, key, task);
  await Promise.all([fs.mkdir(cache, { recursive: true }), fs.mkdir(output, { recursive: true })]);
  const [{ lease, current, file }, build] = await Promise.all([
    timed("deviceMs", () => device(cache, true)),
    nativeBuild(options, command, timed),
  ]);
  const { udid } = lease;
  if (!current.isAvailable)
    throw new Error(`Simulator ${udid} is unavailable. Run pnpm lab stop to remove it.`);
  const running = !options.benchmark?.reset && current.state === "Booted" && uuid.test(lease.nonce);
  if (current.state !== "Booted") await timed("bootMs", () => sim("bootstatus", udid, "-b"));

  const documents = () =>
    timed("containerMs", async () => {
      const container = await sim("get_app_container", udid, bundle, "data");
      if (!path.isAbsolute(container)) throw new Error("Missing Terminal Lab data container");
      return path.join(container, "Documents");
    });
  const seed = (dir, nonce, handoff, timeout) =>
    timed("seedMs", () =>
      request(
        dir,
        nonce,
        { ...options.fixture, scenario, size: sizes[0], probe: target, ...handoff },
        timeout,
      ),
    );
  const host = { lease, file, build, setup, timed, documents, seed };
  const enabled = process.arch === "arm64" && process.env.SLZ_LAB_RELOAD !== "0";
  const plan = reloadPlan(running ? lease : undefined, build, options, enabled);
  let surface;
  if (plan.kind === "replay") surface = await replay(host, options);
  if (plan.kind === "reload") surface = await reload(host, plan, options);
  if (!surface) surface = await launch(host, options);
  const { first } = surface;
  if (first.nonce !== lease.nonce) {
    lease.nonce = first.nonce;
    delete lease.last;
    await write(file, lease);
  }
  if (first.startup && !setup.startup) setup.startup = first.startup;
  return { ...surface, lease, file, version: build.version, sourceHash: build.sourceHash };
}

function batchOptions(options) {
  const { scenario, sizes, action, point, baseline } = options;
  const launcher = launcherScenarios.includes(scenario);
  const target = action === "tap-cancel" ? "cancel" : action === "tap-actions" ? "actions" : undefined;
  if (
    !nativeScenarios.includes(scenario) ||
    !Array.isArray(sizes) ||
    !sizes.length ||
    new Set(sizes).size !== sizes.length ||
    !sizes.every((size) => nativeSizes.includes(size)) ||
    (action !== undefined &&
      (launcher || scenario.endsWith(".voice-submit") || (!target && action !== "cancel"))) ||
    (target ? !probePoints.includes(point) || baseline : point !== undefined)
  )
    throw new Error("Choose a Terminal Lab scenario, distinct sizes and a valid action");
  // Replay only data fields from a saved preset. Keep commands and request
  // IDs out of the overrides and synthetic text out of the simulator lease.
  const { text, progress, repos, width } = options.fixture ?? {};
  const fixture = { text, progress, repos, width };
  const fixtureHash = options.fixture && createHash("sha256").update(JSON.stringify(fixture)).digest("hex");
  return { ...options, fixture, fixtureHash, launcher, target, codex: scenario === "codex.voice-submit" };
}

async function performAction(surface, options, reply, observations, name, timings) {
  const { cache, scenario, target, point, output, action } = options;
  const { dir, lease, version } = surface;
  const before = reply.state;
  let probe, state;
  if (target) {
    if (before.probeID !== reply.id || before.aim || before.tap || before.menuVisible !== false)
      throw new Error("Expected a fresh, untouched simulator probe");
    probe = await measure(timings, "spatialMs", () =>
      driveSpatialInput({
        cache,
        command,
        lease,
        version,
        state: before,
        probe: probePoint(before, target, point),
        hoverImage: path.join(output, name + "-hover.png"),
      }),
    );
    const result = await measure(timings, "observeMs", () =>
      request(dir, lease.nonce, { action: "observe-tap" }),
    );
    state = result.state;
    const { activated, findings } = assessTap(probe, before, state);
    probe.activated = activated;
    observations.findings.push(...findings);
  } else {
    if (!before.canCancel) throw new Error(`Cancel is unavailable in ${scenario}`);
    const result = await measure(timings, "actionMs", () => request(dir, lease.nonce, { action }));
    state = result.state;
    if (state.activatedCancel !== result.id)
      throw new Error("Cancel returned without activating the requested SwiftUI button");
    assertNoDelivery(before, state);
    if (state.capture !== "idle" || state.voiceActive || state.canCancel || state.hasText)
      throw new Error(`Cancel left dictation active: ${JSON.stringify(state)}`);
  }
  // Dismissal must not hide geometry failures from the original draft.
  const after = terminalLayout(state, scenario);
  observations.findings.push(
    ...after.findings.map((issue) => (target ? "After tap: " : "After Cancel: ") + issue),
  );
  observations.maxViolationPt = Math.max(observations.maxViolationPt, after.maxViolationPt);
  return { before, state, ...(probe ? { probe } : {}) };
}

// Swift has already verified 240 ms of stable geometry. Only shorten a
// reload for a measured case in the same window, after a matching reply.
export function captureDelay({ scenario, sizes, benchmark }, repeat, reloaded) {
  if (!repeat) return 400;
  if (!reloaded) return 100;
  if (sizes.length !== 1 || sizes[0] !== "compact" || !benchScenarios.includes(scenario)) return 400;
  return benchmark?.settle ?? reloadWait[scenario];
}

export function runNative({ size, ...options }) {
  return runNativeBatch({ ...options, sizes: [size] });
}

// Only the first size pays for setup. Finish each capture before asking
// SwiftUI to resize the window for the next one.
export async function runNativeBatch(input) {
  const options = batchOptions(input);
  const { scenario, sizes, target, point, action, output, launcher } = options;
  const start = performance.now();
  const setup = {};
  const surface = await openSurface(options, setup);
  const { lease, file, dir, sourceHash, first, repeat } = surface;
  const { udid, name: deviceName, runtime } = lease;
  setup.setupMs = elapsed(start) - setup.seedMs;

  const records = [];
  for (const [index, size] of sizes.entries()) {
    const started = index === 0 ? start : performance.now();
    const timings = index === 0 ? setup : {};
    const reply =
      index === 0
        ? first
        : await measure(timings, "seedMs", () =>
            request(dir, lease.nonce, { ...options.fixture, scenario, size, probe: target }),
          );
    const { state } = reply;
    const name = [scenario, size, action, point].filter(Boolean).join("-");
    const observations = launcher
      ? launcherLayout(state, scenario, size, options.fixture)
      : terminalLayout(state, scenario);
    const result = action
      ? await performAction(surface, options, reply, observations, name, timings)
      : { state };
    timings.readyMs = elapsed(started);
    const delay = captureDelay(options, index === 0 && repeat, timings.moduleBuildMs !== undefined);
    timings.requestedSettleMs = delay;
    if (delay) await measure(timings, "settleMs", () => sleep(delay));
    else timings.settleMs = 0;
    const image = path.join(output, name + ".png");
    const temporary = path.join(output, randomUUID() + ".png");
    await measure(timings, "screenshotMs", () => sim("io", udid, "screenshot", temporary));
    await fs.rename(temporary, image);
    timings.totalMs = elapsed(started);
    timings.captureMs = timings.totalMs - timings.readyMs;
    records.push({
      name,
      image,
      scenario,
      size,
      action,
      sourceHash,
      ...result,
      ...observations,
      ...(lease.revision ? { revision: lease.revision } : {}),
      timings,
      simulator: { name: deviceName, udid, runtime },
    });
    lease.last = action ? undefined : { scenario, size, id: reply.id, fixtureHash: options.fixtureHash };
  }
  await write(file, lease);
  return records;
}

// pnpm dev:roll holds a per-user lockf lock. Pending installs always win
// over a new checkout. No install step sends input or stops the service.
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import { json } from "node:stream/consumers";
import os from "node:os";
import path from "node:path";
import { setTimeout as sleep } from "node:timers/promises";

const home = path.join(os.homedir(), ".slopzooka-dev");
const slot = path.join(os.homedir(), "Applications/SlopZooka Dev.app");
const root = home + "/deployment",
  journal = root + "/install.json";
const next = root + "/next/SlopZooka.app",
  backup = root + "/previous",
  vision = root + "/client.app";
const macID = "com.slopzooka.companion.dev",
  clientID = "com.samragsdale.SlopZooka.dev";
const endpoint = "http://127.0.0.1:7780";
const run = (tool, ...args) =>
  execFileSync(tool, args, { encoding: "utf8", timeout: 120000 }).trim();
const sim = (...args) => run("xcrun", "simctl", ...args);
const read = (file) => JSON.parse(fs.readFileSync(file, "utf8"));
function plist(app) {
  const dir = fs.existsSync(app + "/Contents") ? app + "/Contents" : app;
  return JSON.parse(
    run("plutil", "-convert", "json", "-o", "-", dir + "/Info.plist"),
  );
}

function verify(app, id, build) {
  assert(
    !fs.lstatSync(app).isSymbolicLink(),
    "Refusing to replace a linked app",
  );
  const info = plist(app);
  assert.equal(info.CFBundleIdentifier, id);
  assert.equal(info.SlopZookaDevBuild, build);
  run("codesign", "--verify", "--deep", "--strict", app);
}
async function health() {
  try {
    const res = await fetch(endpoint + "/health", {
      headers: { Connection: "close" },
      signal: AbortSignal.timeout(2500),
    });
    if (res.status === 503) return { starting: true };
    const h = await res.json();
    assert(
      h.devBuild &&
        h.workspacePaths?.slopzookaHome === home &&
        h.cwd === slot + "/Contents",
      "Port 7780 belongs to another app. Leaving it alone.",
    );
    return h;
  } catch (e) {
    if (e.cause?.code === "ECONNREFUSED") return null;
    throw e;
  }
}
const key = createHash("sha256").update(home).digest("hex").slice(0, 24);
const socketDir = "/tmp/slz-sessions-" + process.getuid() + "-" + key;
async function owner() {
  const dir = fs.lstatSync(socketDir, { throwIfNoEntry: false });
  if (!dir) return null;
  assert(
    dir.isDirectory() && dir.uid === process.getuid() && !(dir.mode & 0o077),
  );
  const info = await new Promise((resolve, reject) => {
    http
      .get(
        {
          socketPath: path.join(socketDir, "service.sock"),
          path: "/info",
          agent: false,
          signal: AbortSignal.timeout(3000),
        },
        (res) => {
          if (res.statusCode === 200) resolve(json(res));
          else {
            res.resume();
            reject(Error("Dev service returned HTTP " + res.statusCode));
          }
        },
      )
      .on("error", (err) => {
        if (["ECONNREFUSED", "ENOENT"].includes(err.code)) resolve(undefined);
        else reject(err);
      });
  });
  if (info === undefined) return null;
  assert(
    info?.version === 1 &&
      Number.isSafeInteger(info.pid) &&
      info.pid > 1 &&
      info.instanceId &&
      info.runtimeId,
    "Incompatible session service. Finish active work first.",
  );
  return { id: info.instanceId, runtime: info.runtimeId, pid: info.pid };
}
function simulator() {
  const name = "SlopZooka Dev";
  const runtimes = JSON.parse(sim("list", "runtimes", "-j")).runtimes.filter(
    (r) => r.isAvailable && r.identifier.includes(".xrOS-"),
  );
  const devices = JSON.parse(sim("list", "devices", "available", "-j")).devices;
  for (const runtime of runtimes) {
    const existing = devices[runtime.identifier]?.find((d) => d.name === name);
    if (existing) return existing.udid;
  }
  const runtime = runtimes.at(-1);
  assert(runtime, "Install the visionOS simulator runtime in Xcode.");
  return sim(
    "create",
    name,
    runtime.supportedDeviceTypes[0].identifier,
    runtime.identifier,
  );
}
function build(target, release) {
  const id = randomUUID();
  const device = target !== "mac" && target !== "sim";
  const simulatorID = target === "sim" ? simulator() : null;
  if (!fs.existsSync("node_modules/.pnpm"))
    execFileSync("pnpm", ["install", "--frozen-lockfile"], {
      stdio: "inherit",
    });
  execFileSync(process.execPath, ["scripts/build-mac-app.mjs"], {
    stdio: "inherit",
    env: {
      ...process.env,
      SLOPZOOKA_BUILD_ID: id,
      SLOPZOOKA_BUILD_DIR: root + "/next",
    },
  });
  if (target !== "mac") {
    const sdk = device ? "xros" : "xrsimulator";
    const configuration = release ? "Release" : "Debug";
    const args = [
      "-project",
      "apps/vision-client/SlopZooka/SlopZooka.xcodeproj",
      "-scheme",
      "SlopZooka",
      "-configuration",
      configuration,
      "-sdk",
      sdk,
      "-destination",
      "generic/platform=visionOS" + (device ? "" : " Simulator"),
      "-derivedDataPath",
      root + "/DerivedData",
      "SLZ_BUILD=" + id,
      "SLZ_TAG=-dev",
      "SLZ_SUFFIX=.dev",
      "SLZ_ICON=Dev",
      "SLZ_LABEL= Dev",
    ];
    if (device) args.push("DEVELOPMENT_TEAM=" + process.env.DEVELOPMENT_TEAM);
    if (release)
      args.push("SWIFT_OPTIMIZATION_LEVEL=-O", "MTL_COMPILER_FLAGS=-O3");
    console.log("Building SlopZooka Dev", configuration, "for", sdk);
    execFileSync("xcodebuild", [...args, "-quiet", "build"], {
      stdio: "inherit",
    });
    fs.rmSync(vision, { recursive: true, force: true });
    run(
      "cp",
      "-cR",
      `${root}/DerivedData/Build/Products/${configuration}-${sdk}/SlopZooka.app`,
      vision,
    );
  }
  return { id, target, simulatorID };
}
async function waitFor(check, what) {
  for (let i = 0; i < 100; i++) {
    try {
      const result = await check();
      if (result) return result;
    } catch (error) {
      // A companion exiting mid-probe can reset the socket. Require a fresh
      // observation before concluding the port is free or the new app is ready.
      if (
        !["ECONNRESET", "UND_ERR_SOCKET", "EPIPE"].includes(error.cause?.code)
      )
        throw error;
    }
    await sleep(300);
  }
  throw Error("Timeout waiting for " + what);
}
// The menu may already be launching when a killed install resumes.
function menu(action) {
  return run(
    "swift",
    "-e",
    `import AppKit
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: CommandLine.arguments[1])
for app in apps {
    guard app.bundleURL?.path == CommandLine.arguments[2] else { exit(1) }
    if CommandLine.arguments[3] == "stop" && !app.terminate() { exit(1) }
}
print(apps.count)`,
    macID,
    slot,
    action,
  );
}
function savePlan(plan) {
  fs.writeFileSync(journal + ".tmp", JSON.stringify(plan), {
    mode: 0o600,
    flush: true,
  });
  fs.renameSync(journal + ".tmp", journal);
}
// A missing socket alone is not proof of death. Never replace a live owner.
async function ownerExited(expected) {
  const current = await owner();
  if (current) {
    assert.deepEqual(
      current,
      expected,
      "Dev session service changed. Refusing to switch owners.",
    );
    return false;
  }
  try {
    process.kill(expected.pid, 0);
    throw Error("Dev service is still running but unavailable.");
  } catch (error) {
    if (error.code !== "ESRCH") throw error;
  }
  run(
    "/usr/bin/lockf",
    "-k",
    "-t",
    "0",
    path.join(socketDir, "service.lock"),
    "/usr/bin/true",
  );
  return true;
}
async function deploy(plan) {
  const { id, target, simulatorID } = plan;
  const staged = fs.existsSync(next);
  const replacing = staged && fs.existsSync(slot);
  verify(staged ? next : slot, macID, id);
  if (replacing) verify(slot, macID, plan.old);
  if (target !== "mac") verify(vision, clientID, id);
  if (!fs.existsSync(journal)) savePlan(plan);
  if (simulatorID) {
    const d = Object.values(JSON.parse(sim("list", "devices", "-j")).devices)
      .flat()
      .find((d) => d.udid === simulatorID);
    assert(d?.name === "SlopZooka Dev", "Missing Dev simulator");
    if (d.state === "Shutdown") sim("boot", simulatorID);
    sim("bootstatus", simulatorID, "-b");
  }
  let live = await health();
  if (staged && !replacing) assert(!live, "Unexpected live companion");
  if (live && !live.starting)
    assert.equal(live.devBuild, replacing ? plan.old : id);
  const cold = plan.owner && (await ownerExited(plan.owner));
  // A partially launched menu may still be pinned to the dead service.
  if (replacing || cold) {
    menu("stop");
    await waitFor(
      async () => !(await health()) && menu("count") === "0",
      "Dev shutdown",
    );
    live = null;
    if (cold) {
      assert.equal(await owner(), null);
      plan.owner = null;
      savePlan(plan);
      console.warn(
        "Dev service exited. Checking surviving workers. Review interrupted turns in Threads. No input replayed.",
      );
    } else if (plan.owner) assert.deepEqual(await owner(), plan.owner);
  }
  if (replacing) {
    fs.rmSync(backup, { recursive: true, force: true });
    fs.renameSync(slot, backup);
  }
  if (staged) fs.renameSync(next, slot);
  if (!live && (staged || menu("count") === "0")) {
    const env = { ...process.env };
    delete env.SLOPZOOKA_EXPECT_SERVICE;
    if (plan.owner) env.SLOPZOOKA_EXPECT_SERVICE = plan.owner.id;
    const child = spawn(slot + "/Contents/MacOS/SlopZooka", [], {
      cwd: os.homedir(),
      env,
      detached: true,
      stdio: "ignore",
    });
    child.unref();
  }
  const { current, devAsk } = await waitFor(async () => {
    const h = await health();
    if (!h?.sessionServiceAvailable) return false;
    assert.equal(h.devBuild, id);
    if (plan.host) assert.equal(h.hostId, plan.host);
    const current = await owner();
    assert(current && current.id === h.serviceInstanceId);
    if (plan.owner) assert.deepEqual(current, plan.owner);
    return { current, devAsk: h.devAsk };
  }, "Dev health");
  if (simulatorID) {
    sim("install", simulatorID, vision);
    verify(
      sim("get_app_container", simulatorID, clientID, "app"),
      clientID,
      id,
    );
    sim("launch", "--terminate-running-process", simulatorID, clientID);
  } else if (target !== "mac") {
    const device = (action, kind, ...args) =>
      run(
        "xcrun",
        "devicectl",
        "device",
        action,
        kind,
        "--device",
        target,
        ...args,
      );
    device("install", "app", vision);
    device("process", "launch", "--terminate-existing", clientID);
  }
  if (devAsk === "configured") console.log("Ask SlopZooka configured");
  else if (devAsk === "service-unavailable")
    console.warn(
      "Ask SlopZooka needs a compatible session service. Existing sessions were left running.",
    );
  else
    console.warn(
      "Ask SlopZooka configuration not verified. See docs/coordinator.md and rerun after setup.",
    );
  const bundled = read(
    slot + "/Contents/Resources/session-runtime/runtime.json",
  ).id;
  fs.rmSync(backup, { recursive: true, force: true });
  fs.unlinkSync(journal);
  console.log(
    "SlopZooka Dev",
    id.slice(0, 8),
    "ready ·",
    endpoint + "/dashboard",
  );
  console.log(
    "Session service",
    current.pid,
    current.runtime === bundled
      ? "matches this build"
      : "retained from an earlier build",
  );
}
async function main() {
  const args = process.argv.slice(2);
  const releaseIndex = args.indexOf("--release");
  const release = releaseIndex !== -1;
  if (release) args.splice(releaseIndex, 1);
  const target = !args.length
    ? "sim"
    : !release && args.length === 1 && args[0] === "--mac"
      ? "mac"
      : args.length === 2 &&
          args[0] === "--device" &&
          /^[a-f0-9-]{8,}$/i.test(args[1])
        ? args[1]
        : null;
  assert(
    target,
    "Usage: pnpm dev:roll --mac | pnpm dev:roll [--device ID] [--release]",
  );
  fs.mkdirSync(home, { mode: 0o700, recursive: true });
  assert.equal(
    fs.realpathSync(home),
    home,
    "Dev home must be a dedicated directory",
  );
  fs.mkdirSync(root, { mode: 0o700, recursive: true });
  assert.equal(fs.realpathSync(root), root);
  fs.mkdirSync(path.dirname(slot), { recursive: true });
  if (fs.existsSync(journal)) {
    const pending = read(journal);
    assert.equal(
      target,
      pending.target,
      "Rerun with the same target to finish the pending Dev install.",
    );
    console.log("Resuming SlopZooka Dev", pending.id.slice(0, 8));
    return deploy(pending);
  }
  if (target !== "sim" && target !== "mac")
    assert(
      process.env.DEVELOPMENT_TEAM,
      "Set DEVELOPMENT_TEAM for hardware signing",
    );
  await health();
  const plan = build(target, release);
  const live = await health();
  plan.old = fs.existsSync(slot) ? plist(slot).SlopZookaDevBuild : null;
  plan.owner = await owner();
  plan.host = live?.hostId;
  if (live)
    assert(
      live.sessionServiceAvailable && live.serviceInstanceId === plan.owner?.id,
      "Dev service is unavailable",
    );
  await deploy(plan);
}
main().catch((e) => {
  console.error(e.message, e.cause?.code ?? "");
  if (fs.existsSync(journal))
    console.error("Install pending. Rerun the same command to resume.");
  process.exitCode = 1;
});

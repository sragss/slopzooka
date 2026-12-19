import assert from "node:assert/strict";
import childProcess from "node:child_process";
import { randomUUID } from "node:crypto";
import fs from "node:fs";
import { syncBuiltinESMExports } from "node:module";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { terminalLayout } from "./lab-native-layout.mjs";
import { reloadPlan } from "./lab-reload.mjs";

test("terminal layout measures the shared toolbar and circular hit targets", () => {
  const frames = {
    window: { x: 0, y: 0, width: 680, height: 510 },
    mic: { x: 540, y: 370, width: 120, height: 120 },
    cancel: { x: 540, y: 250, width: 120, height: 120 },
    transcript: { x: 12, y: 171, width: 520, height: 168 },
    transcriptViewport: { x: 28, y: 171, width: 488, height: 152 },
    actions: { x: 14, y: 14, width: 60, height: 60 },
    interrupt: { x: 534, y: 14, width: 60, height: 60 },
    end: { x: 606, y: 14, width: 60, height: 60 },
  };
  const layout = () => terminalLayout({ frames, voiceActive: true, canCancel: true });
  assert.deepEqual(layout().findings, []);
  assert.equal(layout().clearancePt.cancel, 8);
  const counting = () =>
    terminalLayout({ frames, voiceActive: true, canCancel: true }, "terminal.voice-countdown");
  assert.throws(counting, /invalid countdown/);
  frames.countdown = { ...frames.transcript, x: frames.transcript.x + 3 };
  assert.deepEqual(counting().findings, ["Countdown misses the draft edges by 3 pt"]);
  delete frames.countdown;
  // Scrolling through padding alone must not dim a fully visible line.
  frames.fadedText = { ...frames.transcriptViewport, y: 179, height: 144 };
  assert.deepEqual(layout().findings, ["Transcript fades before the first line is clipped"]);
  frames.fadedText.y = 170.5; // The seven-line draft lands half a point above the viewport.
  assert.equal(layout().findings.length, 1);
  frames.fadedText.y = 169;
  assert.deepEqual(layout().findings, []);
  delete frames.fadedText;
  // Shrink Cancel to its visible face without moving its center or overlapping anything.
  const cancel = frames.cancel;
  frames.cancel = { x: 556, y: 266, width: 88, height: 88 };
  assert.deepEqual(layout().findings, ["Cancel hit target is smaller than 120 pt by 32 pt"]);
  frames.cancel = cancel;
  const actions = frames.actions;
  frames.actions = { x: 22, y: 22, width: 44, height: 44 };
  assert.deepEqual(layout().findings, ["Session actions button hit target is smaller than 60 pt by 16 pt"]);
  frames.actions = { ...actions, height: 64 };
  assert.deepEqual(layout().findings, [
    "Session actions button hit target differs in width and height by 4 pt",
  ]);
  frames.actions = actions;
  const viewport = frames.transcriptViewport;
  delete frames.transcriptViewport;
  assert.throws(layout, /invalid transcriptViewport/);
  frames.transcriptViewport = { ...viewport, y: viewport.y + 16 };
  assert.deepEqual(layout().findings, ["Transcript viewport starts below the top of the draft by 16 pt"]);
  frames.transcriptViewport = viewport;
  frames.actions.x -= 36;
  frames.cancel.y += 25;
  frames.interrupt.x += 18;
  const result = layout();
  assert.equal(result.maxViolationPt, 25);
  assert.deepEqual(result.findings, [
    "Session actions button extends outside the window by 22 pt",
    "End session hit target overlaps Interrupt by 6 pt",
    "Cancel hit target overlaps Microphone by 25 pt",
  ]);
  frames.mic.width = Number.NaN;
  assert.throws(layout, /invalid mic/);
  delete frames.actions;
  frames.mic.width = 120;
  assert.throws(layout, /invalid actions/);
});

test("submit captures require the matching overlay and its full container bounds", () => {
  const window = { x: 0, y: 0, width: 680, height: 510 };
  const mic = { x: 540, y: 370, width: 120, height: 120 };
  const frames = { window, mic };
  const state = { frames, canCancel: false, voiceActive: false, deliveryAttempts: 1 };
  const check = () => terminalLayout(state, "codex.voice-submit");
  assert.throws(check, /invalid submitPulse/);
  frames.submitPulse = window;
  assert.deepEqual(check().findings, []);
  frames.submitPulse = { ...window, width: 675 };
  assert.deepEqual(check().findings, ["Submit pulse misses the window edges by 5 pt"]);
  state.deliveryAttempts = 0;
  assert.throws(check, /delivery/);
});

test("terminal reloads require the correct visible notice and recovery replaces the toolbar", () => {
  const window = { x: 0, y: 0, width: 680, height: 510 };
  const toolbar = {
    window,
    actions: { x: 14, y: 14, width: 60, height: 60 },
    interrupt: { x: 534, y: 14, width: 60, height: 60 },
    end: { x: 606, y: 14, width: 60, height: 60 },
    mic: { x: 540, y: 370, width: 120, height: 120 },
  };
  const card = { x: 160, y: 165, width: 360, height: 180 };
  const check = (scenario, frames) =>
    terminalLayout({ frames, voiceActive: false, canCancel: false }, scenario);
  for (const scenario of ["terminal.connecting", "terminal.disconnected"]) {
    assert.throws(() => check(scenario, toolbar), /invalid connectionNotice/);
    assert.deepEqual(check(scenario, { ...toolbar, connectionNotice: card }).findings, []);
    const overlap = check(scenario, { ...toolbar, connectionNotice: { ...card, x: 280, y: 240 } });
    assert.match(overlap.findings[0], /Microphone hit target overlaps the connection notice/);
  }
  assert.throws(() => check("terminal.recovery", toolbar), /invalid recovery/);
  assert.throws(() => check("terminal.recovery", { ...toolbar, recovery: card }), /connection state/);
  assert.deepEqual(check("terminal.recovery", { window, recovery: card }).findings, []);
  const clipped = check("terminal.recovery", { window, recovery: { ...card, y: -8 } });
  assert.deepEqual(clipped.findings, ["recovery extends outside the window by 8 pt"]);
});

test("reload selection respects scene, build mode, original Worktrees types and module budget", () => {
  const build = { sourceHash: "edited", hostHash: "framework" };
  const lease = { factoryKey: "previous", hostHash: "framework", reloads: 12, factories: {} };
  const options = { scenario: "launcher.repos", codex: false };
  const plan = (changes = {}, enabled = true) =>
    reloadPlan(lease, build, { ...options, ...changes }, enabled);
  assert.equal(reloadPlan(undefined, build, options, true).kind, "launch");
  assert.equal(plan().kind, "launch");
  lease.factories["erased:edited"] = "cached";
  assert.equal(plan().reuse, "cached", "A cached module costs no new slot");
  assert.equal(plan({ scenario: "launcher.worktrees" }).kind, "launch");
  assert.equal(plan({ codex: true }).kind, "launch");
  assert.equal(plan({ baseline: true }).kind, "launch");
  lease.hostHash = "old framework";
  assert.equal(plan().kind, "launch");
  lease.hostHash = build.hostHash;
  lease.factoryKey = "erased:edited";
  lease.revision = 1;
  assert.equal(plan().kind, "replay");
  assert.equal(plan({}, false).kind, "launch", "Reload-disabled verification cannot use a module");
  lease.factories.edited = "original";
  assert.equal(plan().reuse, "original");
  assert.equal(plan({ scenario: "launcher.worktrees" }).reuse, "original");
});

// Capture the fake process runner at module load. None of these checks should
// require Xcode or touch the machine's simulator inventory.
async function driver(execute) {
  const original = childProcess.execFile;
  try {
    childProcess.execFile = (tool, args, _, done) => {
      try {
        done(null, { stdout: execute(tool, args) });
      } catch (error) {
        done(error);
      }
    };
    syncBuiltinESMExports();
    return await import("./lab-native.mjs?fixture");
  } finally {
    childProcess.execFile = original;
    syncBuiltinESMExports();
  }
}

test("Terminal Lab reuses only its simulator, checks launch and request IDs, and rebuilds after edits", async (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "slz-lab-test-"));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const cache = path.join(root, "cache");
  const output = path.join(root, "output");
  const doc = path.join(root, "Documents");
  const lab = path.join(root, "prototypes/terminal-controls");
  const project = path.join(lab, "TerminalLab.xcodeproj");
  fs.mkdirSync(doc);
  fs.mkdirSync(path.join(lab, "TerminalLab"), { recursive: true });
  fs.mkdirSync(path.join(project, "xcshareddata/xcschemes"), { recursive: true });
  fs.writeFileSync(path.join(project, "xcshareddata/xcschemes/TerminalLab.xcscheme"), "");
  fs.writeFileSync(path.join(project, "project.pbxproj"), "");
  fs.writeFileSync(path.join(lab, "TerminalLab/Info.plist"), "");
  const shared = path.join(root, "Shared.swift");
  fs.writeFileSync(shared, "original");
  const surface = path.join(lab, "TerminalLab/LabTerminalWindow.swift");
  fs.writeFileSync(surface, "initial surface");
  const launcher = path.join(root, "ContentView.swift");
  fs.writeFileSync(launcher, "launcher");
  const list = path.join(
    cache,
    "native-derived/Build/Intermediates.noindex/TerminalLab.build/Debug-xrsimulator",
    "TerminalLab.build/Objects-normal/arm64/TerminalLab.SwiftFileList",
  );
  const modules = [];
  const erased = [];
  let editDuringBuild = false;
  let compileTimeout = false;
  let failLookup = false;
  let rejectReload = false;

  const udid = randomUUID();
  const other = { udid: randomUUID(), name: "Personal", state: "Booted", isAvailable: true };
  const device = { udid, isAvailable: true, state: "Shutdown" };
  let builds = 0,
    launches = 0,
    nonce,
    deleted;
  const calls = [];
  let currentSize, codexWindow;
  const { runNative, runNativeBatch, stopNative } = await driver((tool, args) => {
    calls.push(tool === "xcrun" ? args[1] : tool);
    if (tool === "plutil")
      return JSON.stringify({
        rootObject: "project",
        objects: {
          project: { mainGroup: "sources" },
          sources: { children: ["shared", "surface", "launcher"] },
          launcher: { isa: "PBXFileReference", path: "../../ContentView.swift" },
          shared: { isa: "PBXFileReference", path: "../../Shared.swift" },
          surface: { isa: "PBXFileReference", path: "TerminalLab/LabTerminalWindow.swift" },
        },
      });
    if (tool === "xcodebuild") {
      if (args[0] === "-version") return "Xcode fixture";
      assert.ok(!args.includes("-enable-experimental-opaque-type-erasure"));
      assert.ok(args.includes("id=" + udid));
      fs.mkdirSync(path.dirname(list), { recursive: true });
      fs.writeFileSync(
        list,
        [shared, surface, launcher, "LabControlView.swift", "LauncherLabWindow.swift"].join("\n"),
      );
      builds++;
      return "";
    }
    assert.equal(tool, "xcrun");
    if (args[0] === "--sdk") {
      if (compileTimeout) throw Object.assign(new Error("Timed out"), { killed: true, code: null });
      assert.deepEqual(args.slice(1, 3), ["xrsimulator", "swiftc"]);
      assert.ok(args.includes("-DTERMINAL_LAB_RELOAD"));
      const flag = args.indexOf("-enable-experimental-opaque-type-erasure");
      if (flag !== -1) assert.equal(args[flag - 1], "-Xfrontend");
      erased.push(flag !== -1);
      assert.ok(args.includes("LabSupport"));
      const isLauncher = args.includes("-DLAUNCHER_LAB");
      const sources = fs
        .readFileSync(args.find((arg) => arg.startsWith("@")).slice(1), "utf8")
        .trim()
        .split("\n");
      assert.deepEqual(
        sources,
        isLauncher ? [launcher, "LauncherLabWindow.swift"] : [surface, "LabControlView.swift"],
      );
      const name = args[args.indexOf("-module-name") + 1];
      assert.ok(!modules.includes(name));
      modules.push(name);
      fs.copyFileSync(isLauncher ? launcher : surface, args.at(-1));
      if (editDuringBuild) fs.appendFileSync(surface, " concurrent edit");
      return "";
    }
    const [, command, arg] = args;
    if (command === "list" && arg === "runtimes")
      return JSON.stringify({
        runtimes: [
          {
            version: "27.0",
            platform: "xrOS",
            isAvailable: true,
            identifier: "runtime",
            supportedDeviceTypes: [{ productFamily: "Apple Vision", identifier: "type" }],
          },
        ],
      });
    if (command === "list") return JSON.stringify({ devices: { runtime: [other, device] } });
    if (command === "create") {
      assert.equal(device.name, undefined);
      device.name = arg;
      return udid;
    }
    assert.equal(command === "launch" ? args[3] : arg, udid);
    switch (command) {
      case "bootstatus":
        device.state = "Booted";
        break;
      case "install":
        break;
      case "launch":
        nonce = args[args.indexOf("--lab-control") + 1];
        codexWindow = args.includes("--codex-window");
        launches++;
        break;
      case "get_app_container":
        if (failLookup) {
          failLookup = false;
          throw Error("Container disappeared");
        }
        return root;
      case "io":
        fs.writeFileSync(args.at(-1), currentSize);
        break;
      case "shutdown":
        device.state = "Shutdown";
        break;
      case "delete":
        deleted = arg;
        break;
      default:
        assert.fail(command);
    }
    return "";
  });

  const input = path.join(doc, "lab-request.json");
  const response = path.join(doc, "lab-response.json");
  function reply(data) {
    // Mirror the app's atomic write so the driver cannot read a partial reply.
    fs.writeFileSync(response + ".tmp", JSON.stringify(data));
    fs.renameSync(response + ".tmp", response);
  }
  const dimensions = { compact: [680, 510], production: [1280, 832], expanded: [1480, 920] };
  let lastID, stale, wrongID, rejectCancel, missButton, sendInstead;
  const factories = new Map();
  const poll = setInterval(() => {
    if (!fs.existsSync(input)) return;
    const {
      id,
      nonce: token,
      scenario,
      action,
      size,
      reloadFrom,
      reuse,
    } = JSON.parse(fs.readFileSync(input, "utf8"));
    if (reloadFrom === nonce && reloadFrom && lastID !== id) {
      assert.notEqual(token, nonce);
      assert.equal(action, undefined);
      const staged = path.join(doc, `lab-${token}.dylib`);
      const contents = fs.readFileSync(scenario.startsWith("launcher.") ? launcher : surface, "utf8");
      if (reuse) {
        assert.equal(fs.existsSync(staged), false);
        if (reuse === "terminal") assert.equal(contents, "initial surface");
        else if (reuse === "launcher") assert.equal(contents, "launcher");
        else assert.equal(factories.get(reuse), contents);
      } else {
        assert.equal(fs.readFileSync(staged, "utf8"), contents);
        factories.set(token, contents);
      }
      nonce = token;
    }
    if (token !== nonce || lastID === id) return;
    if (stale !== id) {
      stale = id;
      reply({ id, nonce: randomUUID(), ok: false });
      return;
    }
    if (wrongID !== id) {
      wrongID = id;
      reply({ id: lastID ?? randomUUID(), nonce, ok: false });
      return;
    }
    lastID = id;
    calls.push(action ?? size);
    if (reloadFrom && rejectReload) {
      reply({ id, nonce, ok: false, error: "Unsettled geometry" });
      return;
    }
    if (action === "cancel" && rejectCancel) {
      reply({ id, nonce, ok: false, error: "Cancel unavailable" });
      return;
    }
    if (size) currentSize = size;
    if (scenario === "launcher.running" || scenario === "launcher.worktrees") {
      const frame = (x, y, width, height) => ({ x, y, width, height });
      const frames = {
        window: frame(0, 0, 760, 500),
        sidebar: frame(0, 0, 230, 500),
        header: frame(230, 0, 530, 92),
        title: frame(266, 20, 120, 44),
        connection: frame(590, 20, 126, 44),
        search: frame(266, 104, 402, 56),
        viewport: frame(230, 160, 530, 340),
        content: frame(230, 160, 530, 512),
        row: frame(266, 180, 458, 68),
      };
      if (scenario === "launcher.worktrees") {
        frames.controls = frame(230, 92, 530, 64);
        frames.search = frame(266, 168, 458, 56);
        frames.viewport = frame(230, 224, 530, 276);
        frames.content = frame(230, 224, 530, 698);
        frames.row = frame(266, 298, 458, 83);
      }
      reply({ id, nonce, ok: true, state: { section: scenario.slice("launcher.".length), frames } });
      return;
    }
    const [width, height] = dimensions[currentSize];
    if (scenario === "codex.voice-submit") {
      const window = { x: 0, y: 0, width, height };
      const mic = { x: width - 140, y: height - 140, width: 120, height: 120 };
      const frames = { window, mic, submitPulse: window };
      reply({
        id,
        nonce,
        ok: true,
        state: { frames, deliveryAttempts: 1, voiceActive: false, canCancel: false },
      });
      return;
    }
    const active = action !== "cancel";
    const frames = {
      window: { x: 0, y: 0, width, height },
      actions: { x: 14, y: 14, width: 60, height: 60 },
      interrupt: { x: width - 146, y: 14, width: 60, height: 60 },
      end: { x: width - 74, y: 14, width: 60, height: 60 },
      mic: { x: width - 140, y: height - 140, width: 120, height: 120 },
    };
    if (active) {
      frames.cancel = { x: width - 140, y: height - 260, width: 120, height: 120 };
      frames.transcript = { x: (width - 520) / 2, y: (height - 168) / 2, width: 520, height: 168 };
      if (builds === 2 && currentSize === "compact") {
        frames.transcript.width = 460.0000000000002;
        frames.mic.x = 560.0000000000002;
      }
      frames.transcriptViewport = { ...frames.transcript };
      frames.fadedText = { ...frames.transcript, y: frames.transcript.y - 60 };
    }
    const state = {
      voiceActive: active,
      hasText: active,
      canCancel: active,
      capture: active ? "listening" : "idle",
      deliveryAttempts: !active && sendInstead ? 1 : 0,
      activatedCancel: active || missButton ? undefined : id,
      frames,
    };
    reply({ id, nonce, ok: true, state });
  }, 30);
  t.after(() => clearInterval(poll));

  const options = { root, output, cache, scenario: "terminal.voice-long", size: "compact" };
  assert.deepEqual(await stopNative(options), { stopped: false });
  for (const sizes of [[], ["compact", "compact"], ["portrait"], "compact"]) {
    await assert.rejects(runNativeBatch({ ...options, sizes }), /distinct sizes/);
  }
  await assert.rejects(runNative({ ...options, scenario: "launcher.running", action: "cancel" }));
  assert.deepEqual(calls, []);
  const [first] = await runNative(options);
  assert.equal(first.clearancePt.cancel, -60);
  assert.match(first.findings[0], /overlaps/);

  calls.length = 0;
  const sizes = ["compact", "expanded", "production"];
  const sweep = await runNativeBatch({ ...options, sizes });
  assert.deepEqual(
    sweep.map((item) => item.size),
    sizes,
  );
  assert.deepEqual(calls.slice(-6), ["compact", "io", "expanded", "io", "production", "io"]);
  assert.deepEqual(calls.slice(0, -6).sort(), ["get_app_container", "list", "plutil", "xcodebuild"]);
  for (const [index, record] of sweep.entries()) {
    assert.equal(record.sourceHash, first.sourceHash);
    assert.equal(record.name, `terminal.voice-long-${record.size}`);
    assert.equal(record.state.frames.window.width, dimensions[record.size][0]);
    assert.equal(fs.readFileSync(record.image, "utf8"), record.size);
    assert.equal(record.findings.length, index === 0 ? 1 : 0);
    assert.equal("setupMs" in record.timings, index === 0);
    if (index > 0) assert.equal(record.timings.requestedSettleMs, 400, "Resize must settle");
    for (const stage of ["seedMs", "readyMs", "settleMs", "screenshotMs", "captureMs", "totalMs"])
      assert.ok(record.timings[stage] >= 0, stage);
  }
  const [cancel] = await runNative({ ...options, action: "cancel" });
  assert.equal(cancel.timings.requestedSettleMs, 400);
  assert.equal(cancel.before.voiceActive, true);
  assert.equal(cancel.state.voiceActive, false);
  assert.deepEqual(cancel.findings, first.findings, "Cancel must retain geometry failures from the draft");
  missButton = true;
  await assert.rejects(runNative({ ...options, action: "cancel" }), /without activating/);
  missButton = false;
  // A successful submit also clears the draft and returns the controller to idle.
  sendInstead = true;
  await assert.rejects(runNative({ ...options, action: "cancel" }), /delivery/);
  sendInstead = false;
  assert.equal(builds, 1);
  assert.equal(launches, 1);
  fs.writeFileSync(shared, "edited");
  const [after] = await runNativeBatch({ ...options, sizes: ["compact", "production"] });
  assert.notEqual(after.sourceHash, first.sourceHash);
  assert.deepEqual(after.findings, []);
  assert.equal(builds, 2);
  assert.equal(launches, 2);

  calls.length = 0;
  const actions = { ...options, sizes: ["production", "compact"], action: "cancel" };
  const cancelled = await runNativeBatch(actions);
  assert.ok(cancelled.every((item) => item.before.voiceActive && !item.state.voiceActive));
  assert.deepEqual(calls.slice(-6), ["production", "cancel", "io", "compact", "cancel", "io"]);
  rejectCancel = true;
  calls.length = 0;
  await assert.rejects(runNativeBatch(actions), /Cancel unavailable/);
  assert.deepEqual(calls.slice(-2), ["production", "cancel"]);
  assert.equal(calls.filter((name) => name === "cancel").length, 1);
  assert.equal(launches, 2);

  if (process.arch === "arm64" && process.env.SLZ_LAB_RELOAD !== "0") {
    const originalNonce = nonce;
    fs.writeFileSync(surface, "changed");
    const [reload] = await runNative(options);
    assert.notEqual(nonce, originalNonce);
    assert.notEqual(reload.sourceHash, after.sourceHash);
    assert.equal(reload.revision, 1);
    assert.ok(reload.timings.moduleBuildMs >= 0);
    assert.equal(reload.timings.launchMs, undefined);
    assert.equal(reload.timings.requestedSettleMs, 400, "No shortcut after an interrupted action");
    assert.equal((await runNative(options))[0].revision, 1);
    assert.equal(modules.length, 1, "Repeated captures reuse the refreshed view");
    fs.writeFileSync(surface, "initial surface");
    const [back] = await runNative(options);
    assert.equal(back.sourceHash, after.sourceHash);
    assert.equal(back.revision, 2);
    assert.equal(back.timings.moduleCacheHit, true);
    assert.equal(back.timings.moduleBuildMs, 0);
    assert.equal(back.timings.requestedSettleMs, 100);
    fs.writeFileSync(surface, "changed");
    const [revisited] = await runNative(options);
    assert.equal(revisited.timings.moduleCacheHit, true);
    assert.equal(revisited.timings.requestedSettleMs, 100);
    assert.equal(revisited.sourceHash, reload.sourceHash);
    assert.equal(modules.length, 1, "Both the installed and previously compiled surfaces can remount");
    const launch = { ...options, scenario: "launcher.running" };
    assert.equal((await runNative(launch))[0].timings.moduleCacheHit, true);
    fs.writeFileSync(launcher, "launcher edit");
    const [edited] = await runNative(launch);
    assert.equal(edited.launcher.sidebarWidthPt, 230);
    assert.ok(edited.timings.moduleBuildMs >= 0);
    assert.deepEqual(erased, [true, true]);
    const worktrees = { ...options, scenario: "launcher.worktrees" };
    const [pinned] = await runNative(worktrees);
    assert.equal(pinned.sourceHash, edited.sourceHash);
    assert.deepEqual(erased, [true, true, false], "Worktrees requires the original lazy section types");
    assert.equal((await runNative(launch))[0].revision, pinned.revision);
    assert.equal(
      (await runNative(options))[0].sourceHash,
      reload.sourceHash,
      "A launcher edit leaves the terminal revision intact",
    );
    assert.equal(modules.length, 3);
    assert.equal((await runNative(worktrees))[0].timings.moduleCacheHit, true);
    assert.equal(modules.length, 3);
    assert.equal(launches, 2);
    editDuringBuild = true;
    fs.writeFileSync(surface, "editing");
    await assert.rejects(runNative(options), /changed during build/);
    assert.equal(launches, 2);
    editDuringBuild = false;
    for (const folder of [cache, doc])
      assert.equal(
        fs.readdirSync(folder).some((file) => file.endsWith(".dylib")),
        false,
      );
    fs.unlinkSync(list);
    const [fallback] = await runNative(options);
    assert.equal(fallback.timings.reloadFallback, "build unavailable");
    assert.equal(fallback.timings.requestedSettleMs, 400);
    assert.equal(fallback.revision, undefined);
    assert.equal(launches, 3);
    compileTimeout = true;
    fs.writeFileSync(surface, "compiler timeout");
    const [retry] = await runNative(options);
    assert.equal(retry.timings.reloadFallback, "build unavailable");
    assert.equal(launches, 4);
    compileTimeout = false;
    rejectReload = true;
    fs.writeFileSync(surface, "unstable");
    await assert.rejects(runNative(options), /Unsettled geometry/);
    assert.equal(launches, 4, "A layout failure must not be masked by relaunching");
    rejectReload = false;
    await runNative(options);
    assert.equal(launches, 5, "A failed handoff invalidates the cached process");
    fs.writeFileSync(surface, "reference");
    await runNative({ ...options, baseline: true });
    assert.equal(launches, 6, "A reference revision needs its own Xcode build");

    // A failed lookup can finish before swiftc even reads the file list.
    // Let the concurrent build end before cleaning up and falling back.
    fs.writeFileSync(surface, "installed");
    await runNative(options);
    const prior = modules.length;
    failLookup = true;
    fs.writeFileSync(surface, "concurrent lookup failure");
    const [recovered] = await runNative(options);
    assert.equal(modules.length, prior + 1);
    assert.equal(recovered.timings.reloadFallback, "build unavailable");
    assert.equal(recovered.revision, undefined);
    assert.equal(launches, 8);
    for (const folder of [cache, doc])
      assert.ok(!fs.readdirSync(folder).some((file) => /\.(dylib|SwiftFileList)$/.test(file)));
  }

  // The plain and system-glass scenes share source files but require distinct launches.
  const beforeGlass = launches;
  const glass = { ...options, scenario: "codex.voice-submit" };
  await runNative(glass);
  assert.equal(codexWindow, true);
  await runNative(glass);
  assert.equal(launches, beforeGlass + 1);
  await runNative(options);
  assert.equal(codexWindow, false);
  assert.equal(launches, beforeGlass + 2);

  const name = device.name;
  device.name = "Personal";
  await assert.rejects(runNative(options), /Refusing/);
  await assert.rejects(stopNative(options), /Refusing/);
  assert.equal(deleted, undefined);
  device.name = name;
  assert.deepEqual(await stopNative(options), { stopped: true, udid });
  assert.equal(deleted, udid);
  assert.deepEqual(await stopNative(options), { stopped: false });
});

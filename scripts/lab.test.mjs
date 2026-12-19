import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { benchScenarios, usage } from "./lab-commands.mjs";
import { parseCommand, pairCaptures } from "./lab.mjs";

const root = path.resolve(import.meta.dirname, "..");
const mac = { skip: process.platform !== "darwin" };
function temporary(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "slz-lab-checks-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}

test("lab selections are explicit and replay never silently changes the viewport", () => {
  const parse = (command) => parseCommand(command.split(" "));
  assert.deepEqual(parse("show terminal.voice-long").spec, {
    scenario: "terminal.voice-long",
    size: "compact",
  });
  assert.deepEqual(parse("show threads.pending-question --widths 480,820").spec, {
    scenario: "threads.pending-question",
    widths: [480, 820],
    appearance: "dark",
  });
  assert.equal(parse("compare --against HEAD").spec, undefined);
  assert.equal(parse("compare threads.question-retry --against HEAD --width 620").spec.widths[0], 620);
  for (const args of [
    "show terminal.voice-long --width 640",
    "show terminal.voice-bogus",
    "act send",
    "show threads.pending-question --widths 480,480",
    "show threads.pending-question --size compact",
    "show threads.question-retry --width 1",
    "compare --width 380",
    "compare terminal.voice-long",
  ])
    assert.throws(() => parse(args), args);
});

test("lab bench defaults to both native scenarios and accepts bounded timing overrides", () => {
  assert.deepEqual(benchScenarios, ["terminal.voice-long", "launcher.repos"]);
  assert.ok(
    usage.includes(
      "pnpm lab bench [terminal.voice-long|launcher.repos] [--samples 1..6] [--settle 0..400] [--parity] [--json]",
    ),
  );
  assert.equal(parseCommand(["bench", "--parity"]).parity, true);
  assert.deepEqual(parseCommand(["bench"]), {
    command: "bench",
    scenario: undefined,
    samples: 3,
    settle: undefined,
    json: undefined,
  });
  for (const [scenario, samples, settle] of [
    ["terminal.voice-long", 1, 0],
    ["launcher.repos", 6, 400],
  ]) {
    const args = ["bench", scenario, "--samples", String(samples), "--settle", String(settle), "--json"];
    assert.deepEqual(parseCommand(args), { command: "bench", scenario, samples, settle, json: true });
  }
});

test("lab bench rejects unsupported scenarios, options and timing values", () => {
  for (const args of [
    "bench terminal.voice-medium",
    "bench terminal.voice-long launcher.repos",
    "bench --samples 0",
    "bench --samples 7",
    "bench --samples 1.5",
    "bench --settle=-1",
    "bench --settle 401",
    "bench --settle 1.5",
    "bench --settle=",
    "bench --check",
    "bench --against HEAD",
    "bench --size compact",
    "bench --sweep",
    "bench --previous",
    "review voice --parity",
    "start voice terminal.voice-long --samples 1",
    "show launcher.repos --settle 0",
  ])
    assert.throws(() => parseCommand(args.split(" ")), args);
});

test("Voice Magic compute kernels produce bounded geometry and finite light", mac, () => {
  execFileSync("xcrun", ["swift", "prototypes/terminal-controls/tests/ParticleChecks.swift"], {
    cwd: root,
    timeout: 60000,
    stdio: "inherit",
  });
});

test("native lab fixtures exercise the offline launcher, fresh geometry and button activation", mac, (t) => {
  const checks = path.join(temporary(t), "checks");
  const lab = "prototypes/terminal-controls";
  const native = "apps/vision-client/SlopZooka/SlopZooka";
  execFileSync(
    "xcrun",
    [
      "swiftc",
      "-swift-version",
      "6",
      "-warnings-as-errors",
      "-o",
      checks,
      "apps/shared/Diagnostics.swift",
      "apps/shared/NativeLogFile.swift",
      "-DLAUNCHER_LAB",
      native + "/CompanionModels.swift",
      native + "/LauncherState.swift",
      lab + "/LauncherLab/LauncherFixtures.swift",
      lab + "/LauncherLab/LauncherServices.swift",
      lab + "/tests/LauncherFixtureChecks.swift",
      native + "/TerminalVoiceController.swift",
      native + "/TerminalZoom.swift",
      native + "/WindowVoiceControlLayout.swift",
      native + "/VoiceFlight.swift",
      lab + "/TerminalLab/LabModel.swift",
      lab + "/TerminalLab/LabChannel.swift",
      lab + "/TerminalLab/LabControl.swift",
      lab + "/tests/LabModelChecks.swift",
    ],
    { cwd: root, timeout: 90000, stdio: "inherit" },
  );
  execFileSync(checks, { timeout: 30000, stdio: "inherit" });
});

test("WebKit replays source edits against a pinned baseline and retries a lost answer", mac, (t) => {
  // A private copy keeps the active lab's simulator, baseline and working files untouched.
  fs.mkdirSync(path.join(root, ".build"), { recursive: true });
  const cwd = fs.mkdtempSync(path.join(root, ".build/lab-check-"));
  t.after(() => fs.rmSync(cwd, { recursive: true, force: true }));
  for (const dir of ["scripts", "apps/mac-companion/src"])
    fs.cpSync(path.join(root, dir), path.join(cwd, dir), { recursive: true });
  for (const dir of [
    "packages",
    "apps/shared",
    "apps/vision-client",
    "apps/mac-companion/scripts",
    "apps/mac-companion/node_modules",
  ])
    fs.symlinkSync(path.join(root, dir), path.join(cwd, dir));
  const lab = (args, status = 0) => {
    const result = spawnSync(process.execPath, ["scripts/lab.mjs", ...args, "--json"], {
      cwd,
      encoding: "utf8",
      timeout: 120_000,
    });
    assert.equal(result.status, status, result.error?.message ?? result.stderr);
    return JSON.parse(result.stdout);
  };
  const retry = lab([
    "show",
    "threads.question-retry",
    "--appearance",
    "light",
    "--widths",
    "320,620",
    "--check",
  ]).records;
  const first = lab(["show", "threads.pending-question", "--widths", "480,559,560,620,820", "--check"]);
  const original = first.records;
  for (const row of [...original, ...retry]) {
    assert.equal(fs.readFileSync(row.image).toString("hex", 0, 8), "89504e470d0a1a0a");
    const m = row.measurements;
    assert.equal(m.viewportWidth, row.width);
    assert.ok(m.cardLeft < m.cardRight && m.sendLeft < m.sendRight);
    assert.equal(m.sendPastEdgePx, m.sendRight - m.cardRight);
    assert.ok(m.sendPastEdgePx < 0, `Send overflows at ${row.width}px`);
    assert.equal(m.controlOverflowPx, 0, `A question control overflows at ${row.width}px`);
    assert.equal(row.answerAttempts, row.scenario === "threads.question-retry" ? 2 : 0);
  }
  assert.equal(original[0].timings.compileMs, 0);
  assert.throws(() => pairCaptures(first, { records: retry }, cwd), /matching/);
  assert.equal(
    pairCaptures(first, { records: [...original].reverse() }, cwd)[0].before,
    original.at(-1).image,
  );

  // Force an overflow even after the shipping layout is fixed.
  fs.appendFileSync(
    path.join(cwd, "apps/mac-companion/src/thread-view/ui.css"),
    "\n.question-send { transform: translateX(1000px) !important; }\n",
  );
  const changed = lab(["compare", "--check"], 1);
  assert.equal(changed.baseline.report, first.report);
  assert.equal(JSON.parse(fs.readFileSync(path.join(cwd, ".build/lab/last.json"))).report, first.report);
  assert.notEqual(changed.records[0].sourceHash, original[0].sourceHash);
  for (const [index, pair] of changed.comparisons.entries()) {
    assert.equal(pair.before, original[index].image);
    assert.ok(fs.statSync(pair.image).size > 0);
    assert.ok(pair.afterFindings.some((f) => f.includes("Send")));
  }
});

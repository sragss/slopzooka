import test from "node:test";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import assert from "node:assert/strict";
import { captureDelay } from "./lab-native.mjs";
import { checkParity, checkSample, editPlan, runBench } from "./lab-bench.mjs";

test("benchmark edits change exactly one dimension and reject ambiguous fixtures", () => {
  const voice = "private let inset: CGFloat = 16";
  const draft = editPlan("terminal.voice-long", voice);
  assert.equal(draft.base, 16);
  assert.equal(draft.edit(17), "private let inset: CGFloat = 17");
  assert.throws(() => editPlan("terminal.voice-long", voice + "\n" + voice));
  assert.throws(() => editPlan("launcher.repos", ".frame(height: 230)"));
  const launcher = ".padding(.vertical, 24).frame(width: 230)";
  assert.equal(editPlan("launcher.repos", launcher).edit(231), launcher.replace("230", "231"));
});

test("benchmark rejects a stale frame, unexpected build path and late compositor change", () => {
  const row = {
    scenario: "terminal.voice-long",
    state: { frames: { transcript: { width: 520 }, transcriptViewport: { width: 486 } } },
    visual: { changed: true },
    timings: { moduleBuildMs: 780, requestedSettleMs: 100 },
  };
  const check = (changes, late = false) =>
    checkSample("fresh", { ...row, ...changes }, 17, { changed: late });
  assert.equal(check({}), undefined);
  assert.match(check({ visual: { changed: false } }), /image/);
  assert.match(check({ timings: { moduleCacheHit: true } }), /fresh/);
  assert.match(check({ timings: { buildMs: 1000 } }), /relaunch/);
  assert.match(checkSample("fresh", row, 17, { changed: false }, 0), /wait/);
  assert.match(check({}, true), /changed after capture/);
  row.state.frames.transcriptViewport.width = 487;
  assert.match(check({}), /expected 17 pt/);
  const repos = {
    scenario: "launcher.repos",
    state: { frames: { sidebar: { width: 230 } } },
    visual: { changed: true },
    timings: { moduleCacheHit: true, moduleBuildMs: 0, requestedSettleMs: 0 },
  };
  const stable = { changed: false };
  assert.equal(checkSample("cached", repos, 230, stable), undefined);
  assert.match(checkSample("unchanged", repos, 230, stable), /replay/);
  repos.timings = { requestedSettleMs: 100 };
  assert.match(checkSample("cached", repos, 230, stable), /cached/);
  assert.equal(checkSample("unchanged", repos, 230, stable), undefined);
});

test("the installed undo and a cached edited module must reproduce different images", () => {
  const row = {
    scenario: "launcher.repos",
    state: { frames: { sidebar: { width: 230 } } },
    visual: { changed: false },
    timings: { moduleCacheHit: true, moduleBuildMs: 0, requestedSettleMs: 0 },
  };
  const late = { changed: false };
  assert.equal(checkSample("undo", row, 230, late), undefined);
  assert.match(checkSample("cached", row, 230, late), /image/);
  row.visual.changed = true;
  assert.match(checkSample("undo", row, 230, late), /image/);
});

test("only a matching, verified compact surface can take the short reload path", () => {
  for (const scenario of ["terminal.voice-long", "launcher.repos"]) {
    const options = { scenario, sizes: ["compact"] };
    assert.equal(captureDelay(options, true, true), scenario === "terminal.voice-long" ? 100 : 0);
    assert.equal(captureDelay(options, true, false), 100);
    assert.equal(captureDelay(options, false, true), 400);
    assert.equal(captureDelay({ ...options, sizes: ["production"] }, true, true), 400);
    const trial = { ...options, benchmark: { settle: 0 } };
    assert.equal(captureDelay(trial, true, true), 0);
    assert.equal(captureDelay(trial, false, true), 400);
  }
  assert.equal(captureDelay({ scenario: "terminal.voice-submit", sizes: ["compact"] }, true, true), 400);
});

test("parity requires the same sources, simulator, all frames and pixels across independent build paths", () => {
  const window = { x: 0, y: 0, width: 700, height: 500 };
  const common = {
    scenario: "launcher.repos",
    size: "compact",
    sourceHash: "same",
    simulator: { udid: "a", runtime: "27" },
    state: { frames: { window, header: { ...window, height: 40 } } },
  };
  const hot = { ...common, revision: 1, timings: { moduleBuildMs: 900 } };
  const installed = { ...common, timings: { buildMs: 1100, installMs: 40, launchMs: 300 } };
  const check = (fields = {}, changed = false) => checkParity(hot, { ...installed, ...fields }, { changed });
  assert.equal(check(), undefined);
  assert.match(check({ timings: hot.timings }), /Xcode/);
  assert.match(checkParity(installed, installed, { changed: false }), /SwiftUI/);
  assert.match(check({ sourceHash: "different" }), /inputs/);
  assert.match(check({ simulator: { udid: "b", runtime: "27" } }), /inputs/);
  assert.match(check({ state: { frames: { window } } }), /header/);
  const compare = (height) => check({ state: { frames: { window, header: { ...window, height } } } });
  assert.equal(compare(39.99999999), undefined);
  assert.match(compare(41), /header.height/);
  assert.match(check({}, true), /screenshots/);
});

test("a mid-run --check failure preserves the partial benchmark and layout evidence", async (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "slz-bench-check-"));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const app = path.join(root, "apps/vision-client/SlopZooka/SlopZooka");
  fs.mkdirSync(app, { recursive: true });
  fs.writeFileSync(path.join(app, "ContentView.swift"), ".frame(width: 230)");
  const cli = path.join(root, "cli.mjs");
  fs.writeFileSync(
    cli,
    `
    import fs from "node:fs";
    const bad = process.argv[2] === "review";
    const image = import.meta.dirname + "/failure.png";
    if (bad) fs.writeFileSync(image, "clipped");
    console.log(JSON.stringify({ report: "captured", records: [
      { simulator: { udid: "test" }, image, findings: bad ? ["Sidebar clipped"] : [] },
    ] }));
    if (bad) process.exitCode = 1;
  `,
  );
  const result = await runBench(
    { scenario: "launcher.repos", samples: 1, json: true },
    { root, cache: path.join(root, "cache"), nativeInputs: ["apps"], cli },
  );
  const reported = JSON.parse(fs.readFileSync(result.report, "utf8"));
  assert.equal(reported.failures, 1);
  assert.equal(reported.rows[0].kind, "inspect");
  assert.equal(reported.rows[1].kind, "fresh");
  assert.deepEqual(reported.rows[1].findings, ["Sidebar clipped"]);
  assert.equal(fs.readFileSync(reported.rows[1].layoutImage, "utf8"), "clipped");
  assert.match(reported.summary, /fresh · no valid samples/);
});

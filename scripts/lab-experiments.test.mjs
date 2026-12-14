import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { parseCommand } from "./lab-commands.mjs";
import { choosePreviews, experimentStore, listExperiments, summarize } from "./lab-experiments.mjs";

test("experiment names and replay options cannot select arbitrary files or change the scenario", () => {
  for (const name of ["", ".", "../other", "a/b", " A", "UPPER", "0first", "a".repeat(49)]) {
    assert.throws(() => parseCommand(["finish", name]));
    assert.throws(() => parseCommand(["act", "cancel", "--experiment", name]));
  }
  for (const args of [
    ["review", "a", "--width", "480"],
    ["review", "a", "--against", "HEAD"],
    ["inspect", "a", "--previous"],
    ["inspect", "a", "--run", "../other"],
    ["inspect", "a", "--run", "tap-actions.bad"],
    ["inspect", "a", "--size", "compact", "--width", "480"],
    ["inspect", "a", "--width", "1.5"],
    ["finish", "a", "b"],
    ["start", "a", "terminal.voice-long", "--sizes", "compact,compact"],
    ["start", "a", "threads.pending-question", "--sweep", "--width", "480"],
  ])
    assert.throws(() => parseCommand(args));
  const command = parseCommand(["start", "voice-2", "terminal.voice-long", "--sweep"]);
  assert.deepEqual(command.spec.sizes, ["compact", "production", "expanded"]);
});

test("spatial probes require named experiments, fixed targets and known locations", () => {
  const parse = (args) => parseCommand(args.split(" "));
  assert.equal(parse("probe cancel --experiment voice").point, "center");
  const action = parse("probe actions --experiment voice --point edge --check");
  assert.equal(action.target, "actions");
  assert.equal(action.point, "edge");
  assert.ok(action.check);
  for (const args of [
    "probe cancel",
    "probe end --experiment voice",
    "probe cancel --experiment voice --point 12,13",
    "probe cancel --experiment voice --size compact",
    "review voice --point edge",
    "act cancel --experiment voice --point outside",
  ])
    assert.throws(() => parse(args), args);
});

test("a missing hover remains visible in the probe summary when the tap worked", () => {
  const probe = {
    target: "actions",
    point: "edge",
    x: 66,
    y: 44,
    hovered: false,
    activated: true,
    expected: true,
  };
  const result = {
    experiment: "voice",
    spec: { scenario: "terminal.voice-long" },
    records: [{ size: "compact", action: "tap-actions", probe, findings: ["Missing hover"] }],
  };
  summarize(result);
  assert.equal(result.verdict.failing, 1);
  assert.match(result.summary, /Session actions edge at \(66, 44\) pt · hover no · activated yes/);
});

test("pruning preserves the baseline, recent reviews and one capture per action and probe point", (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "slz-experiment-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const store = () => experimentStore(dir, "voice");
  const publish = (action, point) => {
    const next = store();
    const run = path.join(next.dir, Date.now() + "-" + randomUUID());
    fs.mkdirSync(run, { recursive: true });
    const report = path.join(run, "result.json");
    const result = { report, spec: { scenario: "terminal.voice-long", size: "compact", action, point } };
    fs.writeFileSync(report, JSON.stringify(result));
    next.publish(result);
    return report;
  };
  const first = publish();
  const oldAction = publish("cancel");
  const oldCenter = publish("tap-cancel", "center");
  const edge = publish("tap-cancel", "edge");
  const menu = publish("tap-actions", "center");
  const reviews = Array.from({ length: 8 }, () => publish());
  const action = publish("cancel");
  const center = publish("tap-cancel", "center");
  assert.equal(store().latest().report, center);
  assert.equal(store().inspect({ run: "tap-cancel.center" }).report, center);
  assert.equal(store().inspect({ run: "tap-actions.center" }).report, menu);
  assert.equal(store().inspect({ run: "cancel" }).report, action);
  assert.equal(store().inspect({ run: "baseline" }).report, first);
  assert.equal(store().inspect({ run: "review" }).report, reviews.at(-1));
  assert.equal(store().inspect({ run: "previous" }).report, reviews.at(-2));
  assert.throws(() => store().inspect({ run: "tap-actions.edge" }), /No saved/);
  const [listing] = listExperiments(dir);
  assert.ok(listing.bytes > 0 && Date.parse(listing.updated) > 0);
  assert.ok(listing.actions.includes("tap-actions.center"));
  assert.equal(store().load().report, first);
  assert.equal(store().load(true).report, reviews.at(-1));
  const reports = listExperiments(dir)[0].history.map((entry) => entry.report);
  assert.deepEqual(reports, [first, ...reviews.slice(-6)]);
  for (const file of [...reports, action, center, edge, menu]) assert.ok(fs.existsSync(file));
  for (const file of [oldAction, oldCenter, ...reviews.slice(0, 2)]) assert.ok(!fs.existsSync(file));
});

test("old experiments inspect the last action without using it for review", (t) => {
  const cache = fs.mkdtempSync(path.join(os.tmpdir(), "slz-lab-old-"));
  t.after(() => fs.rmSync(cache, { recursive: true, force: true }));
  const store = () => experimentStore(cache, "old");
  const { dir } = store();
  function write(time, action) {
    const id = time + "-" + randomUUID();
    const report = path.join(dir, id, "result.json");
    fs.mkdirSync(path.dirname(report), { recursive: true });
    fs.writeFileSync(report, JSON.stringify({ report, spec: { scenario: "terminal.voice-long", action } }));
    return { id, report };
  }
  const first = write(1700000000000);
  const cancel = write(1700000000001, "cancel");
  const index = path.join(dir, "index.json");
  fs.writeFileSync(index, JSON.stringify({ history: [first], action: cancel.id }));
  assert.equal(store().latest().report, cancel.report);
  assert.equal(listExperiments(cache)[0].spec.scenario, "terminal.voice-long");
  assert.equal(store().load(true).report, first.report);
  const next = write(1700000000002);
  store().publish(JSON.parse(fs.readFileSync(next.report)));
  assert.equal(store().latest().report, next.report);
  assert.equal(store().load().report, first.report);
});

test("the default experiment reads old show reports and keeps Git comparisons unpinned", (t) => {
  const cache = fs.mkdtempSync(path.join(os.tmpdir(), "slz-lab-default-"));
  t.after(() => fs.rmSync(cache, { recursive: true, force: true }));
  const store = (command) => experimentStore(cache, undefined, { command });
  function write(time) {
    const report = path.join(store().dir, time + "-" + randomUUID(), "result.json");
    const result = { report, spec: { scenario: "threads.pending-question" } };
    fs.mkdirSync(path.dirname(report), { recursive: true });
    fs.writeFileSync(report, JSON.stringify(result));
    return result;
  }
  const first = write(1700000000000);
  const last = path.join(cache, "last.json");
  store("compare").publish(first);
  assert.equal(fs.existsSync(last), false);
  fs.writeFileSync(last, JSON.stringify(first));
  assert.deepEqual(store().load(), first);
  const next = write(1700000000001);
  fs.writeFileSync(last, "{");
  store("show").publish(next);
  for (let i = 2; i <= 15; i++) store("compare").publish(write(1700000000000 + i));
  assert.deepEqual(JSON.parse(fs.readFileSync(last)), next);
  assert.deepEqual(store().load(), next);
  assert.equal(fs.existsSync(first.report), false);
  assert.equal(fs.readdirSync(store().dir).length, 13);
  assert.deepEqual(listExperiments(cache), []);
  assert.throws(() => experimentStore(cache, "default").load(), /No experiment/);
});

test(
  "named WebKit reviews pin their own baselines and leave unrelated experiments and show intact",
  { skip: process.platform !== "darwin" },
  (t) => {
    const root = path.resolve(import.meta.dirname, "..");
    fs.mkdirSync(path.join(root, ".build"), { recursive: true });
    const cwd = fs.mkdtempSync(path.join(root, ".build/named-lab-check-"));
    t.after(() => fs.rmSync(cwd, { recursive: true, force: true }));
    for (const dir of ["scripts", "apps/mac-companion/src"])
      fs.cpSync(path.join(root, dir), path.join(cwd, dir), { recursive: true });
    for (const dir of [
      "packages",
      "apps/shared",
      "apps/vision-client",
      "pnpm-lock.yaml",
      "tsconfig.base.json",
      "apps/mac-companion/tsconfig.json",
      "apps/mac-companion/package.json",
      "apps/mac-companion/scripts",
      "apps/mac-companion/node_modules",
    ])
      fs.symlinkSync(path.join(root, dir), path.join(cwd, dir));

    const cache = path.join(cwd, ".build/lab");
    function lab(args, status = 0, holdFirst = false) {
      const cli = [process.execPath, "scripts/lab.mjs", ...args, "--json"];
      const lock = ["/usr/bin/lockf", "-s", "-t", "0", path.join(cache, "experiment-first.lock")];
      const [command, ...argv] = holdFirst ? [...lock, ...cli] : cli;
      const result = spawnSync(command, argv, { cwd, encoding: "utf8", timeout: 120_000 });
      assert.equal(result.status, status, result.error?.message ?? result.stderr);
      return JSON.parse(result.stdout || result.stderr);
    }
    const scenario = "threads.pending-question";
    const legacy = lab(["show", scenario, "--width", "620"]);
    const first = lab(["start", "first", scenario, "--width", "480"]);
    assert.match(lab(["probe", "actions", "--experiment", "first"], 1).error, /terminal experiment/);
    assert.match(lab(["start", "first", scenario], 1).error, /already exists/);
    assert.match(lab(["finish", "first"], 1, true).error, /busy/i);
    const second = lab(["start", "other", scenario, "--width", "820"], 0, true);
    assert.notEqual(first.report, second.report);
    assert.ok(fs.existsSync(first.previews[0].image));

    const css = path.join(cwd, "apps/mac-companion/src/thread-view/ui.css");
    const original = fs.readFileSync(css);
    const bundle = path.join(cache, "experiments/first/thread-assets/ui.js");
    const builtAt = fs.statSync(bundle).mtimeMs;
    fs.appendFileSync(css, "\n.question-send { transform: translateX(1000px) !important; }\n");
    const broken = lab(["review", "first", "--check"], 1);
    assert.equal(fs.statSync(bundle).mtimeMs, builtAt, "CSS-only reviews should reuse JS");
    assert.equal(broken.baseline.report, first.report);
    assert.equal(broken.verdict.regressions, 1);
    fs.writeFileSync(css, original);
    const fixed = lab(["review", "first", "--previous", "--check"]);
    assert.equal(fixed.baseline.report, broken.report);
    assert.equal(fixed.verdict.resolved, 1);
    assert.ok(fs.statSync(fixed.comparisons[0].image).size > 0);

    // Move the entire form. Send still fits inside the card, but part of the
    // button is now clipped by the window. The document also scrolls sideways.
    fs.appendFileSync(css, "\n.thread-question { transform: translateX(200px) !important; }\n");
    const shifted = lab(["review", "first", "--check"], 1);
    const { measurements, findings, maxViolationPx } = shifted.records[0];
    assert.equal(shifted.verdict.regressions, 1);
    assert.equal(measurements.controlOverflowPx, 0);
    assert.ok(measurements.sendPastEdgePx < 0);
    assert.ok(measurements.sendRight > measurements.viewportWidth);
    assert.ok(maxViolationPx > 0);
    for (const label of ["Question card", "Send", "Document"])
      assert.ok(
        findings.some((text) => text.includes(label)),
        label,
      );
    fs.writeFileSync(css, original);

    fs.appendFileSync(
      path.join(cwd, "apps/mac-companion/src/thread-view.ts"),
      '\ndocument.body.dataset.labTest = "rebuilt-js";\n',
    );
    const pinned = lab(["review", "first"]);
    assert.ok(fs.readFileSync(bundle, "utf8").includes("rebuilt-js"));
    assert.equal(pinned.baseline.report, first.report);
    assert.deepEqual(pinned.spec, first.spec);
    assert.equal(pinned.comparisons[0].before, first.records[0].image);

    // An unsuccessful build must leave the last published capture readable.
    fs.rmSync(path.join(cwd, "apps/mac-companion/src/thread-view.ts"));
    assert.ok(lab(["review", "first"], 1).error);
    assert.equal(lab(["inspect", "first"]).report, pinned.report);
    const inspectCard = () => lab(["inspect", "first", "--focus", "card", "--corners"]);
    const crop = inspectCard();
    assert.equal(crop.report, pinned.report);
    assert.equal(crop.focus.rendered, 1);
    assert.ok(fs.existsSync(crop.previews[0].image));
    assert.equal(inspectCard().focus.rendered, 0);
    assert.match(lab(["inspect", "first", "--focus", "unknown"], 1).error, /card/);
    assert.equal(lab(["inspect", "first", "--run", "baseline", "--width", "480"]).report, first.report);
    assert.equal(lab(["inspect", "first", "--run", "previous", "--width", "480"]).report, shifted.report);
    assert.match(lab(["inspect", "first", "--width", "820"], 1).error, /No screenshot/);
    assert.equal(lab(["experiments"]).experiments.length, 2);
    lab(["finish", "first"]);
    assert.equal(fs.existsSync(first.report), false);
    assert.equal(lab(["inspect", "other"]).report, second.report);
    assert.deepEqual(
      lab(["experiments"]).experiments.map((entry) => entry.experiment),
      ["other"],
    );
    assert.equal(JSON.parse(fs.readFileSync(path.join(cache, "last.json"))).report, legacy.report);
    assert.ok(fs.existsSync(legacy.records[0].image));
  },
);

test("preview selection drops noisy repeats without hiding visual changes or layout results", () => {
  const row = (width, changed, findings = []) => ({
    name: String(width),
    width,
    findings,
    visual: { changed },
    maxViolationPx: 0,
  });
  const baseline = { records: [row(480, false), row(600, false), row(720, false, ["overflow"])] };
  const selected = (records) =>
    choosePreviews({ experiment: "card", baseline, records }).map(({ row }) => row.width);
  assert.deepEqual(selected([row(480, false), row(600, true), row(720, false)]), [720, 600]);
  assert.deepEqual(selected([row(480, false), row(600, false, ["overlap"])]), [600]);
  assert.deepEqual(selected([row(480, false), row(600, false)]), [480]);
});

test("focused reviews pin their size without losing per-size previous images or narrowing full checks", (t) => {
  const cache = fs.mkdtempSync(path.join(os.tmpdir(), "slz-focused-"));
  t.after(() => fs.rmSync(cache, { recursive: true, force: true }));
  const store = () => experimentStore(cache, "voice");
  const { spec, startSweep } = parseCommand([
    "start",
    "voice",
    "terminal",
    "--voice",
    "countdown",
    "--text",
    "My draft",
    "--progress",
    "0.7",
    "--sweep",
  ]);
  assert.equal(startSweep, true);
  const review = (...args) => store().review(parseCommand(["review", "voice", ...args]));
  function publish(spec) {
    const s = store();
    const dir = path.join(s.dir, Date.now() + "-" + randomUUID());
    fs.mkdirSync(dir, { recursive: true });
    const report = path.join(dir, "result.json");
    const records = (spec.sizes ?? [spec.size]).map((size) => ({
      size,
      image: path.join(dir, size ?? "web"),
    }));
    const result = { spec, report, records };
    fs.writeFileSync(report, JSON.stringify(result));
    s.publish(result);
    return result;
  }
  fs.mkdirSync(store().dir, { recursive: true });
  assert.deepEqual(listExperiments(cache), []);
  const pin = publish(spec);
  const full = publish(spec);
  const focus = review("--size", "compact");
  assert.deepEqual(focus.savedRun, pin);
  assert.deepEqual(focus.uncheckedSizes, ["production", "expanded"]);
  assert.deepEqual(focus.spec, {
    scenario: "terminal.voice-countdown",
    fixture: { text: "My draft", progress: 0.7 },
    size: "compact",
  });
  const production = publish(review("--size", "production").spec);
  const compact = Array.from({ length: 9 }, () => publish(focus.spec)).at(-1);
  publish({ ...spec, action: "cancel" });
  assert.deepEqual(review().spec, spec);
  assert.deepEqual(review().savedRun, pin);
  assert.deepEqual(review("--previous", "--size", "production").savedRun, production);
  assert.deepEqual(store().inspect({ run: "review", size: "production" }), production);
  assert.deepEqual(store().inspect({ run: "previous", size: "production" }), full);
  const mixed = review("--previous").savedRun;
  assert.deepEqual(mixed.records, [compact.records[0], production.records[0], full.records[2]]);
  assert.equal(mixed.reports.production, production.report);
  assert.equal(mixed.reports.expanded, full.report);
  const done = publish(spec);
  assert.deepEqual(review("--previous").savedRun, done);
  assert.deepEqual(store().inspect({ run: "previous", size: "production" }), production);
  assert.deepEqual(store().inspect({ run: "previous", size: "expanded" }), full);
  publish(spec);
  assert.ok(!fs.existsSync(production.report) && !fs.existsSync(full.report));
  assert.throws(() => review("--size", "bogus"));
  store().finish();
  publish(focus.spec);
  assert.throws(() => review("--size", "expanded"), /pinned/);
  store().finish();
  publish({ scenario: "threads.pending-question", widths: [480] });
  assert.throws(() => review("--size", "compact"), /pinned/);
});

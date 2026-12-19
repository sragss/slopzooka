import assert from "node:assert/strict";
import test from "node:test";
import { parseCommand, scenarios, usage } from "./lab-commands.mjs";
import { summarize } from "./lab-experiments.mjs";
import {
  launcherLayout,
  launcherScenarios,
  launcherSizes,
} from "./lab-launcher.mjs";

const rect = (x, y, width, height) => ({ x, y, width, height });

// Mirror the anchor groups in ContentView. The content is deliberately taller
// than the window, with search pinned above the viewport.
function observation(section = "repos", size = "compact") {
  const loading = section.endsWith("-loading");
  section = section.replace(/-loading$/, "");
  const [width, height] = launcherSizes[size];
  const panel = (y, h) => rect(230.5, y, width - 230.5, h);
  const inset = (y, h) => rect(266.5, y, width - 302.5, h);
  const frames = {
    window: rect(0, 0, width, height),
    sidebar: rect(0, 0, 230, height),
    header: panel(0, 96),
    title: rect(266.5, 24, 128, 44),
    connection: rect(width - 236, 24, 200, 44),
  };
  const repos = ["repos", "empty", "long-names"].includes(section);
  let top = 96;
  if (repos || section === "worktrees" || section === "threads") {
    frames.controls = panel(top, 64);
    top += 64;
  }
  if (section !== "frontends") {
    frames.search = inset(top + 12, 56);
    top += 68;
  }
  frames.viewport = panel(top, height - top);
  frames.content = panel(top, height + 200);
  frames[section === "empty" ? "empty" : "row"] = inset(top + 96, 72);
  if (loading) frames.loading = frames.content;
  return { section: repos ? "repos" : section, frames };
}

test("launcher scenarios use native sizes even for the Threads list", () => {
  for (const scenario of launcherScenarios) {
    assert.ok(scenarios.includes(scenario) && usage.includes(scenario));
    const start = (...args) =>
      parseCommand(["start", "launch", scenario, ...args]).spec;
    assert.deepEqual(start(), { scenario, size: "compact" });
    assert.deepEqual(start("--sweep"), {
      scenario,
      sizes: Object.keys(launcherSizes),
    });
    assert.deepEqual(start("--sizes", "expanded,compact").sizes, [
      "expanded",
      "compact",
    ]);
    assert.throws(() => start("--widths", "480,620"));
    assert.throws(() => start("--appearance", "dark"));
    assert.throws(() => start("--sweep", "--size", "compact"));
  }
});

test("all launcher sections measure only their rendered controls and allow vertical scrolling", () => {
  for (const scenario of launcherScenarios) {
    for (const size of Object.keys(launcherSizes)) {
      const state = observation(scenario.split(".")[1], size);
      const { findings, launcher } = launcherLayout(state, scenario, size);
      assert.deepEqual(findings, []);
      assert.equal(launcher.maxViolationPt, 0);
      assert.equal(launcher.firstRowWidthPt, state.frames.row?.width);
      assert.equal(launcher.firstRowHeightPt, state.frames.row?.height);
      assert.equal(launcher.viewportHeightPt, state.frames.viewport.height);
    }
  }
});

test("loading and populated rows cannot substitute for one another", () => {
  for (const tab of ["repos", "threads", "worktrees", "running", "frontends"]) {
    assert.throws(
      () =>
        launcherLayout(
          observation(tab),
          "launcher." + tab + "-loading",
          "compact",
        ),
      /loading state/,
    );
    assert.throws(
      () =>
        launcherLayout(
          observation(tab + "-loading"),
          "launcher." + tab,
          "compact",
        ),
      /loading state/,
    );
  }
});

test("a header collision appears in the review with before and after spacing", () => {
  const scenario = "launcher.repos";
  const size = "compact";
  const state = observation();
  const record = () => ({ size, ...launcherLayout(state, scenario, size) });
  const baseline = { records: [record()] };
  const { title, connection } = state.frames;
  connection.x = title.x + title.width - 12;
  const result = {
    experiment: "launch",
    spec: { scenario },
    host: "simulator",
    records: [record()],
    baseline,
  };
  summarize(result);
  assert.equal(result.verdict.regressions, 1);
  assert.equal(result.records[0].launcher.maxViolationPt, 12);
  assert.match(result.summary, /title overlaps the connection button by 12 pt/);
  assert.match(result.summary, /header gap 129\.5 → -12 pt/);
  assert.match(result.summary, /first row 457\.5×72 pt/);
});

test("horizontal row overflow and pinned control overlap are reported independently", () => {
  const state = observation("worktrees");
  const { row, search } = state.frames;
  row.y = 495;
  row.x += 46;
  search.y -= 14;
  const { findings, launcher } = launcherLayout(
    state,
    "launcher.worktrees",
    "compact",
  );
  assert.deepEqual(findings, [
    "control bar overlaps the search field by 2 pt",
    "first visible row extends outside the viewport by 10 pt",
  ]);
  assert.equal(launcher.maxViolationPt, 10);
});

test("a displaced launcher header cannot skip a pane and cover the viewport", () => {
  const state = observation();
  for (const name of ["header", "title", "connection"])
    state.frames[name].y += 160;
  const { findings } = launcherLayout(state, "launcher.repos", "compact");
  assert.ok(findings.includes("header overlaps the viewport by 28 pt"));
});

test("launcher panes must stay in order even when their edges only touch", () => {
  const state = observation();
  for (const name of ["header", "title", "connection"])
    state.frames[name].y += 64;
  state.frames.controls.y = 0;
  const { findings } = launcherLayout(state, "launcher.repos", "compact");
  assert.match(findings.join(), /header.*below the control bar/);
});

test("the empty state must fit inside the viewport and an unrelated tab cannot satisfy a request", () => {
  const state = observation("empty");
  state.frames.empty.y = 520;
  assert.deepEqual(
    launcherLayout(state, "launcher.empty", "compact").findings,
    ["empty message extends outside the viewport by 92 pt"],
  );
  assert.throws(
    () =>
      launcherLayout(observation("running"), "launcher.frontends", "compact"),
    /did not reach frontends/,
  );
});

test("the fresh launcher must show the search field even when its rows can scroll", () => {
  for (const section of ["repos", "threads", "worktrees", "running"]) {
    const state = observation(section);
    state.frames.search.y += 12;
    assert.deepEqual(
      launcherLayout(state, "launcher." + section, "compact").findings,
      ["search field overlaps the viewport by 12 pt"],
    );
  }
});

test("stale, partial and malformed launcher observations cannot become a clean baseline", () => {
  const state = observation();
  const measure = () => launcherLayout(state, "launcher.repos", "compact");
  assert.throws(
    () => launcherLayout(state, "launcher.running", "compact"),
    /did not reach running/,
  );
  assert.throws(
    () => launcherLayout(state, "launcher.repos", "expanded"),
    /1200×800/,
  );
  state.frames.row.height = 0;
  assert.throws(measure, /invalid row/);
  state.frames.row.height = 72;
  state.frames.connection.x = Number.NaN;
  assert.throws(measure, /invalid connection/);
  state.frames.connection.x = 524;
  delete state.frames.title;
  assert.throws(measure, /invalid title/);
});

import {
  geometry,
  horizontalGap,
  round,
  verticalGap,
} from "./lab-native-layout.mjs";

const launcherTabs = [
  "launcher.repos",
  "launcher.worktrees",
  "launcher.threads",
  "launcher.running",
  "launcher.frontends",
];
export const launcherScenarios = [
  ...launcherTabs,
  ...launcherTabs.map((tab) => tab + "-loading"),
  "launcher.empty",
  "launcher.long-names",
];

export const launcherSizes = {
  compact: [760, 500],
  production: [910, 580],
  expanded: [1200, 800],
};

const labels = {
  controls: "control bar",
  search: "search field",
  connection: "connection button",
  row: "first visible row",
  empty: "empty message",
};
const label = (name) => labels[name] ?? name;

export function launcherLayout(state, scenario, size, fixture = {}) {
  if (
    !launcherScenarios.includes(scenario) ||
    !Object.hasOwn(launcherSizes, size)
  )
    throw Error("Unknown launcher scenario or size");
  const loading = scenario.endsWith("-loading");
  const section = scenario.slice("launcher.".length).replace(/-loading$/, "");
  const repos = ["repos", "empty", "long-names"].includes(section);
  const expectedTab = repos ? "repos" : section;
  if (state?.section !== expectedTab)
    throw Error(`Launcher did not reach ${expectedTab}`);

  const f = state.frames;
  if (Boolean(f?.loading) !== loading)
    throw Error("Launcher did not reach the requested loading state");
  const worktrees = section === "worktrees";
  const first = section === "empty" ? "empty" : "row";
  const panes = ["header"];
  if (repos || worktrees || section === "threads") panes.push("controls");
  if (section !== "frontends") panes.push("search");
  panes.push("viewport");
  const scrolling = ["content", first];

  const required = [
    "window",
    "sidebar",
    "title",
    "connection",
    ...panes,
    ...scrolling,
  ];
  if (loading) required.push("loading");
  const { result, report, contains } = geometry(f, required, scenario);
  const [standard, height] = launcherSizes[size];
  const width = fixture.width ?? standard;
  if (fixture.repos !== undefined && state.repos !== fixture.repos)
    throw Error("Launcher did not mount the requested repository count.");
  if (round(f.window.width) !== width || round(f.window.height) !== height)
    throw Error(
      `Expected the ${size} launcher window at ${width}×${height} pt`,
    );

  function separate(a, b, horizontal) {
    const dx = horizontalGap(f[a], f[b]),
      dy = verticalGap(f[a], f[b]);
    if (round(dx) < 0 && round(dy) < 0)
      report(`${label(a)} overlaps the ${label(b)}`, horizontal ? -dx : -dy);
    else if (!horizontal)
      report(`${label(a)} starts below the ${label(b)}`, f[a].y - f[b].y);
  }

  contains("window", "sidebar");
  for (const [i, pane] of panes.entries()) {
    contains("window", pane, label(pane));
    separate("sidebar", pane, true);
    for (const above of panes.slice(0, i)) separate(above, pane, false);
  }
  contains("header", "title");
  contains("header", "connection", label("connection"));
  separate("title", "connection", true);

  // Rows may be partially visible at either end of the scrolling list.
  for (const item of scrolling)
    contains(
      "viewport",
      item,
      label(item),
      item === "content" || item === "row",
    );

  return {
    findings: result.findings,
    launcher: {
      sidebarWidthPt: round(f.sidebar.width),
      viewportWidthPt: round(f.viewport.width),
      viewportHeightPt: round(f.viewport.height),
      headerGapPt: round(horizontalGap(f.title, f.connection)),
      ...(first === "row"
        ? {
            firstRowWidthPt: round(f.row.width),
            firstRowHeightPt: round(f.row.height),
          }
        : {}),
      maxViolationPt: result.maxViolationPt,
    },
  };
}

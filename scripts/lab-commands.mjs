import { parseArgs } from "node:util";
import { benchScenarios, nativeScenarios, nativeSizes } from "./lab-native.mjs";
import { launcherScenarios, launcherSizes } from "./lab-launcher.mjs";
import { threadScenarios } from "./lab-threads.mjs";
import { experimentName, experimentPattern } from "./lab-experiments.mjs";
import { probePoints, probeTargets } from "./lab-probe.mjs";

const voices = nativeScenarios
  .filter((s) => s.startsWith("terminal.voice-"))
  .map((s) => s.split("voice-")[1]);
export const scenarios = [...nativeScenarios, ...threadScenarios, "terminal", "codex", "launcher"];
const focusFlags = ["focus", "zoom", "corners", "overlay"];
const focusHelp =
  "Focus on a measured element (e.g. window, transcript, row, card) or x,y,width,height in screenshot pixels. Use corners for all four, zoom 1–8, overlay for a frame guide.";
export { benchScenarios };
const defaultSamples = 3;
const benchUsage = `pnpm lab bench [${benchScenarios.join("|")}] [--samples 1..6] [--settle 0..400] [--parity] [--json]`;
const defaultSize = "compact",
  defaultPoint = "center";
const appearances = ["dark", "light"];
const defaultWidths = [480, 620, 820];
const minWidth = 320,
  maxWidth = 2400,
  maxWidths = 8,
  maxIntervals = 120;
const sweepDefaults = { min: minWidth, max: 1200, step: 40 };
const savedRuns = [
  "latest",
  "baseline",
  "review",
  "previous",
  "cancel",
  ...probeTargets.flatMap((target) => probePoints.map((point) => "tap-" + target + "." + point)),
];

// Positional arguments and flags drive CLI parsing, help and MCP registration.
// Unnamed captures, Git comparisons and benchmarks are CLI-only.
const commands = {
  start: {
    args: ["experiment", "scenario"],
    flags: [
      "sweep",
      "size",
      "sizes",
      "width",
      "widths",
      "appearance",
      "min",
      "max",
      "step",
      "voice",
      "progress",
      "text",
      "repos",
      ...focusFlags,
    ],
    description: "Save a named baseline without overwriting an experiment.",
    detail: `Compose terminal with voice, synthetic text, and progress (0–1 for countdown or submit). Use codex for the window submit pulse or launcher with repos (0–100) and width (760–1400 pt). Native scenarios use size (default ${defaultSize}), sizes (${nativeSizes.join(", ")}) or sweep for all three. First simulator boot can take over a minute. Use launcher.threads for the native list. Threads documents in WebKit accept ${appearances.join(" or ")} appearance, 1–${maxWidths} distinct widths from ${minWidth} to ${maxWidth} px or sweep with min, max and step (defaults ${Object.values(sweepDefaults).join(", ")}, up to ${maxIntervals} intervals).`,
  },
  review: {
    args: ["experiment"],
    flags: ["previous", "size", ...focusFlags],
    description: "Compare against the baseline or the last review of each size.",
    detail:
      "Use size to focus on one pinned native size while editing. Omit it to verify the whole experiment.",
  },
  inspect: {
    args: ["experiment"],
    flags: ["run", "size", "width", ...focusFlags],
    description: "Read a saved result without rerunning.",
    detail:
      "Defaults to latest. Select baseline, review, previous, cancel or a probe such as tap-actions.edge. Filter by native size or WebKit screenshot width.",
    annotations: { readOnlyHint: true },
  },
  experiments: {
    tool: "list",
    description: "List saved experiments in this worktree.",
    annotations: { readOnlyHint: true },
  },
  act: {
    tool: "cancel",
    action: "cancel",
    flags: ["experiment"],
    description: "Replay dictation and trigger the mounted Cancel button.",
    detail: "Check layout before and after dismissal, an empty draft and zero delivery attempts.",
  },
  probe: {
    args: ["target"],
    flags: ["experiment", "point"],
    description: `Send simulator gaze and pinch (default ${defaultPoint}).`,
    detail: "Returns hover and post-pinch screenshots. Leaves the Mac cursor and focus alone.",
  },
  finish: {
    args: ["experiment"],
    description: "Remove the named experiment and its images.",
    annotations: { destructiveHint: true },
  },
  stop: {
    description: "Remove only this worktree's lab simulator. Keep saved experiments.",
    annotations: { destructiveHint: true },
  },
};

function helpLine([verb, { args = [], flags = [], action, description }]) {
  const positional = args.map((key) => (key === "target" ? probeTargets.join("|") : `<${key}>`));
  const options =
    verb === "start"
      ? ["[options]"]
      : flags
          .filter((key) => !focusFlags.includes(key))
          .map((key) => {
            if (key === "experiment") return action ? "[--experiment <name>]" : "--experiment <name>";
            if (key === "size") return "[--size <size>]";
            if (key === "width") return "[--width <px>]";
            if (key === "run") return "[--run latest|baseline|review|previous|cancel|tap-<target>.<point>]";
            return key === "point" ? `[--point ${probePoints.join("|")}]` : `[--${key}]`;
          });
  if (verb === "inspect") positional[0] = "[experiment]";
  if (verb !== "start" && flags.includes("focus")) options.push("[focus options]");
  const line = ["pnpm lab", verb, action, ...positional, ...options].filter(Boolean).join(" ");
  return (line.length < 48 ? line.padEnd(48) : line + "\n" + " ".repeat(48)) + "  " + description;
}

export const usage = `${Object.entries(commands).map(helpLine).join("\n")}

${benchUsage}
  Benchmark native reloads for both scenarios by default (${defaultSamples} samples each). Settle time is in ms.
  --parity compares the last fresh edit with an installed Xcode build outside the timed loop.

Compose        terminal --voice ${voices.join("|")} [--text <synthetic>]
               terminal --voice countdown|submit or codex [--progress 0..1]
               launcher [--repos 0..100] [--width 760..1400]
Focus options  start, show, review, compare or inspect [--focus <element|x,y,w,h>] [--corners] [--zoom 1..8] [--overlay]
               Inspect a saved capture without the simulator. For example, inspect voice --focus transcript --corners.

Launcher       ${launcherScenarios.join(", ")}
               ${Object.entries(launcherSizes)
                 .map(([name, bounds]) => name + " " + bounds.join("×") + " pt")
                 .join(", ")}
Terminal Lab   ${nativeScenarios.filter((s) => !launcherScenarios.includes(s)).join(", ")}
Native sizes   --size ${defaultSize} (default), --sizes compact,production or --sweep
               --sweep covers ${nativeSizes.join(", ")}
Threads WebKit ${threadScenarios.join(", ")}
               --width 480 or --widths ${defaultWidths.join(",")} (default)
               --appearance ${appearances.join("|")} (default ${appearances[0]})
               --sweep [--min ${sweepDefaults.min} --max ${sweepDefaults.max} --step ${sweepDefaults.step}] with extra probes around changes

Use --check for exit code 1 on layout findings and pnpm --silent lab ... --json for reports.
For the unnamed baseline use show <scenario> (alias run) and compare.
To compare against Git use compare <scenario> --against HEAD [options].`;

function compose(scenario, { voice, text, progress, repos, width, sizes, sweep }) {
  if (voice !== undefined && (scenario !== "terminal" || !voices.includes(voice)))
    throw Error("Choose terminal --voice " + voices.join("|") + ".");
  if (scenario === "terminal") scenario = "terminal.voice-" + (voice ?? "listening");
  if (scenario === "codex") scenario = "codex.voice-submit";
  if (scenario === "launcher") scenario = "launcher.repos";
  const fixture = {};
  if (text !== undefined) {
    if (
      !/^(terminal\.voice-(listening|partial|medium|long|countdown|submit)|codex\.voice-submit)$/.test(
        scenario,
      ) ||
      !text.trim() ||
      Buffer.byteLength(text) > 4096 ||
      text.includes("\0")
    )
      throw Error(
        "Use nonempty synthetic text up to 4096 UTF-8 bytes on a listening, countdown or submit fixture.",
      );
    fixture.text = text;
  }
  if (progress !== undefined) {
    if (
      !(scenario.endsWith(".voice-countdown") || scenario.endsWith(".voice-submit")) ||
      !/^(?:\d+|\d*\.\d+)(?:e-\d+)?$/.test(progress) ||
      +progress > 1
    )
      throw Error("Use --progress from 0 to 1 for a countdown or submit.");
    fixture.progress = +progress;
  }
  if (repos !== undefined) {
    if (scenario !== "launcher.repos" || !/^(?:0|[1-9]\d?|100)$/.test(repos))
      throw Error("Use --repos 0..100 with launcher or launcher.repos.");
    fixture.repos = +repos;
    if (!fixture.repos) scenario = "launcher.empty";
  }
  if (width !== undefined && launcherScenarios.includes(scenario)) {
    if (sizes || sweep || !/^[1-9]\d*$/.test(width) || +width < 760 || +width > 1400)
      throw Error("Choose one launcher size and a width from 760 to 1400 pt.");
    fixture.width = +width;
  }
  return Object.keys(fixture).length ? { scenario, fixture } : { scenario };
}

function specFor(scenario, settings, named) {
  if (!scenarios.includes(scenario)) throw Error("Choose a scenario from pnpm lab list.");
  const spec = compose(scenario, settings);
  scenario = spec.scenario;
  const { size, sizes, width, widths, appearance = appearances[0], sweep } = settings;
  if (!named && (sizes !== undefined || sweep))
    throw Error("Use lab start <name> <scenario> for batches and sweeps.");
  if (nativeScenarios.includes(scenario)) {
    const list = (sizes ?? size ?? defaultSize).split(",");
    if (
      Object.keys(settings).some(
        (k) =>
          !["size", "sizes", "sweep", "voice", "progress", "text", "repos"].includes(k) &&
          !(k === "width" && spec.fixture?.width),
      ) ||
      (size !== undefined && sizes !== undefined) ||
      (sweep && (size !== undefined || sizes !== undefined)) ||
      (size !== undefined && list.length > 1) ||
      new Set(list).size !== list.length ||
      list.some((s) => !nativeSizes.includes(s))
    )
      throw Error(
        `For ${scenario} choose one --size, distinct --sizes (${nativeSizes.join(",")}) or --sweep.`,
      );
    return sizes || sweep ? { ...spec, sizes: sweep ? nativeSizes : list } : { ...spec, size: list[0] };
  }
  if (
    size !== undefined ||
    sizes !== undefined ||
    !appearances.includes(appearance) ||
    (width !== undefined && widths !== undefined)
  )
    throw Error("Threads accepts --width or --widths and --appearance dark|light.");
  if (sweep) {
    const { min, max, step } = { ...sweepDefaults, ...settings };
    if (
      width !== undefined ||
      widths !== undefined ||
      ![min, max, step].every((n) => /^[1-9]\d*$/.test(n) && Number.isSafeInteger(+n)) ||
      +min < minWidth ||
      +max > maxWidth ||
      +min >= +max ||
      (+max - min) / +step > maxIntervals
    )
      throw Error(
        `Threads sweeps use --min and --max from ${minWidth} to ${maxWidth}, a positive integer --step and at most ${maxIntervals} intervals.`,
      );
    return { scenario, appearance, sweep: { min: +min, max: +max, step: +step } };
  }
  if (Object.keys(sweepDefaults).some((k) => k in settings)) throw Error("Range options require --sweep.");
  const entries = (width ?? widths ?? defaultWidths.join(",")).split(",");
  if (
    entries.length > maxWidths ||
    (width !== undefined && entries.length > 1) ||
    entries.some((w) => !/^[1-9]\d*$/.test(w) || +w < minWidth || +w > maxWidth) ||
    new Set(entries).size !== entries.length
  )
    throw Error(`Use 1–${maxWidths} distinct integer widths from ${minWidth} to ${maxWidth}.`);
  return { scenario, widths: entries.map(Number), appearance };
}

const cliOptions = {
  ...Object.fromEntries(
    Object.values(commands).flatMap(({ flags = [] }) => flags.map((key) => [key, { type: "string" }])),
  ),
  against: { type: "string" },
  samples: { type: "string" },
  settle: { type: "string" },
  parity: { type: "boolean" },
  corners: { type: "boolean" },
  overlay: { type: "boolean" },
  sweep: { type: "boolean" },
  previous: { type: "boolean" },
  check: { type: "boolean" },
  json: { type: "boolean" },
  help: { type: "boolean", short: "h" },
};

export function parseCommand(args) {
  const {
    positionals: [verb, ...pos],
    values,
  } = parseArgs({ args, allowPositionals: true, options: cliOptions });
  const { json, check, help, against, ...settings } = values;
  const command = verb === "run" ? "show" : verb;
  if (help || !command || command === "help" || command === "list") return { command: "list", json };
  const options = { command, json, check };
  if (against !== undefined) {
    if (command !== "compare" || !against.trim())
      throw Error("--against needs a Git revision and is only valid for compare.");
    options.against = against;
  }
  if (command === "bench") {
    const [scenario] = pos;
    const { samples = defaultSamples, settle, parity } = settings;
    if (
      check ||
      pos.length > 1 ||
      (scenario !== undefined && !benchScenarios.includes(scenario)) ||
      Object.keys(settings).some((key) => !["samples", "settle", "parity"].includes(key)) ||
      !/^[1-6]$/.test(samples) ||
      (settle !== undefined && (!/^(0|[1-9]\d*)$/.test(settle) || +settle > 400))
    )
      throw Error(`Use ${benchUsage}.`);
    return {
      command,
      scenario,
      samples: +samples,
      settle: settle === undefined ? undefined : +settle,
      ...(parity && { parity }),
      json,
    };
  }
  const unnamed = command === "show" || command === "compare";
  if (!unnamed && !Object.hasOwn(commands, command)) throw Error("Invalid lab command. See pnpm lab list.");
  const { args: positional = [], flags = [], action } = unnamed ? commands.start : commands[command];
  if (Object.keys(settings).some((key) => !flags.includes(key)) || (action && pos.shift() !== action))
    throw Error("Invalid lab arguments. See pnpm lab list.");
  if (focusFlags.some((key) => key in settings)) {
    const { focus = "window", zoom = settings.corners ? 3 : 1, corners = false, overlay = false } = settings;
    if (
      !/^(?:[a-zA-Z][a-zA-Z0-9.-]{0,70}|\d{1,5},\d{1,5},[1-9]\d{0,4},[1-9]\d{0,4})$/.test(focus) ||
      !/^[1-8]$/.test(zoom)
    )
      throw Error("Choose a measured element or x,y,width,height in pixels and integer zoom 1..8.");
    options.focus = { target: focus, zoom: +zoom, corners, overlay };
    for (const key of focusFlags) delete settings[key];
  }
  if (unnamed) {
    if (command === "compare" && pos.length && !against)
      throw Error("Use lab compare alone for the saved baseline or specify --against HEAD.");
    if (command === "show" || pos.length || Object.keys(settings).length)
      options.spec = specFor(pos.shift(), settings, false);
  } else {
    for (const key of positional) {
      if (key === "scenario") options.spec = specFor(pos.shift(), settings, true);
      else options[key] = pos.shift();
    }
    if (settings.sweep && options.spec?.sizes) options.startSweep = true;
    if (!options.spec) Object.assign(options, settings);
    if (options.size !== undefined && !nativeSizes.includes(options.size))
      throw Error("Choose one native size from " + nativeSizes.join(", ") + ".");
    if (command === "inspect") {
      if (options.run !== undefined && !savedRuns.includes(options.run))
        throw Error("Choose a saved run from " + savedRuns.join(", ") + ".");
      if (options.width !== undefined) {
        if (
          options.size ||
          !/^[1-9]\d*$/.test(options.width) ||
          +options.width < minWidth ||
          +options.width > maxWidth
        )
          throw Error("Inspect one native size or one captured WebKit width.");
        options.width = +options.width;
      }
    }
    if (command === "inspect" && options.experiment === undefined) {
      if (options.run && !["latest", "baseline"].includes(options.run))
        throw Error("Choose a named experiment to select a run.");
    } else if (positional.includes("experiment") || command === "probe" || settings.experiment !== undefined)
      options.experiment = experimentName(options.experiment);
    if (command === "probe") {
      options.point ??= defaultPoint;
      if (!probeTargets.includes(options.target) || !probePoints.includes(options.point))
        throw Error("Choose a known probe target and point. See pnpm lab list.");
    }
  }
  if (pos.length) throw Error("Unexpected lab arguments. See pnpm lab list.");
  return options;
}

// Only the stdio adapter loads Zod. Check combinations through the same parser
// before spawning a CLI, including when the adapter's schema accepts each field.
export function mcpTools(z) {
  const width = z.int().min(minWidth).max(maxWidth);
  const size = z.enum(nativeSizes);
  const fields = {
    experiment: z.string().regex(experimentPattern),
    scenario: z.enum(scenarios),
    target: z.enum(probeTargets),
    voice: z.enum(voices).optional(),
    text: z.string().max(4096).optional(),
    progress: z.number().min(0).max(1).optional(),
    repos: z.int().min(0).max(100).optional(),
    focus: z.string().max(71).optional(),
    zoom: z.int().min(1).max(8).optional(),
    corners: z.boolean().optional(),
    overlay: z.boolean().optional(),
    run: z.enum(savedRuns).optional(),
    point: z.enum(probePoints).optional(),
    size: size.optional(),
    sizes: z.array(size).min(1).max(nativeSizes.length).optional(),
    width: width.optional(),
    widths: z.array(width).min(1).max(maxWidths).optional(),
    appearance: z.enum(appearances).optional(),
    sweep: z.boolean().optional(),
    previous: z.boolean().optional(),
    min: width.optional(),
    max: width.optional(),
    step: z.int().positive().optional(),
  };
  return Object.entries(commands).map(
    ([verb, { args = [], flags = [], action, tool, description, detail, annotations }]) => ({
      name: "lab_" + (tool ?? verb),
      description: [description, detail, flags.includes("focus") && focusHelp].filter(Boolean).join(" "),
      annotations: { openWorldHint: false, destructiveHint: false, ...annotations },
      inputSchema: z.strictObject(Object.fromEntries([...args, ...flags].map((key) => [key, fields[key]]))),
      argv(input) {
        const argv = [verb, ...(action ? [action] : []), ...args.map((key) => input[key])];
        for (const key of flags) {
          const value = input[key];
          if (value === undefined || value === false) continue;
          if (key === "text") {
            argv.push("--text=" + value);
            continue;
          }
          argv.push("--" + key);
          if (value !== true) argv.push(String(value));
        }
        parseCommand(argv);
        return argv;
      },
    }),
  );
}

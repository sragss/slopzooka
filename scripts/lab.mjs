import { execFileSync, spawnSync } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { nativeScenarios, nativeSizes, runNativeBatch, stopNative } from "./lab-native.mjs";
import { differences, render } from "./lab-images.mjs";
import { focusCapture, focusTargets } from "./lab-focus.mjs";
import { runThreads, sweepThreads } from "./lab-threads.mjs";
import { parseCommand, scenarios, usage } from "./lab-commands.mjs";
import {
  experimentStore,
  experimentSummary,
  listExperiments,
  choosePreviews,
  summarize,
  snapshot,
} from "./lab-experiments.mjs";

export { parseCommand };

const root = path.resolve(import.meta.dirname, "..");
const cache = path.join(root, ".build/lab");
// Only a child of the benchmark holding this worktree's simulator lock uses
// the disposable copy. Keep the simulator and comparison binary warm.
const benchmark =
  process.env.SLZ_LAB_NATIVE_LOCK === path.join(cache, "simulator.lock")
    ? JSON.parse(process.env.SLZ_LAB_BENCH ?? "null")
    : null;
const workspace = benchmark ? path.join(cache, "bench") : cache;

function git(...args) {
  return execFileSync("git", args, { cwd: root, encoding: "utf8", timeout: 15000 }).trim();
}

const threadPath = "apps/mac-companion/public/thread";
const labPath = "prototypes/terminal-controls";
const nativeInputs = [labPath, "apps/shared", "apps/vision-client/SlopZooka/SlopZooka"];
function revisionRoot(commit, native) {
  const dir = path.join(cache, "reference", native ? "native" : "threads");
  const marker = path.join(dir, ".revision");
  if (!fs.existsSync(marker) || fs.readFileSync(marker, "utf8") !== commit) {
    fs.rmSync(dir, { recursive: true, force: true });
    fs.mkdirSync(dir, { recursive: true });
    const files = native ? nativeInputs : [threadPath];
    const archive = path.join(dir, "source.tar");
    git("archive", "-o", archive, commit, "--", ...files);
    execFileSync("tar", ["-xf", archive], { cwd: dir });
    fs.unlinkSync(archive);
    fs.writeFileSync(marker, commit);
  }
  if (native && !fs.existsSync(path.join(dir, labPath, "TerminalLab/LabControl.swift")))
    throw Error(
      "This revision predates Terminal Lab automation. Capture with lab show before editing, then use lab compare.",
    );
  return dir;
}

async function capture(spec, output, store, { against, pinned, startSweep } = {}) {
  const native = nativeScenarios.includes(spec.scenario);
  const commit = git("rev-parse", "--verify", "--end-of-options", (against ?? "HEAD") + "^{commit}");
  const source = against ? revisionRoot(commit, native) : root;
  const launcher = spec.scenario.startsWith("launcher.");
  if (
    launcher &&
    against &&
    !fs.existsSync(path.join(source, labPath, "LauncherLab/LauncherLabWindow.swift"))
  )
    throw Error("This revision predates launcher automation. Capture a named experiment before editing.");
  const start = performance.now();
  fs.mkdirSync(output, { recursive: true });
  let records, samples;
  if (native) {
    // End the initial sweep in compact so the first focused edit can
    // reuse the mounted window. Preserve the pinned order for reviews.
    const sizes = spec.sizes ?? [spec.size];
    records = await runNativeBatch({
      ...spec,
      sizes: startSweep ? [...sizes].reverse() : sizes,
      root: benchmark ? path.join(workspace, "source") : source,
      benchmark,
      output,
      cache,
      baseline: Boolean(against),
    });
  } else {
    const assets = against ? path.join(source, threadPath) : path.join(store.dir, "thread-assets");
    if (!against) {
      // Build with the shipping bundler without touching the checked-in public/ tree.
      execFileSync(process.execPath, ["scripts/build-web.mjs", "--thread-output", assets], {
        cwd: path.join(root, "apps/mac-companion"),
        timeout: 60000,
        stdio: "pipe",
      });
    }
    const hash = createHash("sha256");
    for (const file of fs.readdirSync(assets).sort())
      hash.update(file).update(fs.readFileSync(path.join(assets, file)));
    const sourceHash = hash.digest("hex");
    const options = { ...spec, root, output, cache, assets };
    if (spec.sweep) {
      ({ records, samples } = await sweepThreads({
        ...options,
        widths: pinned?.records.map((r) => r.width),
        probeWidths: pinned?.samples?.map((r) => r.width),
      }));
    } else records = await runThreads(options);
    for (const record of records) record.sourceHash = sourceHash;
  }
  return {
    spec,
    host: native ? "visionOS Simulator" : "macOS WebKit",
    fixtures: launcher
      ? ["launcher catalog", "Mac services", "window gateway"]
      : native
        ? ["terminal", "speech"]
        : ["Threads bridge"],
    commit,
    source: against ?? "working tree",
    records,
    samples,
    captureMs: Math.round(performance.now() - start),
  };
}

export function pairCaptures(baseline, result, output, previous = false) {
  return choosePreviews({ ...result, baseline }).map(({ row, old }) => {
    const image = path.join(output, row.name + (old ? "-comparison" : "-preview") + ".png");
    const side = old
      ? previous
        ? "previous → current"
        : "baseline → current"
      : baseline
        ? "current only"
        : "capture";
    return {
      name: row.name,
      label: row.name + " · " + side,
      detail: row.visual?.detail,
      hoverImage: row.probe?.hoverImage,
      image,
      before: old?.image,
      after: row.image,
      beforeFindings: old?.findings,
      afterFindings: row.findings,
      // Session actions extends left and below the compact window.
      // Preserve the whole frame when a popover is visible.
      terminalWidth: row.state?.menuVisible ? 0 : row.state?.frames.window.width,
    };
  });
}

function prepareReview(result, options, output) {
  summarize(result);
  // The CLI's show/run and act commands already have full-size PNGs.
  if (!result.experiment && !result.baseline) {
    result.previews = result.records.map(({ name, image }) => ({ label: name, image }));
    return;
  }
  // Sweeps need differences before ranking. For a single pair, decode the
  // full-resolution images only once for both measurement and rendering.
  const { baseline, records } = result;
  const named = Boolean(result.experiment);
  const measure = named && baseline && records.length === 1;
  if (named && baseline && !measure) {
    const before = new Map(baseline.records.map((row) => [row.name, row.image]));
    const matched = records.filter((row) => before.has(row.name));
    const diffs = differences(
      cache,
      matched.map((row) => [before.get(row.name), row.image]),
    );
    matched.forEach((row, i) => (row.visual = diffs[i]));
  }
  const jobs = pairCaptures(baseline, result, output, options.previous);
  const visual = render(cache, jobs, named, measure && jobs[0]?.before);
  if (visual) {
    records[0].visual = visual;
    jobs[0].detail = visual.detail;
  }
  result.previews = jobs.flatMap((job) => {
    const { name, image, hoverImage, detailImage } = job;
    if (hoverImage)
      return [
        { group: name, image: hoverImage, label: name + " · rest → hover" },
        { group: name, image, label: name + " · after tap" },
      ];
    if (records.find((row) => row.name === name)?.visual?.changed === false)
      job.label += " · no visible change";
    const previews = [{ image, label: job.label }];
    if (detailImage) {
      const [x, y, width, height] = job.detail;
      previews.push({
        image: detailImage,
        label: `${name} · magnified change · ${width}×${height} px at (${x}, ${y})`,
      });
    }
    return previews;
  });
  if (result.baseline) result.comparisons = jobs.filter((j) => j.before);
}

function inspect(store, options) {
  const result = store.inspect(options);
  const dimension = options.size ?? options.width;
  if (dimension === undefined) return result;
  const row = result.records.find((r) => (r.size ?? r.width) === dimension);
  if (!row) throw Error("No screenshot at " + dimension + " in this run. Choose a captured size or width.");
  const selected = {
    ...result,
    records: [row],
    samples: undefined,
    comparisons: result.comparisons?.filter((j) => j.name === row.name),
    previews: result.previews.filter((p) => p.label.startsWith(row.name + " · ")),
  };
  summarize(selected);
  if (result.verdict)
    selected.summary +=
      "\nOriginal run · " + result.verdict.failing + " of " + result.verdict.checked + " failing";
  if (!options.focus && !selected.previews.length) {
    // A capture omitted from the ranked previews still has its raw PNG.
    // An older --previous reference may have already aged out of the store.
    const dir = path.dirname(result.report);
    if (path.dirname(dir) !== store.dir) throw Error("Saved report is outside this experiment.");
    const prior = result.baseline?.records.find((r) => r.name === row.name)?.image;
    const before = prior && fs.existsSync(prior) ? prior : undefined;
    const image = path.join(dir, "inspect-" + dimension + (before ? "-pair.png" : ".png"));
    const job = { image, before, after: row.image, terminalWidth: row.state?.frames.window.width };
    if (!fs.existsSync(image)) render(cache, [job], true);
    const label = row.name + (before ? " · saved comparison" : " · saved capture");
    selected.previews = [{ image, label }];
    if (before) selected.comparisons = [{ ...job, name: row.name, label }];
  }
  return selected;
}

async function execute(options, store, savedRun) {
  const { command, against, experiment } = options;
  const start = performance.now();
  const spec = { ...(options.spec ?? savedRun.spec) };
  // A replay must never inherit spatial input from a saved report.
  if (spec.action || spec.point) throw Error("A lab action cannot be used as a baseline.");
  if (command === "act" || command === "probe") {
    if (!nativeScenarios.includes(spec.scenario) || !spec.scenario.startsWith("terminal."))
      throw Error("Choose a terminal experiment for this action.");
    if (options.target !== "actions" && !savedRun.records[0]?.state?.canCancel)
      throw Error("Show a cancellable terminal dictation first.");
    spec.action = command === "act" ? "cancel" : "tap-" + options.target;
    if (command === "probe") spec.point = options.point;
  }
  if (
    !options.json &&
    nativeScenarios.includes(spec.scenario) &&
    !fs.existsSync(path.join(cache, "native-device.json"))
  )
    console.error("Starting this worktree’s simulator. First launch can take over a minute.");
  const output = path.join(store.dir, Date.now() + "-" + randomUUID());
  const report = path.join(output, "result.json");
  try {
    const baseline = against
      ? await capture(spec, path.join(output, "reference"), store, { against })
      : savedRun;
    const { startSweep } = options;
    const result = {
      experiment,
      report,
      ...(await capture(spec, output, store, { pinned: baseline, startSweep })),
    };
    if (options.uncheckedSizes?.length) result.uncheckedSizes = options.uncheckedSizes;
    if (command === "review" || command === "compare") result.baseline = snapshot(baseline);
    const captured = performance.now();
    prepareReview(result, options, output);
    result.renderMs = Math.round(performance.now() - captured);
    result.elapsedMs = Math.round(performance.now() - start);
    result.summary += "\nCapture " + result.captureMs + " ms · previews " + result.renderMs + " ms";
    fs.writeFileSync(report, JSON.stringify(result, null, 2));
    store.publish(result);
    return result;
  } catch (error) {
    fs.rmSync(output, { recursive: true, force: true });
    throw error;
  }
}

function print(result) {
  if ("stopped" in result) {
    console.log(result.stopped ? "Removed the lab simulator." : "No lab simulator to remove.");
    return;
  }
  console.log(result.summary);
  for (const { image, label } of result.previews ?? []) console.log(label, image);
  if (result.report) console.log("Measurements", result.report);
}

// Lock a single experiment for atomic publication. A second, independent
// lock protects the one worktree-owned simulator even across experiments.
function lock(name, args) {
  const file = path.join(cache, name + ".lock");
  const envKey = name === "simulator" ? "SLZ_LAB_NATIVE_LOCK" : "SLZ_LAB_LOCK";
  if (process.env[envKey] === file) return true;
  fs.mkdirSync(cache, { recursive: true });
  const child = spawnSync(
    "/usr/bin/lockf",
    ["-s", "-t", "0", file, process.execPath, import.meta.filename, ...args],
    {
      stdio: "inherit",
      env: { ...process.env, [envKey]: file },
    },
  );
  if (child.error) throw child.error;
  if (child.status === 75) throw Error("Lab is busy (" + name + "). Retry when the active capture finishes.");
  process.exitCode = child.status ?? 1;
  return false;
}

async function main(args) {
  const options = parseCommand(args);
  const { command, experiment } = options;
  if (command === "list") {
    console.log(options.json ? JSON.stringify({ scenarios, nativeSizes }) : usage);
    return;
  }
  if (process.platform !== "darwin") throw Error("Captures require macOS and Xcode.");
  let result;
  if (command === "experiments") {
    const experiments = listExperiments(cache);
    result = { summary: experimentSummary(experiments), experiments };
  } else if (command === "bench") {
    if (!lock("simulator", args)) return;
    const { runBench } = await import("./lab-bench.mjs");
    result = await runBench(options, { root, cache, nativeInputs, cli: import.meta.filename });
    if (result.failures) process.exitCode = 1;
  } else if (command === "stop") {
    if (!lock("simulator", args)) return;
    result = await stopNative({ cache });
  } else {
    if (!lock(experiment ? "experiment-" + experiment : "default", args)) return;
    const store = experimentStore(workspace, experiment, options);
    if (command === "finish") result = store.finish();
    else if (command === "inspect") result = inspect(store, options);
    else {
      if (command === "start") store.ensureNew();
      const { savedRun, ...selection } =
        command === "review" ? store.review(options) : { savedRun: options.spec ? undefined : store.load() };
      if (nativeScenarios.includes((options.spec ?? savedRun.spec).scenario) && !lock("simulator", args))
        return;
      result = await execute({ ...options, ...selection }, store, savedRun);
    }
    if (result.records) {
      result.targets = focusTargets(result.records);
      if (options.focus) {
        try {
          result = focusCapture(cache, store.dir, result, options.focus);
        } catch (error) {
          throw Error(error.message + " The original capture remains available at " + result.report);
        }
      } else {
        result.summary += "\nFocus on " + result.targets.join(", ");
      }
    }
  }
  if (options.json) console.log(JSON.stringify(result));
  else print(result);
  if (options.check && (result.samples ?? result.records)?.some((r) => r.findings.length))
    process.exitCode = 1;
}

if (process.argv[1] === import.meta.filename) {
  main(process.argv.slice(2)).catch((error) => {
    console.error(process.argv.includes("--json") ? JSON.stringify({ error: error.message }) : error.message);
    process.exitCode = 1;
  });
}

import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { benchScenarios, captureDelay } from "./lab-native.mjs";
import { differences } from "./lab-images.mjs";

const cases = {
  "terminal.voice-long": {
    file: "TerminalVoiceControls.swift",
    pattern: /private let inset: CGFloat = (\d+)/g,
    measure: (f) => (f.transcript.width - f.transcriptViewport.width) / 2,
  },
  "launcher.repos": {
    file: "ContentView.swift",
    pattern: /\.frame\(width: (\d+)\)(?=\s*$)/gm,
    measure: (f) => f.sidebar.width,
  },
};

export function editPlan(scenario, text) {
  const { pattern } = cases[scenario];
  const matches = [...text.matchAll(pattern)];
  if (matches.length !== 1) throw Error("Expected one benchmark dimension in " + cases[scenario].file);
  const [, value] = matches[0];
  return {
    base: Number(value),
    edit: (n) => text.replace(pattern, (needle) => needle.replace(value, String(n))),
  };
}

// A fast result only counts if the intended edit reached both the measured
// view and the compositor, via the intended compilation path.
export function checkSample(kind, row, expected, late, settle) {
  const t = row.timings;
  if (t.buildMs || t.reloadFallback || t.launchMs) return "unexpected relaunch";
  if (kind === "fresh" && (!t.moduleBuildMs || t.moduleCacheHit)) return "expected fresh compile";
  if ((kind === "cached" || kind === "undo") && !t.moduleCacheHit) return "expected cached module";
  if (kind === "unchanged" && t.moduleBuildMs !== undefined) return "expected unchanged replay";
  const request = { scenario: row.scenario, sizes: ["compact"], benchmark: { settle } };
  if (t.requestedSettleMs !== captureDelay(request, true, kind !== "unchanged"))
    return "unexpected compositor wait";
  const actual = cases[row.scenario].measure(row.state.frames);
  if (!(Math.abs(actual - expected) < 0.01)) return `expected ${expected} pt, got ${actual} pt`;
  if (row.visual?.changed !== (kind !== "undo")) return "unexpected image compared with original";
  if (late.changed) return "frame changed after capture";
}

function median(values) {
  const ordered = values.toSorted((a, b) => a - b);
  const mid = Math.floor(ordered.length / 2);
  return (ordered[mid] + ordered[Math.floor((ordered.length - 1) / 2)]) / 2;
}

// A stable screenshot can still show the wrong SwiftUI layout. Check the
// installed app independently, including frames unrelated to the edited inset.
export function checkParity(hot, installed, visual) {
  const t = installed.timings;
  if (!t.buildMs || !t.installMs || !t.launchMs || t.moduleBuildMs !== undefined || installed.revision)
    return "expected a fresh Xcode build, install and launch";
  if (!hot.timings.moduleBuildMs || hot.timings.moduleCacheHit || hot.timings.launchMs || !hot.revision)
    return "expected a fresh SwiftUI reload";
  if (
    !hot.sourceHash ||
    hot.sourceHash !== installed.sourceHash ||
    hot.scenario !== installed.scenario ||
    hot.size !== installed.size ||
    hot.simulator.udid !== installed.simulator.udid ||
    hot.simulator.runtime !== installed.simulator.runtime
  )
    return "parity inputs changed";
  const a = hot.state.frames,
    b = installed.state.frames;
  if (!a.window || !b.window) return "missing window geometry";
  for (const key of new Set([...Object.keys(a), ...Object.keys(b)])) {
    for (const field of ["x", "y", "width", "height"]) {
      const left = a[key]?.[field],
        right = b[key]?.[field];
      if (!(Math.abs(left - right) < 0.01)) return `${key}.${field} differs (${left} vs ${right})`;
    }
  }
  if (visual.changed) return "hot reload and installed screenshots differ";
}

export async function runBench(
  { scenario, samples, settle, parity, json },
  { root, cache, nativeInputs, cli },
) {
  if (process.env.SLZ_LAB_RELOAD === "0") throw Error("Lab benchmarks require SwiftUI reloads.");
  const dir = path.join(cache, "bench");
  const source = path.join(dir, "source");
  const captures = path.join(dir, "experiments");
  const report = path.join(dir, Date.now() + ".json");
  const rows = [],
    lines = [],
    sources = {};
  // Never write into an editor's buffers. Use this checkout's exact inputs,
  // including uncommitted edits, and a separate Xcode Swift file list.
  for (const folder of [source, captures]) fs.rmSync(folder, { recursive: true, force: true });
  for (const input of nativeInputs)
    fs.cpSync(path.join(root, input), path.join(source, input), { recursive: true, dereference: true });

  function run(args, benchmark = {}) {
    const start = performance.now();
    const child = spawnSync(process.execPath, [cli, ...args, "--check", "--json"], {
      env: {
        ...process.env,
        SLZ_LAB_BENCH: JSON.stringify(benchmark),
        ...(benchmark.installed && { SLZ_LAB_RELOAD: "0" }),
      },
      timeout: 360000,
      encoding: "utf8",
      maxBuffer: 8 * 1024 * 1024,
    });
    const wallMs = Math.round(performance.now() - start);
    if (child.error) throw child.error;
    // --check intentionally returns valid captures with status 1 on layout
    // findings. Preserve the failing row and everything measured before it.
    const data = child.stdout && JSON.parse(child.stdout);
    const failure = data?.records?.find((r) => r.findings?.length);
    if (failure) throw Object.assign(Error(failure.findings.join(", ")), { failure, wallMs });
    if (child.status !== 0 || !data) {
      let message;
      try {
        message = JSON.parse(child.stderr.trim().split("\n").at(-1)).error;
      } catch {}
      throw Error(message || "Lab command failed during " + args[0]);
    }
    return { wallMs, ...data };
  }

  function evidence(prefix, images) {
    const paths = {};
    for (const [label, image] of Object.entries(images)) {
      if (!image) continue;
      const file = report.slice(0, -5) + "-" + prefix + "-" + label + ".png";
      fs.copyFileSync(image, file);
      paths[label + "Image"] = file;
    }
    return paths;
  }

  let reset = true;
  for (const name of scenario ? [scenario] : benchScenarios) {
    if (!json && process.stderr.isTTY) console.error("Benchmarking " + name + "…");
    lines.push(name + " · compact · " + samples + " samples per operation");
    const key = name.split(".")[0];
    let operation = "baseline",
      iteration = 0;
    try {
      const file = path.join(source, "apps/vision-client/SlopZooka/SlopZooka", cases[name].file);
      const original = fs.readFileSync(file, "utf8");
      const { base, edit } = editPlan(name, original);
      const pin = run(["start", key, name], { reset });
      sources[name] = { commit: pin.commit, sourceHash: pin.records[0].sourceHash };
      reset = false;
      const { udid, runtime } = pin.records[0].simulator;
      let latest = pin.report,
        fresh;
      for (let i = 1; i <= samples; i++) {
        iteration = i;
        operation = "inspect";
        const inspection = run(["inspect", key]);
        if (inspection.report !== latest) throw Error("Inspect returned a stale capture.");
        rows.push({ scenario: name, kind: "inspect", wallMs: inspection.wallMs });
        for (const kind of ["fresh", "undo", "cached", "unchanged"]) {
          operation = kind;
          const expected = kind === "undo" ? base : base + i;
          if (kind !== "unchanged") fs.writeFileSync(file, kind === "undo" ? original : edit(expected));
          const {
            wallMs,
            records: [row],
            report: saved,
            renderMs,
          } = run(["review", key], { settle });
          latest = saved;
          if (row.simulator.udid !== udid) throw Error("Benchmark simulator changed.");
          if (kind === "fresh") fresh = row;
          // Verify the same mounted frame with a second screenshot, outside
          // the timed command. The parent keeps the simulator lock throughout.
          await sleep(400);
          const reference = path.join(dir, "late.png");
          execFileSync("xcrun", ["simctl", "io", udid, "screenshot", reference], {
            stdio: "pipe",
            timeout: 30000,
          });
          const replay = kind === "cached" || kind === "unchanged";
          const [late, restored] = differences(cache, [
            [row.image, reference],
            ...(replay ? [[row.image, fresh.image]] : []),
          ]);
          const issue =
            checkSample(kind, row, expected, late, settle) ??
            (restored?.changed ? "edited frame did not reproduce" : undefined);
          const actual = cases[name].measure(row.state.frames);
          const { moduleBuildMs, requestedSettleMs, settleMs, screenshotMs, readyMs } = row.timings;
          const sample = {
            scenario: name,
            iteration,
            runtime,
            kind,
            wallMs,
            moduleBuildMs,
            requestedSettleMs,
            settleMs,
            screenshotMs,
            readyMs,
            renderMs,
            expected,
            actual,
            visual: row.visual,
            late,
            restored,
            issue,
          };
          if (issue) {
            const images = { early: row.image };
            if (late.changed) images.late = reference;
            if (restored?.changed) images.fresh = fresh.image;
            if (row.visual?.changed !== (kind !== "undo")) images.baseline = pin.records[0].image;
            Object.assign(sample, evidence(key + "-" + kind + "-" + i, images));
            lines.push(kind + " " + i + " · " + issue);
          }
          rows.push(sample);
        }
      }
      if (parity) {
        operation = "parity";
        const {
          records: [installed],
        } = run(["review", key], { reset: true, installed: true });
        const [visual] = differences(cache, [[fresh.image, installed.image]]);
        const issue = checkParity(fresh, installed, visual);
        const sample = {
          scenario: name,
          kind: "parity",
          runtime,
          sourceHash: fresh.sourceHash,
          frames: Object.keys(fresh.state.frames).length,
          visual,
          issue,
        };
        if (issue) Object.assign(sample, evidence(key, { hot: fresh.image, installed: installed.image }));
        rows.push(sample);
        lines.push(
          "Installed build · " + (issue ?? sample.frames + " frames and screenshot match hot reload"),
        );
      }
    } catch (error) {
      const issue = String(error.message).slice(0, 2048);
      const failure = { scenario: name, kind: operation, iteration, issue, wallMs: error.wallMs };
      if (error.failure) {
        failure.findings = error.failure.findings;
        Object.assign(
          failure,
          evidence(key + "-" + operation + "-" + iteration, { layout: error.failure.image }),
        );
      }
      rows.push(failure);
      lines.push(operation + " · " + issue);
      reset = true;
    }
    const group = rows.filter((r) => r.scenario === name);
    for (const kind of ["fresh", "undo", "cached", "unchanged", "inspect"]) {
      const times = group.filter((r) => r.kind === kind && !r.issue).map((r) => r.wallMs);
      if (!times.length) {
        lines.push(kind + " · no valid samples");
        continue;
      }
      lines.push(
        kind +
          " · median " +
          median(times) +
          " ms · range " +
          Math.min(...times) +
          "–" +
          Math.max(...times) +
          " ms",
      );
    }
  }
  const failures = rows.filter((r) => r.issue).length;
  const summary = failures
    ? failures + " invalid samples · see report"
    : "All geometry and late-frame checks passed.";
  const result = { summary: [...lines, summary].join("\n"), report, settle, parity, failures, sources, rows };
  fs.writeFileSync(report, JSON.stringify(result, null, 2));
  fs.rmSync(captures, { recursive: true, force: true });
  fs.rmSync(path.join(dir, "late.png"), { force: true });
  return result;
}

import fs from "node:fs";
import path from "node:path";
import { threadLayout } from "./lab-thread-layout.mjs";

const read = (file) => JSON.parse(fs.readFileSync(file, "utf8"));

export const experimentPattern = /^[a-z][a-z0-9-]{0,47}$/;

export function experimentName(name) {
  if (typeof name !== "string" || !experimentPattern.test(name))
    throw Error(
      "Use a 1–48 character experiment name starting with a lowercase letter, with lowercase letters, digits or dashes.",
    );
  return name;
}

export function listExperiments(cache) {
  const parent = path.join(cache, "experiments");
  if (!fs.existsSync(parent)) return [];
  return fs
    .readdirSync(parent, { withFileTypes: true })
    .filter((d) => d.isDirectory() && experimentPattern.test(d.name))
    .flatMap(({ name }) => {
      try {
        const store = experimentStore(cache, name);
        const index = store.index();
        if (!index) return [];
        const { history, spec, actions, latest } = index;
        const updated = new Date(Number(latest.slice(0, 13))).toISOString();
        const { verdict, uncheckedSizes } = store.latest();
        const run =
          Object.keys(actions).find((key) => actions[key] === latest) ??
          (history.length === 1 ? "baseline" : "review");
        let bytes = 0;
        for (const file of fs.readdirSync(store.dir, { recursive: true, withFileTypes: true }))
          if (file.isFile()) bytes += fs.statSync(path.join(file.parentPath, file.name)).size;
        return [
          {
            experiment: name,
            spec,
            history,
            actions: Object.keys(actions),
            updated,
            run,
            verdict,
            uncheckedSizes,
            bytes,
          },
        ];
      } catch (error) {
        // An experiment is published atomically only after its first capture.
        if (error.code !== "ENOENT") throw error;
        return [];
      }
    });
}

export function experimentSummary(experiments) {
  const mb = (bytes) => (bytes / 1048576).toFixed(1) + " MiB";
  if (!experiments.length) return "No saved experiments.";
  const lines = experiments
    .toSorted((a, b) => b.updated.localeCompare(a.updated))
    .map((item) => {
      const { experiment, spec, history, actions, updated, verdict, bytes } = item;
      const status = verdict ? verdict.failing + "/" + verdict.checked + " failing" : "unknown";
      const saved = history.length + actions.length;
      return [
        experiment,
        spec.scenario,
        item.run + (item.uncheckedSizes?.length ? " (partial)" : ""),
        status,
        saved + " saved",
        updated.slice(0, 16) + "Z",
        mb(bytes),
      ].join(" · ");
    });
  return [
    experiments.length + " experiments · " + mb(experiments.reduce((n, e) => n + e.bytes, 0)),
    ...lines,
  ].join("\n");
}

// Both interfaces pin one baseline. Only ordinary reviews advance --previous.
// The old unnamed slot keeps its location so an existing show can still be compared.
const runID = /^\d{13}-[a-f0-9-]{36}$/;
const entry = ({ report, commit, verdict, spec }) => ({
  id: path.basename(path.dirname(report)),
  report,
  commit,
  verdict,
  ...(spec?.size && { size: spec.size }),
});

export function experimentStore(cache, name, { command } = {}) {
  const named = name !== undefined;
  const dir = named ? path.join(cache, "experiments", experimentName(name)) : path.join(cache, "runs");
  const index = named ? path.join(dir, "index.json") : path.join(cache, "last.json");
  const replace = !named && command === "show";
  const current = !replace && fs.existsSync(index) ? read(index) : {};
  // The unnamed slot stores its pinned report directly. Earlier named
  // experiments tracked only one Cancel and didn't record publication order.
  const history = current.history ?? (current.report ? [entry(current)] : []);
  const actions = current.actions ?? (current.action ? { cancel: current.action } : {});
  const latest =
    current.latest ?? [history.at(-1)?.id, ...Object.values(actions)].filter(Boolean).sort().at(-1);
  // Older entries and full sweeps always covered the pinned spec.
  const reviewsFor = (size) => history.slice(1).filter((r) => !size || !r.size || r.size === size);
  const lastFor = (size) => reviewsFor(size).at(-1) ?? history[0];
  function requireBaseline() {
    if (history.length) return history[0];
    if (!named) throw Error("No baseline in this worktree. Run pnpm lab show <scenario> first.");
    throw Error(`No experiment named ${name}. Use pnpm lab experiments or pnpm lab start.`);
  }
  function reportFor(id) {
    if (!runID.test(id)) throw Error("Invalid lab capture ID.");
    return read(path.join(dir, id, "result.json"));
  }
  return {
    dir,
    index() {
      if (!history.length) return;
      return { history, spec: current.spec ?? this.load().spec, actions, latest };
    },
    load(previous = false) {
      const baseline = requireBaseline();
      return reportFor(previous ? history.at(-1).id : baseline.id);
    },
    review({ size, previous }) {
      const pin = this.load();
      const { spec } = pin;
      const sizes = spec.sizes ?? (spec.size ? [spec.size] : []);
      if (size && !sizes.includes(size)) throw Error("Choose a native size pinned by this experiment.");
      const requested = size ? [size] : sizes;
      const { sizes: _sizes, ...single } = spec;
      const options = {
        spec: size ? { ...single, size } : spec,
        uncheckedSizes: sizes.filter((s) => !requested.includes(s)),
      };
      if (!previous) return { ...options, savedRun: pin };
      if (!sizes.length) return { ...options, savedRun: this.load(true) };
      const ids = new Set(requested.map((s) => lastFor(s).id));
      if (ids.size === 1) return { ...options, savedRun: reportFor(lastFor(requested[0]).id) };
      const runs = new Map([...ids].map((id) => [id, reportFor(id)]));
      // A full review after focused edits may need several previous runs.
      // Preserve each reference's provenance instead of assigning one commit.
      const reports = {};
      const records = requested.map((s) => {
        const run = runs.get(lastFor(s).id);
        reports[s] = run.report;
        return run.records.find((r) => r.size === s);
      });
      return { ...options, savedRun: { spec, records, reports } };
    },
    latest() {
      requireBaseline();
      return reportFor(latest);
    },
    inspect({ run = "latest", size }) {
      const pin = requireBaseline();
      if (run === "latest") return this.latest();
      if (run === "baseline") return reportFor(pin.id);
      const reviews = reviewsFor(size);
      let id;
      if (run === "review") id = reviews.at(-1)?.id;
      else if (run === "previous" && reviews.length) id = reviews.at(-2)?.id ?? pin.id;
      else id = actions[run];
      if (!id) throw Error("No saved " + run + " for " + name + ". See pnpm lab experiments.");
      return reportFor(id);
    },
    ensureNew() {
      if (history.length) throw Error(`Experiment ${name} already exists. Use review, a new name or finish.`);
    },
    finish() {
      if (!named) throw Error("Choose a named experiment to finish.");
      requireBaseline();
      fs.rmSync(dir, { recursive: true, force: true });
      return { summary: `Finished ${name} and removed its local captures.` };
    },
    publish(result) {
      const item = entry(result);
      const spec = named && history.length ? (current.spec ?? this.load().spec) : result.spec;
      if (named) {
        const { action, point } = result.spec;
        if (action) actions[point ? action + "." + point : action] = item.id;
        else history.push(item);
        if (history.length > 7) {
          // Both inspect --run previous and review --previous must still
          // have the right image after a long sequence at a different size.
          const keep = new Set((spec.sizes ?? []).flatMap((s) => reviewsFor(s).slice(-2)));
          for (let i = history.length - 7; i > 0; i--) if (!keep.has(history[i])) history.splice(i, 1);
        }
      }
      // "show" alone replaces last.json. Comparing against Git needs no baseline.
      if (named || replace) {
        const next = named ? { spec, history, actions, latest: item.id } : result;
        fs.writeFileSync(index + ".tmp", JSON.stringify(next));
        fs.renameSync(index + ".tmp", index);
      }
      // Once the index is committed, pruning must never invalidate a good
      // report. Retry any leftover directories on the next publication.
      try {
        const runs = fs
          .readdirSync(dir)
          .filter((id) => runID.test(id))
          .sort();
        const keep = new Set(
          named
            ? [...history.map((r) => r.id), ...Object.values(actions)]
            : [...runs.slice(-12), history[0]?.id, item.id],
        );
        for (const id of runs)
          if (!keep.has(id)) fs.rmSync(path.join(dir, id), { recursive: true, force: true });
      } catch (error) {
        console.error("Could not prune older lab captures", error.code);
      }
    },
  };
}

export function snapshot(result) {
  const { baseline, comparisons, previews, summary, ...capture } = result;
  return capture;
}

const dimension = (row) => row.size ?? row.width;
const label = (row) => row.size ?? row.width + "px";
const observations = (run) => run?.samples ?? run?.records ?? [];
function severity(row) {
  if (row?.maxViolationPt != null) return row.maxViolationPt;
  if (row?.launcher) return row.launcher.maxViolationPt;
  if (row?.measurements) return row.maxViolationPx ?? threadLayout(row.measurements).maxViolationPx;
  return Math.max(0, ...Object.values(row?.clearancePt ?? {}).map((value) => -value));
}
const number = (n) => String(Number(n.toFixed(2)));
const delta = (value, old, unit) => (old == null ? "" : number(old) + " → ") + number(value) + unit;

export function details(row, before) {
  if (row.launcher) {
    const m = row.launcher;
    const old = before?.launcher;
    const change = (format) => {
      const value = format(m);
      const prior = old && format(old);
      return (prior != null && prior !== value ? prior + " → " : "") + value + " pt";
    };
    const info = [
      "list " + change((v) => v.viewportWidthPt + "×" + v.viewportHeightPt),
      "sidebar " + change((v) => v.sidebarWidthPt),
      "header gap " + change((v) => v.headerGapPt),
    ];
    if (m.firstRowHeightPt !== undefined)
      info.push("first row " + change((v) => v.firstRowWidthPt + "×" + v.firstRowHeightPt));
    return info.join(", ");
  }
  if (row.measurements) {
    const m = row.measurements;
    return `Send inset ${delta(-m.sendPastEdgePx, before && -before.measurements.sendPastEdgePx, "px")}`;
  }
  if (row.probe) {
    const { target, point, x, y, hovered, activated, expected } = row.probe;
    const label = target === "actions" ? "Session actions" : "Cancel";
    const tap = row.state?.tap;
    const landed = tap ? ` · landed (${number(tap.x)}, ${number(tap.y)}) pt` : "";
    const goal = expected === "match" ? "agreement" : expected ? "both" : "neither";
    return (
      `${label} ${point} at (${number(x)}, ${number(y)}) pt · hover ${hovered ? "yes" : "no"}` +
      ` · activated ${activated ? "yes" : "no"} · expected ${goal}${landed}`
    );
  }
  if (row.action) {
    const source = row.state.activatedCancel ? "Cancel button" : "Cancel";
    return source + " · " + row.before.capture + " → " + row.state.capture;
  }
  const frames = row.state.frames;
  const notice = frames.connectionNotice ?? frames.recovery;
  if (notice) return `${row.state.session} · ${number(notice.width)} × ${number(notice.height)} pt`;
  if (frames.submitPulse)
    return `submit pulse ${number(frames.submitPulse.width)} × ${number(frames.submitPulse.height)} pt · deliveries ${row.state.deliveryAttempts}`;
  const info = Object.entries(row.clearancePt).map(
    ([key, value]) => key + " clearance " + delta(value, before?.clearancePt?.[key], "pt"),
  );
  if (frames.transcript)
    info.push("draft width " + delta(frames.transcript.width, before?.state.frames.transcript?.width, "pt"));
  if (frames.transcriptViewport)
    info.push("fade inset " + number(frames.transcriptViewport.y - frames.transcript.y) + " pt");
  if (frames.countdown) info.push("countdown visible");
  if (frames.transcript && (frames.fadedText || frames.plainText))
    info.push(frames.fadedText ? "fade on" : "fade off");
  return info.join(", ") || row.state.capture;
}

export function summarize(result) {
  const before = new Map(observations(result.baseline).map((r) => [dimension(r), r]));
  const rows = observations(result);
  const failures = rows.filter((r) => r.findings.length);
  const resolved = rows.filter((r) => !r.findings.length && before.get(dimension(r))?.findings.length);
  const regressions = failures.filter((r) => before.get(dimension(r))?.findings.length === 0);
  const unpaired = rows.filter((r) => !before.has(dimension(r))).length;
  const verdict = {
    checked: rows.length,
    failing: failures.length,
    resolved: resolved.length,
    regressions: regressions.length,
  };
  const lines = [
    `${result.experiment ?? "default"} · ${result.spec.scenario} · ${result.spec.appearance ?? result.host}`,
    `${rows.length} ${rows.length === 1 ? "size" : "sizes"} checked · ${failures.length} failing` +
      (result.baseline
        ? ` · ${resolved.length} fixed · ${regressions.length} newly failing` +
          (unpaired ? ` · ${unpaired} new sizes` : "")
        : ""),
  ];
  const fixture = result.spec.fixture;
  if (fixture) {
    const inputs = [
      fixture.text !== undefined && "custom sample text",
      fixture.progress !== undefined && "progress " + fixture.progress,
      fixture.repos !== undefined && fixture.repos + " repos",
      fixture.width !== undefined && "width " + fixture.width + " pt",
    ];
    lines.push(inputs.filter(Boolean).join(" · "));
  }
  if (result.uncheckedSizes?.length)
    lines.push(
      "Unchecked this review · " + result.uncheckedSizes.join(", ") + " · omit --size to verify all",
    );
  if (result.samples) {
    const transitions = rows.filter((r) => r.transitions?.length);
    if (transitions.length)
      lines.push(
        "Layout changes at " +
          transitions
            .slice(0, 10)
            .map((r) => label(r) + " (" + r.transitions.join(", ") + ")")
            .join(", ") +
          (transitions.length > 10 ? "…" : ""),
      );
  }
  const issues = result.experiment
    ? failures.toSorted((a, b) => severity(b) - severity(a)).slice(0, 1)
    : failures;
  for (const row of issues) lines.push(`${label(row)} · ${row.findings.join(", ")}`);
  for (const row of result.records) lines.push(`${label(row)} · ${details(row, before.get(dimension(row)))}`);
  const { timings, revision } = result.records[0] ?? {};
  const startup = timings?.startup;
  if (timings?.reloadFallback) lines.push(`Full build after reload failed (${timings.reloadFallback}).`);
  if (startup) {
    const method = revision
      ? `SwiftUI reload ${revision} · ${timings.moduleCacheHit ? "reused module" : "compile " + timings.moduleBuildMs + " ms"}`
      : `Launch to app init ~${startup.estimatedLaunchToInitMs} ms`;
    lines.push(
      method +
        ` · view ${startup.initToServeMs} ms · request ${startup.serveToRequestMs} ms` +
        ` · fixture ${startup.applyMs} ms · layout ${startup.layoutMs} ms`,
    );
  }
  if (result.records[0]?.answerAttempts === 2) lines.push("Lost reply recovered with the same request ID.");
  result.verdict = verdict;
  result.summary = lines.join("\n");
}

export function choosePreviews(result) {
  const baseline = new Map((result.baseline?.records ?? []).map((r) => [r.name, r]));
  // The original compare command promises one full-size pair per requested size.
  // Named sweeps can discover new widths and rank a bounded set of previews.
  if (!result.experiment) {
    if (!result.records.length || result.records.length !== baseline.size)
      throw Error("The comparison needs matching captures.");
    return result.records.map((row) => {
      const old = baseline.get(row.name);
      if (!old || !fs.existsSync(old.image)) throw Error("Missing matching baseline. Repeat lab show.");
      return { row, old };
    });
  }
  const candidates = result.records
    .map((row) => {
      const old = baseline.get(row.name);
      const improved = old?.findings.length && !row.findings.length;
      const score =
        (row.findings.length ? 10000 : improved ? 5000 : 0) +
        Math.max(severity(row), severity(old)) +
        (row.width === 480 || row.size === "compact" ? 100 : 0);
      return { row, old, score };
    })
    .sort((a, b) => b.score - a.score);
  // Always include a representative view on an unchanged replay.
  const useful = candidates.filter(
    ({ row, old }) => row.visual?.changed !== false || row.findings.length || old?.findings.length,
  );
  return useful.length ? useful.slice(0, 3) : candidates.slice(0, 1);
}

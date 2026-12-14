import { threadLayout } from "./lab-thread-layout.mjs";

// Find changes from real renderer measurements. Never infer passing widths
// between samples, and spend extra probes only around observed transitions.
function changes(left, right) {
  const a = left.measurements;
  const b = right.measurements;
  const result = [];
  const wasFailing = left.findings.length > 0;
  const isFailing = right.findings.length > 0;
  if (wasFailing !== isFailing) result.push(isFailing ? "failure begins" : "failure ends");
  const centered = (m) => Math.abs(m.cardLeft + m.cardRight - m.viewportWidth) < 1;
  if (centered(a) !== centered(b)) result.push(centered(b) ? "card centered" : "card offset");
  const stacked = (m) => m.responseBottom <= m.sendTop;
  if (stacked(a) !== stacked(b)) result.push(stacked(b) ? "actions stacked" : "actions inline");
  if (Math.abs(b.cardBottom - b.cardTop - (a.cardBottom - a.cardTop)) > 1) result.push("card height changed");
  return result;
}

export async function sampleWidths({ min, max, step }, pinned, measure, probeWidths = []) {
  if (
    ![min, max, step].every(Number.isSafeInteger) ||
    min < 320 ||
    max > 2400 ||
    min >= max ||
    step <= 0 ||
    [...pinned, ...probeWidths].some((w) => !Number.isInteger(w) || w < min || w > max) ||
    (max - min) / step > 120
  )
    throw new Error("Invalid Threads sweep range or step");
  // Recheck every saved width, even when the issue that first triggered the
  // extra measurement has disappeared from the coarse grid.
  const grid = new Set([max, ...probeWidths]);
  for (let width = min; width < max; width += step) grid.add(width);
  for (const width of [480, 620, 820]) if (width >= min && width <= max) grid.add(width);
  const samples = [];
  // Repeated reviews against the previous result must not grow indefinitely.
  let budget = Math.min(64, 256 - new Set([...grid, ...pinned]).size);
  if (budget < 0) throw new Error("A Threads sweep supports up to 256 measured widths");
  // Refining the same layout should always visit the same widths on review.
  // Revisit saved frames if the new layout moved a transition elsewhere.
  for (const batch of [grid, pinned]) {
    let next = [...batch].filter((width) => !samples.some((s) => s.width === width));
    while (next.length) {
      for (const width of next.sort((a, b) => a - b)) {
        const sample = await measure(width);
        samples.push({ ...sample, ...threadLayout(sample.measurements) });
      }
      samples.sort((a, b) => a.width - b.width);
      // Bisect all changing intervals fairly. Bound work even for a
      // stylesheet with a continuously changing card height.
      next = [];
      for (let i = 1; i < samples.length && budget; i++) {
        const a = samples[i - 1];
        const b = samples[i];
        if (b.width - a.width > 1 && changes(a, b).length) {
          next.push(Math.floor((a.width + b.width) / 2));
          budget--;
        }
      }
    }
  }
  return samples.map((sample, i) => ({
    ...sample,
    transitions: i ? changes(samples[i - 1], sample) : [],
  }));
}

export function captureWidths(samples, pinned) {
  const worst = samples
    .filter((s) => s.findings.length)
    .sort((a, b) => b.maxViolationPx - a.maxViolationPx)[0];
  // Preserve the original comparison pairs. A ninth image added by a
  // previous review can be replaced if the worst failure moved.
  if (pinned.length)
    return worst && !pinned.includes(worst.width) ? [...pinned.slice(0, 8), worst.width] : pinned;

  const selected = new Set();
  if (worst) selected.add(worst.width);
  function edges(pattern) {
    for (const [i, sample] of samples.entries()) {
      if (!sample.transitions.some((value) => pattern.test(value))) continue;
      const pair = new Set([...selected, samples[i - 1].width, sample.width]);
      if (pair.size <= 8) for (const w of pair) selected.add(w);
    }
  }
  const representative = (widths) => {
    for (const width of widths) {
      if (selected.size < 8 && samples.some((sample) => sample.width === width)) selected.add(width);
    }
  };
  representative([480, 620]);
  edges(/card centered|card offset/);
  edges(/failure/);
  edges(/actions/);
  representative([samples[0].width, samples.at(-1).width, 820]);
  edges(/height/);
  return [...selected].sort((a, b) => a - b);
}

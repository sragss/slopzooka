import assert from "node:assert/strict";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { captureWidths, sampleWidths } from "./lab-sweep.mjs";
import { threadLayout } from "./lab-thread-layout.mjs";
import { runThreads, sweepThreads } from "./lab-threads.mjs";

const range = { min: 320, max: 1200, step: 40 };

function measure(width) {
  return {
    width,
    measurements: {
      viewportWidth: width,
      viewportHeight: 620,
      scrollWidth: width,
      micClearancePx: 144,
      composerRight: width - 144,
      composerBottom: 605,
      cardLeft: width < 560 ? 15 : 144,
      cardRight: width - 144,
      cardTop: 100,
      cardBottom: 520,
      responseBottom: width < 709 ? 400 : 480,
      sendLeft: width - 210,
      sendRight: width - 159,
      sendTop: 450,
      sendBottom: 480,
      sendPastEdgePx: -15,
      controlOverflowPx: 0,
      siblings: [],
      blocked: [],
    },
  };
}

test("Threads checks every viewport edge independently of form control overflow", () => {
  const { measurements } = measure(480);
  assert.deepEqual(threadLayout(measurements), { findings: [], maxViolationPx: 0 });
  for (const [field, value, label] of [
    ["cardLeft", -10, /Question card/],
    ["cardRight", 490, /Question card/],
    ["cardTop", -10, /Question card/],
    ["cardBottom", 630, /Question card/],
    ["sendLeft", -10, /Send/],
    ["sendRight", 490, /Send/],
    ["sendTop", -10, /Send/],
    ["sendBottom", 630, /Send/],
    ["scrollWidth", 490, /Document/],
    ["composerBottom", 630, /composer/],
    ["composerRight", 346, /microphone/],
    ["placeholderOverflowPx", 10, /placeholder/],
    ["controlOverflowPx", 10, /Question controls/],
  ]) {
    const { findings, maxViolationPx } = threadLayout({ ...measurements, [field]: value });
    assert.equal(maxViolationPx, 10, field);
    assert.match(findings[0], label);
  }
  assert.throws(() => threadLayout({ ...measurements, cardLeft: undefined }), /Invalid Threads/);
  assert.throws(() => threadLayout({ ...measurements, sendLeft: measurements.sendRight }), /bounds for Send/);
});

test("a sweep refines measured boundaries, preserves both sides and pins review widths", async () => {
  const samples = await sampleWidths(range, [], measure);
  const widths = samples.map((s) => s.width);
  assert.deepEqual(
    [...new Set(widths)].sort((a, b) => a - b),
    widths,
  );
  assert.deepEqual(
    samples.filter((s) => s.transitions.length).map((s) => s.width),
    [560, 709],
  );
  const pinned = captureWidths(samples, []);
  assert.ok(pinned.length <= 8);
  for (const width of [480, 559, 560, 620, 708, 709]) assert.ok(pinned.includes(width));
  assert.deepEqual(await sampleWidths(range, pinned, measure), samples);

  const changed = await sampleWidths(range, pinned, async (width) => {
    const sample = await measure(width);
    if (width >= 632 && width <= 658) sample.measurements.cardLeft = 631 - width;
    return sample;
  });
  for (const width of [631, 632, 658, 659]) assert.ok(changed.some((s) => s.width === width));
  assert.ok(captureWidths(changed, []).includes(658));
  const saved = captureWidths(changed, pinned);
  assert.deepEqual(saved, [...pinned, 658]);
  const probes = changed.map((s) => s.width);
  const fixed = await sampleWidths(range, saved, measure, probes);
  assert.deepEqual(
    fixed.map((s) => s.width),
    probes,
  );
  assert.deepEqual(captureWidths(fixed, saved), saved);
  // --previous pins the last review's records. Its ninth screenshot must not
  // crowd out the new worst failure, even if the old width still fails.
  const worse = changed.map((sample) =>
    sample.width === 720 ? { ...sample, findings: ["Overflow by 50 px"], maxViolationPx: 50 } : sample,
  );
  assert.equal(saved.length, 9);
  assert.deepEqual(captureWidths(worse, saved), [...pinned, 720]);
});

test("a blocked control with no geometry violation still gets a sweep screenshot", async () => {
  const samples = await sampleWidths(range, [], (width) => {
    const sample = measure(width);
    if (width === 640) sample.measurements.blocked = ["Send"];
    return sample;
  });
  const blocked = samples.find((s) => s.width === 640);
  assert.deepEqual(blocked.findings, ["Send failed the center hit test"]);
  assert.equal(blocked.maxViolationPx, 0);
  for (const width of [639, 640, 641]) assert.ok(samples.some((s) => s.width === width));
  assert.ok(captureWidths(samples, []).includes(640));
});

test("invalid ranges fail before probing and continuous reflow has bounded cost", async () => {
  for (const spec of [{ step: 0 }, { step: 1 }, { min: 319 }, { max: 320 }, { max: 2401 }])
    await assert.rejects(sampleWidths({ ...range, ...spec }, [], assert.fail), /range or step/);
  const reflow = async (width) => {
    const row = measure(width);
    row.measurements.cardBottom = 2 * width;
    return row;
  };
  let samples = await sampleWidths(range, [], reflow);
  assert.ok(samples.length < 100);
  assert.ok(captureWidths(samples, []).length <= 8);
  for (let i = 0; i < 5; i++) {
    const previous = samples.map((s) => s.width);
    samples = await sampleWidths(range, [], reflow, previous);
    assert.ok(previous.every((width) => samples.some((s) => s.width === width)));
    assert.ok(samples.length <= 256);
  }
});

test(
  "WebKit finds a regression outside the baseline frames and captures its worst width",
  { skip: process.platform !== "darwin" },
  async (t) => {
    const root = path.resolve(import.meta.dirname, "..");
    const dir = await fs.mkdtemp(path.join(os.tmpdir(), "slz-sweep-"));
    t.after(() => fs.rm(dir, { recursive: true, force: true }));
    const assets = path.join(dir, "assets");
    await fs.cp(path.join(root, "apps/mac-companion/public/thread"), assets, { recursive: true });
    const options = {
      root,
      cache: path.join(dir, "cache"),
      assets,
      scenario: "threads.question-retry",
      appearance: "light",
      sweep: { min: 400, max: 760, step: 40 },
    };
    const baseline = await sweepThreads({ ...options, output: path.join(dir, "baseline") });
    const widths = baseline.records.map((r) => r.width);
    assert.ok(widths.includes(559) && widths.includes(560));
    assert.ok(baseline.samples.every((s) => !s.findings.length));
    assert.ok(widths.every((w) => w < 632 || w > 658));
    await fs.appendFile(
      path.join(assets, "ui.css"),
      `
      @media (min-width: 632px) and (max-width: 658px) {
        .question-send { transform: translateX(calc(100vw - 600px)) !important; }
      }
    `,
    );
    const output = path.join(dir, "review");
    const { samples, records } = await sweepThreads({ ...options, output, widths });
    assert.deepEqual(
      records.map((r) => r.width),
      [...widths, 658],
    );
    assert.equal(samples.find((s) => s.findings.length).width, 632);
    assert.equal(samples.findLast((s) => s.findings.length).width, 658);
    assert.ok(records.at(-1).findings.some((text) => text.includes("Send")));
    assert.equal((await fs.readdir(output)).filter((file) => file.endsWith(".png")).length, records.length);
    for (const row of records) {
      assert.equal(row.timings.compileMs, 0);
      assert.equal(row.answerAttempts, 2);
      assert.deepEqual(row.measurements, samples.find((s) => s.width === row.width).measurements);
      const png = await fs.readFile(row.image);
      assert.equal(png.readUInt32BE(0), 0x89504e47);
      assert.equal(png.readUInt32BE(16) / png.readUInt32BE(20), row.width / row.height);
    }
    // Make one previously measured width clip only the placeholder. It is
    // neither a screenshot width nor a point on the original 40px grid.
    await fs.copyFile(
      path.join(root, "apps/mac-companion/public/thread/ui.css"),
      path.join(assets, "ui.css"),
    );
    await fs.appendFile(
      path.join(assets, "ui.css"),
      `
      @media (width: 632px) {
        .question-footer textarea { min-height: 0; max-height: 35px; max-width: 60px; overflow: hidden; }
      }
    `,
    );
    const clipped = await sweepThreads({
      ...options,
      output: path.join(dir, "clipped"),
      widths: records.map((r) => r.width),
      probeWidths: samples.map((s) => s.width),
    });
    assert.deepEqual(
      clipped.samples.filter((s) => s.findings.length).map((s) => s.width),
      [632],
    );
    const sample = clipped.samples.find((s) => s.width === 632);
    assert.equal(sample.measurements.controlOverflowPx, 0);
    assert.ok(sample.measurements.placeholderOverflowPx > 0);
    assert.ok(sample.findings.some((f) => f.includes("placeholder")));
    assert.ok(clipped.records.length <= 9);

    await fs.appendFile(
      path.join(assets, "ui.css"),
      `
      @media (width: 320px) {
        .question-send { transform: translateY(-30px); }
      }
      @media (width: 480px) {
        .question-footer { position: relative; }
        .question-footer::after { content: ""; position: absolute; inset: 0 0 0 auto; width: 40px; }
      }
    `,
    );
    const [overlap, blocked] = await runThreads({ ...options, output, widths: [320, 480] });
    assert.equal(overlap.measurements.controlOverflowPx, 0);
    assert.ok(overlap.findings.some((f) => /Send overlaps the response field by 21.75 px/.test(f)));
    // Direct .click() can still complete both requests through a transparent overlay.
    assert.equal(blocked.answerAttempts, 2);
    assert.equal(blocked.measurements.controlOverflowPx, 0);
    assert.ok(blocked.findings.some((f) => /Send.*hit test/.test(f)));
  },
);

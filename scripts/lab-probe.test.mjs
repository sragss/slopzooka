import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { promisify } from "node:util";
import { assessTap, driveSpatialInput, probePoint } from "./lab-probe.mjs";

const state = {
  frames: {
    window: { width: 680, height: 510 },
    cancel: { x: 540, y: 250, width: 120, height: 120 },
    actions: { x: 14, y: 14, width: 60, height: 60 },
  },
  canCancel: true,
  hasText: true,
  voiceActive: true,
  capture: "listening",
  deliveryAttempts: 0,
  menuVisible: false,
  probeID: "seed",
};

test("probes sample both sides of the hit boundary, including beyond the visible Cancel glass", () => {
  for (const [target, points] of [
    [
      "cancel",
      [
        [600, 310],
        [600, 260],
        [600, 240],
        [600, 225],
        [600, 218],
      ],
    ],
    [
      "actions",
      [
        [44, 44],
        [66, 44],
        [84, 44],
        [99, 44],
        [106, 44],
      ],
    ],
  ]) {
    for (const [index, point] of ["center", "edge", "near", "snap", "outside"].entries()) {
      const [x, y] = points[index];
      const expected = point === "near" || point === "snap" ? "match" : point !== "outside";
      assert.deepEqual(probePoint(state, target, point), { target, point, x, y, expected });
    }
  }
  assert.throws(() => probePoint({ ...state, canCancel: false }, "cancel", "edge"), /Unavailable/);
});

test("shrinking a button cannot pull the edge probe inside its smaller hit area", () => {
  const frames = {
    ...state.frames,
    cancel: { x: 556, y: 266, width: 88, height: 88 },
    actions: { x: 24, y: 24, width: 40, height: 40 },
  };
  for (const target of ["cancel", "actions"]) {
    assert.deepEqual(probePoint({ ...state, frames }, target, "edge"), probePoint(state, target, "edge"));
  }
});

test("hover, highlight alignment, delivery and resulting state are separate assertions", () => {
  const probe = { ...probePoint(state, "cancel", "center"), hovered: true, aligned: true };
  const after = {
    ...state,
    capture: "idle",
    canCancel: false,
    voiceActive: false,
    hasText: false,
    aim: { x: 600, y: 310 },
    tap: { x: 600, y: 310 },
  };
  const run = (change, result) => assessTap({ ...probe, ...change }, state, { ...after, ...result }).findings;
  assert.deepEqual(run(), []);
  assert.throws(() => run({}, { deliveryAttempts: 1 }), /delivery/);
  assert.throws(() => run({}, { deliveryAttempts: undefined }), /delivery/);
  assert.match(run({ hovered: false })[0], /Missing button hover/);
  assert.match(run({ aligned: false })[0], /does not match/);
  assert.match(run({}, { hasText: true })[0], /discard/);
  assert.match(run({}, { aim: undefined })[0], /No calibration/);
  assert.match(run({}, { tap: { x: 600, y: 430 } })[0], /120.0 pt/);
  assert.throws(() => run({}, { probeID: "old" }), /Stale/);
  assert.throws(() => run({}, { activatedCancel: "seed" }), /synthetic/);
  const outside = { ...probePoint(state, "actions", "outside"), hovered: false, aligned: false };
  const miss = { ...state, aim: { x: 106, y: 44 }, tap: { x: 106, y: 44 } };
  assert.deepEqual(run(outside, miss), []);
  assert.match(run(outside, { ...miss, hasText: false })[0], /dictation state/);
  assert.match(run(outside, { ...miss, tap: undefined })[0], /No tap/);
  assert.match(run(outside, { ...miss, menuVisible: true })[0], /from outside/);
  const menu = { ...probePoint(state, "actions", "edge"), hovered: true, aligned: true };
  const hit = { ...state, aim: { x: 66, y: 44 }, tap: { x: 66, y: 44 }, menuVisible: true };
  assert.deepEqual(run(menu, hit), []);
  assert.match(run(menu, { ...hit, hasText: false })[0], /dictation state/);
  assert.match(run(menu, { ...hit, menuVisible: false })[0], /Session actions/);
  const near = { ...menu, ...probePoint(state, "actions", "near") };
  const snapped = { ...hit, aim: { x: 84, y: 44 }, tap: { x: 73, y: 44 } };
  assert.deepEqual(run(near, snapped), []);
  // At +25 the compact window missed, but both larger windows redirected
  // the pinch to the button boundary. A raw hit at +25 must still fail.
  const snap = { ...menu, ...probePoint(state, "actions", "snap") };
  const aim = { x: 99, y: 44 };
  assert.deepEqual(run(snap, { ...snapped, aim }), []);
  assert.deepEqual(run({ ...snap, hovered: false }, { ...state, aim, tap: aim }), []);
  const between = { x: 102.5, y: 44 };
  for (const point of [snap, outside])
    assert.match(run({ ...point, hovered: false }, { ...state, aim: between, tap: between })[0], /Calibration/);
  assert.match(run(snap, { ...snapped, aim, tap: aim })[0], /boundary/);
  assert.match(run({ ...outside, hovered: true, aligned: true }, { ...snapped, aim: miss.aim }).join(), /outside/);
  assert.match(run(near, { ...snapped, aim: snapped.tap })[0], /Calibration/);
  assert.match(run(near, { ...snapped, tap: snapped.aim, menuVisible: false })[0], /disagree/);
});

test("unsupported spatial input fails before compiling or sending any events", async () => {
  const lease = { runtime: "com.apple.CoreSimulator.SimRuntime.xrOS-27-0" };
  await assert.rejects(driveSpatialInput({ lease, version: "Xcode 26.3" }), /require Xcode 27/);
  await assert.rejects(
    driveSpatialInput({
      lease: { runtime: "com.apple.CoreSimulator.SimRuntime.iOS-27-0" },
      version: "Xcode 27.2",
    }),
    /visionOS 27/,
  );
});

test(
  "the Mac spatial helper builds and rejects a foreign device before contacting SimulatorKit",
  { skip: process.platform !== "darwin" },
  async (t) => {
    const cache = await fs.mkdtemp(path.join(os.tmpdir(), "slz-spatial-"));
    t.after(() => fs.rm(cache, { recursive: true, force: true }));
    const command = async (tool, args, timeout) =>
      (await promisify(execFile)(tool, args, { timeout })).stdout.trim();
    const lease = {
      runtime: "com.apple.CoreSimulator.SimRuntime.xrOS-27-0",
      name: "Other simulator",
      udid: randomUUID(),
    };
    const frames = { ...state.frames, window: { x: 0, y: 0, ...state.frames.window } };
    await assert.rejects(
      driveSpatialInput({
        cache,
        command,
        lease,
        version: "Xcode 27.2",
        state: { frames },
        probe: probePoint(state, "cancel", "center"),
        hoverImage: path.join(cache, "hover.png"),
      }),
      /Invalid lab simulator or target/,
    );
  },
);

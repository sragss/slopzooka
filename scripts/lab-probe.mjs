import { createHash, randomUUID } from "node:crypto";
import fs from "node:fs/promises";
import path from "node:path";
import { terminalTargets } from "./lab-native-layout.mjs";

export const probeTargets = ["cancel", "actions"];
export const probePoints = ["center", "edge", "near", "snap", "outside"];
// At +25 pt both controls miss on compact and snap to their edges on
// larger windows in visionOS 27. Keep that sample and require a miss at +32.
const snapDistances = { near: 10, snap: 25 };
// Keep the tolerance bands for the +25 and +32 samples disjoint.
const tolerance = 2;

// Stay away from the adjacent mic. On Cancel the inner sample deliberately
// lands between the visible 44pt glass radius and the 60pt hit radius.
export function probePoint(state, target, point) {
  const { window, [target]: frame } = state.frames;
  if (!frame || (target === "cancel" && !state.canCancel)) throw Error("Unavailable terminal tap target");
  const radius = terminalTargets[target].minimum / 2;
  const offset = {
    center: 0,
    edge: radius - (target === "cancel" ? 10 : 8),
    near: radius + snapDistances.near,
    snap: radius + snapDistances.snap,
    outside: radius + 32,
  }[point];
  const x = frame.x + frame.width / 2 + (target === "actions" ? offset : 0);
  const y = frame.y + frame.height / 2 - (target === "cancel" ? offset : 0);
  if (!(x > 0 && x < window.width && y > 0 && y < window.height)) throw Error("Tap outside the lab window");
  return { target, point, x, y, expected: point in snapDistances ? "match" : point !== "outside" };
}

// Each action starts from a freshly seeded fixture. A successful send also
// leaves an idle, empty draft, so require proof that no delivery was attempted.
export function assertNoDelivery(before, state) {
  if (before.deliveryAttempts !== 0 || state.deliveryAttempts !== 0)
    throw Error("Expected zero dictation delivery attempts");
}

export function assessTap(probe, before, state) {
  const { target, x, y, expected, hovered, aligned } = probe;
  if (!before.probeID || state.probeID !== before.probeID || state.activatedCancel)
    throw Error("Stale simulator probe or synthetic Cancel activation");
  if (typeof hovered !== "boolean" || typeof aligned !== "boolean" || typeof state.menuVisible !== "boolean")
    throw Error("Missing hover or menu observation");
  assertNoDelivery(before, state);
  const findings = [];
  const cleared = state.capture === "idle" && !state.voiceActive && !state.canCancel && !state.hasText;
  const activated = target === "cancel" ? cleared : state.menuVisible;
  for (const [label, location] of [
    ["Calibration", state.aim],
    ["Tap", state.tap],
  ]) {
    const dx = location?.x - x,
      dy = location?.y - y;
    let distance = Math.hypot(dx, dy);
    // Calibration always lands on the intended coordinate. A snapped pinch
    // must land on the design boundary, never on the raw outside point.
    if (label === "Tap" && expected === "match" && activated && hovered) {
      const offset = snapDistances[probe.point];
      distance = target === "cancel" ? Math.hypot(dx, dy - offset) : Math.hypot(dx + offset, dy);
      if (distance > tolerance) {
        findings.push("Pinch activated outside the button without snapping to its boundary");
        continue;
      }
    }
    if (!Number.isFinite(distance)) findings.push(`No ${label.toLowerCase()} reached the terminal window`);
    else if (distance > tolerance) findings.push(`${label} arrived ${distance.toFixed(1)} pt from requested point`);
  }

  if (expected === "match" && hovered !== activated) findings.push("Hover and tap disagree near the button");
  if (expected !== "match" && hovered !== expected)
    findings.push(hovered ? "Unexpected hover outside the button" : "Missing button hover");
  if (hovered && !aligned) findings.push("Hover highlight does not match the button bounds");
  if (expected !== "match" && activated !== expected)
    findings.push(
      activated
        ? "Tap activated the button from outside"
        : target === "cancel"
          ? "Tap did not discard the draft"
          : "Tap did not present Session actions",
    );
  if (target === "cancel" && state.menuVisible) findings.push("Unexpected Session actions popover");
  if (
    (target !== "cancel" || !activated) &&
    ["capture", "voiceActive", "canCancel", "hasText"].some((key) => state[key] !== before[key])
  )
    findings.push("Unexpected change to dictation state");
  return { activated, findings };
}

export async function driveSpatialInput({ cache, command, lease, version, state, probe, hoverImage }) {
  if (
    !lease.runtime.startsWith("com.apple.CoreSimulator.SimRuntime.xrOS-27-") ||
    !/^Xcode 27\./.test(version)
  )
    throw Error("Spatial probes require Xcode 27 and a visionOS 27 lab simulator");
  const files = ["lab-spatial.h", "lab-spatial.m", "lab-spatial.swift", "lab-hover.swift"].map((file) =>
    path.join(import.meta.dirname, file),
  );
  const [header, bridge, ...swift] = files;
  const hash = createHash("sha256").update(process.arch).update(version);
  for (const file of files) hash.update(await fs.readFile(file));
  const binary = path.join(cache, "spatial-" + hash.digest("hex"));
  if (!(await fs.stat(binary).catch(() => null))) {
    const tmp = binary + "-" + randomUUID();
    const object = tmp + ".o";
    try {
      await command("xcrun", ["clang", "-fobjc-arc", "-O2", "-c", bridge, "-o", object], 60_000);
      await command(
        "xcrun",
        ["swiftc", "-O", "-import-objc-header", header, ...swift, object, "-o", tmp],
        60_000,
      );
      await fs.rename(tmp, binary);
    } finally {
      await fs.rm(object, { force: true });
      await fs.rm(tmp, { force: true });
    }
  }
  const input = {
    developerDirectory: await command("xcode-select", ["-p"]),
    udid: lease.udid,
    name: lease.name,
    window: state.frames.window,
    target: state.frames[probe.target],
    x: probe.x,
    y: probe.y,
    hoverImage,
  };
  let proof;
  try {
    proof = JSON.parse(await command(binary, [JSON.stringify(input)]));
  } catch (error) {
    if (error.stderr?.startsWith("Lab spatial input:")) throw Error(error.stderr.trim());
    throw error;
  }
  await fs.access(hoverImage);
  return { ...probe, ...proof, transport: "simulator-gaze-pinch", hoverImage };
}

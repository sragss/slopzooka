// SwiftUI anchors can put a touching edge a fraction of a point outside its
// parent. Use the same precision for the verdict and its human-readable gap.
export const round = (value) => Math.round(value * 100) / 100;
const right = (frame) => frame.x + frame.width;
const bottom = (frame) => frame.y + frame.height;
export const horizontalGap = (a, b) => Math.max(a.x, b.x) - Math.min(right(a), right(b));
export const verticalGap = (a, b) => Math.max(a.y, b.y) - Math.min(bottom(a), bottom(b));

export function geometry(frames, required, scenario) {
  for (const name of required) {
    const frame = frames?.[name];
    if (
      !frame ||
      ![frame.x, frame.y, frame.width, frame.height].every(Number.isFinite) ||
      frame.width <= 0 ||
      frame.height <= 0
    )
      throw Error(`Missing or invalid ${name} frame for ${scenario}`);
  }
  const result = { findings: [], maxViolationPt: 0 };
  function report(issue, distance) {
    const amount = round(distance);
    if (amount <= 0) return;
    result.maxViolationPt = Math.max(result.maxViolationPt, amount);
    result.findings.push(`${issue} by ${amount} pt`);
  }
  function contains(parent, child, label = child, allowScroll = false) {
    const outer = frames[parent],
      inner = frames[child];
    const x = Math.max(outer.x - inner.x, right(inner) - right(outer));
    const y = Math.max(outer.y - inner.y, bottom(inner) - bottom(outer));
    report(`${label} extends outside the ${parent}`, allowScroll ? x : Math.max(x, y));
  }
  return { result, report, contains };
}

function circle(frame) {
  return {
    x: frame.x + frame.width / 2,
    y: frame.y + frame.height / 2,
    radius: Math.min(frame.width, frame.height) / 2,
  };
}

// Keep the design minimum independent of the measured SwiftUI bounds. A
// smaller button and matching smaller hover highlight can regress together.
export const terminalTargets = {
  mic: { label: "Microphone", minimum: 120 },
  actions: { label: "Session actions button", minimum: 60 },
  interrupt: { label: "Interrupt", minimum: 60 },
  end: { label: "End session", minimum: 60 },
  cancel: { label: "Cancel", minimum: 120 },
};

export function terminalLayout(state, scenario = "terminal") {
  const frames = state.frames;
  const recovery = scenario === "terminal.recovery" || scenario === "terminal.pairing";
  const codex = scenario === "codex.voice-submit";
  const notice = scenario === "terminal.connecting" || scenario === "terminal.disconnected";
  const buttons = recovery ? [] : codex ? ["mic"] : ["mic", "actions", "interrupt", "end"];
  if (state.canCancel) buttons.push("cancel");
  const required = ["window", ...buttons];
  if (recovery) required.push("recovery");
  if (notice) required.push("connectionNotice");
  if (state.voiceActive) required.push("transcript", "transcriptViewport");
  if (state.voiceActive && state.hasText) required.push(frames?.fadedText ? "fadedText" : "plainText");
  const submitting = codex || scenario === "terminal.voice-submit";
  const counting = scenario === "terminal.voice-countdown" && state.voiceActive;
  if (submitting) required.push("submitPulse");
  if (counting) required.push("countdown");
  const { result, report, contains } = geometry(frames, required, scenario);
  if (
    !!frames.recovery !== recovery ||
    !!frames.connectionNotice !== notice ||
    (recovery && Object.keys(terminalTargets).some((name) => frames[name])) ||
    ((recovery || notice) && state.voiceActive)
  )
    throw Error("Inconsistent terminal connection state and bounds");
  if (
    state.canCancel !== state.voiceActive ||
    !!frames.cancel !== state.canCancel ||
    !!frames.transcriptViewport !== state.voiceActive ||
    !!frames.transcript !== state.voiceActive
  )
    throw Error("Inconsistent terminal dictation state and bounds");
  function checkEdges(overlay, surface, label) {
    const dx = Math.max(Math.abs(overlay.x - surface.x), Math.abs(right(overlay) - right(surface)));
    const dy = Math.max(Math.abs(overlay.y - surface.y), Math.abs(bottom(overlay) - bottom(surface)));
    report(label, Math.max(dx, dy));
  }
  if (submitting) {
    if (state.deliveryAttempts !== 1 || state.voiceActive)
      throw Error("Submit pulse requires exactly one completed delivery");
    checkEdges(frames.submitPulse, frames.window, "Submit pulse misses the window edges");
  }
  if (counting) checkEdges(frames.countdown, frames.transcript, "Countdown misses the draft edges");
  const clearancePt = {};
  const { transcript, transcriptViewport, connectionNotice } = frames;
  if (recovery) contains("window", "recovery");
  if (notice) contains("window", "connectionNotice", "Connection notice");
  if (transcript) {
    contains("window", "transcript");
    if (frames.fadedText && round(transcriptViewport.y - frames.fadedText.y) <= 1)
      result.findings.push("Transcript fades before the first line is clipped");
    if (frames.plainText)
      report("Clipped transcript has no fade", transcriptViewport.y - frames.plainText.y - 1);
    contains("transcript", "transcriptViewport", "Transcript viewport");
    report("Transcript viewport starts below the top of the draft", transcriptViewport.y - transcript.y);
  }
  const overlay = transcript ?? connectionNotice;
  for (const [i, name] of buttons.entries()) {
    const { label, minimum } = terminalTargets[name];
    const frame = frames[name];
    contains("window", name, label);
    report(`${label} hit target differs in width and height`, Math.abs(frame.width - frame.height));
    const target = circle(frame);
    report(`${label} hit target is smaller than ${minimum} pt`, minimum - 2 * target.radius);
    for (const other of buttons.slice(0, i)) {
      const peer = circle(frames[other]);
      const distance = Math.hypot(target.x - peer.x, target.y - peer.y);
      report(
        `${label} hit target overlaps ${terminalTargets[other].label}`,
        target.radius + peer.radius - distance,
      );
    }
    if (!overlay) continue;
    // Distance from the circular target to the nearest point of the overlay.
    const dx = Math.max(0, overlay.x - target.x, target.x - right(overlay));
    const dy = Math.max(0, overlay.y - target.y, target.y - bottom(overlay));
    const gap = Math.hypot(dx, dy) - target.radius;
    if (name === "mic" || name === "cancel") clearancePt[name] = round(gap);
    const overlayLabel = transcript ? "transcript bounds" : "connection notice";
    report(`${label} hit target overlaps the ${overlayLabel}`, -gap);
  }
  return { ...result, clearancePt };
}

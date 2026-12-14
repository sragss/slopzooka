// Keep the per-width verdict, sweep refinement and preview ranking in sync.
// The transcript scrolls. The question and its controls must stay in view.
export function threadLayout(m) {
  const findings = [];
  let maxViolationPx = 0;
  function report(issue, distance) {
    if (!Number.isFinite(distance)) throw Error(`Invalid Threads measurement for ${issue}`);
    const amount = Number(distance.toFixed(2));
    if (amount <= 0) return;
    findings.push(`${issue} by ${amount} px`);
    maxViolationPx = Math.max(maxViolationPx, amount);
  }
  function checkViewport(label, left, top, right, bottom) {
    if (!(right > left && bottom > top)) throw Error(`Invalid Threads bounds for ${label}`);
    const overflow = Math.max(-left, -top, right - m.viewportWidth, bottom - m.viewportHeight);
    report(`${label} extends outside the viewport`, overflow);
  }

  checkViewport("Question card", m.cardLeft, m.cardTop, m.cardRight, m.cardBottom);
  checkViewport("Send", m.sendLeft, m.sendTop, m.sendRight, m.sendBottom);
  // Older saved baselines lack the hit data. The driver validates fresh captures.
  const controls = [
    { name: "Send", left: m.sendLeft, top: m.sendTop, right: m.sendRight, bottom: m.sendBottom },
    ...(m.siblings ?? []),
  ];
  for (const [index, a] of controls.entries()) {
    for (const b of controls.slice(index + 1)) {
      const width = Math.min(a.right, b.right) - Math.max(a.left, b.left);
      const height = Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top);
      report(`${a.name} overlaps ${b.name}`, Math.min(width, height));
    }
  }
  for (const name of m.blocked ?? []) findings.push(`${name} failed the center hit test`);
  report("Document exceeds the viewport width", m.scrollWidth - m.viewportWidth);
  report("Send extends past the question card", m.sendPastEdgePx);
  // The aggregate includes Send. Avoid reporting the same overflow twice.
  if (m.controlOverflowPx !== m.sendPastEdgePx)
    report("Question controls extend past the card", m.controlOverflowPx);
  report("Response placeholder overflows its field", m.placeholderOverflowPx ?? 0);
  report(
    "The composer crosses the space reserved for the microphone",
    m.composerRight + m.micClearancePx - m.viewportWidth,
  );
  report("The composer extends below the viewport", m.composerBottom - m.viewportHeight);
  return { findings, maxViolationPx };
}

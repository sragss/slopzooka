import type { ThreadTurn } from "../../../packages/protocol/src/threads.js";

// Display activity follows the turn. Only the local writer owns busy/interrupt.
export function runningTurn(turns?: ThreadTurn[]): ThreadTurn | undefined {
  const last = turns?.at(-1);
  return last?.state === "running" ? last : undefined;
}

export function prependThreadHistory(
  older: ThreadTurn[],
  newer: ThreadTurn[],
): ThreadTurn[] {
  const turns = new Map<string, ThreadTurn>();
  for (const turn of [...older, ...newer]) {
    const previous = turns.get(turn.id);
    if (!previous) {
      turns.set(turn.id, turn);
      continue;
    }
    const items = new Map(
      [...previous.items, ...turn.items].map((item) => [item.id, item]),
    );
    turns.set(turn.id, { ...turn, items: [...items.values()] });
  }
  return [...turns.values()];
}

export function visibleThreadTimeline(
  history: ThreadTurn[],
  recent: ThreadTurn[],
): ThreadTurn[] {
  if (!recent.length) return history;
  const recentIDs = new Set(recent.map((turn) => turn.id));
  const firstRecent = history.findIndex((turn) => recentIDs.has(turn.id));
  const archived = new Map(history.map((turn) => [turn.id, turn]));
  return [
    ...(firstRecent < 0 ? history : history.slice(0, firstRecent)),
    ...recent.map((turn) => {
      const previous = archived.get(turn.id);
      if (!turn.partial || !previous) return turn;
      const items = [...turn.items];
      const present = new Set(items.map((item) => item.id));
      // Saved pages have canonical item order. Walk backward so the next
      // surviving item anchors each gap, including across a page boundary.
      let next = items.length;
      for (const item of [...previous.items].reverse()) {
        if (present.has(item.id)) {
          next = items.findIndex((entry) => entry.id === item.id);
          continue;
        }
        const time = item.recordedAt;
        const later = items.findIndex(
          (entry) =>
            time !== undefined && (entry.recordedAt ?? -Infinity) > time,
        );
        // Legacy items may have neither a timestamp nor an adjacent anchor.
        const fallback =
          next === items.length &&
          (time === undefined ||
            !items.some((entry) => entry.recordedAt !== undefined))
            ? items.findIndex((entry) =>
                item.kind === "prompt"
                  ? entry.kind !== "prompt"
                  : item.kind !== "answer" && entry.kind === "answer",
              )
            : -1;
        const before = later < 0 ? fallback : later;
        next = before < 0 ? next : Math.min(next, before);
        items.splice(next, 0, item);
      }
      return { ...turn, items };
    }),
  ];
}

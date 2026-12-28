import path from "node:path";
import { validId } from "../../../packages/protocol/src/index.js";
import { validThreadId } from "../../../packages/protocol/src/threads.js";
import type { Pairing } from "./auth.js";
import type { CodexThreads } from "./codex-threads.js";
import type { SessionServiceClient } from "./session-service-client.js";
import type { ServiceInfo } from "./session-service-protocol.js";
import type { WindowLayoutStore } from "./window-layout.js";

type Windows = Awaited<ReturnType<WindowLayoutStore["recentWindows"]>>;
const limit = 6;
const label = (value: string) =>
  Array.from(value.replace(/[\p{Cc}\s]+/gu, " ").trim())
    .slice(0, 100)
    .join("");
type Row = {
  id: string;
  title: string;
  project: string;
  touchedAt?: number;
  attention?: "approval" | "question";
  kind: "terminal" | "working" | "idle" | "saved";
  threadId?: string;
  offer?: string;
};

// A terminal always links to its retained session, including fresh CLIs
// without a thread ID. Never rebuild a terminal from a title or directory.
export function handoffRows(windows: Windows, info: ServiceInfo) {
  const writers = new Map(info.codexWriters?.map((t) => [t.id, t]));
  const hints = new Map(
    info.handoffTerminals?.map((t) => [t.sessionId, t.threadId]),
  );
  const terminals = info.sessions.filter(
    (s) =>
      s.status === "running" &&
      !s.ending &&
      s.profile === "codex" &&
      validId(s.id) &&
      (!info.handoffTerminals || hints.has(s.id)),
  );
  const bySession = new Map(terminals.map((s) => [s.id, s]));
  const byThread = new Map(
    terminals.map((s) => [hints.get(s.id) ?? s.codexThreadId, s]),
  );
  const rows = new Map<string, Row>();
  for (const { window: w, at } of windows) {
    const touchedAt = at > 0 ? at : undefined;
    const chat =
      w.kind === "thread" && w.targetID.startsWith("codex:")
        ? w.targetID.slice(6)
        : undefined;
    const terminal =
      w.kind === "terminal"
        ? bySession.get(w.targetID)
        : chat
          ? byThread.get(chat)
          : undefined;
    const threadId = terminal
      ? (hints.get(terminal.id) ?? terminal.codexThreadId)
      : chat;
    const writer = threadId && writers.get(threadId);
    if (terminal && !writer) {
      const id = "terminal:" + terminal.id;
      if (!rows.has(id))
        rows.set(id, {
          id,
          kind: "terminal",
          touchedAt,
          threadId,
          title: label(
            threadId
              ? terminal.title
              : terminal.name || w.name || terminal.title,
          ),
          project: label(terminal.projectName || path.basename(terminal.cwd)),
        });
    } else if (validThreadId(threadId)) {
      const id = "codex:" + threadId;
      if (!rows.has(id))
        rows.set(id, {
          id,
          threadId,
          kind: writer ? (writer.live ? "working" : "idle") : "saved",
          touchedAt,
          attention: writer ? info.handoffAttention?.[threadId] : undefined,
          offer: writer ? info.desktopOffers?.[threadId] : undefined,
          title: label((writer && writer.title) || ""),
          project: writer ? label(path.basename(writer.cwd)) : "",
        });
    }
  }
  return [...rows.values()];
}

export class HeadsetHandoff {
  constructor(
    private readonly layouts: Pick<WindowLayoutStore, "recentWindows">,
    private readonly sessions: Pick<SessionServiceClient, "info" | "request">,
    private readonly threads: Pick<CodexThreads, "names">,
    private readonly destination: () => Promise<string>,
    private readonly pairing: Pick<Pairing, "dashboardLink">,
  ) {}

  private async current() {
    const [windows, info] = await Promise.all([
      this.layouts.recentWindows(),
      this.sessions.info(true),
    ]);
    return { instance: info.instanceId, rows: handoffRows(windows, info) };
  }

  async list() {
    const { instance, rows } = await this.current();
    const visible: Row[] = [];
    // Keep the normal lookup to one batch of six. Refill slots left by
    // deleted chats, with a bound on reads even for a very old layout.
    for (let i = 0; i < Math.min(rows.length, 4 * limit); i += limit) {
      const batch = rows.slice(i, i + limit);
      const names = await this.threads.names.lookup(
        batch.map((r) => r.threadId),
        true,
      );
      for (const row of batch) {
        if (row.threadId) {
          const thread = names.get(row.threadId);
          if (row.kind === "saved" && thread === null) continue;
          if (!thread) delete row.offer;
          else {
            row.title = thread.title;
            row.project ||= label(path.basename(thread.cwd));
          }
        }
        if (!row.title || (!row.threadId && /^codex$/i.test(row.title)))
          row.title = "Codex · " + row.id.slice(-6);
        visible.push(row);
        if (visible.length === limit) break;
      }
      if (visible.length === limit) break;
    }
    return { instance, rows: visible };
  }

  async open(command: {
    ids: unknown;
    instance: unknown;
    desktop?: unknown;
    offer?: unknown;
  }) {
    const { ids, instance, desktop, offer } = command;
    if (
      !Array.isArray(ids) ||
      !ids.length ||
      ids.length > limit ||
      new Set(ids).size !== ids.length
    )
      throw new Error("Invalid selection");
    const current = await this.current();
    if (current.instance !== instance) throw new Error("Service changed");
    // A new focus event can push the displayed selection below sixth place.
    // Honor those exact still-open targets, never substitute the new top six.
    const selected = ids.flatMap(
      (id) => current.rows.find((r) => r.id === id) ?? [],
    );
    if (!selected.length) throw new Error("No longer available");
    const row = selected[0]!;
    let codex: string | undefined;
    if (desktop === true && ids.length === 1 && row.threadId) {
      if (row.kind === "saved" && offer === undefined) codex = row.threadId;
      if (row.kind === "idle" && row.offer && row.offer === offer) {
        const { released } = await this.sessions
          .request<{
            released: boolean;
          }>(`/live-codex/${row.threadId}/release-for-desktop`, "POST", {
            revision: row.offer,
          })
          .catch(() => ({ released: false }));
        if (released) codex = row.threadId;
      }
    }
    // Keep a browser fallback even if Launch Services can't dispatch the link.
    const origin = await this.destination();
    const urls = selected.map(({ id, kind, threadId }) =>
      this.pairing.dashboardLink(
        origin,
        kind === "terminal"
          ? { sessionId: id.slice("terminal:".length) }
          : { threadId: threadId! },
      ),
    );
    return { urls, codex };
  }
}

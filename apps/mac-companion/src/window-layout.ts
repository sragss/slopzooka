import { serialQueue, writeAtomicJSON } from "./storage.js";
import fs from "node:fs/promises";
import path from "node:path";
import crypto from "node:crypto";
import type { Express, Request } from "express";
import { ServiceError } from "./errors.js";
import { connectionMethod } from "./companion-transport.js";

// This is desired UI, not process ownership or a list of connected viewers.
// URLs, credentials, current focus, and physical geometry never belong in a layout.
export type WindowRecord = {
  id: string;
  kind: "terminal" | "preview" | "thread";
  targetID: string;
  name?: string;
  ownerSessionIds?: string[];
  previewReloadID?: string;
};
export type WindowLayout = {
  version: 1;
  revision: number;
  windows: WindowRecord[];
};
type Store = {
  version: 1;
  clients: Record<string, WindowLayout>;
  // Private ordering metadata for desired windows. Never participates in
  // layout revisions, restoration, or the client's serialized schema.
  touched?: Record<string, Record<string, number>>;
};
const empty = (): WindowLayout => ({ version: 1, revision: 0, windows: [] });
const validRevision = (value: unknown): value is number =>
  Number.isSafeInteger(value) && Number(value) >= 0;
const validClient = (value: unknown): value is string =>
  typeof value === "string" &&
  /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);

function parseWindowRecords(value: unknown): WindowRecord[] {
  const text = (v: unknown): v is string =>
    typeof v === "string" &&
    v.length > 0 &&
    v.length <= 512 &&
    // eslint-disable-next-line no-control-regex -- Reject C0 control characters in window identifiers.
    !/[\x00-\x1f]/.test(v);
  if (!Array.isArray(value) || value.length > 128)
    throw new ServiceError("Expected at most 128 window records", 400);
  const ids = new Set<string>();
  return value.map((record) => {
    if (
      !record ||
      !text(record.id) ||
      !text(record.targetID) ||
      !["terminal", "preview", "thread"].includes(record.kind) ||
      ids.has(record.id) ||
      (record.previewReloadID !== undefined &&
        (record.kind !== "preview" || !validClient(record.previewReloadID))) ||
      (record.ownerSessionIds !== undefined &&
        (record.kind !== "preview" ||
          !Array.isArray(record.ownerSessionIds) ||
          !record.ownerSessionIds.length ||
          record.ownerSessionIds.length > 128 ||
          !record.ownerSessionIds.every(text))) ||
      (record.name !== undefined &&
        (!text(record.name) ||
          record.name.length > 120 ||
          record.name.trim() !== record.name))
    )
      throw new ServiceError("Invalid or duplicate window record", 400);
    ids.add(record.id);
    return {
      id: record.id,
      kind: record.kind,
      targetID: record.targetID,
      ...(record.ownerSessionIds
        ? {
            ownerSessionIds: [
              ...new Set<string>(record.ownerSessionIds),
            ].sort(),
          }
        : {}),
      ...(record.name === undefined ? {} : { name: record.name }),
      ...(record.previewReloadID === undefined
        ? {}
        : { previewReloadID: record.previewReloadID }),
    };
  });
}

export function parseWindowLayout(value: unknown): WindowLayout {
  const layout = value as Partial<WindowLayout> | undefined;
  if (layout?.version !== 1 || !validRevision(layout.revision))
    throw new ServiceError("Invalid window layout revision.", 400);
  return {
    version: 1,
    revision: layout.revision,
    windows: parseWindowRecords(layout.windows),
  };
}

/** One serialized, atomic persistence boundary for every client window layout. */
export class WindowLayoutStore {
  private readonly serialized = serialQueue();
  private readonly file: string;
  constructor(
    home: string,
    private readonly runningSessions?: () => Promise<Set<string>>,
  ) {
    this.file = path.join(home, "window-layouts.json");
  }

  private async read(): Promise<Store> {
    let data: Store;
    try {
      data = JSON.parse(await fs.readFile(this.file, "utf8"));
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === "ENOENT")
        return { version: 1, clients: {} };
      throw error;
    }
    if (
      data?.version !== 1 ||
      !data.clients ||
      typeof data.clients !== "object" ||
      Array.isArray(data.clients)
    )
      throw new Error("Invalid window layout store; restore it before writing");
    for (const [client, layout] of Object.entries(data.clients)) {
      if (!validClient(client))
        throw new Error(
          "Invalid window layout store; restore it before writing",
        );
      parseWindowLayout(layout);
    }
    return data;
  }
  get(client: string): Promise<WindowLayout> {
    return this.serialized(
      async () => (await this.read()).clients[client] ?? empty(),
    );
  }
  recentWindows() {
    return this.serialized(async () => {
      const store = await this.read();
      return Object.entries(store.clients)
        .flatMap(([client, layout]) =>
          layout.windows.map((window) => {
            const at = store.touched?.[client]?.[window.id];
            return {
              window,
              at: typeof at === "number" && Number.isFinite(at) ? at : 0,
            };
          }),
        )
        .sort((a, b) => b.at - a.at);
    });
  }
  touch(client: string, target: string, kind: "thread" | "terminal") {
    return this.serialized(async () => {
      if (!validClient(client)) return;
      const store = await this.read();
      const match = store.clients[client]?.windows.find(
        (w) => w.kind === kind && w.targetID === target,
      );
      // Late focus, input or reconnect after close cannot recreate anything.
      if (!match) return;
      const touched = (store.touched ??= {});
      touched[client] = { ...touched[client], [match.id]: Date.now() };
      await this.write(store);
    });
  }
  put(
    client: string,
    revision: unknown,
    records: unknown,
  ): Promise<WindowLayout> {
    return this.serialized(async () => {
      if (!validClient(client) || !validRevision(revision))
        throw new ServiceError(
          "Valid client and layout revision required",
          400,
        );
      const requested = parseWindowRecords(records);
      const store = await this.read();
      const current = store.clients[client] ?? empty();
      if (current.revision !== revision)
        throw new ServiceError(
          "Window layout changed; refresh before saving",
          409,
        );
      if (!store.clients[client] && Object.keys(store.clients).length >= 64)
        throw new ServiceError("Window layout client limit reached", 409);
      const currentById = new Map(current.windows.map((w) => [w.id, w]));
      const nextWindows: WindowRecord[] = [];
      let running: Set<string> | undefined;
      for (const record of requested) {
        const existing = currentById.get(record.id);
        const previous =
          existing?.targetID === record.targetID &&
          existing.kind === record.kind
            ? existing
            : undefined;
        if (previous && !previous.ownerSessionIds) {
          // An independently opened preview stays independent when a terminal reveals it.
          delete record.ownerSessionIds;
        } else if (previous?.ownerSessionIds || record.ownerSessionIds) {
          const owners = new Set(previous?.ownerSessionIds);
          for (const owner of record.ownerSessionIds ?? []) {
            if (!owners.has(owner) && this.runningSessions) {
              running ??= await this.runningSessions();
              if (!running.has(owner)) continue;
            }
            owners.add(owner);
          }
          if (!owners.size) continue;
          record.ownerSessionIds = [...owners].sort();
        }
        // Reload updates the content of an existing scene. An older writer
        // may round-trip the layout without this field.
        const reloadID =
          previous && (record.previewReloadID ?? previous.previewReloadID);
        if (reloadID) record.previewReloadID = reloadID;
        else delete record.previewReloadID;
        nextWindows.push(record);
      }
      // Remote opens append in arrival order. The headset sorts by ID.
      if (
        current.windows.length === nextWindows.length &&
        nextWindows.every(
          (record) =>
            JSON.stringify(currentById.get(record.id)) ===
            JSON.stringify(record),
        )
      )
        return current;
      const next = parseWindowLayout({
        version: 1,
        revision: revision + 1,
        windows: nextWindows,
      });
      store.clients[client] = next;
      const touched = (store.touched ??= {});
      const now = Date.now();
      touched[client] = Object.fromEntries(
        next.windows
          .filter((w) => w.kind !== "preview")
          .map((w) => {
            const old = currentById.get(w.id);
            const same = old?.kind === w.kind && old.targetID === w.targetID;
            return [w.id, same ? (touched[client]?.[w.id] ?? 0) : now];
          }),
      );
      await this.write(store);
      return next;
    });
  }
  closeSessionPreviews(sessionId: string): Promise<void> {
    return this.serialized(async () => {
      const store = await this.read();
      let changed = false;
      for (const layout of Object.values(store.clients)) {
        if (!layout.windows.some((w) => w.ownerSessionIds?.includes(sessionId)))
          continue;
        layout.windows = layout.windows.filter((w) => {
          if (!w.ownerSessionIds?.includes(sessionId)) return true;
          w.ownerSessionIds = w.ownerSessionIds.filter(
            (owner) => owner !== sessionId,
          );
          return w.ownerSessionIds.length > 0;
        });
        layout.revision++;
        parseWindowLayout(layout);
        changed = true;
      }
      if (changed) await this.write(store);
    });
  }

  private async write(store: Store) {
    await fs.mkdir(path.dirname(this.file), { recursive: true, mode: 0o700 });
    await writeAtomicJSON(this.file, store);
  }
}

// Install after pairing middleware. The client ID partitions layouts; it is not authentication.
export function installWindowLayoutRoutes(
  app: Express,
  store: WindowLayoutStore,
  presentationTimeoutMs = 5000,
): void {
  // Ephemeral request/reply probes, not a presence cache or durable window owner.
  // Only a fresh response from the target's window gateway establishes readiness.
  type Readiness = {
    available: boolean;
    webPreviewAvailable?: boolean;
    previewReloadAvailable?: boolean;
    reason?: "no_presenter" | "timeout" | "busy";
  };
  const probes = new Map<
    string,
    {
      id: string;
      reply: (readiness: Readiness) => void;
      result: Promise<Readiness>;
    }
  >();
  function checkPresentation(id: string): Promise<Readiness> {
    const existing = probes.get(id);
    if (existing) return existing.result;
    if (probes.size >= 64)
      return Promise.resolve({ available: false, reason: "busy" });
    let finish!: (readiness: Readiness) => void;
    const result = new Promise<Readiness>((resolve) => {
      finish = resolve;
    });
    const timer = setTimeout(
      () => reply({ available: false, reason: "timeout" }),
      presentationTimeoutMs,
    );
    timer.unref();
    const reply = (readiness: Readiness) => {
      clearTimeout(timer);
      probes.delete(id);
      finish(readiness);
    };
    probes.set(id, { id: crypto.randomUUID(), reply, result });
    return result;
  }
  function clientIdFromRequest(req: Request): string {
    const id = req.header("X-SlopZooka-Client-ID");
    if (!validClient(id))
      throw new ServiceError(
        "A stable client ID is required for window layouts",
        400,
      );
    return id.toLowerCase();
  }
  app.post("/api/window-layout/focus", async (req, res) => {
    const { kind, targetID } = req.body ?? {};
    if (
      (kind !== "thread" && kind !== "terminal") ||
      typeof targetID !== "string" ||
      !targetID ||
      targetID.length > 512
    )
      throw new ServiceError("Expected a window target.", 400);
    await store.touch(clientIdFromRequest(req), targetID, kind);
    res.json({ ok: true });
  });
  app.get("/api/window-layout/availability", async (req, res) => {
    try {
      res.json(await checkPresentation(clientIdFromRequest(req)));
    } catch (error) {
      res
        .status(error instanceof ServiceError ? error.statusCode : 500)
        .json({ error: (error as Error).message });
    }
  });
  app.post("/api/window-layout/availability", (req, res) => {
    try {
      const probe = probes.get(clientIdFromRequest(req));
      if (
        typeof req.body?.available !== "boolean" ||
        typeof req.body?.probe !== "string"
      )
        throw new ServiceError("Presentation probe response required", 400);
      // Timed-out, wrong-client and superseded responses cannot satisfy a new check.
      if (probe && probe.id === req.body.probe)
        probe.reply(
          req.body.available
            ? {
                available: true,
                webPreviewAvailable: connectionMethod(req) === "localNetwork",
                ...(req.body.previewReloadAvailable === true
                  ? { previewReloadAvailable: true }
                  : {}),
              }
            : { available: false, reason: "no_presenter" },
        );
      res.json({ ok: true });
    } catch (error) {
      res
        .status(error instanceof ServiceError ? error.statusCode : 500)
        .json({ error: (error as Error).message });
    }
  });
  app.get("/api/window-layout", async (req, res) => {
    try {
      const id = clientIdFromRequest(req);
      const layout = await store.get(id);
      const presentationProbe = probes.get(id)?.id;
      res.json({
        ...layout,
        ...(presentationProbe ? { presentationProbe } : {}),
      });
    } catch (error) {
      res
        .status(error instanceof ServiceError ? error.statusCode : 500)
        .json({ error: (error as Error).message });
    }
  });
  app.put("/api/window-layout", async (req, res) => {
    try {
      if (req.body?.version !== 1)
        throw new ServiceError("Unsupported window layout version", 400);
      res.json(
        await store.put(
          clientIdFromRequest(req),
          req.body?.revision,
          req.body?.windows,
        ),
      );
    } catch (error) {
      res
        .status(error instanceof ServiceError ? error.statusCode : 500)
        .json({ error: (error as Error).message });
    }
  });
}

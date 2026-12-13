import assert from "node:assert/strict";
import test from "node:test";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { once } from "node:events";
import express from "express";
import { Pairing } from "../src/auth.js";
import {
  WindowLayoutStore,
  installWindowLayoutRoutes,
} from "../src/window-layout.js";

const client = "11111111-1111-1111-1111-111111111111";
const otherClient = "22222222-2222-2222-2222-222222222222";
// The Swift recovery checks decode and round-trip this same wire contract.
const contract = JSON.parse(
  await fs.readFile(
    new URL(
      "../../../packages/protocol/fixtures/window-layout.v1.json",
      import.meta.url,
    ),
    "utf8",
  ),
);
const [terminal, preview, thread] = contract.windows;

test("merged preview owners must fit before replacing any client's layout", async (t) => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "slz-layout-"));
  t.after(() => fs.rm(home, { recursive: true, force: true }));
  const owners = (prefix: string) =>
    Array.from({ length: 65 }, (_, i) => prefix + i);
  let running = owners("first");
  const store = new WindowLayoutStore(home, async () => new Set(running));
  const write = (revision: number) =>
    store.put(client, revision, [{ ...preview, ownerSessionIds: running }]);
  const first = await write(0);
  const other = await store.put(otherClient, 0, [terminal]);
  const file = path.join(home, "window-layouts.json");
  const before = await fs.readFile(file);
  running = owners("second");
  await assert.rejects(write(first.revision), /Invalid or duplicate/);
  assert.deepEqual(await fs.readFile(file), before);
  const restarted = new WindowLayoutStore(home);
  assert.deepEqual(await restarted.get(client), first);
  assert.deepEqual(await restarted.get(otherClient), other);
});

test("layouts survive restart, isolate clients, serialize conflicting edits, and reject corrupt stores", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "slz-layout-"));
  try {
    const store = new WindowLayoutStore(home);
    const first = await store.put(client, 0, [terminal, preview, thread]);
    assert.equal(first.revision, 1);
    assert.deepEqual(await new WindowLayoutStore(home).get(client), first);
    assert.deepEqual((await store.get(otherClient)).windows, []);
    const competing = await Promise.allSettled([
      store.put(client, 1, [preview]),
      store.put(client, 1, [terminal]),
    ]);
    assert.equal(competing[0].status, "fulfilled");
    assert.equal(competing[1].status, "rejected");
    assert.deepEqual((await store.get(client)).windows, [preview]);
    // Retrying an acknowledged close does not change identity or revision.
    assert.equal((await store.put(client, 2, [preview])).revision, 2);
    await store.put(otherClient, 0, [terminal]);
    assert.deepEqual((await store.get(client)).windows, [preview]);
    assert.equal(
      (await fs.stat(path.join(home, "window-layouts.json"))).mode & 0o777,
      0o600,
    );
    for (const invalid of [
      [terminal, terminal],
      [{ ...terminal, kind: "unknown" }],
      [{ ...terminal, targetID: "" }],
      [{ ...preview, name: " " }],
      [{ ...preview, name: "x".repeat(121) }],
      [{ ...preview, name: "bad\nname" }],
      Array(129).fill(terminal),
    ]) {
      await assert.rejects(store.put(client, 2, invalid));
    }
    await fs.writeFile(path.join(home, "window-layouts.json"), "broken");
    await assert.rejects(store.put(client, 2, []));
    assert.equal(
      await fs.readFile(path.join(home, "window-layouts.json"), "utf8"),
      "broken",
    );
  } finally {
    await fs.rm(home, { recursive: true, force: true });
  }
});

test("reordering a layout preserves its revision for another writer", async (t) => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "slz-layout-order-"));
  t.after(() => fs.rm(home, { recursive: true, force: true }));
  const store = new WindowLayoutStore(home);
  const remote = await store.put(client, 0, [preview, terminal]);
  assert.deepEqual(
    await store.put(client, remote.revision, [terminal, preview]),
    remote,
  );
  const renamed = { ...preview, name: "Renamed preview" };
  const saved = await store.put(client, remote.revision, [terminal, renamed]);
  assert.equal(saved.revision, remote.revision + 1);
  assert.deepEqual(saved.windows, [terminal, renamed]);
});

test("End Session releases preview ownership across clients and prevents stale reopen", async (t) => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "slz-end-previews-"));
  t.after(() => fs.rm(home, { recursive: true, force: true }));
  const active = new Set(["a", "b"]);
  const store = new WindowLayoutStore(home, async () => active);
  const solo = { ...preview, ownerSessionIds: ["a"] };
  const shared = { ...preview, id: "shared", ownerSessionIds: ["a", "b"] };
  const global = { ...preview, id: "global", ownerSessionIds: undefined };
  await store.put(client, 0, [solo, shared, global]);
  await store.put(otherClient, 0, [solo]);
  active.delete("a");
  await store.closeSessionPreviews("a");
  const remaining = await store.get(client);
  assert.deepEqual(
    remaining.windows.map((w) => [w.id, w.ownerSessionIds]),
    [
      ["shared", ["b"]],
      ["global", undefined],
    ],
  );
  assert.deepEqual((await store.get(otherClient)).windows, []);
  await assert.rejects(store.put(client, 1, [solo]), /changed/);
  assert.deepEqual(
    await store.put(client, remaining.revision, [solo, shared, global]),
    remaining,
  );
  await store.closeSessionPreviews("a");
  assert.equal((await store.get(client)).revision, remaining.revision);
  await store.closeSessionPreviews("b");
  assert.deepEqual(
    (await store.get(client)).windows.map((w) => w.id),
    ["global"],
  );
});

test("layout API requires pairing and a client ID, checks revisions, and persists only content references", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "slz-layout-api-"));
  const app = express();
  const pairing = new Pairing(home);
  app.use(express.json());
  pairing.install(app);
  installWindowLayoutRoutes(app, new WindowLayoutStore(home));
  const server = app.listen(0, "127.0.0.1");
  await once(server, "listening");
  const base = `http://127.0.0.1:${(server.address() as import("node:net").AddressInfo).port}`;
  try {
    assert.equal((await fetch(base + "/api/window-layout")).status, 401);
    const paired = (await fetch(base + "/api/pair", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ code: pairing.code }),
    }).then((r) => r.json())) as { token: string };
    const headers = {
      Authorization: `Bearer ${paired.token}`,
      "Content-Type": "application/json",
      "X-SlopZooka-Client-ID": client,
    };
    assert.equal(
      (
        await fetch(base + "/api/window-layout", {
          headers: { Authorization: headers.Authorization },
        })
      ).status,
      400,
    );
    assert.equal(
      (
        await fetch(base + "/api/window-layout", {
          headers: { ...headers, Origin: "https://untrusted.invalid" },
        })
      ).status,
      403,
    );
    const put = (
      revision: number,
      windows: unknown[],
      version: unknown = contract.version,
    ) =>
      fetch(base + "/api/window-layout", {
        method: "PUT",
        headers,
        body: JSON.stringify({ version, revision, windows }),
      });
    for (const version of [null, "1", 0, 2]) {
      assert.equal((await put(0, contract.windows, version)).status, 400);
    }
    assert.equal((await put(contract.revision, contract.windows)).status, 200);
    const savedContract = await fetch(base + "/api/window-layout", {
      headers,
    }).then((r) => r.json());
    assert.deepEqual(savedContract, { ...contract, revision: 1 });
    assert.equal(
      (
        await put(1, [
          {
            ...terminal,
            url: "http://secret",
            accessToken: "secret",
            position: [1, 2, 3],
          },
        ])
      ).status,
      200,
    );
    assert.equal((await put(0, [])).status, 409);
    const snapshot = (await fetch(base + "/api/window-layout", {
      headers,
    }).then((r) => r.json())) as { windows: unknown[] };
    assert.deepEqual(snapshot.windows, [terminal]);
    assert.equal((await put(2, [])).status, 200);
    assert.deepEqual(
      (await new WindowLayoutStore(home).get(client)).windows,
      [],
    );
  } finally {
    server.closeAllConnections();
    await new Promise<void>((resolve) => server.close(() => resolve()));
    await fs.rm(home, { recursive: true, force: true });
  }
});

test("presentation checks require a fresh, matching headset reply and never persist or cache availability", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "slz-presentation-"));
  const app = express();
  const pairing = new Pairing(home);
  const store = new WindowLayoutStore(home);
  let checkRequests = 0;
  app.use((req, _res, next) => {
    if (req.method === "GET" && req.path === "/api/window-layout/availability")
      checkRequests++;
    next();
  });
  app.use(express.json());
  pairing.install(app);
  installWindowLayoutRoutes(app, store, 1000);
  const server = app.listen(0, "127.0.0.1");
  await once(server, "listening");
  const base = `http://127.0.0.1:${(server.address() as import("node:net").AddressInfo).port}`;
  try {
    assert.equal(
      (await fetch(base + "/api/window-layout/availability")).status,
      401,
    );
    const { token } = (await fetch(base + "/api/pair", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ code: pairing.code }),
    }).then((r) => r.json())) as { token: string };
    const headers = {
      Authorization: `Bearer ${token}`,
      "X-SlopZooka-Client-ID": client,
      "Content-Type": "application/json",
    };
    const check = () =>
      fetch(base + "/api/window-layout/availability", { headers }).then((r) =>
        r.json(),
      ) as Promise<{ available: boolean }>;
    const probe = async () => {
      for (let i = 0; i < 100; i++) {
        const layout = (await fetch(base + "/api/window-layout", {
          headers,
        }).then((r) => r.json())) as { presentationProbe?: string };
        if (layout.presentationProbe) return layout.presentationProbe;
        await new Promise((resolve) => setTimeout(resolve, 5));
      }
      throw new Error("Missing presentation challenge");
    };
    const answer = (id: string, available: boolean, clientID = client) =>
      fetch(base + "/api/window-layout/availability", {
        method: "POST",
        headers: { ...headers, "X-SlopZooka-Client-ID": clientID },
        body: JSON.stringify({ probe: id, available }),
      });
    const previousChecks = checkRequests;
    const active = check(),
      shared = check();
    const first = await probe();
    for (let i = 0; checkRequests < previousChecks + 2 && i < 100; i++)
      await new Promise((resolve) => setTimeout(resolve, 5));
    assert.equal(checkRequests, previousChecks + 2);
    await answer(first, true);
    assert.equal((await active).available, true);
    assert.equal((await shared).available, true);
    // No positive presence cache: a fresh request with no headset reply fails.
    const offline = check();
    const expired = await probe();
    assert.notEqual(expired, first);
    assert.equal((await offline).available, false);
    const stale = check();
    const current = await probe();
    await answer(expired, true);
    await answer(current, true, otherClient);
    assert.equal(
      (await stale).available,
      false,
      "Expired and wrong-client replies cannot satisfy a new request",
    );
    const background = check();
    await answer(await probe(), false);
    assert.equal((await background).available, false);
    const resumed = check();
    await answer(await probe(), true);
    assert.equal((await resumed).available, true);
    assert.deepEqual(await store.get(client), {
      version: 1,
      revision: 0,
      windows: [],
    });
    await assert.rejects(fs.stat(path.join(home, "window-layouts.json")), {
      code: "ENOENT",
    });
    const plain = await fetch(base + "/api/window-layout", { headers }).then(
      (r) => r.json(),
    );
    assert.equal(plain.presentationProbe, undefined);
  } finally {
    server.closeAllConnections();
    await new Promise<void>((resolve) => server.close(() => resolve()));
    await fs.rm(home, { recursive: true, force: true });
  }
});

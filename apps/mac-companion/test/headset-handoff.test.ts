import test from "node:test";
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { spawn } from "node:child_process";
import { once } from "node:events";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import http from "node:http";
import { createInterface } from "node:readline";
import { setTimeout as sleep } from "node:timers/promises";
import { SessionServiceClient } from "../src/session-service-client.js";
import { WindowLayoutStore } from "../src/window-layout.js";

const thread = (n: number) =>
  "00000000-0000-4000-8000-" + String(n).padStart(12, "0");
const chat = (n: number) => ({
  id: "window-" + n,
  kind: "thread",
  targetID: "codex:" + thread(n),
});

test("headset recency survives restart without changing revisions or reviving closed windows", async (t) => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "slz-recent-"));
  t.after(() => fs.rm(home, { recursive: true, force: true }));
  const store = new WindowLayoutStore(home);
  const client = randomUUID();
  const first = await store.put(client, 0, [chat(1), chat(2)]);
  await sleep(5);
  await store.touch(client, chat(2).targetID, "thread");
  await store.touch(randomUUID(), chat(1).targetID, "thread");
  assert.deepEqual(await store.get(client), first);
  const restored = new WindowLayoutStore(home);
  assert.equal((await restored.recentWindows())[0]?.window.id, chat(2).id);
  await restored.put(client, 1, [chat(1)]);
  await restored.touch(client, chat(2).targetID, "thread");
  assert.deepEqual(
    (await store.recentWindows()).map(({ window }) => window),
    [chat(1)],
  );
});

test(
  "six headset links preserve live sessions, skip stale selections and transfer only an explicitly chosen idle writer",
  { timeout: 30_000 },
  async (t) => {
    const home = await fs.realpath(
      await fs.mkdtemp(path.join(os.tmpdir(), "slz-handoff-")),
    );
    const sessions = await SessionServiceClient.forHome(home);
    const cwd = path.join(home, "project");
    const command = `"${process.execPath}" "${path.join(import.meta.dirname, "fixtures/codex.mjs")}"`;
    await fs.mkdir(cwd);
    await fs.writeFile(path.join(home, "mode"), "live");
    const listener = http.createServer();
    listener.listen(0, "127.0.0.1");
    await once(listener, "listening");
    const port = (listener.address() as import("node:net").AddressInfo).port;
    await new Promise<void>((resolve) => listener.close(() => resolve()));
    const origin = "http://localhost:" + port;
    const env = {
      SHELL: "/bin/sh",
      CODEX_HOME: home,
      SLOPZOOKA_CODEX_COMMAND: command,
    };
    const child = spawn(
      process.execPath,
      ["--import", "tsx", "src/server.ts"],
      {
        cwd: path.resolve(import.meta.dirname, ".."),
        env: {
          ...process.env,
          ...env,
          SLOPZOOKA_HOME: home,
          SLOPZOOKA_PORT: String(port),
          SLOPZOOKA_HOST: "127.0.0.1",
          SLOPZOOKA_DESKTOP: "1",
          SLOPZOOKA_PORTLESS: "0",
        },
        stdio: "pipe",
      },
    );
    t.after(async () => {
      child.stdin.end();
      if (child.exitCode === null && child.signalCode === null)
        await once(child, "exit");
      await sessions.stop().catch(() => {});
      await fs.rm(path.dirname(sessions.socketPath), {
        recursive: true,
        force: true,
      });
      await fs.rm(home, { recursive: true, force: true });
    });
    child.stderr.resume();
    const lines = createInterface({ input: child.stdout });
    const frames = new Map();
    lines.on("line", (line) => {
      if (line.startsWith("SLZ_DESKTOP ") || line.startsWith("SLZ_HANDOFF ")) {
        const data = JSON.parse(line.slice(line.indexOf(" ") + 1));
        frames.set(data.requestId ?? "status", data);
      }
    });
    async function frame(id: string) {
      const end = Date.now() + 12000;
      while (!frames.has(id) && Date.now() < end) await sleep(15);
      assert.ok(frames.has(id), "Expected menu response");
      return frames.get(id);
    }
    const menu = (details: object = {}) => {
      const requestId = randomUUID();
      child.stdin.write(
        JSON.stringify({ type: "list-handoff", requestId, ...details }) + "\n",
      );
      return frame(requestId);
    };
    const status = await frame("status");
    const client = randomUUID();
    let token = "";
    async function api(route: string, body: object, method = "POST") {
      const response = await fetch(origin + route, {
        method,
        headers: {
          "Content-Type": "application/json",
          "X-SlopZooka-Client-ID": client,
          ...(token && { Authorization: "Bearer " + token }),
        },
        body: method === "GET" ? undefined : JSON.stringify(body),
      });
      assert.ok(response.ok, route + " returned " + response.status);
      return response.json();
    }
    token = (await api("/api/pair", { code: status.code })).token;
    await sessions.create({
      id: "retained",
      cwd,
      workspaceId: "fixture",
      profile: "codex",
      environment: env,
      codexResume: { threadId: thread(9), title: "Resumed conversation" },
    });
    const terminal = { id: "retained", kind: "terminal", targetID: "retained" };
    // A deleted chat still present in the headset layout must not take a slot.
    const windows = [
      chat(101),
      terminal,
      chat(9),
      ...[3, 4, 5, 6, 7, 8].map(chat),
    ];
    await api(
      "/api/window-layout",
      { version: 1, revision: 0, windows },
      "PUT",
    );
    await api("/api/threads/codex/" + thread(3) + "/attach", {});
    await api("/api/threads/codex/" + thread(4) + "/attach", {});
    await sleep(10);
    const focusedAt = Date.now();
    await api("/api/window-layout/focus", chat(7));
    const { instance, rows } = await menu();
    assert.equal(rows.length, 6);
    const ids = rows.map((row: { id: string }) => row.id);
    assert.equal(ids[0], chat(7).targetID);
    assert.equal(rows[0].title, "Private thread 7");
    assert.ok(rows[0].touchedAt >= focusedAt);
    assert.ok(!ids.includes(chat(101).targetID));
    assert.ok(ids.includes(chat(6).targetID));
    assert.equal((await menu()).rows[0].touchedAt, rows[0].touchedAt);
    assert.ok(ids.includes("terminal:retained"));
    assert.ok(!ids.includes(chat(9).targetID));
    const open = (selection: string[], extra = {}) =>
      menu({ type: "open-handoff", instance, ids: selection, ...extra });
    // Moving a seventh live window to the front cannot substitute a new
    // tab or silently drop one of the six the user actually chose.
    await api("/api/window-layout/focus", chat(8));
    const batch = await open(ids);
    await sleep(5);
    await api("/api/window-layout/focus", chat(7));
    assert.equal(batch.urls.length, 6);
    assert.equal(batch.codex, undefined);
    assert.equal(new Set(batch.urls).size, 6);
    let browserCookie = "";
    await Promise.all(
      batch.urls.map(async (address: string, i: number) => {
        const url = new URL(address);
        assert.ok(url.origin === origin && url.pathname === "/" && !url.search);
        const ticket = new URLSearchParams(url.hash.slice(1)).get("connect");
        const redeem = () =>
          fetch(origin + "/api/pair/dashboard", {
            method: "POST",
            headers: { Origin: origin, "Content-Type": "application/json" },
            body: JSON.stringify({ ticket }),
          });
        const signedIn = await redeem();
        assert.equal(signedIn.status, 200);
        const cookie = signedIn.headers.get("set-cookie")!.split(";")[0]!;
        if (i === 0) browserCookie = cookie;
        const { next } = await signedIn.json();
        assert.equal(
          next,
          ids[i] === "terminal:retained"
            ? "/terminal?sessionId=retained"
            : "/thread/?thread=" + ids[i].replace(":", "/"),
        );
        assert.equal(
          (
            await fetch(origin + next, {
              headers: { Cookie: cookie },
            })
          ).status,
          200,
        );
        assert.equal((await redeem()).status, 401);
      }),
    );
    assert.equal((await sessions.info()).sessions.length, 1);
    assert.equal((await sessions.info()).codexWriters?.length, 2);
    // When six browser viewers are caught up, at least one must return
    // immediately instead of occupying all connections for the 3.5s poll.
    const route = origin + "/api/threads/codex/" + thread(4);
    const headers = { Cookie: browserCookie };
    const { snapshot } = await (await fetch(route, { headers })).json();
    const stop = new AbortController();
    const signal = AbortSignal.any([stop.signal, AbortSignal.timeout(2000)]);
    try {
      const first = await Promise.any(
        ids.map(() => {
          const query = new URLSearchParams({
            after: snapshot.revision,
            viewer: randomUUID(),
          });
          return fetch(route + "?" + query, { headers, signal });
        }),
      );
      assert.equal(first.status, 200);
      assert.deepEqual(await first.json(), {});
    } finally {
      stop.abort();
    }
    const idle = rows.find(
      (row: { id: string }) => row.id === chat(3).targetID,
    );
    assert.ok(idle.offer);
    assert.equal(
      (await open([idle.id], { desktop: true, offer: "stale" })).codex,
      undefined,
    );
    assert.equal(
      (await open([idle.id], { desktop: true, offer: idle.offer })).codex,
      thread(3),
    );
    assert.deepEqual(
      (await sessions.info()).codexWriters?.map((w) => w.id),
      [thread(4)],
    );
    // A terminal rename updates Codex itself. A stale editor and an
    // unconfirmed write must never fall back to a local session alias.
    const get = (path: string) => api(path, {}, "GET");
    const saved = (n: number) => "/api/threads/codex/" + thread(n);
    const rename = (id: string | null, name: string) =>
      api("/api/sessions/retained", { name, codexThreadId: id }, "PATCH");
    await assert.rejects(rename(null, "Wrong"), /409/);
    await assert.rejects(rename(thread(7), "Wrong"), /409/);
    const renamed = await rename(thread(9), "  Login flow notes  ");
    assert.equal(renamed.session.name, "Login flow notes");
    assert.equal(
      (await get("/api/sessions")).sessions[0].title,
      "Login flow notes",
    );
    assert.equal(
      (await get(saved(9))).snapshot.thread.title,
      "Login flow notes",
    );
    const nameOf = (list: { id: string; title: string }[], n: number) =>
      list.find((t) => t.id === thread(n))?.title;
    assert.equal(
      nameOf((await get("/api/codex/threads")).threads, 9),
      "Login flow notes",
    );
    assert.equal(
      (await menu()).rows.find(
        (r: { id: string }) => r.id === "terminal:retained",
      ).title,
      "Login flow notes",
    );
    await fs.writeFile(path.join(home, "ignore-name"), "");
    await assert.rejects(rename(thread(9), "Unconfirmed"), /409/);
    assert.equal((await sessions.info()).sessions[0]?.name, undefined);
    await fs.unlink(path.join(home, "ignore-name"));

    // A metadata-only edit from another App Server must update every
    // viewer, including when a retained live writer has an older title.
    const file = path.join(home, "thread-names.json");
    const previous = JSON.parse(await fs.readFile(file, "utf8"));
    await fs.writeFile(
      file,
      JSON.stringify({
        ...previous,
        [thread(4)]: "Desktop edit",
        [thread(9)]: "Desktop terminal",
      }),
    );
    await menu();
    const after = saved(4) + "?after=" + encodeURIComponent(snapshot.revision);
    for (let i = 0; i < 2; i++) {
      const next = (await get(after)).snapshot;
      assert.equal(next.thread.title, "Desktop edit");
      assert.notEqual(next.revision, snapshot.revision);
    }
    const catalog = await get("/api/sessions");
    assert.equal(catalog.sessions[0].name, "Desktop terminal");
    assert.equal(nameOf(catalog.codexWriters, 4), "Desktop edit");
    assert.equal(
      nameOf((await get("/api/threads")).threads, 4),
      "Desktop edit",
    );
    assert.deepEqual(
      await api(saved(4) + "/rename", { name: "Headset edit" }),
      { title: "Headset edit" },
    );
    assert.equal((await get(saved(4))).snapshot.thread.title, "Headset edit");
    assert.deepEqual(
      (await sessions.info()).codexWriters?.map((w) => w.id),
      [thread(4)],
    );
    const before = (await get(saved(7))).snapshot;
    await api(saved(7) + "/rename", { name: "Codex" });
    const changed = (
      await get(saved(7) + "?after=" + encodeURIComponent(before.revision))
    ).snapshot;
    assert.equal(changed.thread.title, "Codex");
    assert.equal((await menu()).rows[0].title, "Codex");
    assert.equal((await open([ids[0]], { desktop: true })).codex, thread(7));
    assert.equal((await open(ids, { instance: "replaced" })).unavailable, true);
    await api(
      "/api/window-layout",
      { version: 1, revision: 1, windows: [chat(4)] },
      "PUT",
    );
    assert.equal((await open([idle.id])).unavailable, true);
    assert.equal((await open(ids)).urls.length, 1);

    // A CLI can switch conversations after a resume. The immutable launch
    // identity still deduplicates retries, but an old name editor must fail.
    if (process.platform === "darwin") {
      const locks = path.join(home, "thread-writer-locks");
      await fs.mkdir(locks);
      const lock = path.join(locks, thread(12) + ".lock");
      const shim = path.join(home, "switched");
      await fs.writeFile(
        shim,
        '#!/bin/sh\nexec /usr/bin/lockf -k "' + lock + '" /bin/sleep 60\n',
        { mode: 0o700 },
      );
      await sessions.create({
        id: "switched",
        cwd,
        workspaceId: "fixture",
        profile: "codex",
        codexResume: { threadId: thread(11), title: "Original" },
        environment: { ...env, SLOPZOOKA_CODEX_COMMAND: '"' + shim + '"' },
      });
      for (let n = 0; n < 100 && !(await fs.stat(lock).catch(() => null)); n++)
        await sleep(20);
      const edit = (n: number) =>
        api(
          "/api/sessions/switched",
          { name: "New conversation", codexThreadId: thread(n) },
          "PATCH",
        );
      await assert.rejects(edit(11), /409/);
      assert.equal((await edit(12)).session.title, "New conversation");
      assert.equal(
        (await get("/api/sessions")).sessions.find(
          (s: { id: string }) => s.id === "switched",
        ).codexThreadId,
        thread(12),
      );
      assert.equal(
        (await sessions.info()).sessions.find((s) => s.id === "switched")
          ?.codexThreadId,
        thread(11),
      );
      assert.equal(
        (await get(saved(11))).snapshot.thread.title,
        "Private thread 11",
      );
      await sessions.end("switched");
    }
    assert.doesNotMatch(
      await fs.readFile(path.join(home, "calls.jsonl"), "utf8"),
      /"method":"turn\/(start|interrupt)"/,
    );
  },
);

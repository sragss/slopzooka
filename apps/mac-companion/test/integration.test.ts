import test from "node:test";
import assert from "node:assert/strict";
import { spawn, execFileSync } from "node:child_process";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import http from "node:http";
import https from "node:https";
import { once } from "node:events";
import { WebSocket, WebSocketServer } from "ws";
import { SessionServiceClient } from "../src/session-service-client.js";
import { readPreviewConfig } from "../src/preview-control.js";
import { FrontendService } from "../src/frontends.js";
import { tlsFetch } from "./https.js";
import { isClientMessage } from "../../../packages/protocol/src/index.js";

const delay = (ms = 30) => new Promise((r) => setTimeout(r, ms));
async function until<T>(
  fn: () => T | Promise<T>,
  timeout = 6000,
): Promise<NonNullable<T>> {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    const result = await fn();
    if (result) return result as NonNullable<T>;
    await delay();
  }
  throw new Error("Condition timed out");
}
async function listen(server: http.Server) {
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  return (server.address() as import("node:net").AddressInfo).port;
}
const logger = {
  info() {},
  warn() {},
  error() {},
  logDir: "",
  logFilePath: "",
};

test("protocol rejects malformed dimensions, identifiers, payloads and versions", () => {
  assert.equal(
    isClientMessage({ type: "take-control", sessionId: "session-1" }),
    true,
  );
  for (const value of [
    null,
    {},
    { type: "hello", version: 2 },
    { type: "input", sessionId: "x", data: 1 },
    { type: "input", sessionId: "x", data: "x", probeId: -1 },
    { type: "input", sessionId: "x", data: "x", probeId: "1" },
    { type: "input", sessionId: "x", data: "x", probeId: 0.5 },
    {
      type: "input",
      sessionId: "x",
      data: "x",
      probeId: Number.MAX_SAFE_INTEGER + 1,
    },
    { type: "take-control", sessionId: "../x" },
    { type: "resize", sessionId: "x", cols: Infinity, rows: 40 },
    { type: "resize", sessionId: "x", cols: 999999, rows: 40 },
    { type: "ack", sessionId: "../x", cursor: 1 },
    { type: "input", sessionId: "x", data: "x".repeat(65537) },
  ])
    assert.equal(isClientMessage(value), false);
  assert.equal(
    isClientMessage({
      type: "input",
      sessionId: "session-1",
      data: "x",
      probeId: 0,
    }),
    true,
  );
  assert.equal(
    isClientMessage({
      type: "resize",
      sessionId: "session-1",
      cols: 120,
      rows: 40,
    }),
    true,
  );
});

test(
  "host sessions survive disconnection, restore screens, isolate viewers, and deduplicate input",
  { timeout: 30000 },
  async () => {
    const home = await fs.mkdtemp(path.join(os.tmpdir(), "slz-integration-"));
    const placeholder = http.createServer();
    const port = await listen(placeholder);
    await new Promise<void>((r) => placeholder.close(() => r()));
    const worktree = path.join(home, "project");
    await fs.mkdir(worktree);
    const codexHome = path.join(home, "codex");
    await fs.mkdir(path.join(codexHome, "project"), { recursive: true });
    await fs.mkdir(path.join(home, "workspaces"));
    const record = {
      clusterId: "workspace-1",
      repo: {
        nameWithOwner: "test/project",
        owner: { login: "test" },
        name: "project",
      },
      profile: null,
      localCheckoutPath: worktree,
      worktreePath: worktree,
      branchName: "test",
      baseRef: "main",
      createdAt: new Date().toISOString(),
      updatedAt: new Date().toISOString(),
    };
    await fs.writeFile(
      path.join(home, "workspaces", "index.json"),
      JSON.stringify([record]),
    );
    const child = spawn(
      process.execPath,
      [
        "--import",
        "tsx",
        "--import",
        path.join(import.meta.dirname, "fixtures/github-network.mjs"),
        "src/server.ts",
      ],
      {
        cwd: path.resolve(import.meta.dirname, ".."),
        env: {
          ...process.env,
          GITHUB_TOKEN: "fixture-token",
          SLOPZOOKA_HOME: home,
          SLOPZOOKA_HOST: "127.0.0.1",
          SLOPZOOKA_PORT: String(port),
          PORTLESS_STATE_DIR: path.join(home, "portless"),
          SHELL: "/bin/sh",
          CODEX_HOME: codexHome,
          CLAUDE_CONFIG_DIR: path.join(home, "claude"),
          SLOPZOOKA_REPO_ROOTS: "",
          SLOPZOOKA_CODEX_COMMAND: `"${process.execPath}" "${path.resolve(import.meta.dirname, "fixtures/codex.mjs")}" --yolo`,
        },
        stdio: ["ignore", "pipe", "pipe"],
      },
    );
    let output = "";
    child.stdout.on("data", (d) => {
      output += d;
    });
    child.stderr.on("data", (d) => {
      output += d;
    });
    const base = `http://127.0.0.1:${port}`;
    const sockets: WebSocket[] = [];
    let shutdownChildPID: number | undefined;
    let token = "";
    const api = async (
      route: string,
      body?: unknown,
      method = body ? "POST" : "GET",
    ) => {
      const response = await fetch(base + route, {
        method,
        headers: {
          Authorization: `Bearer ${token}`,
          "Content-Type": "application/json",
        },
        body: body ? JSON.stringify(body) : undefined,
      });
      return { status: response.status, body: await response.json() };
    };
    const connect = async () => {
      const ws = new WebSocket(base.replace("http:", "ws:") + "/ws", {
        headers: { Authorization: `Bearer ${token}`, Origin: base },
      });
      sockets.push(ws);
      const messages: any[] = [];
      ws.on("message", (d) => messages.push(JSON.parse(d.toString())));
      await once(ws, "open");
      await until(() => messages.find((m) => m.type === "hello"));
      return { ws, messages, send: (m: unknown) => ws.send(JSON.stringify(m)) };
    };
    try {
      const code = await until(
        () => output.match(/pairing code: ([0-9]{4})\b/)?.[1],
      );
      // Cold startup installs the runtime before the service's eight-second readiness window.
      await until(async () => {
        try {
          return (await fetch(base + "/health")).ok;
        } catch {
          return false;
        }
      }, 15_000);
      assert.equal((await api("/api/sessions")).status, 401);
      assert.equal((await api("/api/codex/threads")).status, 401);
      assert.equal((await api("/api/repo-avatar?owner=test")).status, 401);
      assert.equal(
        (
          await api(
            "/api/sessions/terminal-1",
            { name: "Unauthorized" },
            "PATCH",
          )
        ).status,
        401,
      );
      const favicon = await fetch(base + "/favicon.png");
      assert.equal(favicon.status, 200, "favicon is available before pairing");
      assert.match(favicon.headers.get("content-type") ?? "", /image\/png/);
      assert.equal(
        Buffer.from(await favicon.arrayBuffer())
          .subarray(0, 8)
          .toString("hex"),
        "89504e470d0a1a0a",
      );
      const dashboardStyle = await fetch(base + "/harness.css");
      assert.equal(
        dashboardStyle.status,
        200,
        "pairing page styles are public",
      );
      assert.match(
        dashboardStyle.headers.get("content-type") ?? "",
        /text\/css/,
      );
      assert.equal(
        (await api("/api/sessions/missing.js", undefined, "DELETE")).status,
        401,
        "an API path ending in .js is not a public asset",
      );
      const badOrigin = await fetch(base + "/api/pair", {
        method: "POST",
        headers: {
          Origin: "http://evil.local",
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ code }),
      });
      assert.equal(badOrigin.status, 403);
      token = (await api("/api/pair", { code })).body.token;
      assert.ok(token);
      assert.deepEqual(await api("/api/repos/recent"), {
        status: 200,
        body: { viewerLogin: null, repos: [], githubUnavailable: true },
      });
      assert.deepEqual(await api("/api/owners"), {
        status: 503,
        body: { error: "GitHub owners are unavailable on your Mac." },
      });
      assert.deepEqual(await api("/api/repo-avatar?owner=Test"), {
        status: 200,
        body: { image: Buffer.from("avatar fixture").toString("base64") },
      });
      const browserAvatar = await fetch(
        base + "/api/repo-avatar?owner=test&format=image",
        {
          headers: { Authorization: `Bearer ${token}` },
        },
      );
      assert.equal(browserAvatar.status, 200);
      assert.equal(browserAvatar.headers.get("content-type"), "image/png");
      assert.equal(await browserAvatar.text(), "avatar fixture");
      assert.equal(
        (await api("/api/repo-avatar?owner=test.example")).status,
        400,
      );
      const clientId = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
      const fresh = await fetch(base + "/api/workspaces/workspace-1/sessions", {
        method: "POST",
        headers: {
          Authorization: `Bearer ${token}`,
          "Content-Type": "application/json",
          "X-SlopZooka-Client-ID": clientId,
        },
        body: JSON.stringify({ profile: "codex", sessionId: "fresh-codex" }),
      });
      assert.equal(fresh.status, 201);
      const launch = await until(async () => {
        const lines = await fs
          .readFile(path.join(codexHome, "calls.jsonl"), "utf8")
          .catch(() => "");
        return lines
          .trim()
          .split("\n")
          .filter(Boolean)
          .map((line) => JSON.parse(line))
          .find((call) => call.args?.includes("-c"));
      });
      assert.equal(launch.args[0], "--yolo");
      const mcpArgs: string[] = JSON.parse(launch.args[4].split("args=")[1]);
      assert.equal(mcpArgs.at(-1), "fresh-codex");
      const route = await readPreviewConfig(mcpArgs.at(-2)!);
      assert.equal(route.clientId, clientId);
      assert.equal(route.origin, base);
      assert.ok(route.token === token);
      assert.ok(!JSON.stringify(launch.args).includes(token));

      const terminal = await connect();
      terminal.send({ type: "attach", sessionId: "fresh-codex" });
      const terminalOutput = () =>
        terminal.messages
          .map((m) =>
            m.type === "attached"
              ? m.snapshot
              : m.type === "output"
                ? m.data
                : "",
          )
          .join("");
      const input = (data: string) =>
        terminal.send({ type: "input", sessionId: "fresh-codex", data });
      await until(() => terminalOutput().includes("Skip until next version"));
      assert.ok(terminalOutput().includes("› 1. Update now"));
      input("\x1b[B");
      await until(() => terminalOutput().includes("› 2. Skip"));
      assert.doesNotMatch(terminalOutput(), /Welcome to Codex|CODEX_READY/);
      input("\r");
      await until(() => terminalOutput().includes("Welcome to Codex"));
      input("\r");
      await until(() => terminalOutput().includes("CODEX_READY"));
      assert.doesNotMatch(terminalOutput(), /FIXTURE_UPDATE_SELECTED/);
      terminal.ws.close();

      await api("/api/sessions/fresh-codex", undefined, "DELETE");
      await until(
        async () =>
          (await api("/api/sessions")).body.sessions.find(
            (s: any) => s.id === "fresh-codex",
          )?.status === "exited",
      );
      await api("/api/sessions/fresh-codex", undefined, "DELETE");
      const codexCatalog = await api("/api/codex/threads");
      assert.equal(codexCatalog.status, 200);
      assert.equal(codexCatalog.body.threads.length, 25);
      const codexThread = codexCatalog.body.threads[1];
      const resumedThread = await api(
        `/api/codex/threads/${codexThread.id}/resume`,
        {
          sessionId: "resumed-thread",
        },
      );
      assert.equal(resumedThread.status, 201);
      const externalWorkspace = resumedThread.body.session.workspaceId;
      assert.match(externalWorkspace, /^codex-/);
      const shell = await api(`/api/workspaces/${externalWorkspace}/sessions`, {
        sessionId: "thread-shell",
        profile: null,
      });
      assert.equal(shell.status, 201);
      assert.equal(
        shell.body.session.cwd,
        await fs.realpath(path.join(codexHome, "project")),
      );
      assert.equal(
        (
          await api("/api/workspaces/codex-unowned/sessions", {
            sessionId: "unowned",
            profile: null,
          })
        ).status,
        404,
        "An arbitrary folder identifier cannot authorize a shell",
      );
      for (const id of ["resumed-thread", "thread-shell"]) {
        await api(`/api/sessions/${id}`, undefined, "DELETE");
        await until(
          async () =>
            (await api("/api/sessions")).body.sessions.find(
              (session: any) => session.id === id,
            )?.status === "exited",
        );
        await api(`/api/sessions/${id}`, undefined, "DELETE");
      }
      assert.equal(
        (await api("/api/frontends", { url: "file:///etc/passwd" })).status,
        400,
      );
      const savedFrontend = await api("/api/frontends", {
        url: "https://example.invalid/preview",
      });
      assert.equal(savedFrontend.status, 201);
      const frontendID = savedFrontend.body.frontend.id;
      const openedFrontend = await api("/api/frontends/open", {
        id: frontendID,
      });
      assert.equal(openedFrontend.status, 200);
      assert.equal(openedFrontend.body.frontend.transport, "direct");
      assert.equal(
        (await api(`/api/frontends/${frontendID}`, undefined, "DELETE")).status,
        200,
      );
      assert.equal(
        (await api("/api/frontends/open", { id: frontendID })).status,
        404,
      );
      assert.equal(
        (
          await api("/api/sessions/missing/input", {
            commandId: "one",
            text: "x",
            sendReturn: true,
          })
        ).status,
        404,
      );
      const create = () =>
        api("/api/workspaces/workspace-1/sessions", {
          sessionId: "terminal-1",
          profile: null,
        });
      // The server can create a session even when its response never reaches the client.
      const abandoned = await fetch(
        base + "/api/workspaces/workspace-1/sessions",
        {
          method: "POST",
          headers: {
            Authorization: `Bearer ${token}`,
            "Content-Type": "application/json",
            Origin: base,
          },
          body: JSON.stringify({ sessionId: "terminal-1", profile: null }),
        },
      );
      await abandoned.body?.cancel();
      assert.equal(abandoned.status, 201);
      const launches = await Promise.all([create(), create()]);
      assert.deepEqual(
        launches.map((r) => r.status),
        [201, 201],
        JSON.stringify(launches),
      );
      await api("/api/workspaces/workspace-1/sessions", {
        sessionId: "terminal-2",
        profile: null,
      });
      assert.equal((await api("/api/sessions")).body.sessions.length, 2);
      const nameContract = JSON.parse(
        await fs.readFile(
          new URL(
            "../../../packages/protocol/fixtures/session-names.v1.json",
            import.meta.url,
          ),
          "utf8",
        ),
      );
      assert.equal(launches[0].body.session.title, "terminal");
      const inventory = (await api("/api/sessions")).body;
      const initial = inventory.sessions;
      assert.deepEqual(inventory.codexWriters, []);
      assert.equal(
        initial.find((session: any) => session.id === "terminal-2").title,
        "terminal2",
      );
      assert.equal(initial[0].projectName, "project");
      assert.match(initial[0].workspaceName, /^[a-z]{3}-\d{2}-\d{4}$/);
      const workspaceRename = await api(
        "/api/workspaces/workspace-1",
        { name: "  Shared workspace  " },
        "PATCH",
      );
      assert.equal(workspaceRename.status, 200);
      assert.equal(workspaceRename.body.workspace.name, "Shared-workspace");
      assert.equal(
        workspaceRename.body.workspace.branchName,
        record.branchName,
      );
      assert.equal(workspaceRename.body.workspace.worktreePath, worktree);
      assert.ok(
        (await api("/api/sessions")).body.sessions.every(
          (session: any) => session.workspaceName === "Shared-workspace",
        ),
      );
      assert.equal(
        (await api("/api/workspaces")).body.workspaces[0].name,
        "Shared-workspace",
      );
      for (const name of ["", " ", 42, "x".repeat(121), "invalid\0name"]) {
        assert.equal(
          (await api("/api/workspaces/workspace-1", { name }, "PATCH")).status,
          400,
        );
      }
      assert.equal(
        (await api("/api/workspaces/missing", { name: "Missing" }, "PATCH"))
          .status,
        404,
      );
      const originalTitle = launches[0].body.session.title;
      const renamed = await api(
        "/api/sessions/terminal-1",
        { name: "  Fix\tthe\nlogin flow  " },
        "PATCH",
      );
      assert.equal(renamed.status, 200);
      assert.equal(renamed.body.session.name, nameContract.sessions[0].name);
      assert.equal(
        renamed.body.session.title,
        originalTitle,
        "The original title remains the fallback",
      );
      const namedSessions = (await api("/api/sessions")).body.sessions;
      assert.equal(
        namedSessions.find((s: any) => s.id === "terminal-1").name,
        nameContract.sessions[0].name,
      );
      assert.equal(
        namedSessions.find((s: any) => s.id === "terminal-2").name,
        undefined,
      );
      const duplicate = await api(
        "/api/sessions/terminal-2",
        { name: renamed.body.session.name },
        "PATCH",
      );
      assert.equal(duplicate.status, 200);
      assert.equal(duplicate.body.session.id, "terminal-2");
      assert.equal(duplicate.body.session.name, renamed.body.session.name);
      for (const name of ["", "   ", 42, "x".repeat(121), "invalid\0name"]) {
        assert.equal(
          (await api("/api/sessions/terminal-1", { name }, "PATCH")).status,
          400,
        );
      }
      assert.equal(
        (await api("/api/sessions/missing", { name: "Missing" }, "PATCH"))
          .status,
        404,
      );
      const cleared = await api(
        "/api/sessions/terminal-1",
        { name: null },
        "PATCH",
      );
      assert.equal(cleared.status, 200);
      assert.equal(cleared.body.session.name, undefined);
      assert.equal(cleared.body.session.title, originalTitle);
      assert.equal(
        (await api("/api/sessions")).body.sessions.length,
        2,
        "Rename cannot create a process",
      );
      const layoutHeaders = {
        Authorization: `Bearer ${token}`,
        "Content-Type": "application/json",
        "X-SlopZooka-Client-ID": "11111111-1111-1111-1111-111111111111",
      };
      const windowRecord = {
        id: "terminal-1",
        kind: "terminal",
        targetID: "terminal-1",
      };
      const saveLayout = (revision: number, windows: unknown[]) =>
        fetch(base + "/api/window-layout", {
          method: "PUT",
          headers: layoutHeaders,
          body: JSON.stringify({ version: 1, revision, windows }),
        });
      assert.equal((await saveLayout(0, [windowRecord])).status, 200);
      const first = await connect();
      assert.equal(first.messages[0].sessions.length, 2);
      first.send({ type: "attach", sessionId: "terminal-1" });
      const attached = await until(() =>
        first.messages.find((m) => m.type === "attached"),
      );
      assert.equal(attached.writable, true);
      first.send({
        type: "ack",
        sessionId: "terminal-1",
        cursor: attached.cursor,
      });
      const reader = await connect();
      reader.send({ type: "attach", sessionId: "terminal-1" });
      assert.equal(
        (await until(() => reader.messages.find((m) => m.type === "attached")))
          .writable,
        false,
      );
      reader.send({
        type: "input",
        sessionId: "terminal-1",
        data: "echo should-not-run\r",
      });
      assert.equal(
        (await until(() => reader.messages.find((m) => m.type === "error")))
          .code,
        "403",
      );
      const command = {
        commandId: "write-once",
        text: "printf 'once\\n' >> marker; echo $$ > pid; printf '\\033[?1049hSCREEN-CHECKPOINT'",
        sendReturn: true,
      };
      assert.equal(
        (await api("/api/sessions/terminal-1/input", command)).status,
        200,
      );
      assert.equal(
        (await api("/api/sessions/terminal-1/input", command)).status,
        200,
      );
      await until(async () => {
        try {
          return (
            (await fs.readFile(path.join(worktree, "marker"), "utf8")) ===
            "once\n"
          );
        } catch {
          return false;
        }
      });
      assert.equal(
        (
          await api("/api/sessions/terminal-1/input", {
            ...command,
            text: "different",
          })
        ).status,
        409,
      );
      // Shell echo includes the marker before printf executes. Wait for the actual
      // alternate-screen escape sequence, allowing PTY output to split across frames.
      await until(() =>
        first.messages
          .filter((m) => m.type === "output")
          .map((m) => m.data)
          .join("")
          .includes("\x1b[?1049hSCREEN-CHECKPOINT"),
      );
      const pid = Number(await fs.readFile(path.join(worktree, "pid"), "utf8"));
      first.ws.close();
      await once(first.ws, "close");
      reader.ws.close();
      await once(reader.ws, "close");
      const retainedLayout = await fetch(base + "/api/window-layout", {
        headers: layoutHeaders,
      }).then((response) => response.json());
      assert.deepEqual(
        retainedLayout.windows,
        [windowRecord],
        "disconnecting all viewers does not erase the desired window layout",
      );
      assert.equal((await saveLayout(retainedLayout.revision, [])).status, 200);
      assert.equal(
        (await api("/api/sessions")).body.sessions.find(
          (session: { id: string }) => session.id === "terminal-1",
        ).status,
        "running",
        "closing a saved window must not end its process",
      );
      process.kill(pid, 0);
      assert.equal(
        (await api("/api/sessions")).body.sessions.filter(
          (s: any) => s.status === "running",
        ).length,
        2,
      );
      const restored = await connect();
      restored.send({ type: "attach", sessionId: "terminal-1" });
      const checkpoint = await until(() =>
        restored.messages.find((m) => m.type === "attached"),
      );
      assert.ok(checkpoint.snapshot.includes("SCREEN-CHECKPOINT"));
      assert.ok(
        checkpoint.snapshot.includes("\x1b[?1049h"),
        "snapshot preserves alternate screen",
      );
      restored.send({
        type: "ack",
        sessionId: "terminal-1",
        cursor: checkpoint.cursor,
      });
      restored.send({
        type: "resize",
        sessionId: "terminal-1",
        cols: 90,
        rows: 30,
      });
      await until(() =>
        restored.messages.some(
          (m) => m.type === "attached" && m.session.cols === 90,
        ),
      );
      const resized = restored.messages
        .filter((m) => m.type === "attached")
        .at(-1);
      restored.send({
        type: "ack",
        sessionId: "terminal-1",
        cursor: resized.cursor,
      });
      restored.ws.close();
      await once(restored.ws, "close");
      const resumed = await connect();
      resumed.send({
        type: "attach",
        sessionId: "terminal-1",
        cursor: resized.cursor,
      });
      assert.equal(
        (await until(() => resumed.messages.find((m) => m.type === "attached")))
          .snapshot,
        undefined,
      );
      // A slow viewer stops receiving incremental frames; the host keeps running and checkpoints after overflow.
      const slow = await connect();
      slow.send({ type: "attach", sessionId: "terminal-2" });
      const slowStart = await until(() =>
        slow.messages.find((m) => m.type === "attached"),
      );
      slow.send({
        type: "ack",
        sessionId: "terminal-2",
        cursor: slowStart.cursor,
      });
      await api("/api/sessions/terminal-2/input", {
        commandId: "flood",
        text: "head -c 1200000 /dev/zero | tr '\\000' x; printf 'FLOOD-DONE'; touch flood-finished",
        sendReturn: true,
      });
      await until(async () =>
        fs.access(path.join(worktree, "flood-finished")).then(
          () => true,
          () => false,
        ),
      );
      await delay(150);
      const frames = slow.messages.filter((m) => m.type === "output");
      assert.ok(
        frames.reduce((n, f) => n + Buffer.byteLength(f.data), 0) < 200000,
        "unacknowledged output is bounded",
      );
      const last = frames.at(-1)!;
      slow.send({ type: "ack", sessionId: "terminal-2", cursor: last.cursor });
      const overflow = await until(() =>
        slow.messages.filter((m) => m.type === "attached").at(1),
      );
      assert.ok(overflow.snapshot.includes("FLOOD-DONE"));
      slow.ws.close();
      await once(slow.ws, "close");
      await api("/api/sessions/terminal-1/input", {
        commandId: "child",
        text: "sleep 60 & echo $! > child-pid",
        sendReturn: true,
      });
      const childPID = Number(
        await until(async () =>
          fs.readFile(path.join(worktree, "child-pid"), "utf8").catch(() => ""),
        ),
      );
      await api("/api/sessions/terminal-1", undefined, "DELETE");
      await until(() => {
        try {
          process.kill(childPID, 0);
          return false;
        } catch {
          return true;
        }
      });
      await until(
        async () =>
          (await api("/api/sessions")).body.sessions.find(
            (s: any) => s.id === "terminal-1",
          )?.status === "exited",
      );
      assert.equal(
        (
          await api("/api/sessions/terminal-1/input", {
            commandId: "late",
            text: "x",
            sendReturn: true,
          })
        ).status,
        409,
      );
      // Concurrent workspace mutations preserve both records and never share a temporary file.
      const second = { ...record, clusterId: "workspace-2" };
      await fs.writeFile(
        path.join(home, "workspaces", "index.json"),
        JSON.stringify([record, second]),
      );
      const archives = await Promise.all([
        api("/api/workspaces/workspace-1/archive", {}),
        api("/api/workspaces/workspace-2/archive", {}),
      ]);
      assert.deepEqual(
        archives.map((r) => r.status),
        [200, 200],
      );
      const index = JSON.parse(
        await fs.readFile(path.join(home, "workspaces", "index.json"), "utf8"),
      );
      assert.ok(index.every((r: any) => r.archivedAt));
      // New local repos use the existing worktree index and require no GitHub lookup.
      const createLocal = (repoName: string, requestId?: string) =>
        api("/api/repos/local", { repoName, requestId });
      const [created, retried] = await Promise.all([
        createLocal("Email Test", "create-local"),
        createLocal("email-test", "create-local"),
      ]);
      assert.equal(created.status, 201);
      assert.deepEqual(retried, created);
      assert.equal((await createLocal("email-test")).status, 409);
      const local = created.body;
      const localCatalog = await api("/api/repos/recent");
      assert.equal(localCatalog.status, 200);
      assert.equal(localCatalog.body.githubUnavailable, true);
      assert.deepEqual(
        localCatalog.body.repos.map(
          (repo: { nameWithOwner: string }) => repo.nameWithOwner,
        ),
        ["~local/email-test"],
      );
      assert.equal(local.repo.nameWithOwner, "~local/email-test");
      assert.equal(local.repo.source, "local");
      assert.equal(local.branchName, "main");
      assert.equal(
        execFileSync("git", ["-C", local.worktreePath, "remote"], {
          encoding: "utf8",
        }),
        "",
      );
      const launchLinked = (fields = {}) =>
        api("/api/workspaces/launch", {
          nameWithOwner: local.repo.nameWithOwner,
          requestId: "linked",
          ...fields,
        });
      const [linked, repeated] = await Promise.all([
        launchLinked(),
        launchLinked(),
      ]);
      assert.equal(linked.status, 201);
      assert.deepEqual(repeated, linked);
      assert.equal((await launchLinked({ requestId: "" })).status, 400);
      for (const fields of [
        { requestId: "create-local" },
        { baseRef: "main" },
        { profile: "codex" },
      ]) {
        assert.equal((await launchLinked(fields)).status, 409);
      }
      assert.notEqual(linked.body.worktreePath, local.worktreePath);
      assert.equal(linked.body.baseRef, "main");
      const reopened = await api(
        `/api/workspaces/${local.workspaceId}/reopen`,
        {},
      );
      assert.equal(reopened.body.worktreePath, local.worktreePath);
      const source = "/api/workspaces/" + local.workspaceId;
      const shared = await api(source + "/shared-worktree", {
        requestId: "4c10abe4-0391-4c91-ab93-a696d8fb825a",
      });
      assert.equal(shared.status, 201);
      assert.notEqual(shared.body.worktreePath, local.worktreePath);
      const native = source + "/codex-worktree";
      assert.equal(
        (await api(native, { profile: "claude", sessionId: "wrong-tool" }))
          .status,
        400,
      );
      const nativeLaunch = await api(native, {
        profile: "codex",
        sessionId: "native-codex",
        cwd: "/ignored",
      });
      assert.equal(nativeLaunch.status, 201);
      assert.equal(
        nativeLaunch.body.session.workspaceId,
        "pending-native-codex",
      );
      const nativeArgs = await until(async () => {
        const calls = await fs.readFile(
          path.join(codexHome, "calls.jsonl"),
          "utf8",
        );
        return calls
          .trim()
          .split("\n")
          .map((line) => JSON.parse(line))
          .find((call) => call.args?.includes("--worktree"))?.args;
      });
      assert.deepEqual(nativeArgs.slice(-4), [
        "--worktree",
        "--no-daemon",
        "--cd",
        local.worktreePath,
      ]);
      assert.equal(
        (
          await api("/api/workspaces/launch", {
            nameWithOwner: "~local/absent",
          })
        ).status,
        404,
      );
      await api("/api/sessions/terminal-2/input", {
        commandId: "shutdown-child",
        text: "nohup sleep 60 >/dev/null 2>&1 & echo $! > shutdown-child",
        sendReturn: true,
      });
      shutdownChildPID = Number(
        await until(() =>
          fs
            .readFile(path.join(worktree, "shutdown-child"), "utf8")
            .catch(() => ""),
        ),
      );
      const exited = once(child, "exit");
      child.kill("SIGTERM");
      await exited;
      const service = await SessionServiceClient.forHome(home);
      assert.ok(
        (await service.info()).sessions.some(
          (session) => session.id === "terminal-2",
        ),
        "HTTP shutdown preserves terminals",
      );
      process.kill(shutdownChildPID, 0);
      await service.stop();
      await until(() => {
        try {
          process.kill(shutdownChildPID!, 0);
          return false;
        } catch {
          return true;
        }
      }, 2000);
    } finally {
      for (const ws of sockets) ws.terminate();
      child.kill("SIGTERM");
      if (child.exitCode === null)
        await Promise.race([once(child, "exit"), delay(4000)]);
      if (shutdownChildPID) {
        try {
          process.kill(shutdownChildPID, "SIGKILL");
        } catch {
          // The process may have already exited during shutdown.
        }
      }
      if (child.exitCode === null) child.kill("SIGKILL");
      const service = await SessionServiceClient.forHome(home);
      await service.stop().catch(() => {});
      await fs.rm(path.dirname(service.socketPath), {
        recursive: true,
        force: true,
      });
      await fs.rm(home, { recursive: true, force: true });
    }
  },
);

test(
  "Portless catalog and gateway reuse names, preserve HTTP/WebSocket routing, and release listeners",
  { timeout: 15000 },
  async () => {
    const dir = await fs.mkdtemp(path.join(os.tmpdir(), "slz-portless-"));
    const oldState = process.env.PORTLESS_STATE_DIR,
      oldHost = process.env.SLOPZOOKA_HOST;
    process.env.PORTLESS_STATE_DIR = dir;
    process.env.SLOPZOOKA_HOST = "127.0.0.1";
    const seen: string[] = [];
    const upstream = http.createServer((req, res) => {
      seen.push(req.headers.host!);
      if (req.url === "/action") {
        // Next.js Server Actions compare Origin with X-Forwarded-Host.
        const origin = new URL(req.headers.origin!);
        res.statusCode =
          origin.host === req.headers["x-forwarded-host"] ? 200 : 403;
        res.end(JSON.stringify(req.headers));
        return;
      }
      res.end(`app:${req.url}`);
    });
    const wss = new WebSocketServer({ server: upstream });
    wss.on("connection", (ws) => ws.on("message", (data) => ws.send(data)));
    const port = await listen(upstream);
    await fs.writeFile(path.join(dir, "proxy.port"), String(port));
    await fs.writeFile(path.join(dir, "proxy.tls"), "0");
    const route = {
      hostname: "feature.web.localhost",
      port: 4999,
      pid: process.pid,
    };
    const routes = (values: unknown) =>
      fs.writeFile(path.join(dir, "routes.json"), JSON.stringify(values));
    await routes([route]);
    const manager = new FrontendService(logger, {
      listeners: async () => [],
      home: dir,
    });
    try {
      assert.equal(
        (await manager.getCatalog()).frontends[0]?.id,
        route.hostname,
      );
      const [one, two] = await Promise.all([
        manager.openFrontend(route.hostname),
        manager.openFrontend(route.hostname),
      ]);
      assert.equal(one.exposedPort, two.exposedPort);
      const base = `http://127.0.0.1:${one.exposedPort}`;
      assert.equal((await fetch(base)).status, 401);
      const access = await fetch(
        `${base}/__slz_access?token=${one.accessToken}`,
        { redirect: "manual" },
      );
      const cookie = access.headers.get("set-cookie")!.split(";")[0]!;
      assert.equal(access.status, 303);
      assert.equal(
        await (
          await fetch(base + "/nested?x=1", { headers: { Cookie: cookie } })
        ).text(),
        "app:/nested?x=1",
      );
      assert.equal(seen.at(-1), `${route.hostname}:${port}`);
      const action = await fetch(base + "/action", {
        method: "POST",
        headers: {
          Cookie: cookie,
          Origin: base,
          "X-Forwarded-Host": "untrusted.invalid",
        },
      });
      assert.equal(action.status, 200);
      const forwarded = (await action.json()) as Record<string, string>;
      assert.equal(forwarded["x-forwarded-host"], forwarded.host);
      assert.equal(forwarded["x-forwarded-proto"], "http");
      const foreignAction = await fetch(base + "/action", {
        method: "POST",
        headers: { Cookie: cookie, Origin: "https://foreign.invalid" },
      });
      assert.equal(foreignAction.status, 403);
      const ws = new WebSocket(base.replace("http:", "ws:") + "/hmr", {
        headers: { Cookie: cookie },
      });
      await once(ws, "open");
      ws.send("hot-update");
      assert.equal((await once(ws, "message"))[0].toString(), "hot-update");
      ws.close();
      await once(ws, "close");
      await routes([route, { ...route, hostname: "api.localhost" }]);
      const apiRoute = await manager.openFrontend("api.localhost");
      const otherAccess = await fetch(
        `http://127.0.0.1:${apiRoute.exposedPort}/__slz_access?token=${apiRoute.accessToken}`,
        { redirect: "manual" },
      );
      assert.notEqual(
        otherAccess.headers.get("set-cookie")!.split("=")[0],
        cookie.split("=")[0],
      );
      await routes([{ ...route, port: 4111 }]);
      assert.equal(
        (await manager.openFrontend(route.hostname)).exposedPort,
        one.exposedPort,
      );
      await fs.writeFile(path.join(dir, "proxy.tls"), "partial");
      assert.ok((await manager.getCatalog()).warning);
      assert.equal(
        (await fetch(base, { headers: { Cookie: cookie } })).status,
        200,
      );
      await fs.writeFile(path.join(dir, "proxy.tls"), "0");
      // Validation must finish before a new proxy configuration can close live gateways.
      await fs.writeFile(path.join(dir, "proxy.port"), String(port + 1));
      await routes([{ ...route, port: "invalid" }]);
      assert.ok((await manager.getCatalog()).warning);
      assert.equal(
        (await fetch(base, { headers: { Cookie: cookie } })).status,
        200,
      );
      await fs.writeFile(path.join(dir, "proxy.port"), String(port));
      await fs.writeFile(path.join(dir, "routes.json"), "partial JSON");
      const stale = await manager.getCatalog();
      assert.equal(stale.frontends.length, 1);
      assert.ok(stale.warning);
      await routes([]);
      assert.equal((await manager.getCatalog()).frontends.length, 0);
      await assert.rejects(fetch(base));
      await fs.writeFile(path.join(dir, "proxy.lan"), "127.0.0.1");
      await routes([{ ...route, hostname: "web.local" }]);
      assert.equal(
        (await manager.openFrontend("web.local")).exposedPort,
        undefined,
      );
      await fs.unlink(path.join(dir, "proxy.lan"));
      await routes([route]);
      const opening = manager.openFrontend(route.hostname);
      const stopped = manager.stop();
      await assert.rejects(opening, /shutting down/);
      await stopped;
      await assert.rejects(
        manager.openFrontend(route.hostname),
        /shutting down/,
      );
    } finally {
      await manager.stop();
      wss.close();
      await new Promise<void>((r) => upstream.close(() => r()));
      if (oldState === undefined) delete process.env.PORTLESS_STATE_DIR;
      else process.env.PORTLESS_STATE_DIR = oldState;
      if (oldHost === undefined) delete process.env.SLOPZOOKA_HOST;
      else process.env.SLOPZOOKA_HOST = oldHost;
      await fs.rm(dir, { recursive: true, force: true });
    }
  },
);

test("branch resolution follows repository default and fails for an invalid explicit branch", async () => {
  const { resolveBaseRef } = await import("../src/workspace.js");
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), "slz-branches-"));
  const git = (...args: string[]) =>
    execFileSync("git", ["-C", dir, ...args], { stdio: "pipe" });
  try {
    git("init", "-b", "main");
    git(
      "-c",
      "user.name=Test",
      "-c",
      "user.email=test@example.invalid",
      "commit",
      "--allow-empty",
      "-m",
      "initial",
    );
    git("branch", "master");
    git("update-ref", "refs/remotes/origin/main", "HEAD");
    git("update-ref", "refs/remotes/origin/master", "HEAD");
    const repo = {
      nameWithOwner: "test/repo",
      defaultBranch: "main",
    } as import("../src/github.js").RecentRepo;
    assert.equal(await resolveBaseRef(dir, repo), "origin/main");
    assert.equal(await resolveBaseRef(dir, repo, "master"), "origin/master");
    await assert.rejects(
      resolveBaseRef(dir, repo, "typo"),
      /Requested branch does not exist/,
    );
  } finally {
    await fs.rm(dir, { recursive: true, force: true });
  }
});

test(
  "HTTPS Portless gateway validates its CA and hostname and forwards application authorization",
  { timeout: 15000 },
  async () => {
    const dir = await fs.mkdtemp(path.join(os.tmpdir(), "slz-tls-"));
    const previous = process.env.PORTLESS_STATE_DIR,
      previousHost = process.env.SLOPZOOKA_HOST;
    process.env.PORTLESS_STATE_DIR = dir;
    process.env.SLOPZOOKA_HOST = "127.0.0.1";
    execFileSync(
      "openssl",
      [
        "req",
        "-x509",
        "-newkey",
        "rsa:2048",
        "-nodes",
        "-keyout",
        path.join(dir, "key.pem"),
        "-out",
        path.join(dir, "ca.pem"),
        "-days",
        "1",
        "-subj",
        "/CN=fixture.localhost",
        "-addext",
        "subjectAltName=DNS:fixture.localhost",
      ],
      { stdio: "ignore" },
    );
    const upstream = https.createServer(
      {
        key: await fs.readFile(path.join(dir, "key.pem")),
        cert: await fs.readFile(path.join(dir, "ca.pem")),
      },
      (req, res) => {
        assert.equal(
          req.headers.authorization,
          "Bearer application-credential",
        );
        assert.ok(!req.headers.cookie?.includes("slz_"));
        assert.equal(req.headers["x-forwarded-proto"], "https");
        assert.equal(req.headers["x-forwarded-host"], req.headers.host);
        assert.equal(new URL(req.headers.origin!).host, req.headers.host);
        res.end("trusted HTTPS");
      },
    );
    const port = await listen(upstream as any);
    await fs.writeFile(path.join(dir, "proxy.port"), String(port));
    await fs.writeFile(path.join(dir, "proxy.tls"), "1");
    await fs.writeFile(
      path.join(dir, "routes.json"),
      JSON.stringify([
        { hostname: "fixture.localhost", port: 4222, pid: process.pid },
      ]),
    );
    const manager = new FrontendService(logger, {
      listeners: async () => [],
      home: dir,
    });
    try {
      const opened = await manager.openFrontend("fixture.localhost");
      const base = `https://127.0.0.1:${opened.exposedPort}`;
      const access = await tlsFetch(
        `${base}/__slz_access?token=${opened.accessToken}`,
        opened.certificateAuthority!,
      );
      const cookie = access.headers.get("set-cookie")!.split(";")[0]!;
      const response = await tlsFetch(base, opened.certificateAuthority!, {
        headers: {
          Cookie: `${cookie}; slz_session=never-forward`,
          Authorization: "Bearer application-credential",
          Origin: base,
        },
      });
      assert.equal(response.status, 200);
      assert.equal(await response.text(), "trusted HTTPS");
      const saved = await manager.addURL(`https://fixture.localhost:${port}/`);
      assert.equal((await manager.getCatalog()).frontends.length, 1);
      const savedOpen = await manager.openFrontend(saved.id);
      const savedBase = `https://127.0.0.1:${savedOpen.exposedPort}`;
      const savedAccess = await tlsFetch(
        `${savedBase}/__slz_access?token=${savedOpen.accessToken}`,
        savedOpen.certificateAuthority!,
      );
      const savedResponse = await tlsFetch(
        savedBase,
        savedOpen.certificateAuthority!,
        {
          headers: {
            Cookie: savedAccess.headers.get("set-cookie")!.split(";")[0]!,
            Authorization: "Bearer application-credential",
            Origin: savedBase,
          },
        },
      );
      assert.equal(
        await savedResponse.text(),
        "trusted HTTPS",
        "deduplicating a saved Portless URL preserves its certificate authority",
      );
    } finally {
      await manager.stop();
      await new Promise<void>((r) => upstream.close(() => r()));
      if (previous === undefined) delete process.env.PORTLESS_STATE_DIR;
      else process.env.PORTLESS_STATE_DIR = previous;
      if (previousHost === undefined) delete process.env.SLOPZOOKA_HOST;
      else process.env.SLOPZOOKA_HOST = previousHost;
      await fs.rm(dir, { recursive: true, force: true });
    }
  },
);

test(
  "concurrent real worktree launches serialize clone/fetch/index and migrate legacy records",
  { timeout: 20000 },
  async () => {
    const home = await fs.mkdtemp(path.join(os.tmpdir(), "slz-launches-"));
    const source = path.join(home, "remote");
    await fs.mkdir(source);
    const git = (...args: string[]) =>
      execFileSync("git", ["-C", source, ...args], { stdio: "pipe" });
    git("init", "-b", "main");
    git(
      "-c",
      "user.name=Test",
      "-c",
      "user.email=test@example.invalid",
      "commit",
      "--allow-empty",
      "-m",
      "initial",
    );
    git("branch", "master");
    const oldHome = process.env.SLOPZOOKA_HOME,
      oldCount = process.env.GIT_CONFIG_COUNT;
    const index = Number(oldCount ?? "0");
    const key = `GIT_CONFIG_KEY_${index}`,
      value = `GIT_CONFIG_VALUE_${index}`;
    const oldKey = process.env[key],
      oldValue = process.env[value];
    process.env.SLOPZOOKA_HOME = path.join(home, "host");
    process.env.GIT_CONFIG_COUNT = String(index + 1);
    process.env[key] = `url.file://${source}.insteadOf`;
    process.env[value] = "git@github.com:test/project.git";
    try {
      // Fresh module instance so environment-owned storage paths are isolated from other fixtures.
      const { WorkspaceService } = await import(
        new URL("../src/workspace.ts?launch-fixture", import.meta.url).href
      );
      const service = new WorkspaceService(logger);
      const repo = {
        name: "project",
        nameWithOwner: "test/project",
        sshUrl: "git@github.com:test/project.git",
        defaultBranch: "main",
        owner: { login: "test" },
      };
      const creation = {
        nameWithOwner: repo.nameWithOwner,
        profile: null,
        requestId: "create",
        createVisibility: "private",
      };
      const [one, two] = await Promise.all([
        service.launchWorkspace(creation, async () => repo),
        service.launchWorkspace(
          { nameWithOwner: repo.nameWithOwner, profile: null },
          async () => repo,
        ),
      ]);
      assert.notEqual(one.workspaceId, two.workspaceId);
      assert.notEqual(one.worktreePath, two.worktreePath);
      assert.equal(one.baseRef, "origin/main");
      assert.equal(two.baseRef, "origin/main");
      assert.equal((await service.listWorkspaces(100)).length, 2);
      await fs.access(one.worktreePath);
      await fs.access(two.worktreePath);
      const summary = (
        id: string,
        profile: "codex" | "claude" | null,
        workspaceId = one.workspaceId,
      ) => ({
        id,
        profile,
        workspaceId,
        title: "Legacy title",
        cwd: one.worktreePath,
        cols: 80,
        rows: 24,
        status: "running" as const,
        exitCode: null,
      });
      const originals = [
        summary("a", "codex"),
        summary("b", "codex"),
        summary("c", "claude"),
        summary("d", null),
        summary("e", "codex", two.workspaceId),
      ];
      const labels = await service.describeSessions(originals);
      assert.deepEqual(
        labels.map((session) => session.title),
        ["codex", "codex2", "claude", "terminal", "codex"],
      );
      // Hold an unrelated clone. Both projection and label backfill must
      // finish before releasing Git, including a concurrent index rename.
      const stub = path.join(home, "git");
      const started = path.join(home, "started");
      const release = path.join(home, "release");
      await fs.writeFile(
        stub,
        `#!/bin/sh
# The registry still needs Git to verify the checkout being renamed.
if [ "$1" != clone ]; then exec /usr/bin/git "$@"; fi
touch "${started}"
while [ ! -e "${release}" ]; do sleep 0.02; done
exit 1
`,
        { mode: 0o700 },
      );
      const originalPath = process.env.PATH;
      process.env.PATH = home + path.delimiter + originalPath;
      const clone = assert.rejects(
        service.launchWorkspace(
          { nameWithOwner: "test/other", profile: null },
          async () => ({ ...repo, name: "other", nameWithOwner: "test/other" }),
        ),
      );
      try {
        await until(() =>
          fs.access(started).then(
            () => true,
            () => false,
          ),
        );
        const reads = Promise.all([
          service.describeSessions(originals),
          service.describeSessions([summary("f", "codex")]),
          service.describeSessions([summary("g", "codex")]),
          service.renameWorkspace(one.workspaceId, "Renamed"),
        ]);
        const result = await Promise.race([reads, delay(2000)]);
        assert.ok(result, "Session metadata waited for Git");
        const [existing, third, fourth] = result;
        assert.equal(existing[0].title, "codex");
        assert.deepEqual([third[0].title, fourth[0].title].sort(), [
          "codex3",
          "codex4",
        ]);
      } finally {
        process.env.PATH = originalPath;
        await fs.writeFile(release, "");
        await clone;
      }
      const reloaded = new WorkspaceService(logger);
      const repeatedCreation = async () =>
        assert.fail("Repeated remote repository creation");
      assert.deepEqual(
        await reloaded.launchWorkspace(creation, repeatedCreation),
        one,
      );
      await assert.rejects(
        reloaded.launchWorkspace(
          { ...creation, createVisibility: "public" },
          repeatedCreation,
        ),
        /different request/,
      );
      const after = await reloaded.describeSessions([
        summary("f", "codex"),
        summary("g", "codex"),
      ]);
      assert.equal(after[0].workspaceName, "Renamed");
      assert.deepEqual(after.map((s) => s.title).sort(), ["codex3", "codex4"]);
      assert.equal(
        (await reloaded.describeSessions([originals[1]]))[0].title,
        "codex2",
        "Removal/reordering and companion replacement never renumber labels",
      );
      const named = await reloaded.renameWorkspace(
        one.workspaceId,
        "  Named\tworkspace  ",
      );
      assert.equal(named.name, "Named-workspace");
      assert.equal(named.branchName, one.branchName);
      assert.equal(named.worktreePath, one.worktreePath);
      assert.ok(
        (await service.describeSessions(originals))
          .filter((session) => session.workspaceId === one.workspaceId)
          .every((session) => session.workspaceName === "Named-workspace"),
      );
      assert.equal(
        (
          await service.describeSessions([{ ...originals[0], name: "Custom" }])
        )[0].name,
        "Custom",
      );
      assert.equal(
        (await service.describeSessions([summary("__proto__", "claude")]))[0]
          .title,
        "claude2",
      );

      await assert.rejects(
        service.launchWorkspace(
          {
            nameWithOwner: repo.nameWithOwner,
            profile: null,
            baseRef: "missing",
          },
          async () => repo,
        ),
        /Requested branch does not exist/,
      );
      assert.equal((await service.listWorkspaces(100)).length, 2);
    } finally {
      for (const [name, original] of [
        ["SLOPZOOKA_HOME", oldHome],
        ["GIT_CONFIG_COUNT", oldCount],
        [key, oldKey],
        [value, oldValue],
      ] as const) {
        if (original === undefined) delete process.env[name];
        else process.env[name] = original;
      }
      await fs.rm(home, { recursive: true, force: true });
    }
  },
);

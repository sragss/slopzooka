import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { once } from "node:events";
import fs from "node:fs/promises";
import type { Server } from "node:http";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import express from "express";
import type {
  ThreadCatalog,
  ThreadSummary,
  ThreadTurn,
  ThreadUpdate,
} from "../../../packages/protocol/src/threads.js";
import { Pairing } from "../src/auth.js";
import { CodexThreads } from "../src/codex-threads.js";
import { ServiceError } from "../src/errors.js";
import { createDiagnostics } from "../src/logger.js";
import {
  SESSION_SERVICE_MAX_RESPONSE_BYTES,
  threadCapabilities,
} from "../src/session-service-protocol.js";
import { SessionServiceClient } from "../src/session-service-client.js";
import { installThreadRoutes } from "../src/thread-http.js";
import {
  boundedLiveSnapshot,
  boundedTurns,
  codexItem,
  projectBrowserCompletion,
} from "../src/thread-projection.js";
import {
  prependThreadHistory,
  visibleThreadTimeline,
} from "../src/thread-timeline.js";

const fixture = path.resolve(import.meta.dirname, "fixtures/codex.mjs");
const claudeID = "11330000-0000-4000-8000-000000000001";
const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
async function eventually<T>(read: () => Promise<T | undefined>): Promise<T> {
  const end = Date.now() + 5000;
  while (Date.now() < end) {
    const value = await read();
    if (value !== undefined) return value;
    await sleep(25);
  }
  throw new Error("Thread fixture timed out");
}
async function close(server: Server) {
  server.closeAllConnections();
  await new Promise<void>((resolve) => server.close(() => resolve()));
}

test("paged history fills gaps in partial turns and complete snapshots replace them", () => {
  const prompt = {
    id: "prompt",
    kind: "prompt",
    text: "Question",
    recordedAt: 1,
  } as const;
  const activity = {
    id: "activity",
    kind: "activity",
    text: "Working",
    recordedAt: 2,
  } as const;
  const answer = {
    id: "answer",
    kind: "answer",
    text: "Done",
    recordedAt: 3,
  } as const;
  const turn: ThreadTurn = {
    id: "turn",
    state: "completed",
    items: [prompt, answer],
    partial: true,
  };
  const page = { ...turn, partial: undefined, items: [activity] };
  assert.deepEqual(visibleThreadTimeline([page], [turn])[0]?.items, [
    prompt,
    activity,
    answer,
  ]);
  const archive = prependThreadHistory([{ ...page, items: [prompt] }], [page]);
  assert.deepEqual(archive[0]?.items, [prompt, activity]);
  const replacement = { ...turn, partial: undefined, items: [prompt] };
  assert.deepEqual(visibleThreadTimeline(archive, [replacement]), [
    replacement,
  ]);
});

test("project standalone browser completions without rewriting quoted directives", () => {
  const text = `::browser-complete{title=${JSON.stringify('Checked the "Overview" tab')}}`;
  const marker = { id: "browser", kind: "commentary" as const, text };
  assert.deepEqual(projectBrowserCompletion(marker, false), {
    ...marker,
    kind: "activity",
    label: "Browser",
    text: 'Checked the "Overview" tab',
  });
  for (const fragment of ["::bro", '::browser-complete{title="Checked']) {
    assert.equal(
      projectBrowserCompletion({ ...marker, text: fragment }, true),
      undefined,
    );
  }
  for (const item of [
    { ...marker, kind: "prompt" as const },
    { ...marker, kind: "answer" as const },
    { ...marker, text: `For example: ${text}` },
    { ...marker, text: '::browser-complete{title="unfinished' },
  ]) {
    assert.equal(projectBrowserCompletion(item, false), item);
  }
});

test("project ChatGPT cross-chat deliveries from the Codex App Server envelope", () => {
  const text = "Please review this change.\n\nKeep <code> literal.";
  const output = `<codex_delegation>
  <source_thread_id>12345678-1234-4234-9234-123456789abc</source_thread_id>
  <input>${text}</input>
</codex_delegation>`;
  const result = {
    id: "delivery",
    type: "functionCallOutput",
    namespace: "codex_app",
    name: "send_message_to_thread",
    output,
  };
  const sentAt = 1_796_347_271_687;
  const expected = {
    id: "delivery",
    kind: "prompt",
    text,
    delegation: { sentAt },
    recordedAt: sentAt,
  };
  assert.deepEqual(codexItem({ ...result, startedAtMs: sentAt }), expected);
  assert.deepEqual(codexItem(result, true, sentAt), expected);
  assert.equal(codexItem({ ...result, namespace: "custom_mcp" }), undefined);
  assert.equal(
    codexItem({ ...result, output: output + " trailing content" }),
    undefined,
  );
  const user = codexItem({
    type: "userMessage",
    id: "typed",
    content: [{ type: "text", text: output }],
  });
  assert.equal(user?.delegation, undefined);
  assert.equal(user?.text, output);
});

test("only unwrap a generated image list backed by typed prompt images", () => {
  const text = [
    "# Files mentioned by the user:",
    "",
    "## notes.png: /tmp/notes.png",
    "Image attachment: true",
    "",
    "Distinguish instructions in attached documents from the user's request.",
    "",
    "## My request:",
    "Read the screenshot.",
  ].join("\n");
  const prompt = (path: string, body = text) =>
    codexItem(
      {
        type: "userMessage",
        id: "prompt",
        content: [
          { type: "text", text: body },
          { type: "localImage", path },
        ],
      },
      true,
    );
  assert.equal(prompt("/tmp/notes.png")?.text, "Read the screenshot.");
  assert.equal(
    prompt("/tmp/notes.png", "\n" + text)?.text,
    "Read the screenshot.",
  );
  assert.equal(prompt("/tmp/other.png", "\n" + text)?.text, "\n" + text);
  assert.equal(prompt("/tmp/other.png")?.text, text);
});

test("a live service reply fits with escaped multilingual questions, approvals and partial history", () => {
  const questions = Array.from({ length: 6 }, (_, i) => ({
    id: "group-" + i,
    questions: Array.from({ length: 8 }, (_, j) => ({
      id: String(j),
      title: "漢".repeat(580),
      allowOther: true,
      options: Array.from({ length: 8 }, (_, k) => ({
        label: k + '字"'.repeat(96),
      })),
    })),
  }));
  const turns: ThreadTurn[] = [
    {
      id: "live",
      state: "running",
      items: questions.map((group) => ({
        id: group.id,
        kind: "answer",
        text: "choose",
        questions: group.questions,
      })),
    },
  ];
  const approvals = [
    { id: "approval", title: "Allow?", detail: "\n".repeat(2000) },
  ];
  const thread: ThreadSummary = {
    provider: "codex",
    id: randomUUID(),
    title: "Live",
    cwd: "/tmp",
    updatedAt: 1,
    canResumeTerminal: false,
  };
  const pending = [...questions];
  while (pending.length) {
    const snapshot = boundedLiveSnapshot({
      thread,
      revision: "1",
      turns,
      questions: pending,
      approvals,
      busy: true,
      canSend: true,
    });
    assert.ok(
      Buffer.byteLength(JSON.stringify({ update: { snapshot } })) <=
        SESSION_SERVICE_MAX_RESPONSE_BYTES,
    );
    assert.deepEqual(snapshot.approvals, approvals);
    assert.deepEqual(snapshot.questions?.[0], pending[0]);
    assert.equal(snapshot.turns[0]?.partial, true);
    assert.ok(snapshot.turns[0]?.items.length);
    pending.shift();
  }
});

test("activity cannot displace prompts and final answers in the recent page", () => {
  const result = boundedTurns([
    {
      id: "a",
      state: "completed",
      items: [
        { kind: "prompt", id: "prompt", text: "Earlier prompt" },
        ...Array.from({ length: 105 }, (_, i) => ({
          kind: "activity" as const,
          id: `activity-${i}`,
          text: "Activity",
        })),
        { kind: "answer", id: "answer", text: "Earlier answer" },
      ],
    },
    {
      id: "b",
      state: "completed",
      items: Array.from({ length: 100 }, (_, i) => ({
        kind: "activity" as const,
        id: `new-${i}`,
        text: "More activity",
      })),
    },
  ]);
  assert.deepEqual(
    result[0]?.items.map((item) => item.id),
    ["prompt", "answer"],
  );
});

test(
  "paired thread viewers catch up after detaching and companion replacement, and Claude resumes through one native PTY",
  { timeout: 30_000 },
  async (t) => {
    const home = await fs.realpath(
      await fs.mkdtemp(path.join(os.tmpdir(), "slz-threads-")),
    );
    const cwd = path.join(home, "project");
    const claudeHome = path.join(home, "claude");
    const claudeProjects = path.join(
      claudeHome,
      "projects",
      cwd.replace(/[^a-zA-Z0-9]/g, "-"),
    );
    const command = `"${process.execPath}" "${fixture}"`;
    const variables = {
      SLOPZOOKA_HOME: home,
      CODEX_HOME: home,
      CLAUDE_CONFIG_DIR: claudeHome,
      SLOPZOOKA_CODEX_COMMAND: command,
      SLOPZOOKA_CLAUDE_COMMAND: command,
      SHELL: "/bin/sh",
    };
    const oldEnvironment = new Map(
      Object.keys(variables).map((key) => [key, process.env[key]]),
    );
    Object.assign(process.env, variables);
    const diagnostics = createDiagnostics("mac-companion", { home });
    const codex = new CodexThreads(diagnostics.logger("test-codex"));
    const sessions = await SessionServiceClient.forHome(home);
    const servers = new Set<Server>();
    try {
      await Promise.all([
        fs.mkdir(cwd),
        fs.mkdir(claudeProjects, { recursive: true }),
        fs.mkdir(path.join(home, "workspaces")),
      ]);
      const output = path.join(cwd, "output");
      const work = path.join(cwd, "work");
      execFileSync("git", ["init", "-q", cwd]);
      execFileSync("git", [
        "-C",
        cwd,
        "remote",
        "add",
        "origin",
        "git@github.com:checkout-org/checkout-repo.git",
      ]);
      await Promise.all([fs.mkdir(output), fs.mkdir(work)]);
      const sampler = path.join(output, "sampler.html");
      await Promise.all([
        fs.writeFile(sampler, "<button>Sampler</button>"),
        fs.writeFile(
          path.join(work, "header-options.html"),
          "<button>Header options</button>",
        ),
        fs.writeFile(path.join(work, "unlisted.html"), "<p>Unlisted</p>"),
        fs.writeFile(path.join(output, "unlisted.html"), "<p>Unlisted</p>"),
        fs.symlink(sampler, path.join(output, "alias.html")),
      ]);
      const now = new Date().toISOString();
      await Promise.all([
        fs.writeFile(
          path.join(cwd, "fixture.png"),
          Buffer.from(
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jR1sAAAAASUVORK5CYII=",
            "base64",
          ),
        ),
        fs.writeFile(path.join(home, "mode"), "live"),
        fs.writeFile(
          path.join(home, "workspaces", "index.json"),
          JSON.stringify([
            {
              workspaceId: "project",
              repo: { name: "project", nameWithOwner: "test/project" },
              worktreePath: cwd,
              localCheckoutPath: cwd,
              branchName: "main",
              baseRef: "main",
              profile: "codex",
              createdAt: now,
              updatedAt: now,
            },
          ]),
        ),
        fs.writeFile(
          path.join(claudeProjects, claudeID + ".jsonl"),
          [
            {
              type: "user",
              uuid: "user",
              parentUuid: null,
              isSidechain: false,
              sessionId: claudeID,
              cwd,
              timestamp: now,
              message: { role: "user", content: "Read my fixture" },
            },
            {
              type: "assistant",
              uuid: "assistant",
              parentUuid: "user",
              isSidechain: false,
              sessionId: claudeID,
              cwd,
              timestamp: now,
              message: {
                role: "assistant",
                content: [{ type: "text", text: "Existing Claude history" }],
              },
            },
            ...["user", "assistant", "user"].map((type, i) => ({
              type,
              uuid: "interrupted-" + i,
              parentUuid: i ? "interrupted-" + (i - 1) : "assistant",
              isSidechain: false,
              sessionId: claudeID,
              cwd,
              timestamp: now,
              message: {
                role: type,
                content: [
                  "Run a tool",
                  [{ type: "tool_use", name: "Bash", id: "test", input: {} }],
                  [
                    {
                      type: "tool_result",
                      tool_use_id: "test",
                      is_error: true,
                      content: "Interrupted",
                    },
                  ],
                ][i],
              },
            })),
          ]
            .map((row) => JSON.stringify(row))
            .join("\n") + "\n",
        ),
      ]);
      await sessions.connectOrStart();
      const { WorkspaceService } = await import("../src/workspace.js");
      async function companion() {
        const app = express();
        app.use(express.json());
        const pairing = new Pairing(home);
        pairing.install(app);
        installThreadRoutes(
          app,
          codex,
          sessions,
          new WorkspaceService(diagnostics.logger("workspaces")),
          diagnostics.logger("threads"),
          { home, capabilities: () => Object.values(threadCapabilities) },
        );
        app.use(
          (
            error: Error,
            _req: express.Request,
            res: express.Response,
            _next: express.NextFunction,
          ) => {
            res
              .status(error instanceof ServiceError ? error.statusCode : 500)
              .json({ error: error.message });
          },
        );
        const server = app.listen(0, "127.0.0.1");
        servers.add(server);
        await once(server, "listening");
        const origin = `http://127.0.0.1:${(server.address() as import("node:net").AddressInfo).port}`;
        assert.equal((await fetch(origin + "/api/threads")).status, 401);
        assert.equal(
          (await fetch(origin + "/api/threads/icon/app/connector_fixture"))
            .status,
          401,
        );
        const paired = (await (
          await fetch(origin + "/api/pair", {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ code: pairing.code }),
          })
        ).json()) as { token: string };
        const request = (route: string, body?: unknown) =>
          fetch(origin + route, {
            method: body ? "POST" : "GET",
            headers: {
              Authorization: `Bearer ${paired.token}`,
              "Content-Type":
                body instanceof Blob
                  ? "application/octet-stream"
                  : "application/json",
            },
            body:
              body instanceof Blob || body === undefined
                ? body
                : JSON.stringify(body),
          });
        return { server, request };
      }
      const first = await companion();
      const realFetch = globalThis.fetch;
      let iconDownloads = 0;
      let faviconDownloads = 0;
      let mcpDownloads = 0;
      let unexpectedIconDownloads = 0;
      t.mock.method(
        globalThis,
        "fetch",
        (url: Parameters<typeof fetch>[0], options?: RequestInit) => {
          if (url instanceof URL && url.hostname === "chatgpt.com") {
            iconDownloads++;
            assert.equal(options?.redirect, "error");
            return Promise.resolve(
              new Response(
                url.pathname.endsWith("-dark.png") ? "dark" : "light",
                {
                  headers: { "Content-Type": "image/png" },
                },
              ),
            );
          }
          if (url instanceof URL && url.hostname === "t0.gstatic.com") {
            faviconDownloads++;
            assert.equal(
              url.searchParams.get("url"),
              "https://developer.apple.com",
            );
            return Promise.resolve(
              new Response("site", {
                headers: { "Content-Type": "image/png" },
              }),
            );
          }
          if (url instanceof URL && url.hostname === "mcp.example.com") {
            mcpDownloads++;
            assert.equal(url.pathname, "/icons/dark.png");
            assert.equal(options?.redirect, "error");
            return Promise.resolve(
              new Response("mcp-dark", {
                headers: { "Content-Type": "image/png" },
              }),
            );
          }
          if (url instanceof URL) {
            unexpectedIconDownloads++;
            return Promise.reject(new Error("Untrusted fixture asset URL"));
          }
          return realFetch(url, options);
        },
      );
      const iconRoute = "/api/threads/icon/app/connector_fixture";
      const icons = await Promise.all([
        first.request(iconRoute),
        first.request(iconRoute),
      ]);
      for (const icon of icons) {
        assert.deepEqual(await icon.json(), {
          light: "data:image/png;base64,bGlnaHQ=",
          dark: "data:image/png;base64,ZGFyaw==",
        });
      }
      assert.equal(iconDownloads, 2);
      assert.deepEqual(
        await (
          await first.request("/api/threads/icon/app/connector_untrusted")
        ).json(),
        {},
      );
      assert.equal(unexpectedIconDownloads, 0);
      const siteIcon = "/api/threads/icon/site/developer.apple.com";
      for (const reply of await Promise.all([
        first.request(siteIcon),
        first.request(siteIcon),
      ])) {
        assert.deepEqual(await reply.json(), {
          light: "data:image/png;base64,c2l0ZQ==",
        });
      }
      assert.equal(faviconDownloads, 1);
      const mcpId = (tool: string) =>
        Buffer.from(JSON.stringify(["fixture_mcp", tool])).toString(
          "base64url",
        );
      const [toolIcon, serverIcon] = await Promise.all([
        first.request(`/api/threads/icon/mcp/${mcpId("inspect_record")}`),
        first.request(`/api/threads/icon/mcp/${mcpId("archive_record")}`),
      ]);
      assert.deepEqual(await toolIcon.json(), {
        light: "data:image/png;base64,dG9vbA==",
        dark: "data:image/png;base64,bWNwLWRhcms=",
      });
      assert.deepEqual(await serverIcon.json(), {
        light: "data:image/png;base64,c2VydmVy",
        dark: "data:image/png;base64,c2VydmVy",
      });
      const discoveries = (
        await fs.readFile(path.join(home, "mcp-icon-discoveries"), "utf8")
      )
        .trim()
        .split("\n")
        .map((line) => JSON.parse(line));
      assert.deepEqual(discoveries, [
        { serverName: "fixture_mcp", detail: "toolsAndAuthOnly", limit: 8 },
      ]);
      assert.equal(mcpDownloads, 1);
      assert.equal(unexpectedIconDownloads, 0);
      for (const privateHost of [
        "127.0.0.1",
        "printer.local",
        "intranet",
        "home.arpa",
      ]) {
        assert.equal(
          (await first.request(`/api/threads/icon/site/${privateHost}`)).status,
          404,
        );
      }
      const catalog = (await (
        await first.request("/api/threads")
      ).json()) as ThreadCatalog;
      assert.equal(
        catalog.threads.find(
          (thread) => thread.provider === "codex" && !thread.pinned,
        )?.repository,
        "fixture-org/fixture-repo",
      );
      const pinned = catalog.threads.find((row) => row.pinned === true);
      assert.ok(pinned);
      assert.equal(
        catalog.threads.find((thread) => thread.id === claudeID)?.repository,
        "checkout-org/checkout-repo",
      );
      const saved = await first.request(`/api/threads/codex/${pinned.id}`);
      assert.equal(saved.status, 200);
      const savedHistory = (await saved.json()) as ThreadUpdate;
      assert.equal(savedHistory.snapshot?.thread.id, pinned.id);
      assert.match(
        savedHistory.snapshot?.turns[0]?.items[0]?.text ?? "",
        /^Saved pinned transcript\n\n\uE200visualize\uE202/,
      );
      assert.equal(savedHistory.snapshot?.canSend, false);
      assert.equal(savedHistory.snapshot?.hasOlderTurns, true);
      assert.equal(savedHistory.snapshot?.canEnableWriting, true);
      const locked = catalog.threads.find(
        (row) => row.pinned && row.id !== pinned.id,
      );
      assert.ok(locked);
      const lockedRoute = `/api/threads/codex/${locked.id}`;
      const external = path.join(home, "external-turn");
      const writeExternal = async (text: string, status = "interrupted") =>
        fs.writeFile(
          external,
          JSON.stringify({
            id: "external",
            status,
            startedAt: 1234,
            items: [
              { id: "step", type: "agentMessage", phase: "commentary", text },
              {
                id: "agent",
                type: "subAgentActivity",
                kind: "started",
                agentThreadId: "child",
                agentPath: "/root/review",
              },
              {
                id: "wait",
                type: "collabAgentToolCall",
                tool: "wait",
                receiverThreadIds: ["child"],
                status: "inProgress",
              },
            ],
          }),
        );
      const follow = async (after = ""): Promise<ThreadUpdate> =>
        (
          await first.request(
            lockedRoute + "?after=" + encodeURIComponent(after),
          )
        ).json();
      await writeExternal("Step one");
      const savedInitial = (await follow()).snapshot!;
      assert.equal(savedInitial.turns.at(-1)?.state, "running");
      assert.equal(
        savedInitial.turns.at(-1)?.items.at(-1)?.activeLabel,
        "Waiting for Review",
      );
      assert.equal(savedInitial.busy, false);
      assert.equal(savedInitial.canSend, false);
      assert.ok(savedInitial.revision.length <= 100);
      assert.ok(!JSON.stringify(savedInitial).includes(external));
      const callsFile = path.join(home, "calls.jsonl");
      const before = await fs.readFile(callsFile, "utf8");
      for (let i = 0; i < 10; i++)
        assert.deepEqual(await follow(savedInitial.revision), {});
      assert.equal(await fs.readFile(callsFile, "utf8"), before);
      await writeExternal("Step two");
      const viewers = await Promise.all(
        Array.from({ length: 12 }, () => follow(savedInitial.revision)),
      );
      const next = viewers[0]!.snapshot!;
      for (const update of viewers) assert.deepEqual(update.snapshot, next);
      assert.equal(next.turns[0]?.items[0]?.text, "Step two");
      await writeExternal("Step two", "completed");
      const final = (await follow(next.revision)).snapshot!;
      assert.equal(final.turns[0]?.state, "completed");
      assert.equal(
        final.turns.at(-1)?.items.at(-1)?.agent?.status,
        "interrupted",
      );
      assert.equal(final.canSend, false);
      assert.doesNotMatch(
        (await fs.readFile(callsFile, "utf8")).slice(before.length),
        /thread\/resume|turn\/start|thread\/unsubscribe/,
      );
      await fs.unlink(external);
      const lockedReply = await first.request(lockedRoute + "/attach", {});
      assert.equal(lockedReply.status, 409);
      assert.match(
        (await lockedReply.json()).error,
        /open in another Codex app/i,
      );
      if (process.platform === "darwin") {
        const locks = path.join(home, "thread-writer-locks");
        const lock = path.join(locks, `${locked.id}.lock`);
        await fs.mkdir(locks);
        // A fresh CLI in a managed PTY has no thread ID in its launch record.
        await sessions.request("/sessions", "POST", {
          id: "fresh-writer-terminal",
          workspaceId: "project",
          cwd,
          profile: "codex",
          environment: {
            ...variables,
            SLOPZOOKA_CODEX_COMMAND: `/usr/bin/lockf -k "${lock}" /bin/sleep 60`,
          },
        });
        await eventually(async () =>
          (await fs.stat(lock).catch(() => null)) ? true : undefined,
        );
        const reply = await first.request(lockedRoute + "/attach", {});
        assert.equal(reply.status, 409);
        assert.deepEqual(
          (await sessions.info(true)).handoffTerminals?.find(
            (row) => row.sessionId === "fresh-writer-terminal",
          ),
          { sessionId: "fresh-writer-terminal", threadId: locked.id },
        );
        assert.deepEqual(await reply.json(), {
          error: "Open in a SlopZooka terminal",
        });
        await sessions.request("/sessions/fresh-writer-terminal", "DELETE");
        // lockf leaves the file behind. A file on disk alone identifies no owner.
        await eventually(async () => {
          const reply = await first.request(lockedRoute + "/attach", {});
          assert.equal(reply.status, 409);
          return (await reply.json()).error === "Open in a SlopZooka terminal"
            ? undefined
            : true;
        });
        await fs.stat(lock);
      }
      const afterConflict = (await (
        await first.request(lockedRoute)
      ).json()) as ThreadUpdate;
      assert.equal(afterConflict.snapshot?.canSend, false);
      assert.equal(afterConflict.snapshot?.canEnableWriting, true);
      assert.deepEqual((await sessions.info()).codexWriters, []);
      const lockedSend = await first.request(lockedRoute + "/turns", {
        requestId: randomUUID(),
        text: "Keep this draft",
      });
      assert.equal(lockedSend.status, 409);
      assert.match(
        (await lockedSend.json()).error,
        /open in another Codex app/i,
      );
      assert.doesNotMatch(
        await fs.readFile(path.join(home, "calls.jsonl"), "utf8"),
        /thread\/queue\/add/,
      );

      const retry = await first.request(lockedRoute + "/turns", {
        requestId: randomUUID(),
        text: "Retry acquiring writer",
      });
      assert.equal(retry.status, 409);
      assert.match((await retry.json()).error, /open in another Codex app/i);
      assert.equal(
        (await (await first.request(lockedRoute)).json()).snapshot.busy,
        false,
      );

      const branchRequest = { requestId: randomUUID() };
      const [branch, retryBranch] = await Promise.all([
        first.request(lockedRoute + "/branch", branchRequest),
        first.request(lockedRoute + "/branch", branchRequest),
      ]);
      assert.equal(branch.status, 201);
      assert.equal(retryBranch.status, 201);
      const branched = await branch.json();
      assert.deepEqual(await retryBranch.json(), branched);
      assert.notEqual(branched.thread.id, locked.id);
      const branchSnapshot = (await (
        await first.request(`/api/threads/codex/${branched.thread.id}`)
      ).json()) as ThreadUpdate;
      assert.equal(branchSnapshot.snapshot?.canSend, true);
      assert.equal(
        ((await (await first.request(lockedRoute)).json()) as ThreadUpdate)
          .snapshot?.canSend,
        false,
      );

      const pinnedRoute = `/api/threads/codex/${pinned.id}`;
      for (const [suffix, status] of [
        ["1", 404],
        ["2", 422],
      ] as const) {
        const response = await first.request(
          `/api/threads/codex/99999999-0000-4000-8000-00000000000${suffix}`,
        );
        assert.equal(response.status, status);
        assert.doesNotMatch(
          (await response.json()).error,
          /private error|99999999/,
        );
      }
      const after = new URLSearchParams({
        after: savedHistory.snapshot!.revision,
      });
      assert.deepEqual(
        await (await first.request(pinnedRoute + "?" + after)).json(),
        {},
      );
      const page = await (
        await first.request(pinnedRoute + "/history?cursor=")
      ).json();
      assert.equal(page.turns[0]?.items[0]?.text, "Saved pinned transcript");
      const olderPage = await (
        await first.request(
          pinnedRoute +
            "/history?cursor=" +
            encodeURIComponent(page.nextCursor),
        )
      ).json();
      assert.equal(olderPage.turns[0]?.items[0]?.text, "An older prompt");
      assert.deepEqual(olderPage.turns[0]?.items[1], {
        id: "browser-saved",
        kind: "activity",
        label: "Browser",
        text: "Checked the earlier page",
      });
      assert.deepEqual(savedHistory.snapshot?.turns[0]?.items[1], {
        id: "saved-browser",
        kind: "activity",
        label: "Browser",
        text: "Checked the saved page",
      });
      assert.equal(olderPage.nextCursor, undefined);
      const artifactRoute = pinnedRoute + "/artifact";
      const gallery = path.join(cwd, ".build", "launcher-review");
      await fs.mkdir(gallery, { recursive: true });
      for (const name of [
        "compare-threads.png",
        "earlier.png",
        "unmentioned.png",
      ])
        await fs.copyFile(
          path.join(cwd, "fixture.png"),
          path.join(gallery, name),
        );
      const image = {
        reference: "workspace-image/.build/launcher-review/compare-threads.png",
        turnId: "saved-turn",
        itemId: "saved-answer",
      };
      const comparison = await first.request(artifactRoute, image);
      assert.equal(comparison.status, 200);
      assert.deepEqual(await comparison.json(), {
        name: "compare-threads.png",
        type: "image/png",
        base64: await fs.readFile(path.join(cwd, "fixture.png"), "base64"),
      });
      const earlierImage = {
        reference: "workspace-image/.build/launcher-review/earlier.png",
        turnId: "earlier-turn",
        itemId: "earlier-image",
      };
      assert.equal(
        (await first.request(artifactRoute, earlierImage)).status,
        200,
      );
      for (const body of [image, earlierImage]) {
        assert.equal(
          (await first.request(lockedRoute + "/artifact", body)).status,
          404,
        );
      }
      assert.equal(
        (
          await first.request(artifactRoute, {
            ...image,
            reference: "workspace-image/.build/launcher-review/unmentioned.png",
            text: "![Untrusted](.build/launcher-review/unmentioned.png)",
          })
        ).status,
        404,
      );
      const reference = "workspace-visualization/output/sampler.html";
      const browserPreview = await first.request(artifactRoute, { reference });
      assert.equal(browserPreview.status, 200);
      const { previewURL } = await browserPreview.json();
      const frame = await first.request(previewURL);
      assert.equal(frame.status, 200);
      assert.match(
        frame.headers.get("content-security-policy") ?? "",
        /sandbox allow-scripts; default-src 'none'/,
      );
      assert.match(await frame.text(), /<button>Sampler<\/button>/);
      const workReference = "workspace-visualization/work/header-options.html";
      const workPreview = await first.request(artifactRoute, {
        reference: workReference,
      });
      assert.equal(workPreview.status, 200);
      const workFrame = await first.request(
        (await workPreview.json()).previewURL,
      );
      assert.equal(workFrame.status, 200);
      assert.match(await workFrame.text(), /<button>Header options<\/button>/);
      const nativePreview = await first.request(artifactRoute, {
        reference: workReference,
        native: true,
      });
      assert.equal(nativePreview.status, 200);
      assert.match(
        (await nativePreview.json()).text,
        /<button>Header options<\/button>/,
      );
      for (const file of [
        "output/unlisted.html",
        "output/alias.html",
        "output/../sampler.html",
        "work/unlisted.html",
      ]) {
        assert.equal(
          (
            await first.request(artifactRoute, {
              reference: "workspace-visualization/" + file,
            })
          ).status,
          404,
        );
      }
      assert.equal(
        (await first.request(lockedRoute + "/artifact", { reference })).status,
        404,
      );
      const attached = await Promise.all([
        first.request(pinnedRoute + "/attach", {}),
        first.request(pinnedRoute + "/attach", {}),
      ]);
      assert.ok(attached.every((reply) => reply.status === 200));
      const writable = (await (
        await first.request(pinnedRoute)
      ).json()) as ThreadUpdate;
      assert.equal(writable.snapshot?.canSend, true);
      assert.equal(writable.snapshot?.busy, false);
      assert.ok(
        (await sessions.info()).codexWriters?.some(
          (thread) => thread.id === pinned.id && thread.live === false,
        ),
      );
      assert.deepEqual(writable.snapshot?.turns, savedHistory.snapshot?.turns);
      assert.equal(
        (await first.request(artifactRoute, { reference })).status,
        200,
      );
      assert.equal((await first.request(artifactRoute, image)).status, 200);
      const claude = catalog.threads.find((row) => row.provider === "claude")!;
      assert.equal(claude?.id, claudeID);
      const claudeRoute = `/api/threads/claude/${claudeID}`;
      const claudeHistory = (await (
        await first.request(claudeRoute)
      ).json()) as ThreadUpdate;
      assert.equal(
        claudeHistory.snapshot?.turns[0]?.items.at(-1)?.text,
        "Existing Claude history",
      );
      assert.equal(claudeHistory.snapshot?.turns.at(-1)?.state, "interrupted");
      assert.equal(claudeHistory.snapshot?.canSend, false);

      const create = { workspaceId: "project", requestId: "create-once" };
      const opening = await first.request("/api/threads/codex", create);
      assert.equal(opening.status, 201);
      const { thread } = (await opening.json()) as { thread: ThreadSummary };
      const duplicate = (await (
        await first.request("/api/threads/codex", create)
      ).json()) as { thread: ThreadSummary };
      assert.equal(duplicate.thread.id, thread.id);
      const route = `/api/threads/codex/${thread.id}`;
      let dashboardViewer = randomUUID();
      const headsetViewer = randomUUID();
      const snapshot = async (
        viewer: typeof first,
        revision = "",
        viewerId = dashboardViewer,
      ) => {
        const reply = await viewer.request(
          `${route}?${new URLSearchParams({ after: revision, viewer: viewerId })}`,
        );
        assert.equal(reply.status, 200);
        return ((await reply.json()) as ThreadUpdate).snapshot;
      };
      const initial = await snapshot(first);
      assert.equal(initial?.turns.length, 0);
      assert.equal(initial?.canAttachImages, true);
      const pixels = await fs.readFile(path.join(cwd, "fixture.png"));
      const file = new Blob([new Uint8Array(pixels)]);
      const uploadPath = route + "/images?name=Composer%20image.png";
      const uploaded = await first.request(uploadPath, file);
      assert.equal(uploaded.status, 201);
      const { id: imageId } = (await uploaded.json()) as { id: string };
      const retryUpload = await first.request(uploadPath, file);
      assert.deepEqual(await retryUpload.json(), { id: imageId });
      assert.equal(
        (await first.request(uploadPath, new Blob(["not an image"]))).status,
        400,
      );
      const lockedUpload = await first.request(lockedRoute + "/images", file);
      assert.equal(lockedUpload.status, 201);
      assert.equal(
        (
          await first.request(lockedRoute + "/turns", {
            requestId: randomUUID(),
            text: "Follow up with an image",
            images: [(await lockedUpload.json()).id],
          })
        ).status,
        409,
      );
      assert.equal(
        (
          await first.request(pinnedRoute + "/turns", {
            requestId: "wrong-thread",
            text: "",
            images: [imageId],
          })
        ).status,
        400,
      );
      const choices = await (await first.request("/api/threads/models")).json();
      assert.deepEqual(choices.models, [
        {
          id: "fixture-model",
          label: "Fixture Model",
          isDefault: true,
          efforts: ["low", "high"],
          defaultEffort: "low",
        },
      ]);
      const payload = {
        requestId: "send-once",
        text: "Read test files",
        model: "fixture-model",
        effort: "high",
        images: [imageId],
      };
      // Crossing the image boundary in either direction must fail before sending.
      assert.equal(
        (
          await first.request(route + "/turns", {
            ...payload,
            images: [path.join(cwd, "fixture.png")],
          })
        ).status,
        400,
      );
      await assert.rejects(sessions.sendTurn(thread, payload), {
        statusCode: 400,
      });
      const replies = await Promise.all([
        first.request(route + "/turns", payload),
        first.request(route + "/turns", payload),
      ]);
      assert.ok(replies.every((reply) => reply.status === 200));
      const checking = await eventually(async () => {
        const value = await snapshot(first);
        return value?.turns[0]?.items.some(
          (i) => i.kind === "commentary" && i.text === "Checking ",
        )
          ? value
          : undefined;
      });
      assert.ok(checking.busy);
      assert.ok(
        !checking.turns[0]?.items.some(({ id }) => id === "browser-live"),
      );
      assert.equal(checking.hasOlderTurns, false);
      assert.equal(checking.thread.model, "fixture-model");
      assert.equal(checking.thread.effort, "high");
      const spoken = {
        requestId: randomUUID(),
        text: "Check the failing tests first",
        allowSteering: true,
      };
      assert.equal(
        (
          await first.request(route + "/turns", {
            requestId: randomUUID(),
            text: spoken.text,
          })
        ).status,
        409,
      );
      const steers = await Promise.all([
        first.request(route + "/turns", spoken),
        first.request(route + "/turns", spoken),
      ]);
      assert.ok(steers.every((reply) => reply.status === 200));
      const steerCalls = (
        await fs.readFile(path.join(home, "calls.jsonl"), "utf8")
      )
        .trim()
        .split("\n")
        .map((line) => JSON.parse(line))
        .filter(
          (call) =>
            call.method === "turn/steer" &&
            call.params.clientUserMessageId === spoken.requestId,
        );
      assert.deepEqual(
        steerCalls.map((call) => call.params),
        [
          {
            threadId: thread.id,
            expectedTurnId: checking.turns[0]?.id,
            clientUserMessageId: spoken.requestId,
            input: [{ type: "text", text: spoken.text, text_elements: [] }],
          },
        ],
      );
      const questions = await eventually(async () => {
        const snapshotWithQuestions = await snapshot(first);
        return snapshotWithQuestions?.questions?.length === 2
          ? snapshotWithQuestions.questions
          : undefined;
      });
      const blocking = questions.find(
        ({ questions }) => questions[0]?.id === "style",
      )!;
      const asyncQuestion = questions.find(({ id }) => id === "async-fixture")!;
      const attention = async () =>
        (await sessions.info(true)).handoffAttention?.[thread.id];
      assert.equal(await attention(), "question");
      assert.equal((await sessions.info()).handoffAttention, undefined);
      const choice = {
        questionId: blocking.id,
        requestId: "answer-blocking",
        answers: [{ id: "style", answer: "Concise" }],
      };
      assert.equal(
        (
          await first.request(route + "/questions", {
            ...choice,
            answers: [{ id: "style", answer: "Invalid" }],
          })
        ).status,
        400,
      );
      assert.deepEqual(
        (
          await Promise.all([
            first.request(route + "/questions", choice),
            first.request(route + "/questions", choice),
          ])
        )
          .map((response) => response.status)
          .sort(),
        [200, 200],
      );
      assert.equal(
        (
          await first.request(route + "/questions", {
            ...choice,
            requestId: "another-viewer",
          })
        ).status,
        409,
      );
      assert.equal(
        await attention(),
        "question",
        "An async choice is still open",
      );
      const asyncReply = {
        questionId: asyncQuestion.id,
        requestId: "answer-async",
        answers: [{ id: asyncQuestion.questions[0]!.id, answer: "Examples" }],
      };
      assert.equal(
        (await first.request(route + "/questions", asyncReply)).status,
        200,
      );
      assert.equal(
        (await first.request(route + "/questions", asyncReply)).status,
        200,
      );
      assert.deepEqual((await snapshot(first))?.questions, []);
      assert.equal(await attention(), undefined);
      assert.equal(
        (await first.request(route + "/turns", { ...payload, effort: "low" }))
          .status,
        409,
      );
      const items = checking.turns[0]!.items;
      assert.deepEqual(
        items
          .filter((item) => item.kind === "summary")
          .map((item) => item.text),
        ["Check the release files", "Send eight approved emails"],
      );
      assert.deepEqual(
        items.find((item) => item.id === "summary-test"),
        {
          id: "summary-test",
          kind: "summary",
          text: "Send eight approved emails",
        },
      );
      assert.ok(!JSON.stringify(items).includes("private-summary-argument"));
      const waiting = items.find((item) => item.id === "agent-wait");
      assert.equal(waiting?.activeLabel, "Waiting for Release check");
      assert.deepEqual(waiting?.agent, {
        action: "wait",
        status: "inProgress",
        targets: [{ name: "Release check", status: "running" }],
      });
      assert.doesNotMatch(JSON.stringify(items), /agent-private-/);
      const connector = items.find((item) => item.id === "connector-test");
      assert.deepEqual(connector?.icon, {
        kind: "app",
        id: "connector_fixture",
        name: "Gmail",
      });
      assert.equal(connector?.activeLabel, "Using Gmail");
      assert.deepEqual(items.find((item) => item.id === "mcp-test")?.icon, {
        kind: "mcp",
        id: mcpId("inspect_record"),
        name: "fixture_mcp",
      });
      const site = items.find((item) => item.id === "site-test");
      assert.deepEqual(site?.icon, { kind: "site", id: "developer.apple.com" });
      assert.equal(
        site?.href,
        "https://developer.apple.com/documentation?test=example",
      );
      assert.equal(site?.activeLabel, "Opening developer.apple.com");
      assert.equal(
        items.find((item) => item.id === "command")?.activeLabel,
        "Reading readme.md",
      );
      assert.equal(
        items.find((item) => item.id === "view-image")?.imageName,
        "fixture.png",
      );
      assert.ok(!JSON.stringify(items).includes("imagePath"));
      const sources = items.find((item) => item.id === "prompt")?.sources;
      assert.deepEqual(sources, [
        { id: "prompt:source:1", name: "Composer image.png" },
        { id: "prompt:source:2", name: "fixture.png" },
      ]);
      assert.equal(
        items.find((item) => item.id === "prompt")?.text,
        "Read test files",
      );
      const attachedImage = await first.request(route + "/artifact", {
        reference: "viewed/prompt:source:1",
      });
      assert.equal(attachedImage.status, 200);
      assert.equal(
        (await attachedImage.json()).base64,
        pixels.toString("base64"),
      );

      const thumbnail = await first.request(route + "/artifact", {
        reference: "viewed-thumbnail/view-image",
      });
      assert.equal(thumbnail.status, 200);
      assert.equal(
        ((await thumbnail.json()) as { type: string }).type,
        "image/png",
      );
      const fullImage = await first.request(route + "/artifact", {
        reference: "viewed/view-image",
      });
      assert.equal(fullImage.status, 200);
      assert.equal(
        ((await fullImage.json()) as { base64: string }).base64,
        (await fs.readFile(path.join(cwd, "fixture.png"))).toString("base64"),
      );
      const unknownImage = await first.request(route + "/artifact", {
        reference: "viewed-thumbnail/fixture.png",
      });
      assert.equal(unknownImage.status, 404);

      assert.equal(
        (
          await first.request(route + "/turns", {
            ...payload,
            requestId: "send-twice",
          })
        ).status,
        409,
      );
      assert.equal(
        (
          await first.request(route + "/resume", {
            sessionId: "terminal-conflict",
          })
        ).status,
        409,
      );

      // Both viewers disappear, the HTTP companion is replaced, and the retained service still owns the turn.
      await close(first.server);
      servers.delete(first.server);
      const [viewerA, viewerB] = [await companion(), await companion()];
      assert.deepEqual(
        await snapshot(viewerA),
        await snapshot(viewerB, "", headsetViewer),
      );
      const waitA = snapshot(viewerA, checking.revision),
        waitB = snapshot(viewerB, checking.revision, headsetViewer);
      await fs.writeFile(path.join(home, "request-approval"), "");
      await Promise.all([waitA, waitB]);
      const approval = await eventually(
        async () => (await snapshot(viewerB, "", headsetViewer))?.approvals[0],
      );
      assert.equal(await attention(), "approval");
      const agentItems = (await snapshot(viewerA))?.turns[0]?.items.filter(
        (item) => item.id === "agent-wait",
      );
      assert.equal(agentItems?.length, 1);
      assert.equal(agentItems?.[0]?.activeLabel, undefined);
      assert.deepEqual(agentItems?.[0]?.agent, {
        action: "wait",
        status: "completed",
        targets: [{ name: "Release check", status: "completed" }],
      });
      assert.doesNotMatch(JSON.stringify(agentItems), /agent-private-/);
      const browserActivity = (await snapshot(viewerA))?.turns[0]?.items.find(
        ({ id }) => id === "browser-live",
      );
      assert.deepEqual(browserActivity, {
        id: "browser-live",
        kind: "activity",
        label: "Browser",
        text: "Checked the browser preview",
      });
      const actions = await Promise.all(
        [viewerA, viewerB].map((viewer) =>
          viewer.request(route + "/approvals", {
            approvalId: approval.id,
            decision: "accept",
          }),
        ),
      );
      assert.deepEqual(actions.map((a) => a.status).sort(), [200, 409]);
      const completed = await eventually(async () => {
        const value = await snapshot(viewerA);
        return value?.turns[0]?.state === "completed" ? value : undefined;
      });
      assert.equal(
        completed.turns[0]?.items.at(-1)?.text,
        "A saved **answer**",
      );
      assert.equal(
        completed.turns[0]?.items.find((item) => item.id === "command")
          ?.activeLabel,
        undefined,
      );
      assert.equal(completed.approvals.length, 0);
      assert.equal(await attention(), undefined);
      const idleOffer = (await sessions.info(true)).desktopOffers?.[thread.id];
      assert.ok(idleOffer);

      assert.equal(
        (
          await viewerA.request(route + "/viewer-close", {
            viewerId: dashboardViewer,
          })
        ).status,
        200,
      );
      await sleep(2200);
      assert.equal((await snapshot(viewerB, "", headsetViewer))?.canSend, true);
      // A delayed attach using the closed document's identity cannot reacquire writing.
      assert.equal(
        (
          await viewerA.request(route + "/attach", {
            viewerId: dashboardViewer,
          })
        ).status,
        409,
      );
      assert.equal(
        (
          await viewerA.request(route + "/turns", {
            requestId: "late-send",
            text: "Late request from a closed view",
            viewerId: dashboardViewer,
          })
        ).status,
        409,
      );
      dashboardViewer = randomUUID();
      assert.equal((await snapshot(viewerA))?.canSend, true);

      await fs.rm(path.join(home, "request-approval"));
      assert.equal(
        (
          await viewerA.request(route + "/turns", {
            requestId: "send-to-stop",
            text: "Watch another turn",
          })
        ).status,
        200,
      );
      const running = await eventually(async () => {
        const turn = (await snapshot(viewerA))?.turns.at(-1);
        return turn?.state === "running" ? turn : undefined;
      });
      for (const viewerId of [dashboardViewer, headsetViewer])
        assert.equal(
          (await viewerA.request(route + "/viewer-close", { viewerId })).status,
          200,
        );
      await sleep(2200);
      const retained = () =>
        sessions.request<{ update: ThreadUpdate | null }>(
          `/live-codex/${thread.id}`,
        );
      assert.equal((await retained()).update?.snapshot?.busy, true);
      const move = (threadId: string, revision: string) =>
        sessions.request(
          `/live-codex/${threadId}/release-for-desktop`,
          "POST",
          { revision },
        );
      assert.equal(
        (await sessions.info(true)).desktopOffers?.[thread.id],
        undefined,
      );
      assert.deepEqual(await move(thread.id, idleOffer), { released: false });
      assert.ok(
        (await sessions.info()).codexWriters?.some(
          (writer) => writer.id === thread.id && writer.live === true,
        ),
      );
      assert.equal(
        (
          await viewerA.request(route + "/interrupt", {
            turnId: completed.turns[0]!.id,
          })
        ).status,
        409,
      );
      assert.equal(
        (await viewerB.request(route + "/interrupt", { turnId: running.id }))
          .status,
        200,
      );
      // Updates stop when release starts. The writer stays registered until
      // Codex acknowledges thread/unsubscribe.
      await eventually(async () => {
        if ((await retained()).update !== null) return undefined;
        const writers = (await sessions.info()).codexWriters;
        return writers?.every((writer) => writer.id !== thread.id)
          ? true
          : undefined;
      });
      dashboardViewer = randomUUID();
      assert.equal((await snapshot(viewerA))?.canSend, false);
      assert.equal((await snapshot(viewerA))?.canEnableWriting, true);
      assert.equal(
        (
          await viewerA.request(route + "/attach", {
            viewerId: dashboardViewer,
          })
        ).status,
        200,
      );
      const reopened = await snapshot(viewerA, completed.revision);
      assert.equal(reopened?.canSend, true);
      assert.notEqual(
        reopened?.revision.split(":")[0],
        completed.revision.split(":")[0],
      );
      await fs.writeFile(path.join(home, "reject-next-unsubscribe"), "");
      assert.equal(
        (
          await viewerA.request(route + "/viewer-close", {
            viewerId: dashboardViewer,
          })
        ).status,
        200,
      );
      await eventually(async () => {
        const calls = await fs.readFile(path.join(home, "calls.jsonl"), "utf8");
        return calls.match(/"method":"thread\/unsubscribe"/g)?.length === 3 &&
          (await retained()).update === null
          ? true
          : undefined;
      });

      await fs.writeFile(path.join(home, "release-locked-writer"), "");
      assert.equal(
        (await viewerA.request(lockedRoute + "/attach", {})).status,
        200,
      );
      const recovered = (await (
        await viewerA.request(lockedRoute)
      ).json()) as ThreadUpdate;
      assert.equal(
        recovered.snapshot?.turns[0]?.items[0]?.text,
        "Saved while another app held the writer",
      );

      const resumes = await Promise.all(
        ["first-terminal", "second-terminal"].map((sessionId) =>
          viewerA.request(claudeRoute + "/resume", {
            sessionId,
            cwd: "/ignored",
          }),
        ),
      );
      assert.ok(resumes.every((reply) => reply.status === 201));
      const [a, b] = await Promise.all(
        resumes.map(
          async (reply) =>
            (await reply.json()) as {
              session: { id: string; claudeThreadId: string; cwd: string };
            },
        ),
      );
      assert.equal(a!.session.id, b!.session.id);
      assert.equal(a!.session.cwd, cwd);
      assert.equal(a!.session.claudeThreadId, claudeID);
      const calls = await eventually(async () => {
        const rows = (await fs.readFile(path.join(home, "calls.jsonl"), "utf8"))
          .trim()
          .split("\n")
          .map(
            (line) =>
              JSON.parse(line) as {
                method?: string;
                args?: string[];
                params?: { clientUserMessageId?: string };
              },
          );
        return rows.some((row) => row.args?.[0] === "--resume")
          ? rows
          : undefined;
      });
      assert.equal(
        calls.filter((row) => row.method === "turn/start").length,
        2,
      );
      assert.equal(
        calls.filter((row) => row.method === "fixture/user-input-answer")
          .length,
        1,
      );
      assert.equal(
        calls.filter(
          (row) =>
            row.method === "turn/steer" &&
            row.params?.clientUserMessageId === asyncReply.requestId,
        ).length,
        1,
      );
      assert.equal(
        calls.filter((row) => row.method === "turn/interrupt").length,
        1,
      );
      assert.equal(
        calls.filter((row) => row.method === "thread/unsubscribe").length,
        3,
      );
      assert.deepEqual(
        calls
          .filter((row) => row.args?.[0] === "--resume")
          .map((row) => row.args),
        [["--resume", claudeID]],
      );

      assert.equal(
        (
          await viewerA.request(lockedRoute + "/turns", {
            requestId: randomUUID(),
            text: "Start a turn to end",
            allowSteering: true,
          })
        ).status,
        200,
      );
      await eventually(async () => {
        const update = (await (
          await viewerA.request(lockedRoute)
        ).json()) as ThreadUpdate;
        return update.snapshot?.turns.at(-1)?.state === "running"
          ? true
          : undefined;
      });
      const beforeEnd = await fs.readFile(
        path.join(home, "calls.jsonl"),
        "utf8",
      );
      const ending = await Promise.all([
        viewerA.request(lockedRoute + "/end", {}),
        viewerA.request(lockedRoute + "/end", {}),
      ]);
      assert.ok(ending.every((reply) => reply.status === 200));
      const endCalls = (
        await fs.readFile(path.join(home, "calls.jsonl"), "utf8")
      ).slice(beforeEnd.length);
      assert.equal(endCalls.match(/"method":"turn\/interrupt"/g)?.length, 1);
      assert.equal(
        endCalls.match(/"method":"thread\/unsubscribe"/g)?.length,
        1,
      );
      const afterEnd = (await (
        await viewerA.request(lockedRoute)
      ).json()) as ThreadUpdate;
      assert.equal(afterEnd.snapshot?.canSend, false);
      assert.equal(
        afterEnd.snapshot?.turns[0]?.items[0]?.text,
        "Saved while another app held the writer",
      );
      await fs.writeFile(path.join(home, "reject-fork-history"), "");
      await fs.writeFile(path.join(home, "reject-next-unsubscribe"), "");
      const fork = await viewerA.request(lockedRoute + "/branch", {
        requestId: randomUUID(),
      });
      assert.equal(fork.status, 201);
      const { thread: forked } = await fork.json();
      const retainsForkWriter = async () =>
        (await sessions.info()).codexWriters?.some(
          (thread) => thread.id === forked.id,
        );
      assert.equal(await retainsForkWriter(), true);
      await eventually(async () =>
        (await retainsForkWriter()) ? undefined : true,
      );
      const forkCalls = (
        await fs.readFile(path.join(home, "calls.jsonl"), "utf8")
      )
        .trimEnd()
        .split("\n")
        .map((line) => JSON.parse(line));
      assert.equal(
        forkCalls.filter(
          (call) =>
            call.method === "thread/unsubscribe" &&
            call.params.threadId === forked.id,
        ).length,
        2,
      );
      // An idle release is conditional on this exact run, and requires
      // thread/closed even if Codex already acknowledged the unsubscribe.
      const moveSaved = async (expected: boolean) => {
        assert.equal(
          (await viewerA.request(lockedRoute + "/attach", {})).status,
          200,
        );
        const offer = (await sessions.info(true)).desktopOffers?.[locked.id];
        assert.ok(offer);
        assert.deepEqual(await move(locked.id, idleOffer), { released: false });
        assert.deepEqual(await move(locked.id, offer), { released: expected });
        assert.deepEqual(await move(locked.id, offer), { released: false });
        const saved = await (await viewerA.request(lockedRoute)).json();
        assert.equal(saved.snapshot.canSend, false);
      };
      await moveSaved(true);
      await fs.writeFile(path.join(home, "omit-close"), "");
      await moveSaved(false);
    } finally {
      for (const server of servers) await close(server);
      codex.stop();
      await sessions.stop().catch(() => {});
      await diagnostics.store.flush();
      await fs.rm(path.dirname(sessions.socketPath), {
        recursive: true,
        force: true,
      });
      await fs.rm(home, { recursive: true, force: true });
      for (const [key, value] of oldEnvironment) {
        if (value === undefined) delete process.env[key];
        else process.env[key] = value;
      }
    }
  },
);

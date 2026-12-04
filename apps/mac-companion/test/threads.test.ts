import assert from "node:assert/strict";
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
  ThreadUpdate,
} from "../../../packages/protocol/src/threads.js";
import { Pairing } from "../src/auth.js";
import { CodexThreads } from "../src/codex-threads.js";
import { ServiceError } from "../src/errors.js";
import { createDiagnostics } from "../src/logger.js";
import { SessionServiceClient } from "../src/session-service-client.js";
import { installThreadRoutes } from "../src/thread-http.js";
import { codexItem } from "../src/thread-projection.js";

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
      await fs.mkdir(output);
      const sampler = path.join(output, "sampler.html");
      await Promise.all([
        fs.writeFile(sampler, "<button>Sampler</button>"),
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
          { home, supportsLive: () => true },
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
      const saved = await first.request(`/api/threads/codex/${pinned.id}`);
      assert.equal(saved.status, 200);
      const savedHistory = (await saved.json()) as ThreadUpdate;
      assert.equal(savedHistory.snapshot?.thread.id, pinned.id);
      assert.match(
        savedHistory.snapshot?.turns[0]?.items[0]?.text ?? "",
        /^Saved pinned transcript\n\n\uE200visualize\uE202/,
      );
      assert.equal(savedHistory.snapshot?.canSend, false);
      assert.equal(savedHistory.snapshot?.canEnableWriting, true);
      const locked = catalog.threads.find(
        (row) => row.pinned && row.id !== pinned.id,
      );
      assert.ok(locked);
      const lockedRoute = `/api/threads/codex/${locked.id}`;
      const lockedReply = await first.request(lockedRoute + "/attach", {});
      assert.equal(lockedReply.status, 409);
      assert.match(
        (await lockedReply.json()).error,
        /open in another Codex app/i,
      );
      const afterConflict = (await (
        await first.request(lockedRoute)
      ).json()) as ThreadUpdate;
      assert.equal(afterConflict.snapshot?.canSend, false);
      assert.equal(afterConflict.snapshot?.canEnableWriting, true);

      const pinnedRoute = `/api/threads/codex/${pinned.id}`;
      const artifactRoute = pinnedRoute + "/artifact";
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
      const nativePreview = await first.request(artifactRoute, {
        reference,
        native: true,
      });
      assert.equal(nativePreview.status, 200);
      assert.match(
        (await nativePreview.json()).text,
        /<button>Sampler<\/button>/,
      );
      for (const file of ["unlisted.html", "alias.html", "../sampler.html"]) {
        assert.equal(
          (
            await first.request(artifactRoute, {
              reference: "workspace-visualization/output/" + file,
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
      assert.deepEqual(writable.snapshot?.turns, savedHistory.snapshot?.turns);
      assert.equal(
        (await first.request(artifactRoute, { reference })).status,
        200,
      );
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
      assert.equal(
        (await first.request(lockedRoute + "/images", file)).status,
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
      assert.equal(checking.thread.model, "fixture-model");
      assert.equal(checking.thread.effort, "high");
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
      await eventually(async () =>
        (await retained()).update === null ? true : undefined,
      );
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
            (line) => JSON.parse(line) as { method?: string; args?: string[] },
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

import fs from "node:fs";
import path from "node:path";
import readline from "node:readline";

const home = process.env.CODEX_HOME;
const record = (value) =>
  fs.appendFileSync(
    path.join(home, "calls.jsonl"),
    JSON.stringify(value) + "\n",
  );
const args = process.argv.slice(2);
record({ args, cwd: process.cwd(), pid: process.pid });
if (process.env.SLOPZOOKA_SESSION_ID === "fresh-codex") {
  // Model the alternate-screen menu captured from Codex CLI 0.171.0.
  const stages = [
    {
      title: "Update available · 0.171.0 → 0.172.0",
      choices: [
        "Update now (runs `bun install -g @openai/codex`)",
        "Skip",
        "Skip until next version",
      ],
    },
    {
      title: "Welcome to Codex",
      choices: [
        "Sign in with ChatGPT",
        "Sign in with Device Code",
        "Provide your own API key",
      ],
    },
  ];
  let stage = 0;
  let selected = 0;
  const draw = () => {
    const { title, choices } = stages[stage];
    const options = choices.map((choice, index) =>
      index === selected
        ? `\x1b[7m› ${index + 1}. ${choice}\x1b[27m`
        : `  ${index + 1}. ${choice}`,
    );
    process.stdout.write(
      `\x1b[H\x1b[2J\x1b[1m${title}\x1b[22m\r\n\r\n${options.join("\r\n")}\r\n\r\nenter continue · esc skip`,
    );
  };
  process.stdin.setRawMode(true);
  process.stdout.write("\x1b[?1049h\x1b[?25l");
  draw();
  // Accept ordinary cursor keys and Return. No action occurs until Return.
  readline.emitKeypressEvents(process.stdin);
  process.stdin.on("keypress", (_text, key) => {
    if (stage === stages.length) return;
    if (key.name === "return") {
      if (stage === 0 && selected === 0) {
        process.stdout.write("FIXTURE_UPDATE_SELECTED");
        process.exit(1);
      }
      stage++;
      selected = 0;
      if (stage === stages.length) {
        process.stdout.write("\x1b[?25h\x1b[?1049lCODEX_READY\r\n");
        return;
      }
    }
    if (key.name === "up" || key.name === "down") {
      const count = stages[stage].choices.length;
      selected = (selected + (key.name === "up" ? -1 : 1) + count) % count;
    }
    draw();
  });
} else if (args.includes("resume") || args.includes("--resume")) {
  console.log("RESUMED_FIXTURE");
  process.stdin.on("data", () => process.exit(0));
} else if (args.includes("app-server")) {
  const mode = fs.existsSync(path.join(home, "mode"))
    ? fs.readFileSync(path.join(home, "mode"), "utf8")
    : "normal";
  if (mode === "exit") process.exit(1);
  const threads = Array.from({ length: 30 }, (_, index) => ({
    id: `00000000-0000-4000-8000-${String(index).padStart(12, "0")}`,
    name: index === 0 ? null : `Private thread ${index}`,
    preview: "Fallback title\nprivate conversation",
    cwd: path.join(home, index === 2 ? "missing" : "project"),
    updatedAt: 2000 - index,
    ephemeral: false,
    gitInfo:
      index === 0
        ? { originUrl: "git@github.com:fixture-org/fixture-repo.git" }
        : index === 1
          ? { originUrl: "https://github.com.example.com/other/repo.git" }
          : null,
    turns: [],
  }));
  let streamTimer;
  let turnNumber = 0;
  let approval;
  let inputRequestThread;
  const reply = (id, result) => console.log(JSON.stringify({ id, result }));
  const notify = (method, params) => console.log(JSON.stringify({ method, params }));
  const lines = readline.createInterface({ input: process.stdin });
  lines.on("line", (line) => {
    const message = JSON.parse(line);
    record({ method: message.method, params: message.params });
    if (mode === "hang" || message.id === undefined) return;
    if (mode === "live" && message.id === "input-fixture" && inputRequestThread) {
      record({ method: "fixture/user-input-answer", params: message.result });
      notify("serverRequest/resolved", { threadId: inputRequestThread, requestId: message.id });
      inputRequestThread = undefined;
      return;
    }
    if (mode === "live" && message.id === "approval-fixture" && approval) {
      const {threadId, turnId} = approval;
      approval = undefined;
      notify("serverRequest/resolved", {threadId, requestId: message.id});
      notify("item/completed", {threadId, turnId, item: {type: "agentMessage", id: "answer", phase: "final_answer", text: "A saved **answer**"}});
      notify("turn/completed", {threadId, turn: {id: turnId, status: "completed"}});
      return;
    }
    if (mode === "oversize") { process.stdout.write("x".repeat(5 * 1024 * 1024)); return; }
    if (mode === "malformed") { console.log(JSON.stringify({ id: message.id, result: { data: null } })); return; }
    let result;
    // Model the shared Codex metadata store across independent App Servers.
    const namesFile = path.join(home, "thread-names.json");
    const names = fs.existsSync(namesFile) ? JSON.parse(fs.readFileSync(namesFile, "utf8")) : {};
    if (message.method === "thread/name/set") {
      const { threadId, name } = message.params;
      if (!fs.existsSync(path.join(home, "ignore-name"))) {
        names[threadId] = name;
        fs.writeFileSync(namesFile, JSON.stringify(names));
        notify("thread/name/updated", { threadId, threadName: name });
      }
      result = {};
    }
    for (const thread of threads) if (thread.id in names) thread.name = names[thread.id];
    if (message.method === "initialize") result = {};
    if (message.method === "thread/list")
      result = { data: threads, nextCursor: "do-not-follow" };
    if (message.method === "thread/search")
      result = {
        data: [{ thread: threads[4], snippet: "paired fixture" }],
        nextCursor: "page-2",
      };
    if (message.method === "thread/turns/list")
      result = {
        data: [
          {
            items: [
              {
                type: "userMessage",
                content: [{ type: "text", text: "x".repeat(600) }],
              },
              { type: "commandExecution", aggregatedOutput: "PRIVATE_OUTPUT" },
              { type: "agentMessage", text: "y".repeat(500) },
            ],
          },
        ],
        nextCursor: "older",
      };
    if (message.method === "thread/read") {
      const thread = threads.find(
        (thread) => thread.id === message.params.threadId,
      );
      if (!thread) {
        console.log(
          JSON.stringify({
            id: message.id,
            error: {
              code: -32600,
              message: message.params.threadId.endsWith("1")
                ? `thread not loaded: ${message.params.threadId}`
                : "private error",
            },
          }),
        );
        return;
      }
      result = { thread: mode === "live" && thread.id === threads[28].id
        ? { ...thread, path: path.join(home, "external-turn") } : thread };
    }
    if (mode === "live") {
      const lockedThread = message.params?.threadId === threads[28].id;
      const releasedWriter = () => fs.existsSync(path.join(home, "release-locked-writer"));
      const forkWithUnavailableHistory = "3ee70211-e0af-4c22-8af1-ea90920a0002";
      if (message.method === "model/list") {
        result = { data: [{
          model: "fixture-model", displayName: "Fixture Model", isDefault: true,
          supportedReasoningEfforts: [{ reasoningEffort: "low" }, { reasoningEffort: "high" }],
          defaultReasoningEffort: "low",
        }] };
      }
      if (message.method === "config/read") {
        result = { config: { mcp_servers: { fixture_mcp: { url: "https://mcp.example.com/rpc" } } } };
      }
      if (message.method === "mcpServerStatus/list") {
        fs.appendFileSync(path.join(home, "mcp-icon-discoveries"), JSON.stringify(message.params) + "\n");
        result = { data: [{
          name: "fixture_mcp",
          serverInfo: { icons: [{ src: "data:image/png;base64,c2VydmVy" }] },
          tools: {
            "mcp__fixture_mcp__inspect_record": { name: "inspect_record", icons: [
              { theme: "light", src: "data:image/png;base64,dG9vbA==" },
              { theme: "dark", src: "https://mcp.example.com/icons/dark.png" },
            ] },
            "mcp__fixture_mcp__archive_record": { name: "archive_record", icons: [
              { src: "https://unrelated.example.net/icons/wrong.png" },
              { src: "data:text/html;base64,dG9vbA==" },
            ] },
          },
        }] };
      }
      if (message.method === "app/read") {
        result = { apps: [
          { id: "connector_fixture", iconUrl: "https://chatgpt.com/images/ecosystem/apps/gmail/icon.png", iconUrlDark: "/images/ecosystem/apps/gmail/icon-dark.png" },
          { id: "connector_untrusted", iconUrl: "https://example.invalid/icon.png" },
        ] };
      }
      if (message.method === "thread/list") {
        // This App Server ignores includedThreadIds, and the saved pin is
        // outside the recent page. Exact lookups must use thread/read.
        result = {
          data: message.params.sectionId === "pins"
            ? [threads[29], threads[28]]
            : threads.slice(0, message.params.limit),
        };
      }
      if (message.method === "threadSection/list") {
        result = { data: [{ id: "pins", name: "Pinned" }] };
      }
      if (message.method === "thread/turns/list") {
        if (message.params.threadId === forkWithUnavailableHistory) {
          console.log(JSON.stringify({
            id: message.id,
            error: { code: -32000, message: "Branch history unavailable" },
          }));
          return;
        }
        const pinnedThread = message.params.threadId === threads[29].id;
        let savedText = lockedThread && releasedWriter() ? "Saved while another app held the writer" : "Saved pinned transcript";
        if (pinnedThread) {
          savedText += "\n\n" + ["output/sampler.html", "output/alias.html", "work/header-options.html"].map((name) =>
            `\uE200visualize\uE202${JSON.stringify({ path: path.join(threads[29].cwd, name) })}\uE201`,
          ).join("\n");
          savedText += "\n\n![Comparison](<" + path.join(threads[29].cwd, ".build/launcher-review/compare-threads.png") + ">)";
        }
        const savedTurn = {
          id: "saved-turn",
          status: lockedThread && !releasedWriter() ? "inProgress" : "completed",
          items: [{
            id: "saved-answer",
            type: "agentMessage",
            phase: "final_answer",
            text: savedText,
          }, ...(pinnedThread ? [{
            id: "saved-browser",
            type: "agentMessage",
            phase: "commentary",
            text: '::browser-complete{title="Checked the saved page"}',
          }] : [])],
        };
        const external = path.join(home, "external-turn");
        const turn = lockedThread && fs.existsSync(external)
          ? JSON.parse(fs.readFileSync(external, "utf8")) : savedTurn;
        result = { data: lockedThread || pinnedThread ? [turn] : [], nextCursor: pinnedThread ? "older-turn" : null };
      }
      if (message.method === "thread/resume") {
        if (lockedThread && !releasedWriter()) {
          console.log(JSON.stringify({
            id: message.id,
            error: { code: -32000, message: "Thread already has an active writer" },
          }));
          return;
        }
        result = { thread: threads.find((thread) => thread.id === message.params.threadId) };
      }
      if (message.method === "thread/fork") {
        const id = fs.existsSync(path.join(home, "reject-fork-history"))
          ? forkWithUnavailableHistory
          : "3ee70211-e0af-4c22-8af1-ea90920a0001";
        result = { thread: { ...threads[28], id, name: "Branched thread" } };
      }
      if (message.method === "thread/start") result = { thread: threads[0] };
      if (message.method === "thread/items/read") {
        const { threadId, turnId, itemIds } = message.params;
        result = { data: threadId === threads[29].id && turnId === "earlier-turn" && itemIds[0] === "earlier-image"
          ? [{ turnId, item: { type: "agentMessage", id: "earlier-image", phase: "commentary", text: "![Earlier](.build/launcher-review/earlier.png)" } }]
          : [] };
      }
      if (message.method === "thread/items/list") {
        if (message.params.cursor === "") {
          console.log(JSON.stringify({ id: message.id, error: { code: -32602, message: "Invalid empty cursor" } }));
          return;
        }
        const older = message.params.cursor === "earlier-fixture-page";
        result = {
          data: [...(older ? [{
            turnId: "earlier-turn",
            item: { type: "agentMessage", id: "browser-saved", phase: "commentary", text: '::browser-complete{title="Checked the earlier page"}' },
          }] : []), {
            turnId: older ? "earlier-turn" : "saved-turn",
            item: older
              ? { type: "userMessage", id: "earlier-prompt", content: [{ type: "text", text: "An older prompt" }] }
              : { type: "agentMessage", id: "saved-answer", phase: "final_answer", text: "Saved pinned transcript" },
          }],
          nextCursor: older ? null : "earlier-fixture-page",
        };
      }
      if (message.method === "turn/steer") return reply(message.id, { turnId: message.params.expectedTurnId });
      if (message.method === "thread/unsubscribe") {
        const failOnce = path.join(home, "reject-next-unsubscribe");
        if (fs.existsSync(failOnce)) {
          fs.unlinkSync(failOnce);
          console.log(JSON.stringify({
            id: message.id,
            error: { code: -32000, message: "Temporary unsubscribe failure" },
          }));
          return;
        }
        result = { status: "unsubscribed" };
        if (!fs.existsSync(path.join(home, "omit-close")))
          setTimeout(() => notify("thread/closed", { threadId: message.params.threadId }), 20);
      }
      if (message.method === "turn/interrupt") {
        const {threadId, turnId} = message.params;
        clearInterval(streamTimer);
        if (approval) notify("serverRequest/resolved", {threadId, requestId: "approval-fixture"});
        approval = undefined;
        reply(message.id, {});
        notify("turn/completed", {threadId, turn: {id: turnId, status: "interrupted"}});
        return;
      }
      if (message.method === "turn/start") {
        const threadId = message.params.threadId;
        const turn = {id: `turn-fixture-${++turnNumber}`, status: "inProgress", items: []};
        const turnId = turn.id;
        reply(message.id, {turn});
        notify("turn/started", {threadId, turn});
        notify("item/completed", {threadId, turnId, item: {type: "userMessage", id: "prompt", content: [...message.params.input, {type: "localImage", path: path.join(home, "project", "fixture.png")}]}});
        notify("item/started", {threadId, turnId, item: {type: "agentMessage", id: "progress", phase: "commentary", text: ""}});
        const command = {type: "commandExecution", id: "command", command: "cat readme.md", status: "inProgress", commandActions: [{type: "read", path: "readme.md"}]};
        const plan = {threadId, turnId, plan: [{step: "Check the release files", status: "inProgress"}]};
        notify("turn/plan/updated", plan);
        notify("turn/plan/updated", plan);
        notify("item/started", {threadId, turnId, item: command});
        const agentThreadId = "agent-private-id";
        notify("item/completed", {threadId, turnId, item: {type: "subAgentActivity", id: "agent-start", agentPath: "/root/release_check", agentThreadId, kind: "started"}});
        const wait = {type: "collabAgentToolCall", id: "agent-wait", tool: "wait", status: "inProgress", senderThreadId: threadId, receiverThreadIds: [agentThreadId], agentsStates: {[agentThreadId]: {status: "running"}}, prompt: "agent-private-task"};
        notify("item/started", {threadId, turnId, item: wait});
        notify("item/completed", {threadId, turnId, item: {type: "mcpToolCall", id: "summary-test", server: "codex_app", tool: "update_running_summary", status: "completed", arguments: {labels: ["## Send eight approved emails", "## Update the tracker"], privateField: "private-summary-argument"}}});
        notify("item/started", {threadId, turnId, item: {type: "mcpToolCall", id: "connector-test", tool: "gmail.search", status: "inProgress", appContext: {connectorId: "connector_fixture", appName: "Gmail"}}});
        notify("item/started", {threadId, turnId, item: {type: "mcpToolCall", id: "mcp-test", server: "fixture_mcp", tool: "inspect_record", status: "inProgress"}});
        notify("item/started", {threadId, turnId, item: {type: "webSearch", id: "site-test", query: "", action: {type: "openPage", url: "https://developer.apple.com/documentation?test=example"}}});
        notify("item/completed", {threadId, turnId, item: {type: "imageView", id: "view-image", path: path.join(home, "project", "fixture.png")}});
        notify("item/agentMessage/delta", {threadId, turnId, itemId: "browser-live", delta: '::browser-complete{title="Checked'});
        notify("item/agentMessage/delta", {threadId, turnId, itemId: "progress", delta: "Checking "});
        if (turnNumber === 1) {
          inputRequestThread = threadId;
          console.log(JSON.stringify({
            id: "resolved-input", method: "item/tool/requestUserInput",
            params: { threadId, turnId, questions: [{id: "obsolete", question: "Already resolved?"}] },
          }));
          notify("serverRequest/resolved", {threadId, requestId: "resolved-input"});
          console.log(JSON.stringify({
            id: "input-fixture",
            method: "item/tool/requestUserInput",
            params: { threadId, turnId, itemId: "fixture-choice", questions: [{
              id: "style", header: "Style", question: "Which style?", isOther: false,
              options: [{ label: "Concise", description: "Use fewer words" }],
            }] },
          }));
          notify("turn/completed", {threadId, turn: {id: "earlier-turn", status: "completed"}});
          notify("item/completed", {threadId, turnId, item: {
            type: "agentMessage", id: "async-fixture", text: "One more choice.", delivery: "async",
            questions: [{ title: "What should I include?", options: ["Examples"] }],
          }});
        }
        streamTimer = setInterval(() => {
          if (!fs.existsSync(path.join(home, "request-approval"))) return;
          clearInterval(streamTimer);
          notify("item/agentMessage/delta", {threadId, turnId, itemId: "browser-live", delta: ' the browser preview"}'});
          notify("item/completed", {threadId, turnId, item: {type: "agentMessage", id: "progress", phase: "commentary", text: "Checking files"}});
          notify("item/completed", {threadId, turnId, item: {...command, status: "completed"}});
          notify("item/completed", {threadId, turnId, item: {...wait, status: "completed", agentsStates: {[agentThreadId]: {status: "completed", message: "agent-private-result"}}}});
          approval = {threadId, turnId};
          console.log(JSON.stringify({id: "approval-fixture", method: "item/commandExecution/requestApproval", params: {threadId, turnId, command: "pwd"}}));
        }, 20);
        return;
      }
    }
    reply(message.id, result);
  });
  lines.on("close", () => process.exit(0));
}

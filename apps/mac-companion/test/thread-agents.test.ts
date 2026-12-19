import assert from "node:assert/strict";
import test from "node:test";
import {
  boundedTurns,
  codexItem,
  codexTurn,
  readCodexHistoryPage,
} from "../src/thread-projection.js";
import { settleAgentCalls } from "../src/thread-agents.js";
import type { CodexThreads } from "../src/codex-threads.js";

const agentThreadId = "private-agent-id";
const event = {
  type: "subAgentActivity",
  id: "event",
  agentPath: "/root/visual_review",
  agentThreadId,
  kind: "started",
};
const call = {
  type: "collabAgentToolCall",
  id: "call",
  tool: "spawnAgent",
  status: "completed",
  senderThreadId: "private-parent-id",
  receiverThreadIds: [agentThreadId],
  prompt: "private-instructions",
  agentsStates: {
    [agentThreadId]: { status: "running", message: "private-result" },
  },
};
const history = (items: unknown[]) =>
  boundedTurns([codexTurn({ id: "turn", items, status: "completed" })!])[0]!
    .items;

test("Codex activity names come only from task paths, with neutral language for interactions", () => {
  for (const [kind, text, state] of [
    ["started", "Started Visual review", "running"],
    ["interacted", "Worked with Visual review", undefined],
    ["completed", "Visual review finished", "completed"],
    ["interrupted", "Interrupted Visual review", "interrupted"],
  ] as const) {
    const item = codexItem({ ...event, kind })!;
    assert.equal(item.text, text);
    assert.equal(item.agent?.targets[0]?.status, state);
    assert.equal(item.activeLabel, undefined);
    assert.doesNotMatch(JSON.stringify(item), /private-|\/root/);
  }
  assert.equal(
    codexItem({ ...event, kind: "interacted", agentPath: "/root" })?.text,
    "Worked with Parent agent",
  );
  for (const agentPath of [
    "",
    "/root/" + agentThreadId,
    "/root/a1234567-1234-1234-1234-123456789abc",
    "/root/malformed\ntext",
  ]) {
    assert.equal(codexItem({ ...event, agentPath })?.text, "Started an agent");
  }
  assert.equal(codexItem({ ...event, kind: "unexpected" }), undefined);
});

test("collaboration calls preserve tool and target status independently without leaking content", () => {
  for (const [tool, action] of Object.entries({
    spawnAgent: "spawn",
    sendInput: "send",
    sendMessage: "send",
    followupTask: "send",
    wait: "wait",
    closeAgent: "close",
    resumeAgent: "resume",
    listAgents: "list",
    interruptAgent: "interrupt",
  })) {
    const item = codexItem({ ...call, tool })!;
    assert.deepEqual(item.agent, {
      action,
      status: "completed",
      targets: [{ status: "running" }],
    });
    assert.equal(item.activeLabel, undefined);
    assert.doesNotMatch(JSON.stringify(item), /private-/);
  }
  assert.equal(codexItem({ ...call, tool: "unknown" }), undefined);
  assert.equal(codexItem({ ...call, status: "invalid" }), undefined);
  assert.equal(
    codexItem({ ...call, status: "failed" })?.text,
    "Couldn’t start an agent",
  );
  const running = codexTurn({
    id: "turn",
    status: "inProgress",
    items: [
      event,
      {
        ...call,
        tool: "wait",
        status: "inProgress",
        receiverThreadIds: [agentThreadId, agentThreadId, "private-2"],
        agentsStates: {
          ...call.agentsStates,
          "private-2": { status: "errored", message: "private-error" },
          "private-3": { status: "notFound" },
        },
      },
    ],
  })!;
  const wait = running.items[1]!;
  assert.equal(wait.activeLabel, "Waiting for 3 agents");
  assert.deepEqual(wait.agent?.targets, [
    { name: "Visual review", status: "running" },
    { status: "errored" },
    { status: "notFound" },
  ]);
  assert.doesNotMatch(JSON.stringify(running), /private-/);
  running.state = "interrupted";
  settleAgentCalls(running);
  assert.equal(wait.agent?.status, "interrupted");
  assert.equal(wait.activeLabel, undefined);
  assert.equal(wait.text, "Stopped waiting for 3 agents");
});

test("history correlates names in either order, folds overlapping tool events, and keeps separate actions", async () => {
  for (const items of [
    [call, event],
    [event, call],
  ]) {
    const result = history(items);
    assert.equal(result.length, 1);
    assert.equal(result[0]?.id, "call");
    assert.equal(result[0]?.text, "Started Visual review");
  }
  assert.equal(history([event, { ...call, tool: "sendMessage" }]).length, 2);
  assert.equal(history([event, { ...event, id: "other" }]).length, 2);
  const codex = {
    withReader: (read: (rpc: unknown) => unknown) =>
      read({
        request: async () => ({
          data: [event, call].map((item) => ({ turnId: "turn", item })),
        }),
      }),
  } as unknown as CodexThreads;
  const page = await readCodexHistoryPage(codex, "fixture");
  assert.deepEqual(page.turns[0]?.items, history([call, event]));
  assert.equal(
    codexItem(call)?.text,
    "Started an agent",
    "No names cross thread boundaries",
  );
});

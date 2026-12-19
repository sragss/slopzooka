import type {
  ThreadAgentActivity,
  ThreadItem,
  ThreadTurn,
} from "../../../packages/protocol/src/threads.js";
import { object, string, type RpcObject } from "./codex-connection.js";

type Action = ThreadAgentActivity["action"];
type Target = ThreadAgentActivity["targets"][number];
const actions = new Map<string, Action>([
  ["spawnAgent", "spawn"],
  ["sendInput", "send"],
  ["sendMessage", "send"],
  ["followupTask", "send"],
  ["wait", "wait"],
  ["resumeAgent", "resume"],
  ["closeAgent", "close"],
  ["interruptAgent", "interrupt"],
  ["listAgents", "list"],
]);
const states = new Set<Target["status"]>([
  "pendingInit",
  "running",
  "interrupted",
  "completed",
  "errored",
  "shutdown",
  "notFound",
]);

// The task path is supplied by subAgentActivity. Tool calls carry only thread
// IDs. Keep this small lookup per live run or history batch, never global.
export function rememberAgent(names: Map<string, string>, row: RpcObject) {
  if (row.type !== "subAgentActivity") return;
  const id = string(row.agentThreadId);
  const path = string(row.agentPath);
  const leaf =
    path === "/root" ? "parent_agent" : (path.split("/").at(-1) ?? "");
  if (
    !id ||
    id.length > 128 ||
    leaf === id ||
    leaf === "root" ||
    !/^[a-zA-Z][a-zA-Z0-9_-]{0,63}$/.test(leaf) ||
    /^[a-f\d]{8}-(?:[a-f\d]{4}-){3}[a-f\d]{12}$/i.test(leaf)
  )
    return;
  const name = leaf.replace(/[_-]+/g, " ").trim();
  if (names.size >= 128 && !names.has(id))
    names.delete(names.keys().next().value!);
  names.set(id, name[0]!.toUpperCase() + name.slice(1));
}

const verbs: Record<Action, [string, string, string]> = {
  spawn: ["Starting", "Started", "start"],
  send: ["Sending a message to", "Sent a message to", "send a message to"],
  wait: ["Waiting for", "Finished waiting for", "wait for"],
  resume: ["Resuming", "Resumed", "resume"],
  close: ["Closing", "Closed", "close"],
  interrupt: ["Interrupting", "Interrupted", "interrupt"],
  list: ["Checking", "Checked", "check"],
  complete: ["Finishing", "Finished", "finish"],
};

function describe({ action, status, targets }: ThreadAgentActivity): string {
  const target =
    targets.length > 1
      ? `${targets.length} agents`
      : (targets[0]?.name ??
        (action === "list" || (action === "wait" && !targets.length)
          ? "agents"
          : "an agent"));
  const [active, done, verb] = verbs[action];
  switch (status) {
    case "inProgress":
      return `${active} ${target}`;
    case "failed":
      return `Couldn’t ${verb} ${target}`;
    case "interrupted":
      return `Stopped ${active.toLowerCase()} ${target}`;
    case "completed":
      return action === "complete"
        ? `${targets[0]?.name ?? "An agent"} finished`
        : `${done} ${target}`;
  }
}

// A migration can emit both the event and its underlying tool call. Pair only
// adjacent representations for the same target. The lookup never serializes.
const origins = new WeakMap<
  ThreadAgentActivity,
  { event: boolean; id: string }
>();

export function distinctAgentItems(items: ThreadItem[]): ThreadItem[] {
  return items.filter((item, index) => {
    if (!item.agent) return true;
    const origin = origins.get(item.agent);
    if (!origin?.event) return true;
    return ![items[index - 1], items[index + 1]].some((neighbor) => {
      const call = neighbor?.agent;
      if (!call || call.action !== item.agent?.action) return false;
      const other = origins.get(call);
      return other && !other.event && other.id === origin.id;
    });
  });
}

export function agentActivity(
  row: RpcObject,
  names: Map<string, string>,
  settled: boolean,
): Pick<ThreadItem, "text" | "label" | "agent" | "activeLabel"> | undefined {
  let agent: ThreadAgentActivity;
  if (row.type === "subAgentActivity") {
    rememberAgent(names, row);
    const name = names.get(string(row.agentThreadId));
    const target: Target = name ? { name } : {};
    const activity = row.kind;
    let action: Action;
    switch (activity) {
      case "started":
        action = "spawn";
        target.status = "running";
        break;
      case "interacted":
        action = "send";
        break;
      case "interrupted":
        action = "interrupt";
        target.status = "interrupted";
        break;
      case "completed":
        action = "complete";
        target.status = "completed";
        break;
      default:
        return;
    }
    agent = { action, status: "completed", targets: [target] };
    const id = string(row.agentThreadId);
    if (id) origins.set(agent, { event: true, id });
  } else {
    const action = actions.get(string(row.tool));
    if (!action) return;
    const status = row.status;
    if (
      status !== "inProgress" &&
      status !== "completed" &&
      status !== "failed" &&
      status !== "interrupted"
    )
      return;
    const byId = object(row.agentsStates);
    const ids = new Set<string>();
    const receivers = Array.isArray(row.receiverThreadIds)
      ? row.receiverThreadIds
      : [];
    for (const id of [...receivers, ...Object.keys(byId)]) {
      if (typeof id === "string" && id && id.length <= 128) ids.add(id);
      if (ids.size >= 32) break;
    }
    const targets = [...ids].map((id): Target => {
      const name = names.get(id);
      const state = object(byId[id]).status as Target["status"];
      return {
        ...(name ? { name } : {}),
        ...(states.has(state) ? { status: state } : {}),
      };
    });
    // Distinct nested tasks may share a leaf name.
    const labels = targets.map((target) => target.name);
    for (const [index, target] of targets.entries()) {
      if (
        target.name &&
        labels.indexOf(target.name) !== labels.lastIndexOf(target.name)
      )
        target.name += ` (${index + 1})`;
    }
    agent = {
      action,
      status: settled && status === "inProgress" ? "interrupted" : status,
      targets,
    };
    if (ids.size === 1)
      origins.set(agent, { event: false, id: ids.values().next().value! });
  }
  const text =
    row.type === "subAgentActivity" && row.kind === "interacted"
      ? `Worked with ${agent.targets[0]?.name ?? "an agent"}`
      : describe(agent);
  return {
    agent,
    label: "Agents",
    text,
    ...(agent.status === "inProgress" ? { activeLabel: text } : {}),
  };
}

// A disconnect or interrupted turn need not include an item/completed event.
export function settleAgentCalls(turn: ThreadTurn) {
  if (turn.state === "running") return;
  for (const item of turn.items) {
    if (item.agent?.status !== "inProgress") continue;
    item.agent = { ...item.agent, status: "interrupted" };
    item.text = describe(item.agent);
    delete item.activeLabel;
  }
}

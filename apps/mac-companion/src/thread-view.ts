import { setTabIcon } from "./tab-icon.js";
import { dictationHints } from "./dictation-context.js";
import MarkdownIt from "markdown-it";
import {
  clearPreviews,
  renderPreviewMarkup,
  installPreviews,
  openFile,
  viewedThumbnail,
  type PreviewContext,
} from "./thread-previews.js";
import {
  threadDraftImages,
  imageBase64,
  type DraftImage,
} from "./thread-draft-images.js";
import { threadComposerControls } from "./thread-composer-controls.js";
import { bindThreadDictation } from "./thread-dictation.js";
import { threadQuestionCard } from "./thread-question-card.js";
import {
  runningTurn,
  prependThreadHistory,
  visibleThreadTimeline,
} from "./thread-timeline.js";
import { threadDetails } from "./thread-details.js";
import { activityIcon, threadIconRenderer } from "./thread-icon-view.js";
import { codexRecentHistoryLimit } from "../../../packages/protocol/src/threads.js";
import type {
  ThreadArtifact,
  ThreadContext,
  ThreadHistoryPage,
  ThreadCatalog,
  ThreadIconImages,
  ThreadIdentity,
  ThreadItem,
  ThreadModel,
  ThreadTurnOptions,
  ThreadSnapshot,
  ThreadSummary,
  ThreadTurn,
  ThreadUpdate,
} from "../../../packages/protocol/src/threads.js";

const $ = <T extends HTMLElement = HTMLElement>(id: string) =>
  document.getElementById(id)! as T;
const markdown = new MarkdownIt({ html: false });
installPreviews(markdown);
// A standalone delivery link gets a larger, gaze-friendly target. Inline
// citations remain in the original answer and use ordinary Markdown links.
markdown.renderer.rules.paragraph_open = (
  tokens,
  index,
  options,
  _env,
  renderer,
) => {
  const contents = tokens[index + 1]?.children;
  if (
    contents?.[0]?.type === "link_open" &&
    contents.at(-1)?.type === "link_close" &&
    contents.filter((token) => token.type === "link_open").length === 1
  ) {
    tokens[index]?.attrJoin("class", "delivery");
  }
  return renderer.renderToken(tokens, index, options);
};
// Markdown-it encodes table alignment as inline style. The bundled viewer's
// CSP blocks those styles, so translate the parser's known values into classes.
for (const cell of ["th_open", "td_open"]) {
  markdown.renderer.rules[cell] = (tokens, index, options, _env, renderer) => {
    const token = tokens[index]!;
    const style = token.attrGet("style");
    token.attrs = token.attrs?.filter(([name]) => name !== "style") ?? null;
    if (style === "text-align:right") token.attrJoin("class", "cell-end");
    if (style === "text-align:center") token.attrJoin("class", "cell-center");
    return renderer.renderToken(tokens, index, options);
  };
}
markdown.renderer.rules.table_open = () => '<div class="table-scroll"><table>';
markdown.renderer.rules.table_close = () => "</table></div>\n";

const renderFence = markdown.renderer.rules.fence!;
markdown.renderer.rules.fence = (tokens, index, options, env, renderer) => {
  const language = tokens[index]?.info.trim().split(/\s+/)[0] || "Code";
  return `<figure class="code-block"><figcaption><span>${markdown.utils.escapeHtml(language)}</span><button type="button" class="copy-code">Copy</button></figcaption>${renderFence(tokens, index, options, env, renderer)}</figure>`;
};
const turnList = $("turns");
const scroll = $("history");
const composer = $<HTMLFormElement>("composer");
const input = $<HTMLTextAreaElement>("input");
const send = $<HTMLButtonElement>("send");
const resume = $<HTMLButtonElement>("resume");
const search = $<HTMLInputElement>("search");
const threadHost = window as Window & {
  slzThreadMicClearance?: number;
  webkit?: {
    messageHandlers?: {
      thread?: { postMessage(body: Record<string, string>): Promise<string> };
    };
  };
};
const native = threadHost.webkit?.messageHandlers?.thread;
if (native) {
  document.body.setAttribute("data-native-thread", "");
  $("conversation-header").hidden = true;
}
const micClearance = threadHost.slzThreadMicClearance;
if (
  native &&
  micClearance !== undefined &&
  Number.isFinite(micClearance) &&
  micClearance > 0
) {
  document.body.setAttribute("data-native-voice", "");
  document.body.style.setProperty(
    "--native-mic-clearance",
    `${micClearance}px`,
  );
}
const composerControls = threadComposerControls({
  input,
  loadModels: async () =>
    native
      ? (
          JSON.parse(await native.postMessage({ action: "models" })) as {
            models: ThreadModel[];
          }
        ).models
      : (await api<{ models: ThreadModel[] }>("/api/threads/models")).models,
  browserDictation: !native,
  report: (message) => {
    $("message").textContent = message;
  },
});
const questionCard = threadQuestionCard(
  $("questions"),
  (input, mic, questionID) =>
    bindThreadDictation({
      input,
      mic,
      questionID,
      nativeDictate: native
        ? (draft) =>
            native.postMessage({
              action: "dictate",
              draft,
              questionId: questionID,
            })
        : undefined,
      report: (text) => {
        $("message").textContent = text;
      },
    }).dispose,
);
const draftImages = threadDraftImages(composer, composerEdited, (value) => {
  $("message").textContent = value;
});
const providerName = (provider: ThreadIdentity["provider"]) =>
  provider === "claude" ? "Claude Code" : "Codex";
const key = (thread: ThreadIdentity) => `${thread.provider}/${thread.id}`;
const same = (a: ThreadIdentity | undefined, b: ThreadIdentity) =>
  !!a && key(a) === key(b);

// A visit owns its requests and display state, even when reopening the same thread.
class ThreadViewer {
  readonly controller = new AbortController();
  readonly turns = new Map<string, TurnView>();
  writeError = "";
  attaching = false;
  detailsContext?: ThreadContext;
  detailsGeneration = 0;
  readonly id?: string;
  actionVersion = 0;
  refresh?: () => void;
  questionReply?: { questionId: string; answers: string; requestId: string };

  connected = false;
  current?: ThreadSnapshot;
  historyTurns: ThreadTurn[] = [];
  historyCursor: string | undefined = "";
  loadingHistory = false;

  resumeID?: string;
  requesting = false;
  draftId?: string;
  recoveryNotice?: string;
  interrupting?: string;
  pendingSend?: ThreadTurnOptions & {
    requestId: string;
    text: string;
    images: DraftImage[];
  };

  constructor(readonly target?: ThreadIdentity) {
    if (!native && target?.provider === "codex") this.id = requestId();
  }

  get active() {
    return !this.controller.signal.aborted;
  }

  close() {
    this.controller.abort();
    if (!this.id || !this.target) return;
    void fetch(`/api/threads/${key(this.target)}/viewer-close`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ viewerId: this.id }),
      keepalive: true,
    }).catch(() => {});
  }

  refreshAfterAction() {
    if (!this.active) return;
    this.actionVersion++;
    this.refresh?.();
  }

  async request<T>(
    action:
      | "snapshot"
      | "send"
      | "attach"
      | "branch"
      | "approve"
      | "interrupt"
      | "context"
      | "history"
      | "answer-question",
    args: Record<string, string>,
  ): Promise<T> {
    if (!this.target) throw new Error("No thread selected.");
    const { signal } = this.controller;
    if (native)
      return JSON.parse(await native.postMessage({ action, ...args })) as T;
    const path = "/api/threads/" + key(this.target);
    switch (action) {
      case "snapshot": {
        const query = new URLSearchParams({ after: args.after ?? "" });
        if (this.id) query.set("viewer", this.id);
        return api<T>(`${path}?${query}`, undefined, signal);
      }
      case "context":
        return api<T>(path + "/context", undefined, signal);
      case "history":
        return api<T>(
          path +
            "/history?" +
            new URLSearchParams({ cursor: args.cursor ?? "" }),
          undefined,
          signal,
        );
      case "answer-question":
        return api<T>(
          path + "/questions",
          {
            questionId: args.questionId,
            requestId: args.requestId,
            answers: JSON.parse(args.answers ?? "[]"),
            viewerId: this.id,
          },
          signal,
        );
      case "attach":
        return api<T>(path + "/attach", { viewerId: this.id });
      case "branch":
        return api<T>(
          path + (args.worktree === "true" ? "/branch-worktree" : "/branch"),
          args,
        );
      case "send": {
        const { images, ...fields } = args;
        return api<T>(path + "/turns", {
          ...fields,
          viewerId: this.id,
          ...(images ? { images: JSON.parse(images) } : {}),
        });
      }
      case "interrupt":
        return api<T>(path + "/interrupt", args);
      case "approve":
        return api<T>(path + "/approvals", args);
    }
  }
}
let viewer = new ThreadViewer();
let catalog: ThreadCatalog | undefined;
let pendingStart: { requestId: string; workspaceId: string } | undefined;

const delay = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
function requestId(): string {
  // randomUUID is limited to secure contexts, including the bundled document.
  // LAN users may open the dashboard at a paired plain HTTP address.
  if (crypto.randomUUID) return crypto.randomUUID();
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  bytes[6] = (bytes[6]! & 15) | 64;
  bytes[8] = (bytes[8]! & 63) | 128;
  const hex = Array.from(bytes, (v) => v.toString(16).padStart(2, "0")).join(
    "",
  );
  return [
    hex.slice(0, 8),
    hex.slice(8, 12),
    hex.slice(12, 16),
    hex.slice(16, 20),
    hex.slice(20),
  ].join("-");
}
function message(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}
async function api<T>(
  path: string,
  body?: Record<string, unknown>,
  signal?: AbortSignal,
): Promise<T> {
  const reply = await fetch(path, {
    signal,
    method: body ? "POST" : "GET",
    ...(body
      ? {
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(body),
        }
      : {}),
  });
  const value = (await reply.json()) as { error?: string } & T;
  if (!reply.ok)
    throw new Error(value.error || "The Mac could not complete this request.");
  return value;
}

async function uploadImage(
  thread: ThreadIdentity,
  { file }: DraftImage,
  signal?: AbortSignal,
): Promise<string> {
  if (native) {
    const data = await imageBase64(file);
    const reply = JSON.parse(
      await native.postMessage({
        action: "upload-image",
        name: file.name.slice(0, 160),
        data,
      }),
    ) as { id: string };
    return reply.id;
  }
  const reply = await fetch(
    "/api/threads/" +
      key(thread) +
      "/images?name=" +
      encodeURIComponent(file.name),
    {
      method: "POST",
      headers: { "Content-Type": "application/octet-stream" },
      body: file,
      signal,
    },
  );
  const value = (await reply.json()) as { id?: string; error?: string };
  if (!reply.ok || !value.id)
    throw new Error(value.error || "Could not attach the image.");
  return value.id;
}

const drawActivityIcon = threadIconRenderer(async ({ kind, id }) =>
  native
    ? (JSON.parse(
        await native.postMessage({ action: "icon", kind, id }),
      ) as ThreadIconImages)
    : api<ThreadIconImages>(
        "/api/threads/icon/" + kind + "/" + encodeURIComponent(id),
      ),
);

const statusText = {
  connecting: "Connecting",
  reconnecting: "Reconnecting…",
  live: "Live",
  ready: "Ready",
  saved: "Saved history",
};
let connectionState: keyof typeof statusText = "connecting";
function snapshotStatus(snapshot: ThreadSnapshot): keyof typeof statusText {
  if (snapshot.busy) return "live";
  if (snapshot.canSend) return "ready";
  return "saved";
}
let reportedControls = "";

function reportWindowControls(): void {
  if (!native) return;
  const fields = {
    action: "window-controls",
    status: connectionState,
    details: String(!detailPanel.hidden),
    available: String(!!viewer.current),
  };
  const report = JSON.stringify(fields);
  if (reportedControls === report) return;
  reportedControls = report;
  void native.postMessage(fields).catch(() => {
    if (reportedControls === report) reportedControls = "";
  });
}
function status(state: keyof typeof statusText): void {
  connectionState = state;
  if (!native) updateBrowserTab();
  $("thread-loading").hidden = !!native || state !== "connecting";
  $("connection").hidden = !!native || state === "connecting";
  $("connection").textContent = state === "ready" ? "" : statusText[state];
  $("connection").dataset.live = String(state === "live");
  $("details-status").textContent = statusText[state];
  reportWindowControls();
}
function updateBrowserTab() {
  const snapshot = viewer.current;
  const connected =
    connectionState !== "reconnecting" && connectionState !== "connecting";
  const actionable = connected && snapshot?.canSend;
  const [icon, label] =
    actionable && snapshot.approvals.length
      ? (["alert", "Needs approval"] as const)
      : actionable && snapshot.questions?.length
        ? (["question", "Open question"] as const)
        : connectionState === "live"
          ? (["working", "Working"] as const)
          : (["default", ""] as const);
  setTabIcon(icon);
  const title = [snapshot?.thread.title || "Threads", label, "SlopZooka"]
    .filter(Boolean)
    .join(" · ");
  if (document.title !== title) document.title = title;
}
function nearEnd(): boolean {
  return scroll.scrollHeight - scroll.scrollTop - scroll.clientHeight < 50;
}
function follow(): void {
  scroll.scrollTop = scroll.scrollHeight;
}
$("jump").onclick = follow;
async function copyText(node: Element): Promise<void> {
  const text = node.textContent ?? "";
  if (native) {
    await native.postMessage({ action: "copy", text });
  } else if (navigator.clipboard) {
    await navigator.clipboard.writeText(text);
  } else {
    const selection = window.getSelection();
    if (!selection) throw new Error("Clipboard unavailable");
    const range = document.createRange();
    range.selectNodeContents(node);
    selection.removeAllRanges();
    selection.addRange(range);
    try {
      if (!document.execCommand("copy"))
        throw new Error("Clipboard unavailable");
    } finally {
      selection.removeAllRanges();
    }
  }
}
document.addEventListener("click", (event) => {
  const button = (event.target as HTMLElement).closest<HTMLButtonElement>(
    ".copy-code",
  );
  const code = button?.closest("figure")?.querySelector("code");
  if (!button || !code) return;
  void (async () => {
    try {
      await copyText(code);
      button.textContent = "Copied";
    } catch {
      button.textContent = "Copy failed";
    }
    window.setTimeout(() => {
      button.textContent = "Copy";
    }, 1600);
  })();
});
scroll.onscroll = () => {
  $("jump").hidden = nearEnd();
};

type ItemView = { value: string; node: HTMLElement };
type ActivityView = {
  node: HTMLDetailsElement;
  label: HTMLElement;
  icon: HTMLElement;
  text: HTMLElement;
  items: HTMLElement;
};
type TurnView = {
  id: string;
  node: HTMLElement;
  items: Map<string, ItemView>;
  activity: Map<string, ActivityView>;
  images: Map<string, ActivityView>;
  status: HTMLElement;
};

// Move only nodes whose relative order changed. Stable nodes keep selection,
// explicit disclosures, and the scroll anchor during rapid snapshot updates.
function order(parent: HTMLElement, children: HTMLElement[]): void {
  const keep = new Set(children);
  for (const existing of Array.from(parent.children)) {
    if (!keep.has(existing as HTMLElement)) existing.remove();
  }
  let cursor = parent.firstElementChild;
  for (const child of children) {
    if (child === cursor) cursor = cursor.nextElementSibling;
    else parent.insertBefore(child, cursor);
  }
}
function previewContext(
  turnId?: string,
  itemId?: string,
): PreviewContext | undefined {
  const identity = viewer.target;
  const thread = viewer.current?.thread;
  return thread && identity
    ? {
        thread,
        read: async (
          reference: string,
          edits?: Record<string, string | number>,
        ): Promise<ThreadArtifact> => {
          if (native)
            return JSON.parse(
              await native.postMessage({
                action: "artifact",
                reference,
                edits: JSON.stringify(edits ?? {}),
                ...(turnId ? { turnId } : {}),
                ...(itemId ? { itemId } : {}),
              }),
            ) as ThreadArtifact;
          return api<ThreadArtifact>(
            "/api/threads/" + key(identity) + "/artifact",
            { reference, edits, turnId, itemId },
          );
        },
      }
    : undefined;
}
function renderDelegation(
  node: HTMLElement,
  text: string,
  sentAt?: number,
): void {
  node.className = "delegated-prompt";
  const attribution = document.createElement("div");
  attribution.className = "delegated-attribution";
  attribution.textContent = "Sent by ChatGPT from another chat";
  const bubble = document.createElement("div");
  bubble.className = "prompt";
  const body = document.createElement("div");
  body.className = "delegated-text";
  body.textContent = text;
  bubble.append(body);
  if (text.length > 320 || text.split("\n", 7).length > 6) {
    const toggle = document.createElement("button");
    toggle.type = "button";
    toggle.className = "delegated-toggle";
    const expand = (expanded: boolean) => {
      toggle.setAttribute("aria-expanded", String(expanded));
      toggle.textContent = expanded ? "Show less" : "Show more";
      body.classList.toggle("collapsed", !expanded);
    };
    expand(false);
    toggle.onclick = () => expand(body.classList.contains("collapsed"));
    bubble.append(toggle);
  }
  const actions = document.createElement("div");
  actions.className = "delegated-actions";
  if (sentAt !== undefined) {
    const timestamp = new Date(sentAt);
    const time = document.createElement("time");
    time.dateTime = timestamp.toISOString();
    time.textContent = timestamp.toLocaleTimeString(undefined, {
      hour: "numeric",
      minute: "2-digit",
    });
    actions.append(time);
  }
  const copy = document.createElement("button");
  copy.type = "button";
  copy.className = "delegated-copy";
  const status = document.createElement("span");
  status.className = "sr-only";
  status.setAttribute("role", "status");
  copy.setAttribute("aria-label", "Copy message");
  copy.title = "Copy message";
  copy.onclick = () => {
    void copyText(body).then(
      () => {
        status.textContent = copy.title = "Copied";
      },
      () => {
        status.textContent = copy.title = "Copy failed";
      },
    );
  };
  actions.append(copy, status);
  node.replaceChildren(attribution, bubble, actions);
}
type AgentActivity = NonNullable<ThreadItem["agent"]>;
const agentGlyphs: Record<AgentActivity["action"], string> = {
  spawn: "AgentStart",
  send: "AgentSend",
  wait: "AgentWait",
  close: "AgentClose",
  resume: "AgentResume",
  interrupt: "AgentStop",
  list: "Agents",
  complete: "AgentDone",
};
const agentStates = {
  pendingInit: "Starting",
  running: "Running",
  interrupted: "Interrupted",
  completed: "Completed",
  errored: "Failed",
  shutdown: "Closed",
  notFound: "Unavailable",
};

function renderAgent(
  node: HTMLElement,
  item: ThreadItem,
  agent: AgentActivity,
): void {
  const existing = node.querySelector("details");
  node.className = "agent-activity";
  const failed = agent.status === "failed";
  const icon = activityIcon();
  drawActivityIcon(
    icon,
    failed ? "AgentError" : (agentGlyphs[agent.action] ?? "Agents"),
  );
  const label = document.createElement("span");
  label.textContent = item.text;
  label.classList.toggle("text-shimmer", !!item.activeLabel);
  const multiple = agent.targets.length > 1;
  const header = multiple
    ? (existing?.querySelector("summary") ?? document.createElement("summary"))
    : document.createElement("div");
  header.className = "agent-heading";
  header.replaceChildren(icon, label);
  node.dataset.state = agent.status;

  const stateLabel = (state: AgentActivity["targets"][number]["status"]) => {
    const badge = document.createElement("span");
    badge.className = "agent-state";
    if (state) {
      badge.dataset.state = state;
      badge.textContent = agentStates[state] ?? "";
    }
    return badge;
  };
  if (!multiple) {
    const status = agent.targets[0]?.status;
    if (
      status &&
      !failed &&
      (agent.action === "wait" ||
        agent.action === "list" ||
        status === "errored" ||
        status === "notFound")
    )
      header.append(stateLabel(status));
    node.replaceChildren(header);
    return;
  }
  const details = existing ?? document.createElement("details");
  if (!existing)
    details.open =
      failed ||
      agent.status === "inProgress" ||
      agent.targets.some((t) => t.status === "errored");
  const targets = document.createElement("ul");
  targets.className = "agent-targets";
  for (const [index, target] of agent.targets.entries()) {
    const row = document.createElement("li");
    const name = document.createElement("span");
    name.textContent = target.name || "Agent " + (index + 1);
    row.append(name, stateLabel(target.status));
    targets.append(row);
  }
  if (existing) existing.querySelector("ul")!.replaceWith(targets);
  else {
    details.append(header, targets);
    node.replaceChildren(details);
  }
}

function renderItem(view: TurnView, item: ThreadItem): HTMLElement {
  // Native snapshots need not preserve JSON key order. Compare only rendered fields.
  const value = JSON.stringify([
    item.kind,
    item.text,
    item.imageName,
    item.sources?.map(({ id, name }) => [id, name]),
    !!item.delegation,
    item.delegation?.sentAt,
    item.label,
    item.icon?.kind,
    item.icon?.id,
    item.icon?.name,
    item.agent && [
      item.agent.action,
      item.agent.status,
      item.activeLabel,
      item.agent.targets.map((t) => [t.name, t.status]),
    ],
  ]);
  const previous = view.items.get(item.id);
  if (previous?.value === value) return previous.node;
  const node = previous?.node ?? document.createElement("div");
  node.className = item.kind === "activity" ? "activity-item" : item.kind;
  const richText =
    !item.imageName && (item.kind === "answer" || item.kind === "commentary");
  if (!richText) clearPreviews(node);
  if (item.agent) {
    renderAgent(node, item, item.agent);
  } else if (item.kind === "prompt" && item.delegation) {
    renderDelegation(node, item.text, item.delegation.sentAt);
  } else if (item.imageName) {
    node.replaceChildren(
      viewedThumbnail(
        item.id,
        item.imageName,
        previewContext(view.id),
        markdown,
      ),
    );
  } else if (item.kind === "prompt" && item.sources?.length) {
    const context = previewContext(view.id);
    const strip = document.createElement("div");
    strip.className = "prompt-image-strip";
    strip.append(
      ...item.sources.map((source) =>
        viewedThumbnail(source.id, source.name, context, markdown),
      ),
    );
    node.replaceChildren(strip);
    if (item.text) node.append(document.createTextNode(item.text));
  } else if (richText) {
    renderPreviewMarkup(
      node,
      item.text,
      previewContext(view.id, item.id),
      markdown,
    );
  } else {
    node.textContent = item.text;
    if (item.label) {
      const label = document.createElement("b");
      label.textContent = item.label;
      node.prepend(label);
    }
    if (item.kind === "activity") {
      const icon = activityIcon();
      node.classList.add("activity-with-icon");
      drawActivityIcon(icon, item.label ?? "Tool", item.icon);
      node.prepend(icon);
    }
  }
  view.items.set(item.id, { value, node });
  return node;
}
function elapsed(milliseconds: number): string {
  const seconds = Math.max(0, Math.floor(milliseconds / 1000));
  const minutes = Math.floor(seconds / 60);
  const remainder = seconds % 60;
  return minutes ? `${minutes}m ${remainder}s` : `${remainder}s`;
}
function updateElapsed(node: HTMLElement): void {
  const started = Number(node.dataset.started);
  node.textContent = started
    ? `Working · ${elapsed(Date.now() - started)}`
    : "Working";
}
window.setInterval(() => {
  for (const { status } of viewer.turns.values())
    if (status.isConnected) updateElapsed(status);
}, 1000);

const activityLabels: Record<string, [string, string]> = {
  Command: ["Ran a command", "Ran commands"],
  Files: ["Changed a file", "Changed files"],
  Tool: ["Used a tool", "Used tools"],
  MCP: ["Used an MCP tool", "Used MCP tools"],
  Web: ["Opened a web page", "Opened web pages"],
  Browser: ["Used the browser", "Used the browser"],
  Search: ["Searched the web", "Searched the web"],
  Plan: ["Updated the plan", "Updated the plan"],
};

function activityView(
  groups: Map<string, ActivityView>,
  id: string,
): ActivityView {
  let group = groups.get(id);
  if (!group) {
    const node = document.createElement("details");
    const label = document.createElement("summary");
    const icon = activityIcon();
    const text = document.createElement("span");
    const items = document.createElement("div");
    items.className = "activity-items";
    label.append(icon, text);
    node.append(label, items);
    group = { node, label, icon, text, items };
    groups.set(id, group);
  }
  return group;
}

function renderTurn(
  turn: ThreadTurn,
  running: boolean,
  reveal: boolean,
): HTMLElement {
  const view = viewer.turns.get(turn.id) ?? {
    id: turn.id,
    node: document.createElement("article"),
    items: new Map(),
    activity: new Map(),
    images: new Map(),
    status: document.createElement("p"),
  };
  viewer.turns.set(turn.id, view);
  view.node.className = "turn";
  const children: HTMLElement[] = [];
  const items = new Set(turn.items.map((item) => item.id));
  const usedActivity = new Set<string>();
  let activity: ThreadItem[] = [];
  let summary: ThreadItem | undefined;
  let summaryItems: ThreadItem[] = [];
  const usedImages = new Set<string>();
  function viewedGroup(images: ThreadItem[]): HTMLElement {
    const id = images[0]!.id;
    const isNew = !view.images.has(id);
    const group = activityView(view.images, id);
    if (isNew) group.node.open = true;
    group.label.dataset.kind = "Images";
    drawActivityIcon(group.icon, "Images");
    group.items.classList.add("viewed-images");
    const label =
      images.length === 1
        ? "Viewed an image"
        : `Viewed ${images.length} images`;
    if (group.text.textContent !== label) group.text.textContent = label;
    order(
      group.items,
      images.map((item) => renderItem(view, item)),
    );
    usedImages.add(id);
    return group.node;
  }
  function activityRows(items: ThreadItem[]): HTMLElement[] {
    const rows: HTMLElement[] = [];
    let images: ThreadItem[] = [];
    for (const item of items) {
      if (item.imageName) images.push(item);
      else {
        if (images.length) {
          rows.push(viewedGroup(images));
          images = [];
        }
        rows.push(renderItem(view, item));
      }
    }
    if (images.length) rows.push(viewedGroup(images));
    return rows;
  }
  function flushSummary(active = false): void {
    if (summary && (active || summaryItems.length)) {
      const group = activityView(view.activity, summary.id);
      const icons = summaryItems.flatMap((item) => item.icon ?? []);
      // A connector logo can represent a step that also ran incidental commands.
      const primary =
        icons.find((icon) => icon.kind === "app") ??
        icons.find((icon) => icon.kind === "mcp") ??
        icons[0];
      const icon =
        primary &&
        icons.every(
          (candidate) =>
            candidate.kind !== primary.kind || candidate.id === primary.id,
        )
          ? primary
          : undefined;
      const text =
        (turn.state === "completed" && summary.completedLabel) || summary.text;
      group.label.dataset.kind = "Summary";
      drawActivityIcon(group.icon, summary.label ?? "Activity", icon);
      group.label.classList.toggle("active-tool", active);
      group.text.classList.toggle("text-shimmer", active);
      group.label.title = text;
      if (group.text.textContent !== text) group.text.textContent = text;
      order(group.items, activityRows(summaryItems));
      children.push(group.node);
      usedActivity.add(summary.id);
    }
    summary = undefined;
    summaryItems = [];
  }
  function flush() {
    if (!activity.length) return;
    const id = activity[0]!.id;
    if (activity[0]?.imageName && running) {
      children.push(viewedGroup(activity));
      activity = [];
      return;
    }
    const group = activityView(view.activity, id);
    const activeLabel = running ? activity[0]?.activeLabel : undefined;
    const firstIcon = activity[0]?.icon;
    const sharedIcon =
      running &&
      firstIcon &&
      activity.every(
        (item) =>
          item.icon?.kind === firstIcon.kind && item.icon.id === firstIcon.id,
      )
        ? firstIcon
        : undefined;
    if (activity.some((item) => view.activity.get(item.id)?.node.open))
      group.node.open = true;
    const counts = new Map<string, number>();
    for (const item of activity) {
      const label = item.label ?? "";
      counts.set(label, (counts.get(label) ?? 0) + 1);
    }
    const steps = `${activity.length} ${activity.length === 1 ? "step" : "steps"}`;
    const label =
      activeLabel ??
      (running
        ? sharedIcon?.kind === "site"
          ? `Browsed ${sharedIcon.id}`
          : sharedIcon?.name
            ? `Used ${sharedIcon.name}`
            : [...counts]
                .map(
                  ([kind, count]) =>
                    activityLabels[kind]?.[count === 1 ? 0 : 1] ?? "Activity",
                )
                .join(" · ")
        : turn.durationMs == null
          ? `Activity · ${steps}`
          : `Worked for ${elapsed(turn.durationMs)}`);
    group.label.dataset.kind = running ? (activity[0]!.label ?? "") : "Elapsed";
    drawActivityIcon(group.icon, group.label.dataset.kind, sharedIcon);
    group.label.classList.toggle("active-tool", !!activeLabel);
    group.text.classList.toggle("text-shimmer", !!activeLabel);
    group.label.title = activeLabel ?? "";
    if (group.text.textContent !== label) group.text.textContent = label;
    order(group.items, activityRows(activity));
    children.push(group.node);
    usedActivity.add(id);
    activity = [];
  }
  for (const item of turn.items) {
    if (item.kind === "summary") {
      if (summary?.text === item.text) continue;
      flush();
      flushSummary();
      if (item.text) summary = item;
      continue;
    }
    // Agent actions have their own disclosure and must stay visible even when
    // neighboring tool steps collapse into an elapsed-time summary.
    if (item.agent) {
      flush();
      flushSummary();
      children.push(renderItem(view, item));
      continue;
    }
    if (summary && item.kind === "activity") {
      summaryItems.push(item);
      continue;
    }
    if (summary && (summaryItems.length || item.kind !== "commentary")) {
      flushSummary();
    }
    if (item.kind === "activity" || (!running && item.kind === "commentary")) {
      if (
        running &&
        (item.activeLabel ||
          activity[0]?.activeLabel ||
          !!item.imageName !== !!activity[0]?.imageName)
      )
        flush();
      activity.push(item);
    } else {
      flush();
      children.push(renderItem(view, item));
    }
  }
  flush();
  const runningSummary = running && !!summary;
  flushSummary(runningSummary);
  if (
    running &&
    !runningSummary &&
    !turn.items.some((item) => item.activeLabel)
  ) {
    view.status.className = "working";
    view.status.dataset.started = turn.startedAt ? String(turn.startedAt) : "";
    updateElapsed(view.status);
    children.push(view.status);
  }
  if (turn.state === "interrupted" || turn.state === "failed") {
    const end = document.createElement("p");
    end.className = "notice";
    end.textContent =
      turn.state === "interrupted" ? "Turn interrupted" : "Turn failed";
    children.push(end);
  }
  // Only enter new blocks. Streaming edits reuse the same node, so existing
  // text never fades again and layout/scroll anchoring remain synchronous.
  if (reveal) {
    for (const child of children) {
      if (
        !child.parentNode &&
        child.matches(".commentary, .answer, details, .agent-activity")
      )
        child.animate([{ opacity: 0.35 }, { opacity: 1 }], {
          duration: 160,
          easing: "ease-out",
        });
    }
  }
  order(view.node, children);
  for (const [id, item] of view.items)
    if (!items.has(id)) {
      clearPreviews(item.node);
      view.items.delete(id);
    }
  for (const id of view.activity.keys())
    if (!usedActivity.has(id)) view.activity.delete(id);
  for (const id of view.images.keys())
    if (!usedImages.has(id)) view.images.delete(id);
  return view.node;
}
function approvalNodes(snapshot: ThreadSnapshot, viewing: ThreadViewer): void {
  const holder = $("approvals");
  const existing = new Map(
    Array.from(holder.children).map((node) => [
      (node as HTMLElement).dataset.id,
      node as HTMLElement,
    ]),
  );
  const cards = snapshot.approvals.map((approval) => {
    const prior = existing.get(approval.id);
    if (prior) return prior;
    const box = document.createElement("section");
    box.dataset.id = approval.id;
    box.className = "approval";
    const title = document.createElement("strong");
    title.textContent = approval.title;
    const detail = document.createElement("p");
    detail.textContent = approval.detail;
    const buttons = document.createElement("div");
    for (const [decision, label] of [
      ["accept", "Allow once"],
      ["decline", "Decline"],
    ]) {
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = label!;
      button.onclick = () => {
        buttons.querySelectorAll("button").forEach((b) => {
          b.disabled = true;
        });
        void viewing
          .request("approve", {
            approvalId: approval.id,
            decision: decision!,
          })
          .catch((error) => {
            if (viewing.active) $("message").textContent = message(error);
            buttons.querySelectorAll("button").forEach((b) => {
              b.disabled = false;
            });
          });
      };
      buttons.append(button);
    }
    box.append(title, detail, buttons);
    return box;
  });
  order(holder, cards);
}

function activeTurn(): ThreadTurn | undefined {
  return viewer.current?.busy ? runningTurn(viewer.current.turns) : undefined;
}

const branchRequests = new Map<string, string>();

const branchButtons = [
  $<HTMLButtonElement>("branch-chat"),
  $<HTMLButtonElement>("branch-worktree"),
  $<HTMLButtonElement>("branch-saved-chat"),
];
async function branchChat(worktree: boolean): Promise<void> {
  const viewing = viewer;
  const source = viewing.target;
  if (
    source?.provider !== "codex" ||
    branchButtons.some((button) => button.disabled)
  )
    return;
  const sourceKey = key(source) + (worktree ? "/worktree" : "");
  const request = branchRequests.get(sourceKey) ?? requestId();
  branchRequests.set(sourceKey, request);
  for (const button of branchButtons) button.disabled = true;
  $("message").textContent = "";
  try {
    const result = await viewing.request<{ thread?: ThreadSummary }>("branch", {
      requestId: request,
      ...(worktree ? { worktree: "true" } : {}),
    });
    if (branchRequests.get(sourceKey) === request)
      branchRequests.delete(sourceKey);
    if (!native && result.thread) {
      if (viewing.active) open(result.thread);
      void loadCatalog();
    }
  } catch (error) {
    if (viewing.active) $("message").textContent = message(error);
  } finally {
    if (viewing.active)
      for (const button of branchButtons) button.disabled = false;
  }
}

for (const button of branchButtons)
  button.onclick = () => void branchChat(button.id === "branch-worktree");
$("enable-writing").onclick = () => {
  const viewing = viewer;
  if (!viewing.current?.canEnableWriting || viewing.attaching) return;
  viewing.attaching = true;
  viewing.writeError = "";
  syncComposer();
  void viewing
    .request("attach", {})
    .then(() => viewing.refreshAfterAction())
    .catch((error) => {
      if (viewing.active) viewing.writeError = message(error);
    })
    .finally(() => {
      if (!viewing.active) return;
      viewing.attaching = false;
      syncComposer();
    });
};

function syncComposer(): void {
  const viewing = viewer;
  const {
    current,
    connected,
    attaching,
    writeError,
    requesting,
    questionReply,
  } = viewing;
  if (
    questionReply &&
    !current?.questions?.some(({ id }) => id === questionReply.questionId)
  )
    viewing.questionReply = undefined;
  questionCard.update(
    current?.questions ?? [],
    {
      canAnswer: connected && !!current?.canSend,
      advanceOnChoice: !!native && current?.thread.provider === "codex",
    },
    async (questionId, answers) => {
      if (!viewing.active) return;
      const encoded = JSON.stringify(answers);
      const prior = viewing.questionReply;
      const reply =
        prior?.questionId === questionId && prior.answers === encoded
          ? prior
          : { questionId, answers: encoded, requestId: requestId() };
      viewing.questionReply = reply;
      await viewing.request("answer-question", reply);
      if (viewing.questionReply === reply) viewing.questionReply = undefined;
      viewing.refreshAfterAction();
    },
  );
  const locked = !!current && !current.canSend;
  composer.toggleAttribute("data-locked", locked);
  $("composer-fields").inert = locked;
  $("composer-lock").hidden = !locked;
  const savedCodex = locked && current?.thread.provider === "codex";
  $("lock-message").textContent =
    current?.thread.provider === "claude"
      ? "Continue in Claude Code"
      : writeError || "Saved chat";
  const enable = $<HTMLButtonElement>("enable-writing");
  enable.hidden = !savedCodex || !current?.canEnableWriting;
  enable.disabled = !connected || attaching;
  enable.dataset.retry = writeError ? "true" : "false";
  enable.textContent = attaching
    ? "Enabling…"
    : writeError
      ? "↻"
      : "Enable Writing";
  enable.setAttribute(
    "aria-label",
    writeError ? "Retry enabling writing" : "Enable Writing",
  );
  $("branch-saved-chat").hidden = !savedCodex;
  const canEdit =
    connected && !!current?.canSend && !current.busy && !requesting;
  composerControls.setEnabled(canEdit, !!current?.canSend);
  draftImages.setEnabled(current?.canAttachImages === true, canEdit);
  const active = activeTurn();
  send.type = active ? "button" : "submit";
  send.dataset.mode = active ? "stop" : "send";
  const label = active ? "Stop turn" : "Send message";
  send.setAttribute("aria-label", label);
  send.title = label;
  send.disabled =
    !connected ||
    !current?.canSend ||
    (active
      ? viewing.interrupting === active.id
      : requesting ||
        !!current?.busy ||
        (!input.value.trim() && !draftImages.list().length));
}

send.onclick = () => {
  const viewing = viewer;
  const turn = activeTurn();
  if (!turn || send.disabled) return;
  viewing.interrupting = turn.id;
  syncComposer();
  $("message").textContent = "";
  void viewing.request("interrupt", { turnId: turn.id }).catch((error) => {
    if (!viewing.active || viewing.interrupting !== turn.id) return;
    viewing.interrupting = undefined;
    $("message").textContent = message(error);
    syncComposer();
  });
};

const detailsToggle = $<HTMLButtonElement>("toggle-details");
const detailPanel = $("thread-details");

const details = threadDetails(
  $("details-body"),
  turnList,
  (reference) => {
    const context = previewContext();
    if (context) void openFile(reference, context, markdown);
  },
  (image) =>
    viewedThumbnail(image.id, image.name, previewContext(), markdown, true),
  clearPreviews,
  (kind, reference) => {
    const icon = activityIcon();
    drawActivityIcon(icon, kind, reference);
    return icon;
  },
);
// Cache hints in the owning window so recognition never waits for WebKit or Git.
let vocabularyTimer: number | undefined;
let lastVocabulary = "";
function scheduleVocabulary() {
  if (!native || vocabularyTimer !== undefined) return;
  vocabularyTimer = window.setTimeout(() => {
    vocabularyTimer = undefined;
    const snapshot = viewer.current;
    if (!snapshot || !viewer.active || snapshot.thread.provider !== "codex")
      return;
    const bounds = scroll.getBoundingClientRect();
    const visible: string[] = [];
    for (const element of Array.from(
      scroll.querySelectorAll(
        ".turn > .prompt, .turn > .answer, .turn > .commentary",
      ),
    ).reverse()) {
      const rect = element.getBoundingClientRect();
      if (rect.bottom <= bounds.top) break;
      if (rect.top >= bounds.bottom || !rect.height) continue;
      const blocks = element.querySelectorAll("p, li, h1, h2, h3, pre, td");
      for (const paragraph of blocks.length ? Array.from(blocks) : [element]) {
        const box = paragraph.getBoundingClientRect();
        if (box.height && box.bottom > bounds.top && box.top < bounds.bottom)
          visible.push((paragraph.textContent ?? "").slice(0, 1024));
        if (visible.length >= 24) break;
      }
      if (visible.length >= 24) break;
    }
    const recent = snapshot.turns.slice(-4).flatMap((turn) =>
      turn.items
        .filter(
          (item) =>
            item.kind === "answer" ||
            item.kind === "prompt" ||
            item.kind === "commentary",
        )
        .slice(-4)
        .map((item) => item.text.slice(-2048)),
    );
    const repo = viewer.detailsContext?.repository;
    const terms = JSON.stringify(
      dictationHints({
        model: $("model-title").textContent || snapshot.thread.model,
        title: snapshot.thread.title,
        branch: repo?.branch,
        repository: repo?.name ?? snapshot.thread.repository,
        visible,
        recent,
      }),
    );
    if (terms === lastVocabulary) return;
    lastVocabulary = terms;
    void native.postMessage({ action: "dictation-hints", terms }).catch(() => {
      if (lastVocabulary === terms) lastVocabulary = "";
    });
  }, 160);
}
if (native) {
  scroll.addEventListener("scroll", scheduleVocabulary, { passive: true });
  window.addEventListener("resize", scheduleVocabulary);
  new MutationObserver(scheduleVocabulary).observe($("model-title"), {
    childList: true,
    subtree: true,
    characterData: true,
  });
}
function syncDetails(): void {
  if (!detailPanel.hidden && viewer.current)
    details.render(viewer.current, viewer.detailsContext);
}
function refreshDetails(): void {
  const viewing = viewer;
  if (!viewing.target || (detailPanel.hidden && !native)) return;
  const generation = ++viewing.detailsGeneration;
  void viewing
    .request<ThreadContext>("context", {})
    .catch(() => ({}))
    .then((context) => {
      if (!viewing.active || generation !== viewing.detailsGeneration) return;
      viewing.detailsContext = context;
      scheduleVocabulary();
      syncDetails();
    });
}
function showDetails(open: boolean): void {
  const atEnd = nearEnd();
  detailPanel.hidden = !open;
  detailsToggle.setAttribute("aria-expanded", String(open));
  $("conversation").classList.toggle("details-open", open);
  syncDetails();
  if (open) refreshDetails();
  if (atEnd) follow();
  reportWindowControls();
}
detailsToggle.onclick = () => showDetails(detailPanel.hidden);
window.addEventListener("slz-toggle-thread-details", () => {
  if (native && viewer.current) showDetails(detailPanel.hidden);
});
document.addEventListener("keydown", (event) => {
  if (
    event.key !== "Escape" ||
    detailPanel.hidden ||
    document.querySelector("dialog[open]")
  )
    return;
  showDetails(false);
  (native ? scroll : detailsToggle).focus();
});

function render(snapshot: ThreadSnapshot, reconnecting: boolean): void {
  const { current, historyTurns } = viewer;
  const atEnd = !current || nearEnd();
  const finished = runningTurn(current?.turns) && !runningTurn(snapshot.turns);
  const firstRecent =
    current?.turns.findIndex((turn) => turn.id === snapshot.turns[0]?.id) ?? -1;
  if (current && firstRecent > 0) {
    const visible = visibleThreadTimeline(historyTurns, current.turns);
    const boundary = visible.findIndex(
      (turn) => turn.id === snapshot.turns[0]?.id,
    );
    const prefix = visible.slice(0, boundary);
    const ids = new Set(prefix.map((turn) => turn.id));
    viewer.historyTurns = [
      ...prefix,
      ...historyTurns.filter((turn) => !ids.has(turn.id)),
    ];
  }
  viewer.current = snapshot;
  $("branch-worktree").hidden = $("branch-chat").hidden =
    !!native || snapshot.thread.provider !== "codex";
  detailsToggle.hidden = !!native;
  if (activeTurn()?.id !== viewer.interrupting) viewer.interrupting = undefined;
  if (!native) {
    $("rename-thread").hidden = snapshot.thread.provider !== "codex";
    $("title").textContent = snapshot.thread.title;
    $("provider").textContent = providerName(snapshot.thread.provider);
  }
  const project = $("project");
  project.textContent =
    snapshot.thread.cwd.split("/").filter(Boolean).at(-1) ?? "";
  project.title = snapshot.thread.cwd;
  status(snapshotStatus(snapshot));
  renderTimeline(
    !!native &&
      !!current &&
      !reconnecting &&
      snapshot.thread.provider === "codex" &&
      !matchMedia("(prefers-reduced-motion: reduce)").matches,
  );
  if (snapshot.canSend) viewer.writeError = "";
  composer.hidden = false;
  composerControls.setThread(snapshot.thread);
  syncComposer();
  resume.hidden =
    !!native || !snapshot.thread.canResumeTerminal || snapshot.busy;
  approvalNodes(snapshot, viewer);
  if (atEnd) follow();
  $("jump").hidden = nearEnd();
  syncDetails();
  scheduleVocabulary();
  if (finished || (native && (!current || (!current.busy && snapshot.busy))))
    refreshDetails();
  if (catalog) {
    const i = catalog.threads.findIndex((row) => same(row, snapshot.thread));
    if (i >= 0) {
      const old = catalog.threads[i]!;
      if (
        old.title !== snapshot.thread.title ||
        old.live !== snapshot.thread.live
      ) {
        catalog.threads[i] = {
          ...old,
          ...snapshot.thread,
          pinned: old.pinned,
          canResumeTerminal: old.canResumeTerminal,
        };
        renderCatalog();
      }
    }
  }
}

function renderTimeline(reveal = false): void {
  const { historyTurns, current, historyCursor, loadingHistory } = viewer;
  const timeline = visibleThreadTimeline(historyTurns, current?.turns ?? []);
  const liveID = runningTurn(current?.turns)?.id;
  order(
    turnList,
    timeline.map((turn) =>
      renderTurn(turn, turn.id === liveID, reveal && turn === timeline.at(-1)),
    ),
  );
  // An evicted turn must release its blobs and any unstarted lazy reads.
  for (const [id, turn] of viewer.turns) {
    if (turn.node.parentNode === turnList) continue;
    clearPreviews(turn.node);
    viewer.turns.delete(id);
  }
  const older = $<HTMLButtonElement>("load-older");
  // Older retained services only expose the recent turns and partial markers.
  const hasOlderTurns =
    current?.hasOlderTurns ??
    (current?.turns.length ?? 0) >= codexRecentHistoryLimit;
  older.hidden =
    current?.thread.provider !== "codex" ||
    !timeline.length ||
    historyCursor === undefined ||
    (!historyCursor &&
      !hasOlderTurns &&
      !timeline.some((turn) => turn.partial));
  older.disabled = loadingHistory;
  older.textContent = loadingHistory ? "Loading…" : "Load older messages";
}

$<HTMLButtonElement>("load-older").onclick = () => {
  const viewing = viewer;
  if (
    !viewing.target ||
    viewing.historyCursor === undefined ||
    viewing.loadingHistory ||
    $("load-older").hidden
  )
    return;
  viewing.loadingHistory = true;
  $("message").textContent = "";
  renderTimeline();
  void (async () => {
    let cursor: string | undefined = viewing.historyCursor;
    const itemKey = (turn: ThreadTurn, item: ThreadItem) =>
      `${turn.id}/${item.id}`;
    const existing = new Set(
      visibleThreadTimeline(
        viewing.historyTurns,
        viewing.current?.turns ?? [],
      ).flatMap((turn) => turn.items.map((item) => itemKey(turn, item))),
    );
    const pages: ThreadTurn[][] = [];
    for (
      let pageNumber = 0;
      pageNumber < 6 && cursor !== undefined;
      pageNumber++
    ) {
      const page: ThreadHistoryPage = await viewing.request("history", {
        cursor,
      });
      if (!viewing.active) return;
      pages.push(page.turns);
      if (page.nextCursor === cursor)
        throw new Error("Could not move to the previous page.");
      cursor = page.nextCursor;
      if (
        page.turns.some((turn) =>
          turn.items.some((item) => !existing.has(itemKey(turn, item))),
        )
      )
        break;
    }
    const top = scroll.getBoundingClientRect().top;
    const anchor = Array.from(
      turnList.querySelectorAll<HTMLElement>(".turn > *"),
    ).find((item) => item.getBoundingClientRect().bottom > top);
    const offset = anchor?.getBoundingClientRect().top;
    for (const page of pages)
      viewing.historyTurns = prependThreadHistory(page, viewing.historyTurns);
    viewing.historyCursor = cursor;
    renderTimeline();
    if (anchor?.isConnected && offset !== undefined)
      scroll.scrollTop += anchor.getBoundingClientRect().top - offset;
  })()
    .catch((error: unknown) => {
      if (viewing.active) $("message").textContent = message(error);
    })
    .finally(() => {
      if (!viewing.active) return;
      viewing.loadingHistory = false;
      renderTimeline();
    });
};

async function watch(viewing: ThreadViewer): Promise<void> {
  const { signal } = viewing.controller;
  let revision = "";
  let failures = 0;
  while (!signal.aborted) {
    const start = performance.now();
    const version = viewing.actionVersion;
    try {
      const update = await viewing.request<ThreadUpdate>("snapshot", {
        after: revision,
      });
      if (signal.aborted) return;
      // An attach or send can succeed while an older history read is in flight.
      if (version !== viewing.actionVersion) continue;
      viewing.connected = true;
      turnList.removeAttribute("data-stale");
      if (update.snapshot) {
        if (failures && !viewing.current) $("message").textContent = "";
        if (
          !viewing.current &&
          native &&
          update.snapshot.thread.provider === "codex"
        ) {
          await restoreComposer(viewing, update.snapshot.thread.id);
          if (!viewing.active) return;
        }
        render(update.snapshot, failures > 0);
        revision = update.snapshot.revision;
      } else if (viewing.current) {
        syncComposer();
        status(snapshotStatus(viewing.current));
      }
      if (viewing.current?.thread.provider === "claude") return;
      if (failures && !detailPanel.hidden) refreshDetails();
      failures = 0;
      const interval = revision.startsWith("history:")
        ? 1500
        : update.snapshot?.busy
          ? 140
          : update.snapshot
            ? 250
            : 1400;
      await new Promise<void>((resolve) => {
        const timer = setTimeout(
          wake,
          Math.max(0, interval - (performance.now() - start)),
        );
        function wake() {
          clearTimeout(timer);
          signal.removeEventListener("abort", wake);
          viewing.refresh = undefined;
          resolve();
        }
        viewing.refresh = wake;
        signal.addEventListener("abort", wake, { once: true });
      });
    } catch (error) {
      if (signal.aborted) return;
      if (version !== viewing.actionVersion) continue;
      if (failures === 0 && !viewing.current)
        $("message").textContent = message(error);
      viewing.connected = false;
      status("reconnecting");
      turnList.setAttribute("data-stale", "");
      syncComposer();
      revision = "";
      await delay(Math.min(4000, 500 * 2 ** failures++));
    }
  }
}

// The headset uses the native name ornament and never edits a title in WebKit.
const renameForm = $<HTMLFormElement>("rename-form");
function bindBrowserRename() {
  const edit = $("rename-thread");
  const field = $<HTMLInputElement>("thread-name");
  const save = $<HTMLButtonElement>("save-rename");
  const cancel = $<HTMLButtonElement>("cancel-rename");
  const errorLabel = $("rename-error");
  const saving = (busy: boolean) => {
    field.disabled = save.disabled = cancel.disabled = busy;
  };
  const close = () => {
    renameForm.hidden = true;
    edit.focus();
  };
  edit.onclick = () => {
    if (viewer.current?.thread.provider !== "codex") return;
    field.value = viewer.current.thread.title;
    errorLabel.textContent = "";
    saving(false);
    renameForm.hidden = false;
    field.focus();
    field.select();
  };
  cancel.onclick = close;
  renameForm.onkeydown = (event) => {
    if (event.key !== "Escape" || save.disabled) return;
    event.preventDefault();
    close();
  };
  renameForm.onsubmit = async (event) => {
    event.preventDefault();
    const viewing = viewer;
    if (viewing.current?.thread.provider !== "codex" || save.disabled) return;
    const name = field.value.trim();
    if (!name || name.length > 120) {
      errorLabel.textContent = "Use a name between 1 and 120 characters.";
      return;
    }
    saving(true);
    errorLabel.textContent = "";
    try {
      const { title } = await api<{ title: string }>(
        "/api/threads/" + key(viewing.current.thread) + "/rename",
        { name },
      );
      if (!viewing.active) return;
      close();
      const snapshot = viewing.current;
      render({ ...snapshot, thread: { ...snapshot.thread, title } }, false);
      viewing.refreshAfterAction();
    } catch (error) {
      if (!viewing.active) return;
      errorLabel.textContent = message(error);
      saving(false);
      field.focus();
    }
  };
}

function open(thread: ThreadIdentity): void {
  if (same(viewer.target, thread)) return;
  if (!native) $("thread-empty").hidden = true;
  viewer.close();
  renameForm.hidden = true;
  $("rename-thread").hidden = true;
  viewer = new ThreadViewer(thread);
  $("branch-worktree").hidden = $("branch-chat").hidden = true;
  for (const button of branchButtons) button.disabled = false;
  resume.disabled = false;
  $("load-older").hidden = true;
  questionCard.reset();
  showDetails(false);
  details.reset();
  detailsToggle.hidden = true;
  turnList.removeAttribute("data-stale");
  draftImages.remove(draftImages.list());
  composerControls.setThread(undefined);
  syncComposer();
  input.value = "";
  clearPreviews(turnList);
  for (const id of ["turns", "approvals", "message", "provider"])
    $(id).replaceChildren();
  $("title").textContent = "";
  composer.hidden = true;
  resume.hidden = true;
  status("connecting");
  if (!native) {
    const url = new URL(location.href);
    url.searchParams.set("thread", key(thread));
    window.history.replaceState(null, "", url);
    renderCatalog();
  }
  void watch(viewer);
}

async function restoreComposer(viewing: ThreadViewer, threadId: string) {
  if (!native) return;
  try {
    const draft = JSON.parse(
      await native.postMessage({ action: "composer-draft", threadId }),
    ) as {
      id: string;
      text: string;
      attempted: boolean;
      hasImages: boolean;
    } | null;
    if (!draft?.id || !viewing.active || viewing.draftId || input.value) return;
    viewing.draftId = draft.id;
    input.value = draft.text;
    const notices = [];
    if (draft.attempted)
      notices.push(
        "Delivery wasn’t confirmed. Check this thread before sending again.",
      );
    if (draft.hasImages) notices.push("Reattach any images before sending.");
    if (notices.length) {
      viewing.recoveryNotice = notices.join(" ");
      $("message").textContent = viewing.recoveryNotice;
    }
  } catch {
    if (viewing.active)
      $("message").textContent = "Couldn’t recover the draft on this device.";
  }
}

function composerEdited() {
  syncComposer();
  const viewing = viewer;
  const thread = viewing.current?.thread;
  if (!native || thread?.provider !== "codex") return;
  if (!input.value && viewing.recoveryNotice === $("message").textContent)
    $("message").textContent = "";
  const id = requestId();
  viewing.draftId = id;
  void native
    .postMessage({
      action: "composer-draft",
      threadId: thread.id,
      id,
      text: input.value,
      hasImages: String(draftImages.list().length > 0),
    })
    .catch(() => {
      if (viewing.active && viewing.draftId === id)
        $("message").textContent = "Couldn’t save the draft on this device.";
    });
}

composer.onsubmit = (event) => {
  event.preventDefault();
  const thread = viewer.target;
  const text = input.value.trim();
  const images = draftImages.list();
  if (
    !thread ||
    !viewer.current?.canSend ||
    viewer.current?.busy ||
    viewer.requesting ||
    send.disabled ||
    (!text && !images.length)
  )
    return;
  const viewing = viewer;
  const { signal } = viewing.controller;
  const { pendingSend, draftId } = viewing;
  const settings = composerControls.selection();
  const payload =
    pendingSend?.text === text &&
    pendingSend.images.length === images.length &&
    pendingSend.images.every((image, index) => image === images[index]) &&
    pendingSend.model === settings.model &&
    pendingSend.effort === settings.effort
      ? pendingSend
      : { requestId: requestId(), text, images, ...settings };
  const fields = {
    requestId: payload.requestId,
    ...(draftId ? { draftId } : {}),
    text,
    ...(payload.model ? { model: payload.model } : {}),
    ...(payload.effort ? { effort: payload.effort } : {}),
  };
  viewing.pendingSend = payload;
  viewing.requesting = true;
  syncComposer();
  $("message").textContent = "";
  void (async () => {
    const ids: string[] = [];
    for (const image of payload.images) {
      ids.push(await uploadImage(thread, image, signal));
      if (!viewing.active) return;
    }
    return viewing.request("send", {
      ...fields,
      ...(ids.length ? { images: JSON.stringify(ids) } : {}),
    });
  })()
    .then((reply) => {
      if (!viewing.active || !reply) return;
      draftImages.remove(payload.images);
      if (viewing.draftId === draftId && input.value.trim() === text) {
        input.value = "";
        viewing.draftId = undefined;
      } else if (payload.images.length) composerEdited();
      viewing.pendingSend = undefined;
      viewing.refreshAfterAction();
    })
    .catch((error) => {
      if (viewing.active) $("message").textContent = message(error);
    })
    .finally(() => {
      if (viewing.active) {
        viewing.requesting = false;
        syncComposer();
      }
    });
};
input.oninput = composerEdited;
input.onkeydown = (event) => {
  if (event.key === "Enter" && !event.shiftKey && !event.isComposing) {
    event.preventDefault();
    if (!viewer.current?.busy) composer.requestSubmit();
  }
};

function renderCatalog(): void {
  if (!catalog) return;
  const term = search.value.trim().toLowerCase();
  const rows = catalog.threads.filter((row) =>
    [row.title, row.cwd, row.repository ?? "", providerName(row.provider)].some(
      (value) => value.toLowerCase().includes(term),
    ),
  );
  const groups = [
    { title: "Active", rows: rows.filter((row) => row.live) },
    { title: "Pinned", rows: rows.filter((row) => !row.live && row.pinned) },
    {
      title: "Recent",
      rows: rows
        .filter((row) => !row.live && !row.pinned)
        .sort((a, b) => b.updatedAt - a.updatedAt),
    },
  ];
  $("thread-list").replaceChildren(
    ...groups.flatMap((group) => {
      if (!group.rows.length) return [];
      const section = document.createElement("section");
      const heading = document.createElement("h3");
      heading.textContent = group.title;
      section.append(heading);
      for (const row of group.rows) {
        const button = document.createElement("button");
        button.type = "button";
        button.className = "thread-row";
        if (same(viewer.target, row))
          button.setAttribute("aria-current", "true");
        const label = document.createElement("b");
        label.textContent = row.title;
        const detail = document.createElement("small");
        detail.textContent = `${providerName(row.provider)} · ${row.cwd.split("/").filter(Boolean).at(-1) ?? "/"}`;
        const text = document.createElement("span");
        text.className = "thread-row-text";
        text.append(label, detail);
        const avatar = document.createElement("span");
        avatar.className = "thread-repo-avatar";
        avatar.setAttribute("aria-hidden", "true");
        const fallback = activityIcon();
        drawActivityIcon(fallback, row.repository ? "Folder" : "Thread");
        avatar.append(fallback);
        const owner = row.repository?.match(
          /^([a-z\d][a-z\d-]{0,38})\/[^/]+$/i,
        )?.[1];
        if (owner) {
          const image = document.createElement("img");
          image.alt = "";
          image.loading = "lazy";
          image.onload = () => fallback.remove();
          image.onerror = () => image.remove();
          image.src = `/api/repo-avatar?owner=${encodeURIComponent(owner.toLowerCase())}&format=image`;
          avatar.append(image);
        }
        button.append(avatar, text);
        button.onclick = () => open(row);
        section.append(button);
      }
      return [section];
    }),
  );
}
async function loadCatalog(): Promise<void> {
  try {
    catalog = await api<ThreadCatalog>("/api/threads");
    $("catalog-status").textContent =
      Object.values(catalog.warnings).join(" ") ||
      (!catalog.canStartCodex
        ? "Restart the Mac session service to enable live Codex threads."
        : catalog.workspaces.length
          ? ""
          : "Open a project first to start a new thread.");
    const workspace = $<HTMLSelectElement>("workspace");
    const value = workspace.value;
    workspace.replaceChildren(
      ...catalog.workspaces.map((entry) => new Option(entry.title, entry.id)),
    );
    if (catalog.workspaces.some((entry) => entry.id === value))
      workspace.value = value;
    $("new-thread").hidden =
      !catalog.canStartCodex || !catalog.workspaces.length;
    renderCatalog();
  } catch {
    $("catalog-status").textContent =
      "Could not load threads. Pair from the SlopZooka dashboard, then try again.";
  }
}
function bindDashboard(): void {
  bindBrowserRename();
  const panel = $("catalog");
  const toggle = $("toggle-catalog");
  const navigation = $<HTMLTemplateElement>("dashboard-navigation");
  panel.before(navigation.content.cloneNode(true));
  const route = new URL(location.href).searchParams.get("thread");
  const [provider, id] = route?.split("/") ?? [];
  const initialThread: ThreadIdentity | undefined =
    (provider === "codex" || provider === "claude") &&
    id &&
    /^[0-9a-f-]{36}$/i.test(id)
      ? { provider, id }
      : undefined;
  const compact = matchMedia("(max-width: 44rem)");
  const showCatalog = (visible: boolean) => {
    const atEnd = nearEnd();
    panel.hidden = !visible;
    toggle.setAttribute("aria-expanded", String(visible));
    const label = visible ? "Hide thread list" : "Show thread list";
    toggle.setAttribute("aria-label", label);
    toggle.title = label;
    if (atEnd) follow();
  };
  showCatalog(!compact.matches || !initialThread);
  toggle.hidden = false;
  toggle.onclick = () => showCatalog(panel.hidden);
  compact.addEventListener("change", () =>
    showCatalog(!compact.matches || !viewer.target),
  );
  panel.addEventListener("click", (event) => {
    if (compact.matches && (event.target as Element).closest(".thread-row")) {
      showCatalog(false);
      toggle.focus();
    }
  });
  $("refresh").onclick = () => {
    void loadCatalog();
  };
  search.oninput = renderCatalog;
  $<HTMLFormElement>("new-thread").onsubmit = (event) => {
    event.preventDefault();
    const workspaceId = $<HTMLSelectElement>("workspace").value;
    if (!workspaceId) return;
    const button = $("new-thread").querySelector("button")!;
    if (button.disabled) return;
    const payload =
      pendingStart?.workspaceId === workspaceId
        ? pendingStart
        : { workspaceId, requestId: requestId() };
    const viewing = viewer;
    pendingStart = payload;
    button.disabled = true;
    void api<{ thread: ThreadSummary }>("/api/threads/codex", payload)
      .then((result) => {
        pendingStart = undefined;
        if (viewing.active) open(result.thread);
        void loadCatalog();
      })
      .catch((error) => {
        $("catalog-status").textContent = message(error);
      })
      .finally(() => {
        button.disabled = false;
      });
  };
  resume.onclick = () => {
    const viewing = viewer;
    const thread = viewing.target;
    if (!thread) return;
    resume.disabled = true;
    void api<{ session: { id: string } }>(
      "/api/threads/" + key(thread) + "/resume",
      { sessionId: (viewing.resumeID ??= requestId()) },
    )
      .then((result) => {
        if (viewing.active)
          location.href =
            "/terminal?sessionId=" + encodeURIComponent(result.session.id);
      })
      .catch((error) => {
        if (viewing.active) $("message").textContent = message(error);
      })
      .finally(() => {
        if (viewing.active) resume.disabled = false;
      });
  };
  if (initialThread) open(initialThread);
  else $("thread-empty").hidden = false;
  void loadCatalog();
}

if (native) {
  // Swift binds every document to one stable host/provider/thread target.
  open({ provider: "codex", id: "" });
} else {
  bindDashboard();
}
window.addEventListener("pagehide", (event) => {
  // Native close comes from WindowGateway. A suspended page can still return.
  if (!native && !event.persisted) viewer.close();
});

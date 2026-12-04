import MarkdownIt from "markdown-it";
import {
  clearPreviews,
  enhancePreviews,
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
import { threadDetails } from "./thread-details.js";
import { activityIcon, threadIconRenderer } from "./thread-icon-view.js";
import type {
  ThreadArtifact,
  ThreadContext,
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
const native = (
  window as Window & {
    webkit?: {
      messageHandlers?: {
        thread?: { postMessage(body: Record<string, string>): Promise<string> };
      };
    };
  }
).webkit?.messageHandlers?.thread;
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
  nativeDictate: native
    ? (draft) => native.postMessage({ action: "dictate", draft })
    : undefined,
  report: (message) => {
    $("message").textContent = message;
  },
});
const draftImages = threadDraftImages(composer, syncComposer, (value) => {
  $("message").textContent = value;
});
const providerName = (provider: ThreadIdentity["provider"]) =>
  provider === "claude" ? "Claude Code" : "Codex";
const key = (thread: ThreadIdentity) => `${thread.provider}/${thread.id}`;
const same = (a: ThreadIdentity | undefined, b: ThreadIdentity) =>
  !!a && key(a) === key(b);

let target: ThreadIdentity | undefined;
let viewer: { controller: AbortController; id?: string } | undefined;
let connected = false;
let current: ThreadSnapshot | undefined;
let catalog: ThreadCatalog | undefined;
let requesting = false;
let interrupting: string | undefined;
let pendingSend:
  | ({
      requestId: string;
      text: string;
      images: DraftImage[];
    } & ThreadTurnOptions)
  | undefined;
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

async function threadRequest<T>(
  thread: ThreadIdentity,
  action: "snapshot" | "attach" | "send" | "approve" | "interrupt" | "context",
  args: Record<string, string>,
  signal?: AbortSignal,
): Promise<T> {
  if (native)
    return JSON.parse(await native.postMessage({ action, ...args })) as T;
  const path = "/api/threads/" + key(thread);
  switch (action) {
    case "snapshot": {
      const query = new URLSearchParams({ after: args.after ?? "" });
      if (viewer?.id) query.set("viewer", viewer.id);
      return api<T>(`${path}?${query}`, undefined, signal);
    }
    case "context":
      return api<T>(path + "/context");
    case "attach": {
      const reply = await fetch(path + "/attach", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ viewerId: viewer?.id }),
        signal,
      });
      return { ok: reply.ok, status: reply.status } as T;
    }
    case "send": {
      const { images, ...fields } = args;
      return api<T>(path + "/turns", {
        ...fields,
        viewerId: viewer?.id,
        ...(images ? { images: JSON.parse(images) } : {}),
      });
    }
    case "interrupt":
      return api<T>(path + "/interrupt", args);
    case "approve":
      return api<T>(path + "/approvals", args);
  }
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
let reportedControls = "";

function reportWindowControls(): void {
  if (!native) return;
  const fields = {
    action: "window-controls",
    status: connectionState,
    details: String(!detailPanel.hidden),
    available: String(!!current),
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
  $("thread-loading").hidden = !!native || state !== "connecting";
  $("connection").hidden = !!native || state === "connecting";
  $("connection").textContent = state === "ready" ? "" : statusText[state];
  $("connection").dataset.live = String(state === "live");
  $("details-status").textContent = statusText[state];
  reportWindowControls();
}
function nearEnd(): boolean {
  return scroll.scrollHeight - scroll.scrollTop - scroll.clientHeight < 50;
}
function follow(): void {
  scroll.scrollTop = scroll.scrollHeight;
}
$("jump").onclick = follow;
document.addEventListener("click", (event) => {
  const button = (event.target as HTMLElement).closest<HTMLButtonElement>(
    ".copy-code",
  );
  const code = button?.closest("figure")?.querySelector("code");
  if (!button || !code) return;
  const text = code.textContent ?? "";
  void (async () => {
    try {
      if (native) await native.postMessage({ action: "copy", text });
      else if (navigator.clipboard) await navigator.clipboard.writeText(text);
      else {
        const selection = window.getSelection();
        if (!selection) throw new Error("Clipboard unavailable");
        const range = document.createRange();
        range.selectNodeContents(code);
        selection.removeAllRanges();
        selection.addRange(range);
        if (!document.execCommand("copy"))
          throw new Error("Clipboard unavailable");
        selection.removeAllRanges();
      }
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
  node: HTMLElement;
  items: Map<string, ItemView>;
  activity: Map<string, ActivityView>;
  images: Map<string, ActivityView>;
  status: HTMLElement;
};
const turns = new Map<string, TurnView>();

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
function previewContext(): PreviewContext | undefined {
  const identity = target;
  const thread = current?.thread;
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
              }),
            ) as ThreadArtifact;
          return api<ThreadArtifact>(
            "/api/threads/" + key(identity) + "/artifact",
            { reference, edits },
          );
        },
      }
    : undefined;
}
function renderItem(view: TurnView, item: ThreadItem): HTMLElement {
  const value = JSON.stringify(item);
  const previous = view.items.get(item.id);
  if (previous?.value === value) return previous.node;
  const node = previous?.node ?? document.createElement("div");
  node.className = item.kind === "activity" ? "activity-item" : item.kind;
  clearPreviews(node);
  if (item.imageName) {
    node.replaceChildren(
      viewedThumbnail(item.id, item.imageName, previewContext(), markdown),
    );
  } else if (item.kind === "prompt" && item.sources?.length) {
    const context = previewContext();
    const strip = document.createElement("div");
    strip.className = "prompt-image-strip";
    strip.append(
      ...item.sources.map((source) =>
        viewedThumbnail(source.id, source.name, context, markdown),
      ),
    );
    node.replaceChildren(strip);
    if (item.text) node.append(document.createTextNode(item.text));
  } else if (item.kind === "answer" || item.kind === "commentary") {
    const context = previewContext();
    node.innerHTML = markdown.render(item.text, { preview: context });
    enhancePreviews(node, context, markdown);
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
  for (const { status } of turns.values())
    if (status.isConnected) updateElapsed(status);
}, 1000);

const activityLabels: Record<string, [string, string]> = {
  Command: ["Ran a command", "Ran commands"],
  Files: ["Changed a file", "Changed files"],
  Tool: ["Used a tool", "Used tools"],
  MCP: ["Used an MCP tool", "Used MCP tools"],
  Web: ["Opened a web page", "Opened web pages"],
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

function renderTurn(turn: ThreadTurn, running: boolean): HTMLElement {
  const view = turns.get(turn.id) ?? {
    node: document.createElement("article"),
    items: new Map(),
    activity: new Map(),
    images: new Map(),
    status: document.createElement("p"),
  };
  turns.set(turn.id, view);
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
function approvalNodes(snapshot: ThreadSnapshot, thread: ThreadIdentity): void {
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
        void threadRequest(thread, "approve", {
          approvalId: approval.id,
          decision: decision!,
        }).catch((error) => {
          if (same(target, thread)) $("message").textContent = message(error);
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
  const turn = current?.turns.at(-1);
  return current?.busy && turn?.state === "running" ? turn : undefined;
}

const enableWriting = $<HTMLButtonElement>("enable-writing");
let attaching = false;
let writeError = "";

function syncComposer(): void {
  enableWriting.hidden =
    current?.canEnableWriting !== true || !!current.canSend;
  enableWriting.disabled = !connected || attaching;
  const retry = !!writeError;
  enableWriting.toggleAttribute("data-retry", retry);
  $("enable-writing-retry").hidden = !retry;
  const writingLabel = $("enable-writing-label");
  writingLabel.hidden = retry;
  writingLabel.textContent = attaching ? "Checking…" : "Enable writing";
  enableWriting.setAttribute(
    "aria-label",
    retry ? "Retry enabling writing" : writingLabel.textContent,
  );
  enableWriting.title = retry ? "Retry enabling writing" : "";
  const locked = !!current && !current.canSend;
  composer.toggleAttribute("data-locked", locked);
  $("composer-fields").inert = locked;
  $("composer-lock").hidden = !locked;
  $("lock-message").textContent =
    writeError ||
    (current?.thread.provider === "claude"
      ? "Continue in Claude Code"
      : "Read-only thread");
  composerControls.setEnabled(
    connected && !!current?.canSend && !current.busy && !requesting,
  );
  const active = activeTurn();
  draftImages.setEnabled(
    current?.canAttachImages === true,
    connected && !!current?.canSend && !current.busy && !requesting,
  );
  send.type = active ? "button" : "submit";
  send.dataset.mode = active ? "stop" : "send";
  const label = active ? "Stop turn" : "Send message";
  send.setAttribute("aria-label", label);
  send.title = label;
  send.disabled =
    !connected ||
    (active
      ? interrupting === active.id
      : requesting ||
        !!current?.busy ||
        (!input.value.trim() && !draftImages.list().length));
}

send.onclick = () => {
  const thread = target;
  const turn = activeTurn();
  if (!thread || !turn || send.disabled) return;
  interrupting = turn.id;
  syncComposer();
  $("message").textContent = "";
  void threadRequest(thread, "interrupt", { turnId: turn.id }).catch(
    (error) => {
      if (!same(target, thread) || interrupting !== turn.id) return;
      interrupting = undefined;
      $("message").textContent = message(error);
      syncComposer();
    },
  );
};

const detailsToggle = $<HTMLButtonElement>("toggle-details");
const detailPanel = $("thread-details");
let detailsContext: ThreadContext | undefined;
let detailsGeneration = 0;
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
function syncDetails(): void {
  if (!detailPanel.hidden && current) details.render(current, detailsContext);
}
function refreshDetails(): void {
  const thread = target;
  if (!thread || detailPanel.hidden) return;
  const generation = ++detailsGeneration;
  void threadRequest<ThreadContext>(thread, "context", {}).then(
    (context) => {
      if (generation !== detailsGeneration) return;
      detailsContext = context;
      syncDetails();
    },
    () => {
      if (generation !== detailsGeneration) return;
      detailsContext = {};
      syncDetails();
    },
  );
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
  if (native && current) showDetails(detailPanel.hidden);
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

function render(snapshot: ThreadSnapshot, thread: ThreadIdentity): void {
  const atEnd = !current || nearEnd();
  const finished = current?.busy && !snapshot.busy;
  current = snapshot;
  detailsToggle.hidden = !!native;
  if (activeTurn()?.id !== interrupting) interrupting = undefined;
  $("title").textContent = snapshot.thread.title;
  $("provider").textContent = providerName(snapshot.thread.provider);
  const project = $("project");
  project.textContent =
    snapshot.thread.cwd.split("/").filter(Boolean).at(-1) ?? "";
  project.title = snapshot.thread.cwd;
  status(snapshot.busy ? "live" : snapshot.canSend ? "ready" : "saved");
  const live = activeTurn();
  order(
    turnList,
    snapshot.turns.map((turn) => renderTurn(turn, turn === live)),
  );
  for (const id of turns.keys())
    if (!snapshot.turns.some((turn) => turn.id === id)) {
      clearPreviews(turns.get(id)!.node);
      turns.delete(id);
    }
  if (snapshot.canSend) writeError = "";
  composer.hidden = false;
  composerControls.setThread(snapshot.thread);
  syncComposer();
  resume.hidden =
    !!native || !snapshot.thread.canResumeTerminal || snapshot.busy;
  approvalNodes(snapshot, thread);
  if (atEnd) follow();
  $("jump").hidden = nearEnd();
  syncDetails();
  if (finished) refreshDetails();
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

async function watch(
  thread: ThreadIdentity,
  signal: AbortSignal,
): Promise<void> {
  let revision = "";
  let failures = 0;
  while (!signal.aborted) {
    const start = performance.now();
    try {
      const update = await threadRequest<ThreadUpdate>(
        thread,
        "snapshot",
        { after: revision },
        signal,
      );
      if (signal.aborted) return;
      connected = true;
      turnList.removeAttribute("data-stale");
      if (update.snapshot) {
        if (failures && !current) $("message").textContent = "";
        render(update.snapshot, thread);
        revision = update.snapshot.revision;
      } else if (current) {
        syncComposer();
        status(current.busy ? "live" : current.canSend ? "ready" : "saved");
      }
      if (current?.thread.provider === "claude") return;
      if (failures && !detailPanel.hidden) refreshDetails();
      failures = 0;
      const interval = update.snapshot?.busy
        ? 140
        : update.snapshot
          ? 250
          : 1400;
      await delay(Math.max(0, interval - (performance.now() - start)));
    } catch (error) {
      if (signal.aborted) return;
      if (failures === 0 && !current) $("message").textContent = message(error);
      connected = false;
      status("reconnecting");
      turnList.setAttribute("data-stale", "");
      syncComposer();
      revision = "";
      await delay(Math.min(4000, 500 * 2 ** failures++));
    }
  }
}

function closeViewer(): void {
  const closing = viewer;
  viewer = undefined;
  closing?.controller.abort();
  const viewerId = closing?.id;
  if (!viewerId || target?.provider !== "codex") return;
  void fetch(`/api/threads/${key(target)}/viewer-close`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ viewerId }),
    keepalive: true,
  }).catch(() => {});
}

function open(thread: ThreadIdentity): void {
  if (same(target, thread)) return;
  closeViewer();
  const controller = new AbortController();
  viewer = {
    controller,
    id: !native && thread.provider === "codex" ? requestId() : undefined,
  };
  const signal = controller.signal;
  target = thread;
  current = undefined;
  detailsGeneration++;
  detailsContext = undefined;
  showDetails(false);
  details.reset();
  detailsToggle.hidden = true;
  connected = false;
  turnList.removeAttribute("data-stale");
  requesting = false;
  interrupting = undefined;
  pendingSend = undefined;
  draftImages.remove(draftImages.list());
  attaching = false;
  writeError = "";
  composerControls.setThread(undefined);
  syncComposer();
  input.value = "";
  clearPreviews(turnList);
  turns.clear();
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
  void watch(thread, signal);
}

enableWriting.onclick = () => {
  const thread = target;
  if (!thread || enableWriting.disabled || enableWriting.hidden) return;
  const signal = viewer?.controller.signal;
  const isCurrent = () => !signal?.aborted && same(target, thread);
  attaching = true;
  $("message").textContent = "";
  syncComposer();
  void threadRequest<{ ok: boolean; status?: number }>(
    thread,
    "attach",
    {},
    signal,
  )
    .then(({ ok, status }) => {
      if (isCurrent() && !ok)
        writeError =
          status === 409 ? "In use elsewhere" : "Writing unavailable";
    })
    .catch(() => {
      if (isCurrent()) writeError = "Writing unavailable";
    })
    .finally(() => {
      if (!isCurrent()) return;
      attaching = false;
      syncComposer();
    });
};

composer.onsubmit = (event) => {
  event.preventDefault();
  const thread = target;
  const text = input.value.trim();
  const images = draftImages.list();
  if (
    !thread ||
    !current?.canSend ||
    current.busy ||
    requesting ||
    send.disabled ||
    (!text && !images.length)
  )
    return;
  const signal = viewer?.controller.signal;
  const stillHere = () => !signal?.aborted && same(target, thread);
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
    text,
    ...(payload.model ? { model: payload.model } : {}),
    ...(payload.effort ? { effort: payload.effort } : {}),
  };
  pendingSend = payload;
  requesting = true;
  syncComposer();
  $("message").textContent = "";
  void (async () => {
    const ids: string[] = [];
    for (const image of payload.images) {
      ids.push(await uploadImage(thread, image, signal));
      if (!stillHere()) return;
    }
    await threadRequest(thread, "send", {
      ...fields,
      ...(ids.length ? { images: JSON.stringify(ids) } : {}),
    });
  })()
    .then(() => {
      if (!stillHere()) return;
      if (input.value.trim() === text) input.value = "";
      draftImages.remove(payload.images);
      pendingSend = undefined;
    })
    .catch((error) => {
      if (stillHere()) $("message").textContent = message(error);
    })
    .finally(() => {
      if (stillHere()) {
        requesting = false;
        syncComposer();
      }
    });
};
input.oninput = syncComposer;
input.onkeydown = (event) => {
  if (event.key === "Enter" && !event.shiftKey && !event.isComposing) {
    event.preventDefault();
    if (!current?.busy) composer.requestSubmit();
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
        if (same(target, row)) button.setAttribute("aria-current", "true");
        const label = document.createElement("b");
        label.textContent = row.title;
        const detail = document.createElement("small");
        detail.textContent = `${providerName(row.provider)} · ${row.cwd.split("/").filter(Boolean).at(-1) ?? "/"}`;
        button.append(label, detail);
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
    showCatalog(!compact.matches || !target),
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
    pendingStart = payload;
    button.disabled = true;
    void api<{ thread: ThreadSummary }>("/api/threads/codex", payload)
      .then((result) => {
        pendingStart = undefined;
        open(result.thread);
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
    if (!target) return;
    const thread = target;
    resume.disabled = true;
    void api<{ session: { id: string } }>(
      "/api/threads/" + key(thread) + "/resume",
      { sessionId: requestId() },
    )
      .then((result) => {
        location.href =
          "/terminal?sessionId=" + encodeURIComponent(result.session.id);
      })
      .catch((error) => {
        if (same(target, thread)) $("message").textContent = message(error);
      })
      .finally(() => {
        resume.disabled = false;
      });
  };
  if (initialThread) open(initialThread);
  else $("message").textContent = "Select a thread to view its conversation.";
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
  if (!native && !event.persisted) closeViewer();
});

// src/dashboard-symbols.ts
var paths = {
  chat: "M7 4h10a4 4 0 0 1 4 4v5a4 4 0 0 1-4 4h-5l-5.5 3.5V17A4 4 0 0 1 3 13V8a4 4 0 0 1 4-4Z M8 9h8 M8 12.5h5",
  branch: "M7 8v8m0-2h7a3 3 0 0 0 3-3V8 M5 6a2 2 0 1 0 4 0 2 2 0 1 0-4 0 M5 18a2 2 0 1 0 4 0 2 2 0 1 0-4 0 M15 6a2 2 0 1 0 4 0 2 2 0 1 0-4 0",
  folder: "M2.5 8V6.5A2.5 2.5 0 0 1 5 4h4l2.5 2.5H19A2.5 2.5 0 0 1 21.5 9v8a2.5 2.5 0 0 1-2.5 2.5H5A2.5 2.5 0 0 1 2.5 17V8Z M2.5 9.5h19",
  terminal: "M5 4.5h14a2.5 2.5 0 0 1 2.5 2.5v10a2.5 2.5 0 0 1-2.5 2.5H5A2.5 2.5 0 0 1 2.5 17V7A2.5 2.5 0 0 1 5 4.5Z M7 9l3 3-3 3m6 0h4",
  globe: "M3 12a9 9 0 1 0 18 0 9 9 0 1 0-18 0 M3 12h18 M8 12a4 9 0 1 0 8 0 4 9 0 1 0-8 0",
  report: "M12 3a9 9 0 1 0 0 18 9 9 0 1 0 0-18 M12 7.5v5.8m0 3.2v.1",
  external: "M6 18 18 6 M7 6h11v11",
  plus: "M5 12h14M12 5v14",
  search: "M3 10a7 7 0 1 0 14 0 7 7 0 1 0-14 0 M15 15l6 6"
};
function symbol(name) {
  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  svg.setAttribute("viewBox", "0 0 24 24");
  svg.setAttribute("aria-hidden", "true");
  const path = document.createElementNS(svg.namespaceURI, "path");
  path.setAttribute("d", paths[name]);
  svg.append(path);
  return svg;
}

// src/worktree-list.ts
function worktreeTitle(w) {
  return [w.repo.nameWithOwner, w.name ?? w.branchName].join(" / ");
}
function hasDuplicateWorktreeTitle(source, catalog) {
  const title = worktreeTitle(source);
  return catalog.some(
    (w) => w.workspaceId !== source.workspaceId && worktreeTitle(w) === title
  );
}
function worktreeOrigin(w) {
  return w.origin === "codex" ? "Codex" : w.origin === "git" ? "Git" : "SlopZooka";
}
function worktreeGroups(workspaces, query) {
  const terms = query.toLowerCase().split(/\s+/).filter(Boolean);
  const groups = /* @__PURE__ */ new Map();
  for (const w of workspaces) {
    const repo = w.repo.nameWithOwner;
    if (terms.length) {
      const text = [
        repo,
        w.name,
        worktreeOrigin(w),
        w.branchName,
        w.worktreePath
      ].join(" ").toLowerCase();
      if (!terms.every((term) => text.includes(term))) continue;
    }
    const group = groups.get(repo);
    if (group) group.push(w);
    else groups.set(repo, [w]);
  }
  return groups;
}

// ../../packages/protocol/src/index.ts
var validProfile = (value) => value === null || value === "codex" || value === "claude" || value === "opencode" || value === "antigravity";

// src/worktree-launch.ts
function workspaceRoute(workspaceId, action2) {
  return "/api/workspaces/" + encodeURIComponent(workspaceId) + "/" + action2;
}
var WorktreeLauncher = class {
  constructor(post) {
    this.post = post;
  }
  pending = /* @__PURE__ */ new Map();
  async launch(source, mode, selection) {
    const tool = mode === "native" ? "codex" : selection || null;
    if (tool !== "thread" && !validProfile(tool))
      throw new Error("Unknown worktree tool.");
    const key = JSON.stringify([source, mode, tool]);
    const requestId = this.pending.get(key) ?? crypto.randomUUID();
    this.pending.set(key, requestId);
    let workspaceId = source;
    if (mode === "shared") {
      const created = await this.post(
        workspaceRoute(source, "shared-worktree"),
        { requestId }
      );
      workspaceId = created.workspaceId;
    }
    const url = await this.open(
      workspaceId,
      tool,
      mode === "native",
      requestId
    );
    if (this.pending.get(key) === requestId) this.pending.delete(key);
    return url;
  }
  async open(workspaceId, tool, native, requestId) {
    if (tool === "thread") {
      const { thread } = await this.post(
        "/api/threads/codex",
        { workspaceId, requestId }
      );
      return "/thread/?thread=codex/" + encodeURIComponent(thread.id);
    }
    const { session } = await this.post(
      workspaceRoute(workspaceId, native ? "codex-worktree" : "sessions"),
      { sessionId: requestId, profile: tool }
    );
    return "/terminal?sessionId=" + encodeURIComponent(session.id);
  }
};

// ../../packages/protocol/src/diagnostics.ts
var DIAGNOSTICS_VERSION = 1;
var MAX_LOG_EVENT_BYTES = 8 * 1024;
var MAX_LOG_BATCH = 32;
var correlationKeys = [
  "hostId",
  "clientId",
  "actionId",
  "requestId",
  "sessionId",
  "workspaceId",
  "windowId",
  "commandId",
  "connectionId"
];
var validLogId = (value) => typeof value === "string" && /^[a-zA-Z0-9._:-]{1,120}$/.test(value);
var privateKey = /authorization|cookie|token|ticket|password|secret|api[_-]?key|credential|private[_-]?key|pairingCode|transcript|^(text|data|body|environment|payload|command)$/i;
function safeLogText(value) {
  return value.slice(0, 2048).replace(/\b(?:https?|wss?):\/\/[^\s"'<>]+/gi, (text) => {
    try {
      const url = new URL(text);
      return `${url.protocol}//${url.host}${url.pathname}`;
    } catch {
      return "[url]";
    }
  }).replace(/\bBearer\s+[^\s,;]+/gi, "Bearer [redacted]").replace(
    /\b(token|ticket|password|secret|api[_ -]?key|credentials?|private[_ -]?key|pairing[ -]?code|authorization)\s*[:=]\s*[^\s,;]+/gi,
    "$1=[redacted]"
  );
}
function logError(value, depth = 0) {
  try {
    if (!value || typeof value !== "object")
      return {
        message: safeLogText(
          typeof value === "string" ? value : "Unknown error"
        )
      };
    const error = value;
    const result = {
      message: safeLogText(
        typeof error.message === "string" ? error.message : "Unknown error"
      )
    };
    for (const key of ["name", "stack"])
      if (typeof error[key] === "string") result[key] = safeLogText(error[key]);
    if (typeof error.code === "string") result.code = safeLogText(error.code);
    else if (typeof error.code === "number" && Number.isFinite(error.code))
      result.code = error.code;
    if (error.cause !== void 0 && depth < 2)
      result.cause = logError(error.cause, depth + 1);
    return result;
  } catch {
    return { message: "Unreadable error details" };
  }
}
function safeLogFields(fields) {
  const result = /* @__PURE__ */ Object.create(null);
  for (const key of correlationKeys)
    if (validLogId(fields[key])) result[key] = fields[key];
  if (fields.error !== void 0) result.error = logError(fields.error);
  let remaining = 24;
  for (const key of Object.keys(fields)) {
    if (key === "error" || correlationKeys.includes(key))
      continue;
    if (remaining-- <= 0) break;
    const descriptor = Object.getOwnPropertyDescriptor(fields, key);
    if (!descriptor || !("value" in descriptor)) continue;
    const value = descriptor.value;
    if (privateKey.test(key)) result[key.slice(0, 80)] = "[redacted]";
    else if (typeof value === "string")
      result[key.slice(0, 80)] = safeLogText(value);
    else if (value === null || typeof value === "boolean" || typeof value === "number" && Number.isFinite(value))
      result[key.slice(0, 80)] = value;
  }
  return result;
}
function boundedLogEvent(event) {
  const result = {
    version: DIAGNOSTICS_VERSION,
    source: event.source,
    instanceId: event.instanceId,
    sequence: event.sequence,
    ts: event.ts,
    monotonicMs: event.monotonicMs,
    level: event.level,
    component: safeLogText(event.component).slice(0, 120),
    event: safeLogText(event.event).slice(0, 160),
    fields: safeLogFields(event.fields),
    ...event.buildId ? { buildId: event.buildId } : {},
    ...event.runtimeId ? { runtimeId: event.runtimeId } : {},
    ...event.receivedAt ? { receivedAt: event.receivedAt } : {},
    ...event.clock ? { clock: event.clock } : {}
  };
  if (new TextEncoder().encode(JSON.stringify(result)).length > MAX_LOG_EVENT_BYTES) {
    result.fields = {
      truncated: true,
      ...Object.fromEntries(
        correlationKeys.filter((key) => validLogId(event.fields[key])).map((key) => [key, event.fields[key]])
      ),
      ...result.fields.error ? { error: result.fields.error } : {}
    };
    if (new TextEncoder().encode(JSON.stringify(result)).length > MAX_LOG_EVENT_BYTES)
      result.fields.error = {
        message: result.fields.error.message.slice(0, 256)
      };
  }
  return result;
}

// src/log-events.ts
function logId() {
  const bytes2 = new Uint8Array(16);
  if (globalThis.crypto?.getRandomValues)
    globalThis.crypto.getRandomValues(bytes2);
  else
    for (let index = 0; index < bytes2.length; index++)
      bytes2[index] = Math.floor(Math.random() * 256);
  return Array.from(bytes2, (byte) => byte.toString(16).padStart(2, "0")).join(
    ""
  );
}
function eventLogger(source, sink, options = {}) {
  const instanceId = options.instanceId ?? logId();
  let sequence = 0;
  function scoped(component, fields = {}) {
    const bound = { ...fields };
    function write(level, event, fields2 = {}) {
      if (level === "debug" && !options.debug) return;
      try {
        sink({
          version: DIAGNOSTICS_VERSION,
          source,
          instanceId,
          sequence: ++sequence,
          ts: (/* @__PURE__ */ new Date()).toISOString(),
          monotonicMs: performance.now(),
          level,
          component,
          event,
          buildId: options.buildId,
          runtimeId: options.runtimeId,
          fields: { ...options.context?.current(), ...bound, ...fields2 }
        });
      } catch {
      }
    }
    return {
      debug: (event, fields2) => write("debug", event, fields2),
      info: (event, fields2) => write("info", event, fields2),
      warn: (event, fields2) => write("warn", event, fields2),
      error: (event, fields2) => write("error", event, fields2),
      child: (fields2) => scoped(component, { ...bound, ...fields2 })
    };
  }
  return scoped;
}

// src/browser-logger.ts
var queue = [];
var bytes = 0;
var dropped = 0;
var sending = false;
var clock;
var size = (event) => new TextEncoder().encode(JSON.stringify(event)).length;
var browserLog = eventLogger(
  "browser",
  (event) => {
    event = boundedLogEvent(event);
    const bridge = window.webkit?.messageHandlers?.diagnostics;
    if (bridge) {
      bridge.postMessage(event);
      return;
    }
    const length = size(event);
    while (queue.length && bytes + length > 256 * 1024) {
      bytes -= queue.shift().bytes;
      dropped++;
    }
    queue.push({ event, bytes: length });
    bytes += length;
  },
  {
    buildId: true ? "86c59ba1aa0f9daa653c0ee52b43163b4225b0d57645ba0189d3829c6f25f632" : "unknown"
  }
);
var log = browserLog("diagnostics");
async function flushBrowserLogs() {
  if (sending || !queue.length) return;
  sending = true;
  try {
    let length = 0;
    const batch = [];
    for (const pending of queue.slice(0, MAX_LOG_BATCH)) {
      length += pending.bytes;
      if (length > 48 * 1024) break;
      batch.push(pending.event);
    }
    const response = await fetch("/api/diagnostics/events", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        version: DIAGNOSTICS_VERSION,
        clock,
        events: batch
      }),
      signal: AbortSignal.timeout(4e3)
    });
    if (response.ok) {
      const sent = new Set(batch.map((event) => event.sequence));
      for (let index = queue.length - 1; index >= 0; index--) {
        if (sent.has(queue[index].event.sequence))
          bytes -= queue.splice(index, 1)[0].bytes;
      }
      if (dropped) {
        const count = dropped;
        dropped = 0;
        log.warn("logs.dropped", { count });
      }
    }
  } catch {
  } finally {
    sending = false;
  }
}
setInterval(() => void flushBrowserLogs(), 2e3);
window.addEventListener("online", () => void flushBrowserLogs());
window.addEventListener(
  "error",
  (event) => browserLog("browser").error("browser.error", {
    error: event.error ?? event.message
  })
);
window.addEventListener(
  "unhandledrejection",
  (event) => browserLog("browser").error("browser.unhandled-rejection", {
    error: event.reason
  })
);
async function loggedFetch(route, init = {}) {
  const method = init.method ?? "GET", actionId = logId();
  const fields = { actionId, method, route: route.split("?")[0] };
  const log3 = browserLog("http", fields), started = performance.now();
  if (method !== "GET") log3.info("http.started");
  try {
    const headers = new Headers(init.headers);
    headers.set("X-SlopZooka-Action-ID", actionId);
    const response = await fetch(route, { ...init, headers });
    const durationMs = performance.now() - started;
    const serverTime = Date.parse(
      response.headers.get("X-SlopZooka-Time") ?? ""
    );
    if (Number.isFinite(serverTime))
      clock = {
        observedAt: (/* @__PURE__ */ new Date()).toISOString(),
        offsetMs: serverTime - (Date.now() - durationMs / 2),
        uncertaintyMs: durationMs / 2
      };
    const result = {
      status: response.status,
      durationMs,
      requestId: response.headers.get("X-SlopZooka-Request-ID")
    };
    if (!response.ok) log3.warn("http.completed", result);
    else if (method !== "GET") log3.info("http.completed", result);
    return response;
  } catch (error) {
    log3.error("http.failed", {
      error: logError(error),
      durationMs: performance.now() - started
    });
    throw error;
  }
}

// src/harness.ts
var log2 = browserLog("harness");
var sections = {
  sessions: "Terminals",
  workspaces: "Worktrees",
  frontends: "Frontends"
};
var $ = (id) => document.getElementById(id);
var dashboardTicket = new URLSearchParams(location.hash.slice(1)).get(
  "connect"
);
if (dashboardTicket)
  history.replaceState(null, "", location.pathname + location.search);
var section = "sessions";
var paired = false;
var refreshing = false;
var busy = 0;
var collapsedRepos = /* @__PURE__ */ new Set();
var tools = [
  { value: "", title: "Terminal", open: "Open Terminal" },
  { value: "claude", title: "Claude Code", open: "Open in Claude Code" },
  {
    value: "antigravity",
    title: "Antigravity CLI",
    open: "Open Antigravity CLI"
  },
  { value: "opencode", title: "OpenCode", open: "Open in OpenCode" },
  { value: "codex", title: "Codex CLI", open: "Open Codex CLI" },
  { value: "thread", title: "Codex Chat", open: "New Codex Chat" }
];
var appIcon = new Image(36, 36);
appIcon.src = "/favicon.png";
appIcon.alt = "";
document.querySelector(".brand svg")?.replaceWith(appIcon);
document.querySelector(".threads-link [aria-hidden]")?.replaceWith(symbol("chat"));
document.querySelector('[data-section="workspaces"] svg')?.replaceWith(symbol("branch"));
$("report-bug").prepend(symbol("report"));
$("report-bug").title = "Report a bug";
$("add-url").prepend(symbol("plus"));
var toolLabel = document.createElement("label");
toolLabel.className = "worktree-tool";
var toolPicker = document.createElement("select");
toolPicker.className = "button";
for (const tool of tools) toolPicker.append(new Option(tool.title, tool.value));
toolPicker.onchange = () => render("workspaces", true);
var pickerTitle = document.createElement("span");
pickerTitle.textContent = "Open with";
toolLabel.append(pickerTitle, toolPicker);
$("refresh").before(toolLabel);
var toolbar = document.querySelector("#dashboard .toolbar");
var filterRow = document.querySelector(
  "#dashboard .filter-row"
);
toolbar.append(filterRow);
new ResizeObserver(() => {
  $("workspaces").style.setProperty(
    "--toolbar-height",
    toolbar.offsetHeight + "px"
  );
}).observe(toolbar);
var newWorktree = document.createElement("dialog");
newWorktree.className = "new-worktree";
newWorktree.setAttribute("aria-labelledby", "new-worktree-title");
newWorktree.setAttribute("aria-describedby", "new-worktree-source");
document.body.append(newWorktree);
var worktreeLauncher = new WorktreeLauncher(api);
var data = { sessions: [], workspaces: [], frontends: [] };
var signatures = /* @__PURE__ */ new Map();
var showServices = false;
function message(id, text = "") {
  delete $(id).dataset.detail;
  $(id).textContent = text;
  $(id).hidden = !text;
}
function failure(id, error, guidance) {
  log2.warn("action.failed", {
    surface: id,
    errorType: error instanceof Error ? error.name : "unknown"
  });
  const detail = error instanceof Error ? `${error.name}: ${error.message}` : String(error);
  const element = $(id);
  if (element.dataset.detail === detail) return;
  element.dataset.detail = detail;
  element.replaceChildren(document.createTextNode(guidance));
  const details = document.createElement("details");
  const summary = document.createElement("summary");
  summary.textContent = "Details";
  const pre = document.createElement("pre");
  pre.textContent = detail;
  details.append(summary, pre);
  element.append(details);
  element.hidden = false;
}
function connection(text, connected = false) {
  $("connection-label").textContent = text;
  document.body.dataset.connected = String(connected);
}
function gate(authorized) {
  paired = authorized;
  $("loading").hidden = true;
  $("pairing").hidden = authorized;
  $("dashboard").hidden = !authorized;
  if (!authorized) {
    $("add-dialog").close();
    newWorktree.close();
    connection("Pairing required");
    for (const key of Object.keys(sections)) $(key + "-count").textContent = "";
  }
}
async function api(path, body, method = body ? "POST" : "GET") {
  let response;
  try {
    response = await loggedFetch(path, {
      method,
      signal: AbortSignal.timeout(3e4),
      headers: body ? { "Content-Type": "application/json" } : {},
      body: body ? JSON.stringify(body) : void 0
    });
  } catch (error) {
    throw new Error(
      `${method} ${path}: ${error instanceof Error ? error.message : String(error)}`,
      { cause: error }
    );
  }
  if (response.status === 401) gate(false);
  const text = await response.text();
  let result;
  try {
    result = JSON.parse(text);
  } catch (error) {
    throw new Error(
      `${method} ${path} \u2014 HTTP ${response.status}: Invalid JSON response. ${String(error)}
${text.slice(0, 2048)}`,
      { cause: error }
    );
  }
  if (!response.ok)
    throw new Error(
      `${method} ${path} \u2014 HTTP ${response.status}: ${result.error ?? response.statusText}`
    );
  return result;
}
function row(title, detail) {
  const li = document.createElement("li");
  li.className = "row";
  const copy = document.createElement("div");
  copy.className = "row-copy";
  const name = document.createElement("span");
  name.className = "row-title";
  name.textContent = title;
  const subtitle = document.createElement("span");
  subtitle.className = "row-detail";
  subtitle.textContent = detail;
  copy.append(name, subtitle);
  const actions = document.createElement("div");
  actions.className = "row-actions";
  li.append(copy, actions);
  return { li, copy, actions };
}
function action(parent, title, run, quiet = false, disabled = false) {
  const button = document.createElement("button");
  button.textContent = title;
  button.disabled = disabled;
  if (quiet) button.className = "quiet danger";
  button.onclick = async () => {
    log2.info("action.requested", { action: title });
    button.disabled = true;
    busy++;
    try {
      await run();
    } catch (error) {
      failure(
        "notice-message",
        error,
        "Couldn\u2019t complete that action. Try again, or check Details."
      );
      $("notice").hidden = false;
    } finally {
      busy--;
      button.disabled = disabled;
      void refresh();
    }
  };
  parent.append(button);
  return button;
}
async function openResult(resolve) {
  const tab = window.open("about:blank", "_blank");
  if (!tab)
    throw new Error("Allow pop-ups for SlopZooka to open a new window.");
  tab.opener = null;
  try {
    tab.location.replace(await resolve());
  } catch (error) {
    tab.close();
    throw error;
  }
}
function openFrontend(frontend) {
  return openResult(async () => {
    if (new URL(frontend.url).protocol === "https:") return frontend.url;
    const result = await api("/api/frontends/open", { id: frontend.id });
    const url = new URL(result.frontend.url);
    if (result.exposedPort) {
      url.protocol = "http:";
      url.hostname = location.hostname;
      url.port = String(result.exposedPort);
      url.pathname = "/__slz_access";
      url.search = "";
      url.hash = "";
      url.searchParams.set("token", result.accessToken);
    }
    return url.href;
  });
}
function workspaceFrontends(actions, workspaceId) {
  const frontends = data.frontends.filter(
    (f) => f.workspaceId === workspaceId && f.workspaceVisible !== false && f.category !== "service"
  );
  if (!frontends.length) return;
  if (frontends.length === 1) {
    const frontend = frontends[0];
    action(
      actions,
      "Open app",
      () => openFrontend(frontend),
      false,
      frontend.status === "stopped"
    );
    return;
  }
  const picker = document.createElement("select");
  picker.className = "button";
  picker.setAttribute("aria-label", "Open worktree frontend");
  const placeholder = new Option(`Frontends (${frontends.length})`, "");
  picker.append(placeholder);
  for (const frontend of frontends) {
    const option = new Option(
      `${frontend.title}${frontend.preferred ? " (default)" : ""}${frontend.status === "stopped" ? " \u2014 Stopped" : ""}`,
      frontend.id
    );
    option.disabled = frontend.status === "stopped";
    picker.append(option);
  }
  picker.onchange = () => {
    const frontend = frontends.find((f) => f.id === picker.value);
    picker.value = "";
    if (frontend)
      void openFrontend(frontend).catch(
        (error) => failure(
          `${section}-error`,
          error,
          "Couldn\u2019t open frontend. See Details."
        )
      );
  };
  actions.append(picker);
}
function worktreeSource(source) {
  const details = document.createElement("details");
  details.className = "worktree-source";
  const summary = document.createElement("summary");
  summary.id = "new-worktree-source";
  const name = document.createElement("span");
  name.textContent = "From " + worktreeTitle(source);
  summary.append(name);
  const branch = document.createElement("div");
  branch.append(symbol("branch"), source.branchName);
  const path = document.createElement("div");
  const folder = document.createElement("span");
  for (const [index, part] of source.worktreePath.split("/").entries()) {
    if (index) folder.append("/", document.createElement("wbr"));
    folder.append(part);
  }
  path.append(symbol("folder"), folder);
  details.append(summary, branch, path);
  details.open = hasDuplicateWorktreeTitle(source, data.workspaces);
  return details;
}
function chooseWorktree(source, tool) {
  const heading = document.createElement("h2");
  heading.id = "new-worktree-title";
  heading.textContent = "New worktree";
  const choices = document.createElement("fieldset");
  choices.className = "worktree-choices";
  choices.setAttribute("aria-label", "Worktree type");
  function choice(title, description) {
    const label = document.createElement("label");
    const radio = document.createElement("input");
    radio.type = "radio";
    radio.name = "worktree-type";
    const detail = document.createElement("span");
    detail.textContent = description;
    label.append(radio, title, detail);
    choices.append(label);
    return radio;
  }
  const shared = choice("Shared Git", "Opens a new branch in " + tool.title);
  shared.checked = true;
  shared.autofocus = true;
  const native = choice("Managed by Codex", "Opens in Codex CLI");
  const actions = document.createElement("div");
  actions.className = "dialog-actions";
  const cancel = document.createElement("button");
  cancel.textContent = "Cancel";
  cancel.onclick = () => newWorktree.close();
  actions.append(cancel);
  action(actions, "Create & Open", async () => {
    const mode = native.checked ? "native" : "shared";
    newWorktree.close();
    await openResult(
      () => worktreeLauncher.launch(source.workspaceId, mode, tool.value)
    );
  }).classList.add("primary");
  newWorktree.replaceChildren(
    heading,
    worktreeSource(source),
    choices,
    actions
  );
  newWorktree.showModal();
}
function worktreeGroup(repo, rows, tool, searching) {
  const group = document.createElement("li");
  group.className = "worktree-group";
  const heading = document.createElement("h2");
  const count = document.createElement("span");
  count.className = "worktree-count";
  count.textContent = String(rows.length);
  const label = repo + ", " + rows.length + (rows.length === 1 ? " worktree" : " worktrees");
  const list = document.createElement("ul");
  list.className = "rows";
  list.setAttribute("aria-label", repo);
  if (searching) {
    heading.append(symbol("folder"), repo, count);
    heading.setAttribute("aria-label", label);
  } else {
    const toggle = document.createElement("button");
    toggle.append(symbol("folder"), repo, count);
    toggle.setAttribute("aria-label", label);
    const update = () => {
      list.hidden = collapsedRepos.has(repo);
      toggle.setAttribute("aria-expanded", String(!list.hidden));
    };
    toggle.onclick = () => {
      if (list.hidden) collapsedRepos.delete(repo);
      else collapsedRepos.add(repo);
      update();
      if (list.hidden) heading.scrollIntoView({ block: "nearest" });
    };
    update();
    heading.append(toggle);
  }
  for (const row2 of rows) list.append(worktreeRow(row2, tool));
  group.append(heading, list);
  return group;
}
function worktreeRow(w, tool) {
  const title = worktreeTitle(w);
  const detail = [worktreeOrigin(w), w.name ? w.branchName : null].filter(Boolean).join(" \xB7 ");
  const r = row(w.name ?? w.branchName, detail);
  const path = document.createElement("span");
  path.className = "row-detail worktree-path";
  path.id = "worktree-path-" + w.workspaceId;
  path.textContent = w.worktreePath;
  r.copy.append(path);
  if (w.codexThreadId) {
    const link = document.createElement("a");
    link.href = "/thread/?thread=codex/" + encodeURIComponent(w.codexThreadId);
    link.target = "_blank";
    link.rel = "noopener";
    link.append(symbol("chat"), "Open saved chat");
    const desktop = document.createElement("a");
    desktop.href = "codex://threads/" + encodeURIComponent(w.codexThreadId);
    desktop.append("Open in Codex Desktop", symbol("external"));
    const links = document.createElement("div");
    links.className = "worktree-links";
    links.append(link, desktop);
    r.copy.append(links);
  }
  if (!w.existsOnDisk) {
    r.li.classList.add("unavailable");
    r.actions.textContent = "Unavailable";
    return r.li;
  }
  const open = action(
    r.actions,
    tool.open,
    () => openResult(
      () => worktreeLauncher.launch(w.workspaceId, "open", tool.value)
    )
  );
  open.className = "primary";
  open.setAttribute("aria-describedby", path.id);
  open.setAttribute("aria-label", tool.open + " \xB7 " + title);
  const create = document.createElement("button");
  create.append(symbol("plus"), "New worktree\u2026");
  create.setAttribute("aria-label", "New worktree from " + title);
  create.setAttribute("aria-haspopup", "dialog");
  create.setAttribute("aria-describedby", path.id);
  create.onclick = () => chooseWorktree(w, tool);
  r.actions.append(create);
  workspaceFrontends(r.actions, w.workspaceId);
  return r.li;
}
function render(key, force = false) {
  const query = $("filter");
  const term = key === section ? query.value.trim().toLowerCase() : "";
  const signature = JSON.stringify([
    data[key],
    term,
    key !== "frontends" ? data.frontends : null
  ]);
  if (!force && signatures.get(key) === signature) return;
  signatures.set(key, signature);
  const list = $(key);
  list.replaceChildren();
  const matches = (text) => text.toLowerCase().includes(term);
  if (key === "sessions")
    for (const s of data.sessions) {
      if (!matches(
        `${s.name ?? ""} ${s.title} ${s.projectName ?? ""} ${s.workspaceName ?? ""} ${s.cwd} ${s.status}`
      ))
        continue;
      const detail = [
        s.projectName,
        s.workspaceName,
        s.status === "running" ? "Running" : "Ended"
      ].filter(Boolean).join(" \xB7 ");
      const r = row(s.name ?? s.title, detail);
      r.li.prepend(symbol("terminal"));
      r.li.dataset.status = s.status;
      r.li.title = s.cwd;
      const link = document.createElement("a");
      link.className = "button primary";
      link.textContent = "Open";
      link.href = `/terminal?sessionId=${encodeURIComponent(s.id)}`;
      link.target = "_blank";
      link.rel = "noopener";
      r.actions.append(link);
      workspaceFrontends(r.actions, s.workspaceId);
      action(
        r.actions,
        s.status === "running" ? "End" : "Remove",
        async () => {
          if (s.status === "running" && !confirm(
            `End ${s.name ?? s.title}? This stops the terminal and its running processes.`
          ))
            return;
          await api(
            `/api/sessions/${encodeURIComponent(s.id)}`,
            void 0,
            "DELETE"
          );
        },
        true
      );
      list.append(r.li);
    }
  if (key === "workspaces") {
    const tool = tools[toolPicker.selectedIndex];
    for (const [repo, rows] of worktreeGroups(data.workspaces, term)) {
      list.append(worktreeGroup(repo, rows, tool, !!term));
    }
  }
  const services = document.createElement("ul");
  services.className = "rows";
  if (key === "frontends")
    for (const f of data.frontends) {
      if (!matches(`${f.title ?? ""} ${f.hostname} ${f.url} ${f.project ?? ""}`))
        continue;
      const statuses = {
        ready: "Ready",
        registered: "Available",
        starting: "Starting",
        stopped: "Stopped"
      };
      const r = row(
        f.title ?? f.hostname,
        `${f.project && f.source !== "local" ? f.project + " \xB7 " : ""}${f.title && f.title !== f.hostname ? f.hostname + " \xB7 " : ""}${statuses[f.status] ?? f.status}`
      );
      r.li.prepend(symbol("globe"));
      r.li.dataset.status = f.status;
      action(
        r.actions,
        "Open",
        () => openFrontend(f),
        false,
        f.status === "stopped"
      ).classList.add("primary");
      if (f.source === "manual")
        action(
          r.actions,
          "Remove",
          async () => {
            await api(
              `/api/frontends/${encodeURIComponent(f.id)}`,
              void 0,
              "DELETE"
            );
          },
          true
        );
      (f.category === "service" ? services : list).append(r.li);
    }
  if (!list.children.length) {
    const hints = {
      sessions: "Open a worktree to start a shell, or launch an agent from Vision Pro.",
      workspaces: "Open a repo in SlopZooka, Codex, or Claude Code, then refresh.",
      frontends: "Start a web app on your Mac or add a URL."
    };
    const empty = document.createElement("li");
    empty.className = "empty";
    const title = document.createElement("strong");
    title.textContent = term ? "No matches" : `No ${sections[key].toLowerCase()} yet`;
    empty.append(
      symbol(
        term ? "search" : key === "workspaces" ? "branch" : key === "sessions" ? "terminal" : "globe"
      ),
      title,
      document.createTextNode(term ? "Try a different search." : hints[key])
    );
    list.append(empty);
  }
  if (services.children.length) {
    const group = document.createElement("li");
    group.className = "other-services";
    const details = document.createElement("details");
    details.open = showServices || !!term;
    details.ontoggle = () => {
      showServices = details.open;
    };
    const summary = document.createElement("summary");
    summary.textContent = `Other services (${services.children.length})`;
    details.append(summary, services);
    group.append(details);
    list.append(group);
  }
}
function navigate() {
  const hash = location.hash.slice(1);
  section = Object.hasOwn(sections, hash) ? hash : "sessions";
  log2.info("navigation.changed", { section });
  $("page-title").textContent = sections[section];
  $("add-url").hidden = section !== "frontends";
  toolLabel.hidden = section !== "workspaces";
  newWorktree.close();
  const filter = $("filter");
  filter.value = "";
  filter.placeholder = section === "workspaces" ? "Search repos, branches or paths" : `Search ${sections[section].toLowerCase()}`;
  filter.setAttribute("aria-label", filter.placeholder);
  for (const key of Object.keys(sections)) {
    $(key + "-panel").hidden = key !== section;
    const link = document.querySelector(`[data-section="${key}"]`);
    if (key === section) link.setAttribute("aria-current", "page");
    else link.removeAttribute("aria-current");
  }
  render(section);
}
async function refresh(force = false) {
  if (!paired || refreshing || busy) return;
  refreshing = true;
  $("refresh").disabled = true;
  const keys = Object.keys(sections);
  const results = await Promise.allSettled(
    keys.map(
      (key) => api(
        "/api/" + key + (key === "workspaces" ? "?limit=100&all=1" + (force ? "&refresh=1" : "") : "")
      )
    )
  );
  if (paired) {
    results.forEach((result, i) => {
      const key = keys[i];
      if (result.status === "fulfilled") {
        Object.assign(data, { [key]: result.value[key] });
        $(key + "-count").textContent = String(
          key === "frontends" ? data.frontends.filter((f) => f.category !== "service").length : data[key].length
        );
        message(key + "-error");
        if (key === "frontends")
          message("frontend-warning", result.value.warning ?? "");
        render(key);
      } else
        failure(
          key + "-error",
          result.reason,
          `Couldn\u2019t update ${sections[key].toLowerCase()}. Showing the last available list; retrying automatically.`
        );
    });
    render("sessions");
    render("workspaces");
    const healthy = results.every((result) => result.status === "fulfilled");
    connection(healthy ? "Connected to Mac" : "Reconnecting\u2026", healthy);
  }
  refreshing = false;
  $("refresh").disabled = false;
}
$("report-bug").onclick = (event) => {
  if (!paired) return;
  event.preventDefault();
  const around = (/* @__PURE__ */ new Date()).toISOString();
  void openResult(async () => {
    await flushBrowserLogs();
    return `/report-bug?around=${encodeURIComponent(around)}`;
  }).catch((error) => {
    failure("notice-message", error, "Allow pop-ups to open the bug report.");
    $("notice").hidden = false;
  });
};
$("refresh").onclick = () => {
  log2.info("refresh.requested");
  void refresh(true);
};
$("dismiss-notice").onclick = () => {
  $("notice").hidden = true;
};
$("filter").oninput = () => {
  render(section);
  if (section === "workspaces" && $("workspaces").getBoundingClientRect().top < toolbar.getBoundingClientRect().bottom) {
    $("workspaces").scrollIntoView({ block: "start" });
  }
};
window.addEventListener("hashchange", navigate);
navigate();
$("pair").onsubmit = async (event) => {
  event.preventDefault();
  const button = document.querySelector("#pair button");
  button.disabled = true;
  try {
    await api("/api/pair", { code: $("code").value.trim() });
    message("pair-error");
    gate(true);
    await refresh();
  } catch (error) {
    failure(
      "pair-error",
      error,
      "Couldn\u2019t pair. Check the code in the Mac menu and try again."
    );
  } finally {
    button.disabled = false;
  }
};
var dialog = $("add-dialog");
$("add-url").onclick = () => {
  message("add-error");
  dialog.showModal();
  $("frontend-url").focus();
};
$("cancel-add").onclick = () => dialog.close();
$("add-frontend").onsubmit = async (event) => {
  event.preventDefault();
  const input = $("frontend-url");
  const buttons = dialog.querySelectorAll("button");
  buttons.forEach((b) => b.disabled = true);
  busy++;
  try {
    await api("/api/frontends", { url: input.value.trim() });
    input.value = "";
    dialog.close();
  } catch (error) {
    failure(
      "add-error",
      error,
      "Couldn\u2019t save this URL. Check the address and try again."
    );
  } finally {
    busy--;
    buttons.forEach((b) => b.disabled = false);
    void refresh();
  }
};
dialog.addEventListener("cancel", (event) => {
  if (busy) event.preventDefault();
});
async function connect() {
  if (dashboardTicket) {
    const ticket = dashboardTicket;
    dashboardTicket = null;
    try {
      const { next } = await api("/api/pair/dashboard", { ticket });
      if (next) {
        location.replace(next);
        return;
      }
    } catch (error) {
      gate(false);
      failure(
        "pair-error",
        error,
        "Open Dashboard again from the SlopZooka menu to sign in automatically."
      );
      return;
    }
  }
  try {
    const health = await api("/health");
    gate(health.paired);
    if (paired) await refresh();
  } catch (error) {
    connection("Mac unavailable");
    $("loading").hidden = false;
    failure(
      "loading",
      error,
      "Waiting for your Mac. Keep SlopZooka running in the menu bar; retrying automatically."
    );
  }
}
window.dispatchEvent(new Event("slz-dashboard-ready"));
void connect();
setInterval(() => {
  if (!document.hidden) {
    if (paired) void refresh();
    else if (!$("loading").hidden) void connect();
  }
}, 5e3);
document.addEventListener("visibilitychange", () => {
  if (!document.hidden && paired) void refresh();
});

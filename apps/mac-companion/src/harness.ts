import "./dashboard.css";
import { symbol } from "./dashboard-symbols.js";
import {
  hasDuplicateWorktreeTitle,
  worktreeGroups,
  worktreeOrigin,
  worktreeTitle,
  type Workspace,
} from "./worktree-list.js";
import { WorktreeLauncher } from "./worktree-launch.js";
import { browserLog, loggedFetch, flushBrowserLogs } from "./browser-logger.js";
import type { SessionSummary } from "../../../packages/protocol/src/index.js";
import type { Frontend } from "./frontend-discovery.js";
const log = browserLog("harness");

const sections = {
  sessions: "Terminals",
  workspaces: "Worktrees",
  frontends: "Frontends",
};
type Section = keyof typeof sections;
const $ = <T extends HTMLElement = HTMLElement>(id: string) =>
  document.getElementById(id) as T;
let dashboardTicket = new URLSearchParams(location.hash.slice(1)).get(
  "connect",
);
if (dashboardTicket)
  history.replaceState(null, "", location.pathname + location.search);
let section: Section = "sessions";
let paired = false;
let refreshing = false;
let busy = 0;
const collapsedRepos = new Set<string>();
const tools = [
  { value: "", title: "Terminal", open: "Open Terminal" },
  { value: "claude", title: "Claude Code", open: "Open in Claude Code" },
  {
    value: "antigravity",
    title: "Antigravity CLI",
    open: "Open Antigravity CLI",
  },
  { value: "opencode", title: "OpenCode", open: "Open in OpenCode" },
  { value: "codex", title: "Codex CLI", open: "Open Codex CLI" },
  { value: "thread", title: "Codex Chat", open: "New Codex Chat" },
] as const;
type Tool = (typeof tools)[number];

const appIcon = new Image(36, 36);
appIcon.src = "/favicon.png";
appIcon.alt = "";
document.querySelector(".brand svg")?.replaceWith(appIcon);
document
  .querySelector(".threads-link [aria-hidden]")
  ?.replaceWith(symbol("chat"));
document
  .querySelector('[data-section="workspaces"] svg')
  ?.replaceWith(symbol("branch"));
$("report-bug").prepend(symbol("report"));
$("report-bug").title = "Report a bug";
$("add-url").prepend(symbol("plus"));

// The picker stays mounted across searches and background catalog updates.
const toolLabel = document.createElement("label");
toolLabel.className = "worktree-tool";
const toolPicker = document.createElement("select");
toolPicker.className = "button";
for (const tool of tools) toolPicker.append(new Option(tool.title, tool.value));
toolPicker.onchange = () => render("workspaces", true);
const pickerTitle = document.createElement("span");
pickerTitle.textContent = "Open with";
toolLabel.append(pickerTitle, toolPicker);
$("refresh").before(toolLabel);
const toolbar = document.querySelector<HTMLElement>("#dashboard .toolbar")!;
const filterRow = document.querySelector<HTMLElement>(
  "#dashboard .filter-row",
)!;

toolbar.append(filterRow);
// The tools can wrap at narrow widths. Pin the repository just below them.
new ResizeObserver(() => {
  $("workspaces").style.setProperty(
    "--toolbar-height",
    toolbar.offsetHeight + "px",
  );
}).observe(toolbar);

const newWorktree = document.createElement("dialog");
newWorktree.className = "new-worktree";
newWorktree.setAttribute("aria-labelledby", "new-worktree-title");
newWorktree.setAttribute("aria-describedby", "new-worktree-source");
document.body.append(newWorktree);
const worktreeLauncher = new WorktreeLauncher(api);
const data: {
  sessions: SessionSummary[];
  workspaces: Workspace[];
  frontends: Frontend[];
} = { sessions: [], workspaces: [], frontends: [] };
const signatures = new Map<Section, string>();
let showServices = false;
function message(id: string, text = "") {
  delete $(id).dataset.detail;
  $(id).textContent = text;
  $(id).hidden = !text;
}
function failure(id: string, error: unknown, guidance: string) {
  log.warn("action.failed", {
    surface: id,
    errorType: error instanceof Error ? error.name : "unknown",
  });
  const detail =
    error instanceof Error ? `${error.name}: ${error.message}` : String(error);
  const element = $(id);
  // Preserve expanded details across polling failures, without discarding the actual error.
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
function connection(text: string, connected = false) {
  $("connection-label").textContent = text;
  document.body.dataset.connected = String(connected);
}
function gate(authorized: boolean) {
  paired = authorized;
  $("loading").hidden = true;
  $("pairing").hidden = authorized;
  $("dashboard").hidden = !authorized;
  if (!authorized) {
    $<HTMLDialogElement>("add-dialog").close();
    newWorktree.close();
    connection("Pairing required");
    for (const key of Object.keys(sections)) $(key + "-count").textContent = "";
  }
}
async function api(
  path: string,
  body?: unknown,
  method = body ? "POST" : "GET",
) {
  let response: Response;
  try {
    response = await loggedFetch(path, {
      method,
      signal: AbortSignal.timeout(30_000),
      headers: body ? { "Content-Type": "application/json" } : {},
      body: body ? JSON.stringify(body) : undefined,
    });
  } catch (error) {
    throw new Error(
      `${method} ${path}: ${error instanceof Error ? error.message : String(error)}`,
      { cause: error },
    );
  }
  if (response.status === 401) gate(false);
  const text = await response.text();
  let result;
  try {
    result = JSON.parse(text);
  } catch (error) {
    throw new Error(
      `${method} ${path} — HTTP ${response.status}: Invalid JSON response. ${String(error)}\n${text.slice(0, 2048)}`,
      { cause: error },
    );
  }
  if (!response.ok)
    throw new Error(
      `${method} ${path} — HTTP ${response.status}: ${result.error ?? response.statusText}`,
    );
  return result;
}
function row(title: string, detail: string) {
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
function action(
  parent: HTMLElement,
  title: string,
  run: () => Promise<void>,
  quiet = false,
  disabled = false,
) {
  const button = document.createElement("button");
  button.textContent = title;
  button.disabled = disabled;
  if (quiet) button.className = "quiet danger";
  button.onclick = async () => {
    log.info("action.requested", { action: title });
    button.disabled = true;
    busy++;
    try {
      await run();
    } catch (error) {
      failure(
        "notice-message",
        error,
        "Couldn’t complete that action. Try again, or check Details.",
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
// Reserve the new tab during the click, before awaiting network requests.
async function openResult(resolve: () => Promise<string>) {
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
function openFrontend(frontend: Frontend) {
  return openResult(async () => {
    // On the Mac, keep the app's trusted HTTPS origin (including login cookies).
    // The headset uses the separately authenticated TLS gateway instead.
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
function workspaceFrontends(actions: HTMLElement, workspaceId: string) {
  const frontends = data.frontends.filter(
    (f) =>
      f.workspaceId === workspaceId &&
      f.workspaceVisible !== false &&
      f.category !== "service",
  );
  if (!frontends.length) return;
  if (frontends.length === 1) {
    const frontend = frontends[0]!;
    action(
      actions,
      "Open app",
      () => openFrontend(frontend),
      false,
      frontend.status === "stopped",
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
      `${frontend.title}${frontend.preferred ? " (default)" : ""}${frontend.status === "stopped" ? " — Stopped" : ""}`,
      frontend.id,
    );
    option.disabled = frontend.status === "stopped";
    picker.append(option);
  }
  picker.onchange = () => {
    const frontend = frontends.find((f) => f.id === picker.value);
    picker.value = "";
    if (frontend)
      void openFrontend(frontend).catch((error) =>
        failure(
          `${section}-error`,
          error,
          "Couldn’t open frontend. See Details.",
        ),
      );
  };
  actions.append(picker);
}

function worktreeSource(source: Workspace) {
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
  // A filtered list can hide another clone with the same display name.
  details.open = hasDuplicateWorktreeTitle(source, data.workspaces);
  return details;
}

function chooseWorktree(source: Workspace, tool: Tool) {
  const heading = document.createElement("h2");
  heading.id = "new-worktree-title";
  heading.textContent = "New worktree";
  const choices = document.createElement("fieldset");
  choices.className = "worktree-choices";
  choices.setAttribute("aria-label", "Worktree type");
  function choice(title: string, description: string) {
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
    await openResult(() =>
      worktreeLauncher.launch(source.workspaceId, mode, tool.value),
    );
  }).classList.add("primary");
  newWorktree.replaceChildren(
    heading,
    worktreeSource(source),
    choices,
    actions,
  );
  newWorktree.showModal();
}

function worktreeGroup(
  repo: string,
  rows: Workspace[],
  tool: Tool,
  searching: boolean,
) {
  const group = document.createElement("li");
  group.className = "worktree-group";
  const heading = document.createElement("h2");
  const count = document.createElement("span");
  count.className = "worktree-count";
  count.textContent = String(rows.length);
  const label =
    repo +
    ", " +
    rows.length +
    (rows.length === 1 ? " worktree" : " worktrees");
  const list = document.createElement("ul");
  list.className = "rows";
  list.setAttribute("aria-label", repo);
  if (searching) {
    // Search reveals matches without changing the user's collapsed groups.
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
  for (const row of rows) list.append(worktreeRow(row, tool));
  group.append(heading, list);
  return group;
}

function worktreeRow(w: Workspace, tool: Tool) {
  const title = worktreeTitle(w);
  const detail = [worktreeOrigin(w), w.name ? w.branchName : null]
    .filter(Boolean)
    .join(" · ");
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
  const open = action(r.actions, tool.open, () =>
    openResult(() =>
      worktreeLauncher.launch(w.workspaceId, "open", tool.value),
    ),
  );
  open.className = "primary";
  open.setAttribute("aria-describedby", path.id);
  open.setAttribute("aria-label", tool.open + " · " + title);
  const create = document.createElement("button");
  create.append(symbol("plus"), "New worktree…");
  create.setAttribute("aria-label", "New worktree from " + title);
  create.setAttribute("aria-haspopup", "dialog");
  create.setAttribute("aria-describedby", path.id);
  create.onclick = () => chooseWorktree(w, tool);
  r.actions.append(create);
  workspaceFrontends(r.actions, w.workspaceId);
  return r.li;
}
function render(key: Section, force = false) {
  const query = $("filter") as HTMLInputElement;
  const term = key === section ? query.value.trim().toLowerCase() : "";
  const signature = JSON.stringify([
    data[key],
    term,
    key !== "frontends" ? data.frontends : null,
  ]);
  if (!force && signatures.get(key) === signature) return;
  signatures.set(key, signature);
  const list = $(key);
  list.replaceChildren();
  const matches = (text: string) => text.toLowerCase().includes(term);
  if (key === "sessions")
    for (const s of data.sessions) {
      if (
        !matches(
          `${s.name ?? ""} ${s.title} ${s.projectName ?? ""} ${s.workspaceName ?? ""} ${s.cwd} ${s.status}`,
        )
      )
        continue;
      const detail = [
        s.projectName,
        s.workspaceName,
        s.status === "running" ? "Running" : "Ended",
      ]
        .filter(Boolean)
        .join(" · ");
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
          if (
            s.status === "running" &&
            !confirm(
              `End ${s.name ?? s.title}? This stops the terminal and its running processes.`,
            )
          )
            return;
          await api(
            `/api/sessions/${encodeURIComponent(s.id)}`,
            undefined,
            "DELETE",
          );
        },
        true,
      );
      list.append(r.li);
    }
  if (key === "workspaces") {
    const tool = tools[toolPicker.selectedIndex]!;
    for (const [repo, rows] of worktreeGroups(data.workspaces, term)) {
      list.append(worktreeGroup(repo, rows, tool, !!term));
    }
  }
  const services = document.createElement("ul");
  services.className = "rows";
  if (key === "frontends")
    for (const f of data.frontends) {
      if (
        !matches(`${f.title ?? ""} ${f.hostname} ${f.url} ${f.project ?? ""}`)
      )
        continue;
      const statuses = {
        ready: "Ready",
        registered: "Available",
        starting: "Starting",
        stopped: "Stopped",
      };
      const r = row(
        f.title ?? f.hostname,
        `${f.project && f.source !== "local" ? f.project + " · " : ""}${f.title && f.title !== f.hostname ? f.hostname + " · " : ""}${statuses[f.status] ?? f.status}`,
      );
      r.li.prepend(symbol("globe"));
      r.li.dataset.status = f.status;
      action(
        r.actions,
        "Open",
        () => openFrontend(f),
        false,
        f.status === "stopped",
      ).classList.add("primary");
      if (f.source === "manual")
        action(
          r.actions,
          "Remove",
          async () => {
            await api(
              `/api/frontends/${encodeURIComponent(f.id)}`,
              undefined,
              "DELETE",
            );
          },
          true,
        );
      (f.category === "service" ? services : list).append(r.li);
    }
  if (!list.children.length) {
    const hints = {
      sessions:
        "Open a worktree to start a shell, or launch an agent from Vision Pro.",
      workspaces:
        "Open a repo in SlopZooka, Codex, or Claude Code, then refresh.",
      frontends: "Start a web app on your Mac or add a URL.",
    };
    const empty = document.createElement("li");
    empty.className = "empty";
    const title = document.createElement("strong");
    title.textContent = term
      ? "No matches"
      : `No ${sections[key].toLowerCase()} yet`;
    empty.append(
      symbol(
        term
          ? "search"
          : key === "workspaces"
            ? "branch"
            : key === "sessions"
              ? "terminal"
              : "globe",
      ),
      title,
      document.createTextNode(term ? "Try a different search." : hints[key]),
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
  section = Object.hasOwn(sections, hash) ? (hash as Section) : "sessions";
  log.info("navigation.changed", { section });
  $("page-title").textContent = sections[section];
  $("add-url").hidden = section !== "frontends";
  toolLabel.hidden = section !== "workspaces";
  newWorktree.close();
  const filter = $<HTMLInputElement>("filter");
  filter.value = "";
  filter.placeholder =
    section === "workspaces"
      ? "Search repos, branches or paths"
      : `Search ${sections[section].toLowerCase()}`;
  filter.setAttribute("aria-label", filter.placeholder);
  for (const key of Object.keys(sections) as Section[]) {
    $(key + "-panel").hidden = key !== section;
    const link = document.querySelector(`[data-section="${key}"]`)!;
    if (key === section) link.setAttribute("aria-current", "page");
    else link.removeAttribute("aria-current");
  }
  render(section);
}
async function refresh(force = false) {
  if (!paired || refreshing || busy) return;
  refreshing = true;
  $<HTMLButtonElement>("refresh").disabled = true;
  const keys = Object.keys(sections) as Section[];
  const results = await Promise.allSettled(
    keys.map((key) =>
      api(
        "/api/" +
          key +
          (key === "workspaces"
            ? "?limit=100&all=1" + (force ? "&refresh=1" : "")
            : ""),
      ),
    ),
  );
  if (paired) {
    results.forEach((result, i) => {
      const key = keys[i]!;
      if (result.status === "fulfilled") {
        Object.assign(data, { [key]: result.value[key] });
        $(key + "-count").textContent = String(
          key === "frontends"
            ? data.frontends.filter((f) => f.category !== "service").length
            : data[key].length,
        );
        message(key + "-error");
        if (key === "frontends")
          message("frontend-warning", result.value.warning ?? "");
        render(key);
      } else
        failure(
          key + "-error",
          result.reason,
          `Couldn’t update ${sections[key].toLowerCase()}. Showing the last available list; retrying automatically.`,
        );
    });
    render("sessions");
    render("workspaces");
    const healthy = results.every((result) => result.status === "fulfilled");
    connection(healthy ? "Connected to Mac" : "Reconnecting…", healthy);
  }
  refreshing = false;
  $<HTMLButtonElement>("refresh").disabled = false;
}
$("report-bug").onclick = (event) => {
  if (!paired) return;
  event.preventDefault();
  const around = new Date().toISOString();
  void openResult(async () => {
    await flushBrowserLogs();
    return `/report-bug?around=${encodeURIComponent(around)}`;
  }).catch((error) => {
    failure("notice-message", error, "Allow pop-ups to open the bug report.");
    $("notice").hidden = false;
  });
};
$("refresh").onclick = () => {
  log.info("refresh.requested");
  void refresh(true);
};
$("dismiss-notice").onclick = () => {
  $("notice").hidden = true;
};
$("filter").oninput = () => {
  render(section);
  if (
    section === "workspaces" &&
    $("workspaces").getBoundingClientRect().top <
      toolbar.getBoundingClientRect().bottom
  ) {
    $("workspaces").scrollIntoView({ block: "start" });
  }
};
window.addEventListener("hashchange", navigate);
navigate();
$<HTMLFormElement>("pair").onsubmit = async (event) => {
  event.preventDefault();
  const button = document.querySelector<HTMLButtonElement>("#pair button")!;
  button.disabled = true;
  try {
    await api("/api/pair", { code: $<HTMLInputElement>("code").value.trim() });
    message("pair-error");
    gate(true);
    await refresh();
  } catch (error) {
    failure(
      "pair-error",
      error,
      "Couldn’t pair. Check the code in the Mac menu and try again.",
    );
  } finally {
    button.disabled = false;
  }
};
const dialog = $<HTMLDialogElement>("add-dialog");
$("add-url").onclick = () => {
  message("add-error");
  dialog.showModal();
  $("frontend-url").focus();
};
$("cancel-add").onclick = () => dialog.close();
$<HTMLFormElement>("add-frontend").onsubmit = async (event) => {
  event.preventDefault();
  const input = $<HTMLInputElement>("frontend-url");
  const buttons = dialog.querySelectorAll("button");
  buttons.forEach((b) => (b.disabled = true));
  busy++;
  try {
    await api("/api/frontends", { url: input.value.trim() });
    input.value = "";
    dialog.close();
  } catch (error) {
    failure(
      "add-error",
      error,
      "Couldn’t save this URL. Check the address and try again.",
    );
  } finally {
    busy--;
    buttons.forEach((b) => (b.disabled = false));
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
        "Open Dashboard again from the SlopZooka menu to sign in automatically.",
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
      "Waiting for your Mac. Keep SlopZooka running in the menu bar; retrying automatically.",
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
}, 5000);
document.addEventListener("visibilitychange", () => {
  if (!document.hidden && paired) void refresh();
});

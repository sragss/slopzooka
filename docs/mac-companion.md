# Mac companion

[Back to README](../README.md) · [Development](../CONTRIBUTING.md)

## Build and install

Build on macOS with Node.js 22+, pnpm 10.28.0, and Xcode's macOS toolchain. The
visionOS SDK is for the headset build. For development, use the
[Dev roll command](../CONTRIBUTING.md#run-the-companion). The instructions below build Prod.

```sh
pnpm install
pnpm build:mac-app
```

Builds stage and verify a complete signed bundle before replacing the last good build. A failed compile leaves the previous app intact. Quit an app running directly from `build/mac-app` before rebuilding; the build refuses to overwrite a live app.

Move `build/mac-app/SlopZooka.app` to Applications and open it. SlopZooka
lives in the menu bar and stays out of the Dock. The four-digit pairing
code sits at the top right, beside the connection status and terminal and
frontend counts. **Open Dashboard** signs your browser in automatically.
Under **Settings**, choose **View Logs** or enable **Start at Login**. If
macOS requires approval, the app links to Login Items settings.

The app bundles Node, production dependencies (including native PTY support), and the compiled companion. Running it does not require the repo, pnpm, or an installed Node. Your repo tools (`git`, `gh`, Codex, etc.) still need to be installed. The app loads your login-shell PATH with a bounded timeout so tools managed by nvm/mise/pnpm remain available when launched from Finder.

## Pick up work from Vision Pro

Take off the headset and open the SlopZooka menu on the same Mac. Look
for the goggles beside **From Vision Pro**. This section appears when
you have Codex chats or terminals to resume. It lists up to six headset
windows, most recently used first. The time beside the project is the last
time you used that window on the headset. A new reply on the Mac won’t
move it to the top. Hover over a title to see where it opens.

With two or more sessions, choose **Open All in Chrome** below the list to
open the displayed sessions in separate tabs. A newly focused window can’t
replace one you picked. Closed sessions are skipped. If Chrome is missing,
SlopZooka uses your default browser. Opening the list sends no prompts and
starts no new sessions.

| Row | Where to continue |
| --- | --- |
| Needs approval or Open question | A bell or question mark means you can respond in the chat. Click to open it in Chrome. |
| Working | A speech bubble with three dots marks a running turn. Click to follow it in Chrome. |
| Idle | Click to keep writing in Chrome. To switch the original chat to Desktop, choose **… → Move to Codex**. This releases writing in all SlopZooka views. |
| Terminal | Click to reconnect to the running terminal. If it opens read-only, click **Take Control**. |
| Opens in Codex | Click to open the local chat in Codex Desktop. Choose **… → Open in Chrome** to follow saved history. If Desktop isn’t installed, the row says **Saved** and opens in the browser. |

In Chrome, look for a blue bubble on a working tab, an orange question mark
for a question, or an orange exclamation mark for an approval. Terminal tabs
show a prompt icon. A new terminal bell in a hidden tab changes it to an
exclamation mark until you return. A bell can mean several things, so check
the terminal for details.

**Move to Codex** needs a saved chat, an idle SlopZooka writer, an updated
session service and Codex Desktop installed. If a turn starts or SlopZooka
can’t confirm release, the link falls back to Chrome. Desktop can keep the
writer even after you select another chat. Prefer Chrome if you'll switch
back to the headset. A saved chat can still belong to another app.

The list survives a disconnect or dead headset battery. Explicitly closing
a headset window removes it once the Mac receives the change. Ending a
terminal also removes it. For older chats, use **Dashboard → Threads**.
An older headset supplies openings and successful actions but may miss
focus changes. Older session services can lack the menu’s attention labels
and show terminals that have returned to a shell. Let work drain before restarting the service. Unsent drafts stay
on their original device. A sleeping Mac resumes work when it wakes.

## Session controls

Closing the menu or choosing **Quit SlopZooka** leaves terminal sessions and their processes running. The menu owns the HTTP companion. Its private parent/child pipe stops that companion if the UI exits or crashes. A separate local session service owns the PTYs and screens, so reopening the menu or restarting the HTTP companion reconnects to the same sessions. **Settings → Restart Companion** is safe for running terminals. **Restart Session Service** and **End All Sessions and Stop Service** explicitly end sessions and their descendants after confirmation.

A companion crash triggers bounded restart attempts without restarting the session service. A host that never finishes startup is stopped after 15 seconds, with force termination five seconds later if it ignores shutdown; the UI remains available to retry. A pre-existing companion on the same port is left alone: stop the Terminal-launched host before switching to the app. Pairing credentials remain in the same `~/.slopzooka` store.

If the Dev session service dies during an install, [rerun the same roll](../CONTRIBUTING.md#rolling-with-work-in-flight).
Review interrupted Codex and Claude Code turns in Threads. Coordinated workers
may still be running, even when history reports an interruption. Check their
status and queued tasks before retrying anything.

## Signing and distribution

The build uses an available Apple Development / Developer ID certificate so its signing identity survives updates and macOS can retain folder permissions. Set `SLOPZOOKA_SIGN_IDENTITY` to a specific identity when multiple teams are installed. Without a certificate, the build stops with setup guidance; `SLOPZOOKA_SIGN_IDENTITY=-` explicitly permits an ad-hoc test build, whose privacy permissions may reset after every rebuild. Run the app from Applications rather than from a repo inside Documents or Downloads. The bundle targets the build machine's architecture. Distribution to other Macs still requires Developer ID signing/notarization.

Set `SLOPZOOKA_BUILD_DIR` to build outside the default `build/mac-app` directory.

See [packaged-app verification](../CONTRIBUTING.md#verify) for build and supervision checks.

## Dashboard and Portless

Choose **Open Dashboard** from the Mac menu. Use the sidebar to switch between
Terminals, Threads, Worktrees and Frontends. In narrow windows the dashboard
navigation moves above the list. The dashboard follows the system’s light
or dark appearance. Search and the current tool stay visible as you scroll.

When an installed Portless proxy is configured, the companion automatically registers `slopzooka.localhost` through `portless alias`. **Open Dashboard** checks that the named route reaches this companion, then redirects there; if Portless is absent, stopped, misconfigured, or the name belongs to another port, it opens the regular localhost dashboard. The companion keeps running on its own port and Bonjour continues to advertise the Mac’s LAN address for Vision Pro. `.localhost` is for browsers on the Mac.

The named URL follows the existing proxy: `https://slopzooka.localhost` on HTTPS port 443, or e.g. `https://slopzooka.localhost:1355` on a custom port. SlopZooka does not restart the shared proxy, change its port, install Portless, or alter certificate trust. The static alias remains available across companion restarts. If Safari cannot resolve a `.localhost` name, use Portless’s `hosts sync` setup or the direct localhost URL. Set `SLOPZOOKA_PORTLESS=0` to disable the dashboard alias. Opening from the menu signs the browser in at the selected hostname. Visiting a dashboard URL directly still requires pairing once per browser and hostname.

Portless is optional. Set `PORTLESS_STATE_DIR` to select a particular Portless
instance. The registry adapter is tested against the Portless 0.14 schema; use
the Node version required by your installed Portless when running Portless itself.

## Host configuration

The companion boots with defaults and needs no `.env` file or credentials.
Set overrides in the environment that launches the companion. The Finder-launched
app recovers your login shell's `PATH`. Shell exports from a Terminal session
apply when you launch from that session.

| Optional override | Purpose |
| ----------------- | ------- |
| `SLOPZOOKA_PORT` | Companion port, default `7777` |
| `SLOPZOOKA_HOST` | Bind address, default dual-stack `::` |
| `SLOPZOOKA_HOME` | Data for worktrees, pairing, and sessions, default `~/.slopzooka` |
| `SLOPZOOKA_REPO_ROOTS` | Optional colon-separated absolute paths to additional Git checkouts on the Mac |
| `SLOPZOOKA_DIRECT` | Set `0` to disable Direct to Mac advertising |
| `SLOPZOOKA_PORTLESS` | Set `0` to disable the optional dashboard alias |

Dev fixes its own home, port and discovery identity. [Roll it in place](../CONTRIBUTING.md#run-the-companion).

## Optional integrations

- **GitHub browsing.** Run `gh auth login` on the Mac, or pass `GITHUB_TOKEN` or
  `GH_TOKEN` in the companion's launch environment.
- **GitHub cloning.** SlopZooka clones through GitHub SSH URLs. Set up GitHub SSH
  access separately from the credentials used to browse repos. Local repos work
  with Git alone.
- **Coding agents.** Install and sign in to the CLI you want to use.
  `SLOPZOOKA_CODEX_COMMAND`, `SLOPZOOKA_CLAUDE_COMMAND`,
  `SLOPZOOKA_ANTIGRAVITY_COMMAND`, and
  `SLOPZOOKA_OPENCODE_COMMAND` override the executable or launch command.
  Agents use their normal authentication and permission settings.
- **Ask and agent previews.** [Ask](coordinator.md#mac-configuration) has its
  own config file. The [preview MCP](#terminal-preview-mcp-development) uses
  the headset pairing for SlopZooka-launched Codex terminals.

## Antigravity CLI

[Install agy](https://antigravity.google/docs/getting-started/?tab=cli) on the Mac.
Run `agy login` and check `agy models` in the same shell account SlopZooka uses.
For [Gemini Platform API billing](https://antigravity.google/docs/gemini-api/),
select **Pay As You Go** with the intended Cloud project and region. Verify credit
eligibility and expiry first. Usage beyond coverage can incur charges. SlopZooka
uses your CLI login and does not enforce a billing account or spending limit.

Choose **Antigravity CLI** for Gemini Neon at Extra High reasoning effort.
Each terminal runs `agy --no-server --model gemini-4-neon-xhigh` in the selected
checkout with its own embedded server. Use a shared worktree for an isolated checkout. Reopen
the running terminal to keep working. After exiting, use
`agy conversations list --sort age` and `agy --conversation ID` in that
checkout to resume a saved conversation. Antigravity manages this history
outside SlopZooka’s Threads tab.

## Worktrees

In **Worktrees**, click a repository heading to collapse or expand its
checkouts. The heading and search stay visible as you scroll. Search checks
every group, including collapsed ones. Combine words from the repository,
worktree name, branch, path or origin. For example, `editor codex` finds
checkouts that match both words. Clear search to restore the groups you
had open.

The dashboard combines SlopZooka workspaces with the Git checkouts it
finds through Codex projects, recent Codex and Claude Code sessions, the
default Codex worktree folder, and any extra roots you configured. Refresh
to pick up changes made in other apps. Two clones can share a heading and
branch. Check the path before opening one.

Choose **Terminal**, **Claude Code**, **Antigravity CLI**, **OpenCode**, **Codex CLI** or **Codex Chat**
in **Open with**. This selection applies to all rows in the tab and stays
visible as you scroll. The primary button opens the selected tool in that
checkout with your current files, including uncommitted edits.

- **New Codex Chat** starts a new conversation. **Open saved chat** opens the
  owning conversation in SlopZooka. **Open in Codex Desktop** follows the
  [local chat link](https://developers.openai.com/codex/app/commands/) on the
  computer running the browser. Both saved chat links require a verified owner.
- **New worktree…** starts from the current commit of the checkout you chose.
  Expand **From** to check the branch and folder. If two sources have the same
  name, these details open automatically. **Shared Git** is selected by default
  and creates a new branch for the tool you picked. **Managed by Codex** always
  opens Codex CLI with `--worktree`. Codex chooses the location and manages the
  checkout. The terminal exits with Codex. Choose **Create & Open** to proceed
  or **Cancel** to leave everything unchanged.

Both creation options leave uncommitted edits in the source. Codex or another
tool may clean up its own worktrees. Save work there before closing or archiving
the owning chat. SlopZooka never moves, prunes or deletes a discovered checkout.

Native creation requires a CLI supporting `--worktree --no-daemon`. Branching
a chat into its own checkout requires `codex exec fork --worktree`. If the Mac
has an older session service, finish existing terminals before explicitly
restarting the service. If a launch is interrupted, refresh Worktrees before
starting another one.

## Threads

The dashboard shows the GitHub owner avatar beside threads with a known repository.

Open **Threads** from the Mac dashboard or Vision Pro launcher. In the browser,
use the left rail to return to the dashboard or jump to Worktrees or Frontends.
Hover an icon or focus it with the keyboard to see its label. The catalog shows
recent local Codex and Claude Code threads. It includes local Codex pins when the
installed App Server exposes them. New Codex threads start in the selected
checkout and use its Codex project when the match is unambiguous. Open the same thread on the Mac and headset to follow one
running turn.

In the browser, click the **pencil** beside a Codex title to edit it in place.
Return saves and Escape cancels. On Vision Pro, pinch the title above the
chat or linked terminal, say a name and pause to save. Changes appear
in Codex Desktop too. You can rename a saved chat while another app holds
its writer. A new chat needs a saved first message.
External changes can take a few seconds to appear in an open viewer.
Refresh the thread list to check other chats.

A linked terminal uses that same name. SlopZooka shows a short prompt preview
when Codex has no saved name. If the Mac cannot identify a terminal’s thread,
it keeps the terminal’s local label. Old local labels never overwrite Codex.

Browser completions appear under thread activity with the title Codex supplied.

Leave a saved Codex thread open to follow it while Desktop or a terminal
writes. New activity appears in batches as Codex saves it. Scroll up to read
at your own pace or jump to the bottom to follow along. Sending messages in **Saved history** requires a writer even when a progress indicator is moving.

**Enable Writing** connects
the original chat when its writer is available. If another Codex app holds the
writer, choose **Branch Chat** to copy the saved history into a separate live
conversation in the same folder. **Branch in New Worktree** forks the saved
history into a Codex-managed checkout at the current commit. It opens the
saved fork without sending a prompt. Use **Enable Writing** to continue there.
Both SlopZooka viewers can watch a turn once SlopZooka owns it.

When the last SlopZooka viewer closes, SlopZooka releases its Codex writer
after any running turn finishes. A viewer on the Mac or headset keeps the
writer available across brief reconnects. If an app or connection drops
before it can report a close, idle cleanup releases the writer after ten
minutes without viewer activity or a running turn.

**Known Codex Desktop limitation.** On macOS, Desktop can keep a chat loaded
and hold its writer after you select another chat. SlopZooka follows saved
updates, so it can miss intermediate steps or pause during a long command.
Only the app running that turn can stop it. Sharing live events and continuing
the original chat while Desktop holds the writer still requires a shared App Server.
See [Codex issue #37403](https://github.com/openai/codex/issues/37403).

The model picker lists the models and reasoning levels available to the paired Mac. The microphone uses on-device browser dictation when available and puts the result in the composer.

Messages delivered by ChatGPT from another chat have a ChatGPT attribution
above the message. Expand a long message or copy its full text from the row.

When more history is available, **Load older messages** appears at the top of
a Codex chat. Loading a page keeps your place in the transcript.
When Codex asks a structured question,
choose an option or enter your own response if available. In narrow cards,
the response field appears above the buttons. **Skip** leaves that question unanswered. Another viewer sees the
question clear after the answer is accepted.
If a reply is lost, submit the same answer again to confirm it without sending
it twice.
Use the plus button or paste to add PNG, JPEG, GIF, or WebP images to a draft.
Hover over or focus a thumbnail to remove it. Sent images open from the
message transcript.

Codex history and execution use the installed CLI's App Server
(`SLOPZOOKA_CODEX_COMMAND`, or `codex`). Claude Code browsing uses the Agent SDK
to read local history. **Resume in Terminal** runs the installed Claude Code
binary (`SLOPZOOKA_CLAUDE_COMMAND`, or `claude`) in the original folder.
In a live Codex thread, progress appears between messages and folds into an
activity row when the turn ends. When Codex publishes a running summary or an
active plan step, it appears as one expandable row with the tool calls underneath.
Active commands and writes show a short label
with a horizontal shimmer. Activity and Sources show connector logos and
website favicons when available. Custom MCP activity prefers the icon
advertised by the tool, then the server icon. For public sites, Google's favicon service
receives the domain name. Viewed images appear in an expandable thumbnail
strip and open at full size when selected. Choose **Stop turn** in the composer to
interrupt the active turn from either viewer. Claude Code continues in its
terminal. Threads started in other apps are available as saved history. Thread
messages render Markdown, including tables with aligned columns and code blocks
with a **Copy** button. Mermaid, display math, and supported code languages
render on demand.

The **Thread details** button beside the conversation status opens the repository
and branch, tracked changes against HEAD, linked outputs, sources, and active
work reported by the thread.

Codex previews can read files from a chat’s generated `outputs` folder under
`~/Documents/Codex` and its thread-scoped visualization folder. They show still
images, GIFs, short audio and video, and interactive HTML. Inline visualizations
can also open HTML referenced by the chat in its workspace’s `work`, `output`,
or `outputs` folder. Choose **Run preview** for HTML. Local file links open a sheet in the
thread viewer. The sheet supports Markdown, PDF, TeX source with an existing
sibling PDF, Word documents, slides, and spreadsheet drafts. PDF previews show
up to the first 24 pages. Word and slide previews use LibreOffice on the Mac
(the standard Applications install, a command-line installation, or
`SLOPZOOKA_SOFFICE`). Spreadsheet draft
edits recalculate supported formulas in the preview and leave the source file
intact.

Live Codex and Claude Code terminal resume require the updated session service.
If prompted, choose **Restart Session Service** when ready to end its existing
terminals and live turns. Closing the dashboard, window, or HTTP companion
leaves the retained session service running. Thread text and tool arguments
stay out of SlopZooka diagnostics.

## Diagnostics

**Settings → View Logs** opens `SLOPZOOKA_HOME/logs` (default
`~/.slopzooka/logs`). Dev logs live in `~/.slopzooka-dev/logs`. The former `SLOPZOOKA_LOG_DIR` override
is no longer used.

Companion, session-service, and menu logs use separate rotating JSONL files in
that directory. Vision Pro and browser events are collected into the companion’s
files, preserving their source timestamps, sequence numbers, and correlation IDs.
Native window, persistence, voice, and WebView activity joins HTTP, terminal
transport, process lifecycle, and periodic traffic summaries. Terminal text,
dictation transcripts, request bodies, and credentials are excluded by default.

The live structured-log budget is 256 MiB: 128 MiB for the companion and collected clients,
112 MiB for the session service, and 16 MiB for the menu. Writers rotate at 4 MiB
or 15 minutes. Writers start fresh segments after startup or a write failure,
leaving previous crash tails intact for capture. They reserve capacity for a
whole segment and prune only when opening one, with a 512-segment bound per role.
The menu uses a serial file actor and appends to uniquely named segments. Retention targets 24 hours;
heavy activity can shorten it. Queues and individual events are also bounded.
`SLOPZOOKA_LOG_LEVEL=debug` enables successful HTTP-read diagnostics in the
companion. These logs are local; there is no automatic external upload.

### Investigating terminal lag

Terminal browsers emit `latency.summary` about every ten seconds during activity,
and once when detached. Measurements contain counts and durations, never keys or
terminal text. Match `sessionId`, `connectionId`, and `serviceInstanceId` with the
session service's `traffic.summary` and transport events around the incident time.

| Measurement | What a high value points toward |
| --- | --- |
| `eventDispatchMaxMs`, `eventToSendMaxMs` | WebKit event delivery or local input handling |
| `inputAckMaxMs`, `inputAckTimeouts` | The round trip from browser input submission through the native route and companion relay to the session service's PTY write submission |
| `queueWaitMaxMs`, `queuedFramesMax`, `queuedCharactersMax` | Output waiting in the browser before xterm parsing |
| `parseMaxMs`, `parseToRenderMaxMs` | Browser parser work or the wait from parsed output to xterm's render event |
| `eventLoopDelayMaxMs` | Browser timer delay while the document is visible |
| Service `parserMaxMs`, `parserPendingMs`, `pauseMaxMs` | Headless parser backlog and PTY output backpressure on the Mac |
| Service `checkpointMaxMs`, `checkpoints`, `cols`, `rows` | Expensive screen serialization or repeated resizing/checkpoint recovery |
| Service `event-loop.summary` | Scheduling stalls in the Node session-service process |
| Companion `event-loop.summary` | Scheduling stalls in the HTTP/WebSocket relay process |

Input receipts sample at most once per second, with one outstanding probe and a
ten-second timeout. They bypass the browser's output queue and require a service
advertising `supportsInputAck`; retained older services still work but provide no
receipts. A receipt confirms submission to node-pty, not that the foreground app
read or echoed the input. All durations use local monotonic clocks, so no clock
synchronization is needed. Maxima describe the summary interval, not percentiles.
The Node event-loop monitor samples at 20 ms; its normal floor is about 20 ms.

For a useful device reproduction, note the time, connection method, whether you
are using Mac Virtual Display keyboard sharing or a directly connected keyboard,
and whether the terminal is idle or producing output. Repeat in a fresh shell
and a busy agent terminal, then capture the incident from the affected Mac.
Keyboard-sharing delay before WebKit creates/delivers the event, foreground app
processing, and physical display/compositor latency still require device checks;
these timings do not claim to measure key-to-photon latency. Network disconnects
appear separately as route failures and terminal retries.

Output has both byte and frame limits. The browser combines consecutive queued
output into bounded parser batches; checkpoint and control messages preserve their
ordering. Each viewer has at most 256 unacknowledged frames and replay retains at
most 4,096 frames or 512 KiB. A lagging viewer whose replay expires gets the current
screen checkpoint while other viewers and the existing process continue.

Browser changes require rebuilt assets and **Reload Content**. New service-side
timings and frame limits require an updated session service. The service survives
companion restarts: an explicit session-service restart ends its sessions, so save
work first. See [development reload behavior](../CONTRIBUTING.md#run-the-companion).

Paired clients can use these endpoints for debugging and future report tooling:

| Endpoint | Purpose |
| --- | --- |
| `POST /api/diagnostics/events` | Internal versioned batch intake for clients |
| `GET /api/diagnostics/reports/:id` | Download a captured incident as self-contained JSON |
| `POST /api/diagnostics/capture` | Capture retained evidence and return its manifest/download path |

Capture accepts an optional `around` UTC ISO timestamp as an incident bookmark.
It preserves retained events without filtering, sorting, or deduplicating them;
time filtering belongs to future bug-report tooling, which can interpret source
clocks and retry identities. From a paired
dashboard’s browser console:

```js
const report = await fetch("/api/diagnostics/capture", {
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify({ around: new Date().toISOString() }),
}).then((response) => response.json());
location.href = report.download;
```

Each JSON artifact is bounded to 32 MiB, favoring recently written segments when
full. It includes raw events and a manifest of producer/build/runtime identities,
missing builds or role coverage, truncation, damaged segments, storage loss
counters, and incomplete Mac flushes. Build identity travels with each event, so
it survives startup-record rotation. Original timestamps remain intact; buffered
client events acquire the latest clock observation at upload. Its observation
time and uncertainty remain explicit; a later observation cannot establish whether
a device’s clock changed earlier.

Captures persist under `reports` with separate limits of 64 MiB, 128 reports, and
seven days, pruned on capture. Save the download when filing a bug: a timestamp
alone cannot recover logs after rotation or a report after eviction. No report is
sent externally automatically.

A preloaded fatal-error handler retains the latest uncaught bootstrap failure in
`bootstrap.jsonl` for each Node role, independently of structured logger startup.
Each fallback is at most 8 KiB plus a newline and uses no inherited log descriptor.
It covers application-import failures; errors before Node can run its preload and
raw third-party stderr are not captured. The Mac menu also records launch failures.

Delivery is best effort. The headset retains up to 8 MiB in memory during an
outage; standalone browser documents retain up to 256 KiB. Successful authenticated
uploads acknowledge only the submitted identities. Buffer overflow is reported in
subsequent events. Reloading a standalone tab or restarting the headset loses
unsent events; suspension delays uploads. Forced termination or power loss can lose
a recent write. Captures include already collected client events, not unreachable
clients’ pending buffers. They do not capture arbitrary preview applications’
internal logs.

Updating the companion leaves existing terminal processes running. A retained
older session service keeps its legacy `session-service.log` and reports an
incomplete diagnostic flush. Previously launched services keep their original
log path, including any former override, and mark capture incomplete when that
path is outside the current home’s logs. **View Logs** identifies the actual path.
Use the existing explicit session-service restart
when ready to end those sessions and enable its new writer. Historical unbounded
log files are not rewritten or deleted automatically.

## Bug reports

Choose **Report a bug** in the dashboard or **Settings → Report a Bug…** in the
Mac menu. The report page saves a diagnostic snapshot on this Mac and lets you
describe the problem. **Review on GitHub** opens a draft in `sragss/slopzooka`
using your browser’s GitHub login; submit it there when ready. GitHub CLI login
is not required for this desktop browser flow. The headset instead opens a native
voice composer, then shows the public preview and GitHub account before **Create
Public Issue**. It uses the companion’s existing `GITHUB_TOKEN` / `GH_TOKEN` or
`gh auth token`; credentials stay on the Mac and go only to GitHub’s API. Missing
credentials fall back to the browser composer. See [headset reporting](vision-pro.md#diagnostics).

Issues are public. The public draft includes only your summary/description,
incident timestamp, local report ID, and a bounded list of build fingerprints and
runtime versions. Expand **Preview public report** to inspect exactly what will
be sent to GitHub. It contains no captured event bodies, file paths, host/client
identities, or private error details. What you type or dictate is included as written.

Logs stay local. **Download local snapshot** requires companion authentication
and downloads the full JSON for your own inspection; it does not attach or upload
it. Redacted diagnostics can still contain private paths, repo names, URLs,
and action history. Attachments on public GitHub issues are public too. Share a
snapshot only through a separately agreed access-controlled channel. Retention
and capture bounds are described above; a local report ID is not a remote
maintainer download link. Captures can omit still-buffered/offline client events.
Native captures are saved as `SLOPZOOKA_HOME/logs/reports/<report-id>.json` on the
Mac; their report ID appears in the public preview. Only authenticated companion
requests can download them through `/api/diagnostics/reports/<report-id>`.

Native public drafts expire after 30 minutes or a companion restart. **Review Again**
prepares a fresh review after expiry or an account/connection rejection, keeping
your report text. Preparing a review refreshes the Mac’s GitHub credentials. Before
creating an issue, the companion verifies the reviewed account and writes using
that same credential snapshot. Repeated requests for a submitted draft return its
cached outcome, even if the account has since changed. Timeouts and cancellation
never automatically retry a write; check existing issues after an ambiguous failure.

If capture or pairing fails, you can still review and submit the public issue
without logs. Use **Retry local snapshot** after reconnecting. The Mac menu can
also open GitHub directly when its companion is unavailable.

## Browser terminal control

One viewer controls a terminal's keyboard and size. Other views show **Read only**. Click **Take Control** in a browser terminal to move control to that tab; the previous viewer stays connected and becomes read-only. This preserves the session and shell process, including when recovering after a companion restart. Closing the controlling view still transfers control automatically.

The button is hidden on Vision Pro. It requires an updated session service; updating the companion alone leaves older services and their sessions running. Use the Mac menu's explicit session-service restart when ready to end those sessions and load the new runtime.

## Shutdown and launch retries

HTTP companion shutdown closes public admission, viewer connections, and frontend gateways without stopping terminal ownership. Session-service shutdown closes its own admission before terminating session descendants. An in-flight launch may have succeeded even if an HTTP reply was lost; retry with the same session ID instead of launching another agent.

## Authentication and network access

The companion registers its `_slopzooka._tcp` service through macOS's built-in DNS-SD service. macOS owns the hostname and network address records; SlopZooka does not publish competing host records or rename the Mac. The registration ends when the HTTP companion exits, including after a crash. Restarting discovery does not restart the session service.

Opening the dashboard from the menu uses a single-use sign-in link, issued through the private app/companion pipe and valid for 60 seconds at the selected dashboard origin. The browser removes the link's fragment and exchanges it for an HttpOnly session cookie; the PIN and reusable credentials are never placed in the URL.

Pairing credentials are hashed in a mode-600 host store. HTTP control endpoints require authentication; browser requests and WebSocket upgrades also enforce the companion origin. Connection codes contain four digits, expire after five minutes, and rotate on host restart. Pairing is limited to ten attempts per minute across the host; paired credentials persist.

The named dashboard supports Portless HTTPS with Secure cookies and exact-origin validation limited to the registered hostname through a loopback proxy. Direct LAN control transport remains HTTP; pairing is an access boundary, not transport encryption. Do not publish the control port to the internet.

## Worktree storage

If a checkout has moved or another repository now occupies its path, the
old row can show **Unavailable**. Refresh and check the path before
opening the current checkout. SlopZooka leaves the old row and the replacement
folder alone. New managed worktrees save their Git registration identity when
created. Existing records keep their IDs and need no migration.

Reading the catalog and opening external worktrees leave the SlopZooka index
untouched. Names and hidden flags for external worktrees live separately in
`$SLOPZOOKA_HOME/workspaces/external-display.json`. **Hide in SlopZooka** only
changes visibility. The files, Git registration and Codex chat stay in place.

Worktree mutations are serialized within the companion and the index is replaced atomically. Run one companion per `SLOPZOOKA_HOME`. Legacy indexes with `clusterId` migrate to `workspaceId` on the next mutation. An explicit nonexistent branch fails. Defaults follow the repo's default branch.

## Terminal preview MCP (development)

The optional `slopzooka-previews` MCP lets a coding agent present either a Mac
window stream or a web app rendered on the headset. It uses the paired headset's
launcher layout. Closing a preview releases its viewer and leaves source apps
and terminals running.

### Codex terminals launched from SlopZooka

Pair your headset and choose **Open with → Codex CLI** in its launcher.
SlopZooka automatically adds the MCP to the terminal and binds it to the
companion and headset that launched it. No manual config file or global
Codex settings change is needed. This also applies to supported Codex
terminal launches from saved threads or Ask. Another viewer can join the
terminal without changing its preview destination.

After updating the companion, relaunch any Codex CLI session that loaded the
old MCP. If the companion reports that the retained session service is too old,
use **Settings → Restart Session Service** when you can end its running sessions.

### Preview tools

Start with `preview_list`. For a Mac window stream, call
`preview_open(source_id, name?)` with an ID from `sources`. For a web preview,
call `preview_open_web(frontend_id, name?)` with an ID from `web_sources`, or
pass `url` and the selected `destination` ID. An undiscovered HTTP or HTTPS URL
is registered in **Frontends** through the existing Mac route. Repeated opens
reuse the same preview for that frontend. Web previews require Local Network
and work independently of screen recording permission. For Mac window streams,
grant [Screen Recording access](vision-pro.md#mac-window-previews-experimental)
on the companion Mac.

Prefer web previews for a running dev server or website the user will interact
with on Vision Pro. Stream a Mac window to show a native Mac app, a browser
tab's current state, or actions the agent performs on the Mac.

Use `preview_reload(preview_id)` to refresh an already open preview in place
after changing the app. It preserves the window and its placement. Update
both the companion and headset for this tool. The reply confirms that the
companion saved the request. The headset shows whether the page loads.

Use `preview_rename(preview_id, name)` and `preview_close(preview_id)` for
either preview type. The companion supplies stream dimensions and naming does
not restart content.

Mutation success means the desired layout was acknowledged after a fresh headset
readiness check, not that the user has seen it. Local Network and Direct both
support Mac window streams through the same layout.
The headset's active terminal or preview scene can handle these commands with the
launcher closed. Simultaneous edits re-read the layout and reapply only their own
intent after a revision conflict.

The mutation receipt records how the Mac confirmed the desired state. A normal save returns `confirmation: "write_reply"`. If the reply is lost, the adapter verifies the companion identity again and reads the same client's layout once. A matching result returns `confirmation: "layout_readback"`. If the state differs or the read fails, the tool reports uncertainty. Use `preview_list` to inspect the layout before deciding on another change. Readback never resends the write.

### Laptop Codex and manual configuration

A laptop Codex session with the MCP installed discovers registered pairings each
time it calls `preview_list`. Open the headset launcher once so the companion
can register its pairing through window-layout sync. If several pairings are
ready, choose one with `preview_list(destination)`. Later operations use the
destination encoded in the tool's handle. Dev uses its own registry at
`~/.slopzooka-dev/preview-destinations`. Keep the two registries separate.

For a manually configured MCP that needs a private fallback pairing, create an
owner-only JSON file (`chmod 600`).

```json
{
  "origin": "http://127.0.0.1:7780",
  "hostId": "<paired companion UUID>",
  "clientId": "<existing headset client UUID>",
  "token": "<credential issued by that companion's pairing flow>"
}
```

Use the intended headset's existing client ID. The client ID selects its
layout, and the credential authenticates access. Keep the file outside the
repo and out of agent prompts. The adapter checks companion identity and
accepts explicit loopback HTTP origins.

In the agent's stdio MCP configuration, use
`/Applications/SlopZooka.app/Contents/Resources/runtime/node` as the command
and pass these arguments in order.

```text
/Applications/SlopZooka.app/Contents/Resources/host/src/preview-mcp.mjs
/absolute/path/to/private-preview-config.json
```

From a source checkout, use the repo root as the working directory.

```sh
pnpm --filter @slz/mac-companion exec tsx src/preview-mcp.ts /absolute/path/to/private-preview-config.json
```

For Codex started manually inside a SlopZooka shell, include
`SLOPZOOKA_SESSION_ID` in the MCP's `env_vars` to associate previews with
that shell. **End Session** closes its owned previews and preserves those
shared with another session.

### Troubleshooting

For an incident, `preview.list.completed` identifies the pairing that answered and its availability. Search the companion diagnostics for `preview.write.confirmed`, `preview.write.uncertain`, `preview.write.rejected`, or `preview.route.rejected`. Use the host, client, session and action IDs to distinguish two running instances and match an MCP action to its HTTP requests. Terminal MCPs also emit bounded structured events on stderr, so their local trace is available if the companion cannot receive diagnostics. Fields include confirmation method, revision or rejection reason as applicable. Preview names, screen content and bearer credentials stay out of these events.

The MCP may remain configured during ordinary laptop coding. Its server instructions
and tool descriptions tell agents to use it only when the user explicitly requests
a Vision Pro/headset preview or a follow-up change to that preview. Initialization
does not enumerate windows, check the headset, or open anything.

On a request, `preview_list` checks the target headset before enumerating sources.
`headset_available: false` includes the destinations checked and what failed.
The agent should report that once and continue ordinary work, without polling or
queuing a retry. For a selected ready headset, `state` describes Mac capture
readiness separately.
Every open, reload, rename and close requires a new readiness reply immediately before its
layout write, including conflict retries. If the headset does not respond within
five seconds, or has no active window presenter, the tool saves no change. Reconnect
and explicitly ask again; keeping the MCP installed does not create deferred work.

The readiness challenge travels through the existing authenticated window-layout
sync and is answered by WindowGateway's active scene presenters. It works with the
launcher closed when a terminal or preview can present windows. It uses no historical
online flag and creates no durable presence state. Both companion and headset must
be updated; older headsets that do not answer are unavailable to these tools.
A device can disconnect just after answering, so even an accepted change remains
“visibility not observed,” not proof that the wearer saw it. Existing user-requested
saved windows still restore normally; a failed offline MCP call adds no new intent.

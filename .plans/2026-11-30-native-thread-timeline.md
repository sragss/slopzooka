# Live thread timeline for Vision Pro

Build one TypeScript timeline inside a SwiftUI window. A Mac-owned Codex App Server runs the conversation, and Vision Pro and the Mac dashboard can watch the same turn. Local Work-originated threads already have a history adapter through Codex App Server. ChatGPT-hosted history needs a supported provider before it can feed the same timeline. Keep terminal windows for terminal interaction. All three surfaces can use the existing paired transport.

## Live ownership and multiple viewers

I ran the installed CLI and the desktop-bundled binary separately against a temporary Codex home and a gated loopback Responses fixture. In both versions, two WebSocket connections to the **same App Server process** received the same in-flight item delta with identical turn and item IDs. A second App Server process was able to read the stored metadata and reported `notLoaded`. Its attempt to resume the thread failed with the active-writer error, `-32600`. OpenAI’s upstream tests also check the writer conflict and successful resume after the original process releases the thread. [Upstream resume tests](https://github.com/openai/codex/blob/main/codex-rs/app-server/tests/suite/v2/thread_resume.rs)

Closing both original connections while the fixture held the response open did not cancel the turn. A fresh connection to the original server joined it with `thread/resume` and received completion with the original turn ID. Only one model request ran. Two boundaries mattered in the probe.

- A second connection could resume once the turn had materialized history. Before the first turn, the separate connection got a missing-rollout error. SlopZooka’s broker should publish its own pending thread state as soon as the owner has a thread ID.
- The late connection’s requested initial page correctly reported `inProgress` and contained the user message. It did not contain the assistant text that had already streamed but whose item had not completed. The Mac broker needs an in-memory projection of the current turn, including incomplete text and pending actions, for a viewer to join halfway through.

A real `thread/fork` in the same probe returned a different thread ID with the original as its parent. Use **Fork thread** for a new conversation with inherited context and an independent execution history. Use **Watch live** for an additional viewer of the original thread. A fork alone does not isolate filesystem changes. If the user wants competing approaches to edit independently, pair the fork with a distinct worktree. [App Server thread methods](https://learn.chatgpt.com/docs/app-server#threads) · [Codex worktrees](https://learn.chatgpt.com/docs/environments/git-worktrees)

OpenAI’s mobile Remote Control supports continuing and tracking work on a connected computer. That is a first-party route back to its managed host. The product’s SSH path also documents how the app starts and manages a remote App Server, and the official CLI can act as a remote TUI over a WebSocket. These are separate integration options. A second local process pointed at the same Codex home still competes for the writer lock. The probe did not attach to the production ChatGPT desktop process or qualify the full desktop Work toolset in SlopZooka’s runtime. Treat first-party live attachment and a same-runtime remote terminal as compatibility experiments. [Codex mobile](https://learn.chatgpt.com/docs/mobile) · [Remote connections](https://learn.chatgpt.com/docs/remote-connections) · [Remote CLI TUI](https://learn.chatgpt.com/docs/app-server#connect-the-cli-terminal-ui)

### Mac broker

Let Vision Pro create and control a thread through the companion. A retained Mac App Server owns execution, workspace access, and the writer lock. The Mac broker holds one upstream connection, receives turn events and server requests, and fans out a SlopZooka stream to paired viewers. The dashboard and headset should be able to open the same thread ID at once. Closing a viewer releases only its subscription. To survive a companion update, retain the owner and its live projection across HTTP process replacement, using the existing retained-service ownership pattern. An initial dev slice can scope recovery to viewer reconnects and report an owner restart explicitly.

Use an atomic snapshot and watermark from the same serialized projection that applies App Server events. Give each viewer its own acknowledgement and bounded queue. When a viewer falls behind, send a fresh snapshot without pausing the model or another viewer. Bind each mutation to an action ID and the expected turn or request. Start with one controlling surface and other views watching, with explicit control transfer if needed. A controller is a UI permission and may disconnect while the Mac keeps working. An approval remains outstanding until the owner resolves it or invalidates it. After an uncertain send, reconcile against the owner’s accepted action and turn before allowing a retry. A restarted App Server can recover durable history. An in-flight generation may be interrupted and needs an honest status.

For threads started outside SlopZooka, show durable history until a documented attachment path to the exact owning runtime is qualified. Offer an explicit continuation or fork only where upstream can perform it and report writer conflicts at the thread boundary. This gives SlopZooka a useful live mode without coupling its first release to private desktop IPC or taking ownership of an active external run.

## TypeScript renderer and startup

Build one browser renderer with a small environment-specific adapter. The dashboard sends and receives through its paired web connection. The visionOS WKWebView loads the same document and exchanges typed messages with its SwiftUI host. SwiftUI owns the native window, chrome, scene lifecycle, voice input, and route credentials. TypeScript owns the scroll container, Markdown, expansion, active text, and card layout. Prefer the same initial document and theme tokens on both surfaces. Keep viewport preferences local to each viewer. [Existing WebView wrapper](../apps/vision-client/SlopZooka/SlopZooka/CompanionWebView.swift)

Add a dedicated entry point to the existing esbuild pipeline and compile Tailwind to a static stylesheet. Give it separate output from the terminal and dashboard entry points. Use a small Markdown pipeline with raw HTML disabled, typed links, and no remote media fetched by the shell. Preserve completed item DOM while batching changes to the active item. Code highlighting, complex cards, previews, and older history load on demand. Use a native bridge call for artifact opens and context actions. Keep it narrow and generation-bound, accept messages only from the known document’s main frame, and pass structured arguments to JavaScript. The WebView should get neither upstream credentials nor a generic network proxy. [Browser build](../apps/mac-companion/scripts/build-web.mjs) · [Tailwind build](https://tailwindcss.com/docs/installation/tailwind-cli) · [WKWebView](https://developer.apple.com/documentation/webkit/wkwebview)

Bundle the production shell in the headset app and serve the same build from the Mac for web development and dashboard use. In the headset, start loading the local shell and opening the authenticated thread route in parallel. SwiftUI can show the native header and connection state immediately. Swift owns the data subscription through `CompanionClient`. It supplies one initial projection to the page when the bridge is ready and batches subsequent patches. If the document reloads, give it a fresh projection and watermark from the current subscription. If the route drops, leave the document and its scroll position in place while native networking reconnects. Use the existing browser asset build as the source of packaged resources and test the packaging path so the dashboard and installed app consume the same renderer build.

### Startup measurements and qualification

For a small macOS WKWebView smoke benchmark, I loaded the same synthetic HTML, CSS, and JS from a local file and a loopback HTTP server, alternating six fresh app processes in each mode. The start point was before WKWebView creation. The ready event was the script’s native bridge message. The first bridge application passed about 12 KB of synthetic text, built 20 DOM nodes, and forced layout.

| macOS probe | Local file | Loopback HTTP |
| --- | ---: | ---: |
| WebView create to script ready, median | 163 ms | 199 ms |
| WebView create to script ready, range | 156–242 ms | 137–207 ms |
| First bridge and forced layout, median | 2.3 ms | 2.8 ms |

The readiness ranges overlap. The benchmark omits Markdown, a real paired route, window presentation, and headset paint. Bundling’s concrete benefit is making renderer readiness independent of the Mac and radio, with fewer sequential steps before first text. On Vision Pro, measure tap to native chrome, document ready, first snapshot received, first visible text, and live subscription ready separately. Run cold launch, second window, route recovery, and WebKit process termination over Local Network and Direct. Test long history and a fast stream with two viewers before deciding if a single blank prewarmed WebView is worth its memory. Apple marks the process-pool configuration as deprecated, so treat any observed WebKit startup reuse as an implementation detail. [Apple process pool](https://developer.apple.com/documentation/webkit/wkwebviewconfiguration/processpool)

## What ships today

The Projects catalog spawns the configured Codex executable through a login shell and initializes a short-lived JSON-RPC process over stdio. It asks for up to 25 non-archived threads ordered by update time, accepts `cli`, `vscode`, `appServer`, and `exec` sources, drops the continuation cursor, and projects each result into ID, title, working directory, update time, and directory availability. It returns no turns or items. It caps subprocess concurrency, time, and stdout. Resume does a metadata read, checks and resolves the directory on the Mac, and requests a retained PTY running `codex resume <thread-id>`. The session service deduplicates resumption for the same thread and configured Codex scope. The native launcher opens that terminal via `WindowGateway`. [Catalog](../apps/mac-companion/src/codex-threads.ts) · [HTTP routes](../apps/mac-companion/src/codex-http.ts) · [Session ownership](../apps/mac-companion/src/sessions.ts)

The terminal path transports PTY output. The Mac’s headless xterm interprets terminal control sequences for screen checkpoints and replay. The WebView’s xterm renders the terminal and acknowledges output. A screen checkpoint retains a bounded amount of scrollback and contains no reliable boundaries for turns, answers, approvals, or cards. The thread timeline can share discovery, authentication, and route recovery with this path. It needs structured history and updates as its payload. [SlopZooka architecture](../docs/architecture.md#terminal-transport)

## Storage and labels

The following observations are from ChatGPT desktop `26.1117.31558`, its bundled Codex `0.171.0-alpha.13`, and the separately installed CLI `0.172.0`. The probes inspected schema, IDs in memory, field names, and aggregate counts. They issued catalog and history reads and did not resume threads or send messages.

| Surface | Observed backing and labels | Implication |
| --- | --- | --- |
| CLI, IDE, and older Codex desktop | Local session rollouts with `session_meta`, an index row in `state_5.sqlite`, and paginated history in `thread_history_1.sqlite` on this machine. The runtime `source` can be `cli` or `vscode` even when the originator is `codex-tui`. Older desktop examples used `source=vscode`, `originator=Codex Desktop`. | Runtime source describes an integration path. Product origin is a separate field. |
| Threads with desktop Work origin | 62 user-classified local rows used `source=vscode`, `originator=codex_work_desktop`, `thread_source=user`, and `history_mode=paginated`. In sampled installed desktop code, a local start path supplies the Work service name, and resume/fork code checks the stored originator for runtime overrides. | The originator is useful provenance. It cannot establish current execution mode, available tools, or the first-party sidebar category. |
| ChatGPT-backed catalog entries | The desktop’s in-app tools exposed a distinct `source=chatgpt` history feed. All 20 sampled entries returned `kind=chatgpt` and had no matching row in the local Codex thread index. A sample was readable through the in-app tool, and both standalone App Servers rejected a direct read of that same ID. | A separate backing source exists. The in-app tool’s projected turns establish first-party access, and its availability inside the app does not establish an external client API. |
| Local Codex-backed catalog entries | All 20 sampled desktop `source=codex` IDs matched local index rows, including 11 with the Work originator. Both App Server versions read and paged a Work-originated thread using the same calls as other local threads. | One local history adapter can serve both. The sampled app catalog groups those Work-originated threads under the local Codex backing kind. |

OpenAI documents local Work, hosted Work, and hosted Work with access to a connected local computer. In the last case, cloud history and approval to run a step against a local folder are separate. Work history stays separate from Codex history in the product, and cloud Work with local access does not appear in Codex history. The desktop catalog experiment did not distinguish ordinary hosted Chat from hosted Work within its ChatGPT sample, or establish what proprietary caches retain. [Projects and chats](https://learn.chatgpt.com/docs/projects) · [Work overview](https://learn.chatgpt.com/docs/enterprise/chatgpt-work-overview) · [Work admin FAQ](https://learn.chatgpt.com/docs/enterprise/work-admin-faq)

The rollout is a record of execution and replay. Sampled files interleaved `response_item`, `event_msg`, `turn_context`, and usage records, with some items represented at multiple layers. Archived rollouts can move, compaction changes the model context, and fork history can inherit an earlier rollout prefix. `state_5.sqlite` holds the catalog, while `thread_history_1.sqlite` projects turns, items, and realtime records with rollout positions. `session_index.jsonl` serves indexing, and the separate `history.jsonl` is not the paged thread store. A reader built on these files would have to own compatibility with format migrations, concurrent writes, duplicated representations, partial turns, inherited history, and index lag. App Server already handles that projection. [Thread metadata](https://github.com/openai/codex/blob/main/codex-rs/state/src/model/thread_metadata.rs) · [History projection](https://github.com/openai/codex/blob/main/codex-rs/app-server-protocol/src/protocol/thread_history.rs) · [Local thread store](https://github.com/openai/codex/blob/main/codex-rs/thread-store/src/local/mod.rs)

### History interface to use

- `thread/list` for paged discovery. The existing source-kind filter already admits Work-originated rows. The local probe returned 11 Work-originated rows in a 25-entry page with otherwise equivalent SlopZooka filters and indexed-only mode. Both versions rejected a nonempty `originators` filter with `-32602`. That filter is hosted-only in the generated schema. Use returned provenance for optional client filtering with a real continuation cursor. Prefer account-scoped visibility where supported and enforce the same scope on direct detail and attachment requests.
- `thread/read` with `includeTurns: false` for metadata. Use opaque upstream revisions or cursors only inside the Mac adapter. Treat `cwd` as an optional workspace association for presentation. A missing working folder blocks terminal resume but can still allow history review.
- `thread/turns/list` with `itemsView: "notLoaded"` for a bounded recent turn index, and `thread/items/list` by turn for its visible timeline. The latter returns entries with `turnId`, timestamps where available, and a nested `item`. Both tested binaries returned local history through this route. Older or incompatible providers should advertise a narrower capability.
- Generate bindings from the actual supported binaries and compare experimental and public schemas. In the live CLI probe, `deferOutput` was rejected without experimental negotiation and worked with it enabled. Small pages and a Mac-side byte budget are the baseline. Experimental deferral and item-by-ID hydration are optional optimizations. A single oversized item needs a defined fallback even when the page size is one.
- ChatGPT’s account export is a snapshot. The Enterprise and Edu Compliance Platform is an admin audit surface. The OpenAI Platform Conversations API persists API-created conversation state. None provides a verified, ordinary-user integration for live ChatGPT Work history, approvals, and artifact rendering. Keep hosted account history outside the initial provider contract implementation. Building a Work-style agent with the API would create a separate product history. [App Server](https://learn.chatgpt.com/docs/app-server) · [Export](https://help.openai.com/en/articles/7260999-exporting-your-chatgpt-history-and-data) · [Compliance Platform](https://help.openai.com/en/articles/9261474-compliance-api-for-enterprise-customers) · [API conversation state](https://developers.openai.com/api/docs/guides/conversation-state)

## From runtime items to a readable turn

The user-facing boundary exists in the structured message. `agentMessage.phase` can be `commentary`, `partial_answer`, or `final_answer`. Commentary belongs in the activity timeline and can be legible while the agent works. A partial answer is already part of the answer even if the agent works again afterwards. Give final text the main reading column. A turn can contain multiple answer blocks. For missing phase metadata, use the provider’s supported legacy behavior or a conservative completion fallback. The last message of a running turn can still be commentary. [Items and deltas](https://learn.chatgpt.com/docs/app-server#items)

Eight recent Work-originated histories had 576 commentary items and 248 final-answer items in the local projection. Eight recent CLI-origin histories also contained both. The Work-origin set included `delivery` and `questions` on some messages, along with structured tool results. Those fields describe presentation needs beyond a Markdown string. A persisted question and an outstanding request that accepts a response have different lifetimes. The latter needs a current action ID and capability.

The installed desktop bundles contain paged history hydration, an item/delta reducer, and separate presentation code for activity duration and MCP cards. They also parse at least one inline sentinel for a structured browser completion label. That marker appeared in Work-origin and CLI samples. Structured items, structured results, and text conventions coexist. The marker and parser are version-specific observations. Semantic blocks can preserve the presentation without reproducing the desktop text format. [Items and deltas](https://learn.chatgpt.com/docs/app-server#items) · [Plugin UI reference](https://developers.openai.com/plugins/reference)

| Presentation | Model for SlopZooka |
| --- | --- |
| Prompt and answer | Typed text, code, links, and resolved citations. Preserve original order and phase. Stream into the same item ID, then replace with the authoritative completed item. |
| Work activity | Commentary, allowed reasoning summaries, plans, searches, command summaries, file changes, and tool outcomes. Preserve ordering and timestamps. Use a disclosure with on-demand detail and keep raw reasoning, hidden instructions, and raw tool arguments outside the headset projection. |
| Delivered work | Typed image, file, diff, artifact, or external link with a display name, safe preview, and availability. Link to host-backed content by opaque reference. Local file paths, plugin resources, and signed URLs have distinct resolution rules. |
| Questions and approvals | A separately authorized action that names its thread, turn, request, and expiry. Keep unresolved requests visible even if activity is collapsed. Historical decisions render as receipts. |
| Third-party app UI | Map a known, versioned result to a first-party card where the provider supports it. For an unknown card, use a bounded summary or an open-in-provider action. Interactive MCP Apps require an isolated widget host and a narrowly scoped bridge if added later. |

MCP card metadata can include a descriptor resource URI and display preference, a tool result’s `structuredContent`, and widget-only `_meta`. A structured result alone does not identify a view or imply the original UI can be reconstructed. A full widget host would need resource fetching, permissions, isolation, action routing, host context, and lifecycle. Keep that boundary behind the card registry. First-party read-only cards can cover the most valuable output types first. [App Server MCP items](https://learn.chatgpt.com/docs/app-server#items) · [Plugin UI reference](https://developers.openai.com/plugins/reference)

## Ownership and wire contract

```mermaid
flowchart LR
    A["Local App Server"] --> B["Mac provider adapter"]
    B --> C["Versioned thread snapshots and updates"]
    C --> D["SwiftUI host and route"]
    D --> E["TypeScript turns, disclosures, and cards"]
    C --> I["Same renderer in Mac dashboard"]
    F["Mac session service and PTY"] --> G["Terminal frames and replay"]
    G --> H["Terminal WebView"]
```

Reuse the paired host, accepted origin, `CompanionClient`, and route-owned networking on both Local Network and Direct. Put the new JSON contract alongside the existing terminal protocol. The identity is the accepted host plus an opaque provider-scoped thread handle. Keep account and runtime routing on the Mac. Keep only the stable host and target identity in a thread window record. Extend the current layout schema, `WindowGateway`, and `WindowScene` in the same change. Use scene preferences for local zoom and disclosure state. Resolve restored windows through the gateway even when the launcher is absent. [Mac transport ownership](../docs/architecture.md#companion-transport) · [Window ownership](../AGENTS.md#window-architecture)

Keep the initial provider interface small. It needs a catalog page, a thread snapshot, older history pages, and a live subscription for companion-owned runs. Let per-thread capabilities describe live observation, compose, interrupt, approvals, and artifact resolution independently. Add a provider when one actually exists. On the Mac, decode upstream types, enforce visibility and size policy, and map provider-specific conventions into validated semantic items. In TypeScript, merge items into one store per rendered thread and derive grouping, styling, expansion, scroll, and accessibility from those items. An unknown type gets a safe summary where one exists.

### Snapshot, updates, and reconnect

1. Start with authenticated HTTP catalog and paged snapshots. Fetch the recent answer and activity summary first, retain opaque older-page cursors, and fetch expanded detail on demand. Opening a completed transcript should require no process launch beyond the reader.
2. For another process’s local thread, re-read the persisted tail while visible at a bounded cadence. Tail changes are durable observations. In a live probe of this active desktop thread, an independently spawned App Server returned `notLoaded` and projected the newest turn as `interrupted`. Treat external runtime state as unknown without evidence from its owner, and avoid rendering that projected interruption as an authoritative live failure.
3. When SlopZooka owns the structured App Server session, deliver live updates through one authenticated subscription on the existing route. Start with a snapshot carrying a stream generation and sequence watermark. Upsert turns and items, and coalesce text patches by stable item ID. Keep wire sequence independent of upstream history pagination. Replay bounded updates after reconnect if the generation still matches. On a gap, restart, or history replacement, refresh the snapshot while retaining the scene and scroll anchor. A late old-host or old-generation callback must not replace current content.
4. Attach to an existing desktop run only if a supported shared-runtime interface proves that attachment, live delivery, and authorization work in the intended configuration. The installed CLI exposes `app-server proxy` for an app-server control socket. A proxy transport by itself does not make the desktop’s managed plugins, approvals, subscriptions, or live session ownership available to SlopZooka. A renderer must never silently resume a thread just to show activity. [App Server lifecycle](https://learn.chatgpt.com/docs/app-server#threads)

### When writing becomes available

An explicit native continuation must select one execution owner for the thread. A terminal viewing or owning that thread, an attached desktop session, and a companion-owned App Server session are different states. Keep arbitration with the Mac and treat an external lock or unknown writer conservatively. A lost write reply requires reconciliation against the owner before retry. Correlate a request ID with its accepted turn or action, and bind steer and interrupt to the expected turn. Closing a window, losing focus, switching routes, or a sleeping headset only releases the viewer. PTY sessions remain owned by the existing session service.

Persisted transcript, live actions, and asset resolution need distinct permissions at the route boundary. Cap history pages, per-item content, media sizes, and outgoing queues. Resolve only approved attachment references associated with the thread. Keep upstream auth, raw results, and credentials on the Mac. Recheck account scope on history, subscriptions, and asset opens to prevent access after a workspace switch. Diagnostics should record latency, counts, and safe error codes, never prompt text or result bodies.

## Vision Pro storyboard

```text
Preparing the launch review

You       Turn the notes into a review deck and flag the open decisions.

◉ Working
  Read the launch notes
  Drafted the narrative
  Checking dates against the release plan…

             ↓ Once the turn completes

› Worked for 1m 42s

The release deck is ready. Review the rollout owner and launch date
on the final slide before sharing.

▤ Launch review
  8 slides                                      Open deck
```

Give the live turn a quiet activity rail with a small spinner and the latest useful milestone. Keep final prose in a comfortable reading column with larger type, generous leading, and cards placed where the result refers to them. A completed activity group becomes a single disclosure row. Leave a group expanded if someone opened it before completion, and hold the reader’s scroll position when they inspect older work. Let the newest turn follow output until the reader scrolls away. Keep approvals and required questions as full-width interactive rows. Use stable gaze targets, keyboard navigation, selectable answer text, VoiceOver labels, and reduced motion. Opening an artifact should feel like inspecting an object beside the conversation. It should use an existing supported preview or a separate gateway-managed scene with the same thread context.

## First vertical slice and acceptance

Ship **Threads** as a launcher destination, with **View threads** links from Projects and **Resume in Terminal** on compatible thread rows. Prove the live path in the same vertical slice from a companion-owned thread. Prioritize phased Markdown, collapsed activity, live commentary, and one working artifact card. Build the visual states from sanitized fixtures. Then start one turn through the Mac owner, open it on headset and dashboard, and reconnect a viewer midway through a message. Qualify local Work-origin and CLI history with the same renderer. Keep interactive approvals and control transfer behind verified runtime capabilities, and hosted history behind a supported history interface.

Cover opening history without resuming, a missing working folder, identical IDs on different hosts, current-account scope, unknown item/phase, multiple answer blocks, missing final answer, and oversized results. Exercise older pages during live updates, snapshots racing deltas, duplicate completion, dropped connections, route changes, stale approvals, and explicit close versus connection loss. Verify shared TypeScript/Swift fixtures, gateway restoration without the launcher, and absence of duplicate processes. Run the repo’s normal verification when implementing and validate gaze, scroll anchoring, disconnect recovery, and room-lock behavior on Vision Pro.

## Claude Code and provider boundaries

Claude Code’s TypeScript Agent SDK is a practical second provider. It can list local sessions, look up metadata, read message history without launching an agent, and fork stored history. `query()` owns a live CLI conversation and emits structured SDK events. With partial messages enabled, `stream_event` carries content-block deltas, while the final assistant message and result let the host reconcile text and settle the run. Streaming input, interrupt, and permission callbacks have their own SDK surfaces. The public integration is shaped around a local session and a live query handle. No public Claude Code API was verified for subscribing a third-party client to the full structured stream of an arbitrary already-running local CLI process. [Agent SDK TypeScript](https://code.claude.com/docs/en/agent-sdk/typescript) · [Sessions](https://code.claude.com/docs/en/agent-sdk/sessions) · [Streaming](https://code.claude.com/docs/en/agent-sdk/streaming-output)

I tested Claude Code `2.1.330` with Agent SDK `0.3.333`. The SDK read a real local session’s metadata and six user/assistant history entries. In a separate temporary home with a loopback model fixture, a single request yielded init, stream events, an assistant message, and a successful result, including two text deltas. The SDK then read the saved fixture history and forked it to a distinct ID. The fixture establishes our two basic integration paths. It did not qualify live attachment, real account authentication, tool approvals, or packaging.

### Native Claude Code and desktop storage

The official native updater moved the Mac’s standalone `claude` from `2.1.330` to `2.1.333`. The shell resolves `~/.local/bin/claude` to the latter arm64 Mach-O binary. The local history, synthetic streaming, and fork probes also passed after updating. The installed Claude Desktop app manages a separate copy of its Code runtime, observed here at `2.1.331`. [Native Claude Code installation](https://code.claude.com/docs/en/overview)

| Store | Verified content and use |
| --- | --- |
| `~/.claude/projects/<encoded-project>/<session-id>.jsonl` | Main local Claude Code transcript. Sampled records include user and assistant messages linked by UUID and parent UUID, content blocks for text and tools, timestamps, working directory, branch, CLI version, entrypoint, custom title, and permission-mode records. Some records carry private runtime context and tool data, so send a projection to the renderer. Read with the SDK rather than rebuilding transcript reconstruction. |
| `~/.claude/projects/<encoded-project>/<session-id>/` | Documented location for subagent transcripts, large tool output, and related task data. Treat these as independently bounded detail. |
| Per-project `sessions-index.json` and `~/.claude/history.jsonl` | Optional index and prompt history. This Mac had eight index files with 11 entries whose saved full paths no longer existed. Prompt history records had a display string, project, and timestamp. Neither supplies authoritative current session history. |
| `~/Library/Application Support/Claude/claude-code-sessions/<scope>/<scope>/local_<id>.json` | Desktop Code’s local metadata, including its own session ID, CLI session ID when assigned, title, title source, archive flag, working directories, model, effort, completed turn count, and activity and focus timestamps. Of four records, two had a CLI session ID and both resolved to ordinary transcripts with `entrypoint: claude-desktop`. The SDK listed and read both from their recorded directories. The other two records had no CLI session ID. |
| `~/Library/Application Support/Claude/local-agent-mode-sessions/` | Separate desktop agent-mode records. The five sampled records linked to adjacent audit JSONL and none joined the regular CLI transcript store by CLI ID. Keep this as a separate possible provider. The sample does not establish the full Cowork or cloud catalog. |

Use the installed native binary for terminal continuation. For the original desktop UI, `claude --desktop --resume <session-id>` is a documented handoff for eligible idle local sessions. The command takes the CLI session UUID, while Desktop metadata uses its own ID. It requires the supported Desktop and sign-in setup. Anthropic documents that it declines to move an already open or running session. The installed command exposes the flag, and the handoff was not exercised against a real conversation. [Claude application data](https://code.claude.com/docs/en/claude-directory) · [CLI reference](https://code.claude.com/docs/en/cli-reference) · [Desktop usage](https://code.claude.com/docs/en/desktop)

Ship the shared CLI/Desktop Code transcript catalog using the SDK’s read-only session functions. A versioned Desktop metadata reader could optionally enrich that catalog with titles, archive flags, and focus times, using `cliSessionId` for exact matches. Keep that enrichment optional and preserve a usable catalog when sidecars are absent. The sampled records expose useful sorting fields. They did not establish Desktop’s exact sidebar grouping, pin order, or hosted metadata. Also keep the distinction between observing a saved transcript and resuming it. Anthropic documents that two concurrent resumes can write to one transcript and cause messages to go missing on subsequent resume. [Manage sessions](https://code.claude.com/docs/en/sessions)

Claude also offers official Remote Control for keeping terminal, browser, and phone in sync. Its local agent view can list active sessions through `claude agents --json`. `claude attach` opens a background terminal session, and `claude logs` prints recent terminal output. Those are useful for presence or terminal affordances. The inventory and terminal output have different contracts from a structured event subscription. For a SlopZooka-owned structured run, configure the Agent SDK’s supported API-key or cloud-provider authentication. Anthropic’s CLI hosting and third-party product credential rules distinguish that integration from ordinary sign-in to the unmodified CLI. [Remote Control](https://code.claude.com/docs/en/remote-control) · [Agent view](https://code.claude.com/docs/en/agent-view) · [Authentication and credential rules](https://code.claude.com/docs/en/legal-and-compliance)

The community Claude Agent ACP adapter demonstrates another integration shape. It wraps the SDK in Agent Client Protocol and exposes session history, prompts, permissions, and streaming. ACP could later sit behind our provider boundary if it reduces the work of supporting additional agents. SlopZooka still needs its own paired viewer fan-out and launcher metadata. The adapter’s richer v2 interface is in preview. [Claude Agent ACP adapter](https://github.com/agentclientprotocol/claude-agent-acp)

Share the catalog, turn projection, action and capability model, Mac replay buffer, paired wire format, and TypeScript renderer. Keep acquisition and execution in separate provider adapters. Codex adapts App Server RPCs, explicit message phases, and turn/item IDs. Claude adapts SDK history plus content blocks keyed by message and block index, with tool results matched to their tool-use IDs. Claude’s streaming text can appear before tools and its output does not use Codex’s phase enum. Keep text visible while the answer boundary is uncertain. Classify blocks as activity or answer only when the provider can justify it, and keep provider-specific request decisions outside the shared renderer. The capability model should distinguish saved history, observed activity, subscribed live output, and control. Starting a second query is an execution action.

Use host and provider-scoped opaque IDs. Project grouping and provider are independent. A repo can have Codex, Claude Code, and terminal activity at once. Claude’s SDK returns `cwd`, branch, title, summary, tag, and last-modified metadata. Associate it with a SlopZooka workspace using canonical roots and the existing worktree context. Keep sessions unassigned when multiple project roots make the association ambiguous. Claude history uses SDK offset and limit parameters while Codex uses cursors. Adapt pagination inside each provider and preserve upstream ordering within a section.

## What sidebar data can carry over

| Data | Evidence from this Mac | Launcher behavior |
| --- | --- | --- |
| Local Codex pinned threads and ordered sections | `threadSection/list` returned the built-in Pinned section without experimental negotiation. A `thread/list` page ordered by `section_position` matched all 12 local pinned threads from the desktop tool in exactly the same order. The RPCs document named custom sections too. | Mirror the supported local sections and item order. Load pins separately from Recents so the ordinary page limit cannot hide them. |
| Local Codex projects and sorting | The experimental `project/list` returned 19 projects in both manual `position` order and `recencyAt` order, with different ordering. All 19 local desktop project entries matched by canonical root, and their identifiers differed from the App Server IDs in this sample. None of 50 recent App Server thread rows exposed a project ID, including 13 Work-originated entries. | Use App Server’s own project IDs and order. Render explicit membership when available. Use a uniquely matched local workspace when inferring it. Preserve multiple roots and a safe unassigned group. |
| Mixed ChatGPT and Codex sidebar | The in-app tools returned 12 Codex pins, two ChatGPT pins, a mixed ordered Pinned section containing project entries as well as threads, and one ChatGPT project alongside the 19 local projects. They returned section item keys and grouping and sorting preferences. This account sample used project grouping, manually ordered pins, and update-time order for chats and projects. | This establishes what the first-party app can see. The standalone App Server path suffices for the local subset. Exact mixed ordering, project pins, and first-party preference sync need an authorized sidebar provider before SlopZooka offers them. |

The desktop’s on-disk settings also contain keys for project order, pins, grouping, customization, and collapsed state. They are versioned application state with mixed treatment of local and hosted objects. Keep launchers usable through documented reads and capability detection. If a provider cannot supply a pin or ordering preference, let SlopZooka store its own preference in its own scope. A project’s membership, its order in Projects, and the ordering of chats within it are separate attributes. [App Server sections and thread sorting](https://learn.chatgpt.com/docs/app-server#threads) · [Project recency API change](https://github.com/openai/codex/pull/41223) · [ChatGPT projects and chats](https://learn.chatgpt.com/docs/projects)

## Launcher placement

The current top-level destinations are **Terminals**, **Projects**, and **Frontends**. Projects’ **Open with** picker chooses the CLI for opening a repository or workspace. The existing Codex threads section is embedded at the bottom of Projects, and choosing a row resumes the CLI inside a terminal. Keep **Open with** as the CLI picker. Add **Threads** between Terminals and Projects, and place provider choice inside **New thread**. That keeps browsing existing conversations independent of the user’s default tool for new terminals. [Launcher](../apps/vision-client/SlopZooka/SlopZooka/ContentView.swift) · [Launch profiles](../apps/vision-client/SlopZooka/SlopZooka/CompanionModels.swift)

```text
Terminals       Threads       Projects       Frontends

Search threads                     All providers     + New thread

Needs attention
  Launch review                  Codex       Approval needed
Active
  Fix scroll anchoring           Codex       Live
Pinned
  Transport recovery notes       Claude Code
Recent by project
  SlopZooka
    Cover reconnect races        Codex
    Check keyboard handoff       Claude Code
```

Use one row per thread in the default list. Give actionable and actively streaming items precedence, preserve upstream pin order among the remaining pins, and show a pin indicator on active pinned rows. Search across the current host’s threads and label the provider per row. A row tap opens or focuses its thread window through the existing gateway. The row menu can expose **Resume in Terminal**, **Fork thread**, and provider-specific open actions as available. **Watch live** is the state of opening a running row from another viewer. A detached detail window can offer **Browse threads** as a way back without permanently taking up transcript width.

Projects remains the place to find folders, repos, and worktrees. A project row’s **View threads** opens the same Threads destination scoped to that project, and **New thread** inherits the project until the user changes it. Keep navigation native and load the thread catalog when this destination needs it. The packaged WebView and typed update bridge belong in the detail window. Respect the launcher’s existing remembered destination and avoid opening a session on select, search, or restore.

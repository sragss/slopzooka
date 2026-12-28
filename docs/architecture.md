# Architecture

[Back to README](../README.md) · [Development](../CONTRIBUTING.md)

The Mac owns worktrees and terminal processes. The headset owns native presentation and input. The HTTP companion connects them; a separate local session service keeps terminals alive when the companion restarts.

## Dev deployments

[`scripts/roll-dev.mjs`](../scripts/roll-dev.mjs) owns the [Dev install](../CONTRIBUTING.md#run-the-companion).
A per-user lock serializes checkouts. A staged build UUID and the prior service
identity in `~/.slopzooka-dev/deployment/install.json` allow interrupted installs
to resume. The service owns PTYs. A coordinated Codex backend can outlive
the service. Dev stores its socket, PID, launch identity, paths, thread and
request IDs and fingerprints in private `worker-bindings` files before dispatch.
`CodexWorkers` checks the process and loaded thread on the original socket,
then uses its normal reconnect path to read native turns and queued deliveries.
Only the terminal view is recreated. An unverified backend stays unavailable.
Never infer a dead writer from a saved transcript.

Dev reserves agent launch and Codex send IDs with hashed files under
`send-receipts`. A repeat after a crash can read history or return a conflict.
Neither path sends input. These guarantees rely on stable request IDs and an
intact Dev home. Never persist task text, launch environments or credentials
in recovery records.

The scene adapter stamps restored references with the build ID. On the first
launch of a replacement, a single matching prior-build discard within 90 seconds
preserves the desired window. Explicit closes still go through WindowGateway.
A delayed OS discard alone cannot prove the user's intent. Verify placement and
close behavior on hardware before relying on this heuristic.

## Repo map

| Path                                                | Responsibility                                                                  |
| --------------------------------------------------- | ------------------------------------------------------------------------------- |
| [apps/shared](../apps/shared) | Native diagnostics, Mac file sink and shared SwiftUI shapes |
| [apps/mac-menu](../apps/mac-menu)                   | SwiftUI menu-bar app, companion supervision, pairing display, and login startup |
| [apps/mac-companion/src](../apps/mac-companion/src) | HTTP companion, session service, worktree management, and browser UI           |
| [apps/vision-client](../apps/vision-client)         | Native visionOS launcher, windows, WebViews, and speech input                   |
| [packages/protocol](../packages/protocol)           | Terminal messages, runtime validators, and the shared window-layout fixture     |
| [scripts](../scripts)                               | App packaging, native regression checks and the [visual lab](../CONTRIBUTING.md#visual-lab) |

### Corners

Use [AppCorners](../apps/shared/AppCorners.swift) in SwiftUI and the
[companion theme](../apps/mac-companion/src/companion-theme.css) in the browser.
Start with the 20-point surface for cards, rows and edge-to-edge previews.
Use 12 for compact details and 32 for large padded glass panels. Browser
controls can go down to 8 and Threads scales the radii with its text.

Reuse one shape for fills, strokes, clips, hit areas and hover. When an edge
meets its parent, follow that outline with `containerShape` and
`ConcentricRectangle`, or subtract the inset from the outer radius in CSS.
System glass supplies its own corners. Keep circles and capsules as such.

### Visual lab

The [lab CLI](../scripts/lab.mjs) and [MCP adapter](../scripts/lab-mcp.mjs)
share [command definitions and validation](../scripts/lab-commands.mjs).
The adapter calls the CLI for capture locks, measurements and comparisons,
then returns bounded inline previews. The [experiment store](../scripts/lab-experiments.mjs)
pins the original sweep and its fixture inputs, tracks review history per size
and stores actions and probes separately. [On-demand inspection](../scripts/lab-focus.mjs)
maps saved frames to preview crops. The simulator camera projection is only
a visual aid and plays no part in checks or gesture routing.
The [image comparator](../scripts/lab-compare.swift) measures full-size
frames before cropping previews. The [native benchmark](../scripts/lab-bench.mjs)
runs the CLI under the simulator lock with private source files and build
products. It checks the same mounted frame again after the timed capture.
With `--parity` it also compares the edited module with an independently
installed Xcode build of the same snapshot.

[Terminal Lab](../prototypes/terminal-controls) links the production
launcher, terminal and dictation views. The app and lab
mount [TerminalWindowSurface.swift](../apps/vision-client/SlopZooka/SlopZooka/TerminalWindowSurface.swift)
with the same title, controls, menu and status overlays. The app's
`TerminalWindowView` supplies WebKit content and gateway actions. The lab's
`LabTerminalWindow` supplies local content and offline callbacks. Its private LabSupport
framework owns scripted speech, terminal input and the [fixture catalogs](../prototypes/terminal-controls/LauncherLab)
that feed the production launcher state.

The [native runner](../scripts/lab-native.mjs) owns
the simulator and capture sequence. Its [reload planner](../scripts/lab-reload.mjs)
checks project inputs to choose a replay, a SwiftUI module for the active
surface or a full app launch. The Debug simulator caches view factories.
Each remount gets fresh state, a new request UUID and new geometry.
Host, framework and resource edits require a new process. The [reload tests](../scripts/lab-reload.test.mjs)
check the Swift source lists and compiler flags against the Xcode project.

The [spatial probe](../scripts/lab-probe.mjs) sends gaze and pinch directly to
this worktree’s simulator. The [Mac helper](../scripts/lab-spatial.swift)
keeps the private SimulatorKit ABI in a [host-only bridge](../scripts/lab-spatial.m).
The production app has no dependency on it. The
[hover check](../scripts/lab-hover.swift) compares the resting screenshot
with the highlight after the calibration pinch. A second pinch tests the
mounted SwiftUI controls. The lab observes tap positions, dictation state
and popover presentation without invoking the fast Cancel trigger.

The [Threads driver](../apps/vision-client/tests/ThreadRendererLab.swift) loads
the production web assets in Mac WebKit with the same local bridge fixture
as the renderer tests. The [sweep](../scripts/lab-sweep.mjs) selects extra
widths around layout changes. Both labs run without a live companion.

## Mac ownership

Paths below are relative to `apps/mac-companion/src`.

| File                                     | Responsibility                                                                                                                    |
| ---------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------- |
| `server.ts`                              | HTTP routes, authenticated WebSocket transport, discovery, and shutdown                                                           |
| `logger.ts` / `log-events.ts`             | Process diagnostics composition and portable scoped logging; component loggers have no storage API |
| `log-store.ts` / `diagnostics-http.ts`    | Per-process log rings, raw incident capture/export, and paired-client batch intake; future report tooling owns time filtering |
| `companion-transport.ts` / `transport-helper.ts` | Native ingress lifetime and bounded helper IPC; observations enter the process logger |
| `bonjour.ts`                             | Service registration through macOS DNS-SD; macOS owns hostname/address records, and a private pipe bounds registration to the HTTP companion lifetime |
| `sessions.ts`                            | `SessionManager`: PTYs, screen state, replay, resize ownership, and input deduplication; instantiated only by the session service |
| `session-service.ts`                     | Private service entry point, terminal dispatch, shutdown, and lock-protected socket/runtime cleanup                               |
| `session-service-client.ts`              | Connect-or-start, retained runtime installation, HTTP control, and bounded viewer relay; no session registry                      |
| `session-service-protocol.ts`            | Versioned local control contract                                                                                                  |
| `window-layout.ts`                       | Client-scoped desired window layouts, atomic persistence, and revision checking                                                   |
| `workspace.ts`                           | Git worktrees and worktree persistence                                                                                           |
| `bug-report.ts` / `bug-report-draft.ts` / `bug-report-http.ts` | Browser composition, explicit public draft projection, and bounded native review/submission; captures stay local |
| `github.ts`                              | Repo discovery/creation and fixed-destination bug issue submission through host credentials                                                                                  |
| `dashboard-address.ts`                   | Optional Portless dashboard alias, verified redirects, and localhost fallback                                                     |
| `frontend-discovery.ts`                  | Read-only Portless adapter, listener inventory, and bounded HTTP probes                                                           |
| `frontends.ts`                           | Unified frontend catalog, saved URLs, and preview gateways                                                                        |
| `project-frontends.ts`                   | Worktree frontend configuration and ownership matching                                                                           |
| `harness.ts`                             | Browser dashboard                                                                                                                 |
| `terminal.ts` / `terminal-connection.ts` | Browser terminal renderer, reconnect, and ordered rendering                                                                       |
| `terminal-performance.ts` | Payload-free input receipts and browser queue/parser/render timing summaries through the existing scoped logger |

[`scripts/build-mac-app.mjs`](../scripts/build-mac-app.mjs) packages the signed Mac app. [`build-session-runtime.mjs`](../apps/mac-companion/scripts/build-session-runtime.mjs) builds the retained terminal runtime using existing dependencies.

The companion connects to the existing session service or launches it under macOS's kernel-backed `lockf` utility. Local sockets live in a private user-owned directory, with no extra LAN listener or OS service registration. A versioned runtime under `SLOPZOOKA_HOME/session-runtimes` retains Node and native PTY helpers across app replacement. Only the service holding the lifetime lock prunes inactive runtimes at startup. Incompatible services are left running, and the Mac menu retains diagnostics and explicit restart controls. Logs share [`SLOPZOOKA_HOME/logs`](mac-companion.md#diagnostics). Each process owns its writer; diagnostics never own terminal lifetime or require another daemon. The session service reports its actual log path; a retained writer is never relocated implicitly. Older services keep their legacy log until explicitly restarted.

`git-worktrees.ts` reads Git’s worktree inventory once per common Git
directory and verifies linked registrations in both directions.
`worktree-registry.ts` combines those results with the managed index and
external display preferences. Index membership determines where labels
are saved, even for a shared worktree created from an external checkout.
Discovery never changes the index. The registry rechecks a checkout on
launch, resume and retry, even with a warm catalog. It accepts aliases
in parent directories but rejects a symlink replacing the checkout itself.
It excludes unavailable rows from frontend matching.

New managed rows save a fingerprint of the checkout path, Git directory,
common directory and registration. External rows use that same fingerprint
as their ID. Older rows retain their IDs and use the recorded clone,
registration links and creation time. The registry remembers the first
verified identity for the lifetime of the companion. Legacy folder-only
projects can still open a terminal but cannot create a Git worktree.

`worktree-launch.ts` on the Mac dashboard and `WindowGateway.swift` on
the headset keep one request ID per source, action and tool until a launch
succeeds. Shared checkout creation and the subsequent terminal or thread
launch use the same ID. A lost reply at either step can be retried without
creating a second checkout or process while the service retains the request.

`codex-worktrees.ts` isolates the Codex CLI, project discovery, versioned
ownership metadata and writer-lock checks. The companion
uses the CLI to fork a saved thread or start a native worktree in a PTY. A
terminal’s new workspace ID is published only after the recorded owner’s
writer lock matches that PTY’s process tree. A missing or unfamiliar owner
record leaves an ordinary Git row. No code writes Codex metadata or claims
an existing writer during discovery. Older retained services reject native
launches and keep running their existing terminals.

Managed worktree display names and stable default window labels live in the Mac worktree index, using its existing serialized mutations and atomic writes. `workspace.ts` enriches HTTP session summaries with repo/worktree context and defaults, including sessions from an older retained service. Unlinked terminal renames remain with `SessionManager` and use `names.ts` for validation. Linked Codex terminals use the saved thread name. Naming metadata does not own process or window lifetime. Worktree renames keep Git branches and worktree paths unchanged. Native naming uses one voice controller and gateway route for both targets. Metadata naming availability is independent of renderer readiness and terminal input focus; scene inactivity still pauses capture. The header uses the same diagonal geometry for divider lines, hit targets, and full-height hover fills, clipped once to its outer glass shape; a forced session refresh rejects pre-mutation replies and also works for windows tied to another accepted Mac.

## Terminal transport

The stream uses ordered cursors, a bounded replay buffer, and headless xterm screen checkpoints. Clients acknowledge output after rendering. Slow viewers receive a checkpoint when their replay history expires. The host bounds parser input with PTY pause/resume and bounds each viewer's outstanding output. Checkpoints retain 1,000 scrollback lines; they are not an archival transcript. The terminal serializer is experimental, so unusual terminal extensions still need device validation.

Native pinch-drag on the terminal body and the optional scrollback strip move
xterm's local normal-buffer viewport through the first-party WebView bridge. The
browser renderer owns the scroll position and signals when the body gesture is
eligible. See the [scrolling investigation](terminal-scrolling.md) for the input
paths, platform APIs, and alternatives.

Replay and outstanding output are bounded by both bytes and frame count. Pumping
starts at the next unsent cursor, independently of retained history length. The
browser combines consecutive queued output into bounded parser batches while
preserving checkpoint/control barriers and acknowledging only parsed cursors.
Optional `supportsInputAck` negotiation enables sampled `probeId` input receipts
after node-pty write submission. Receipts bypass the browser output queue; they
measure neither foreground-app consumption nor physical display. Browser timing
summaries and both Node processes' event-loop summaries use the existing bounded
diagnostics pipeline. See [terminal lag diagnostics](mac-companion.md#investigating-terminal-lag).

The session service detects BEL, OSC 9, and OSC 777 notifications through the same headless parser. Optional `notificationSequence` counters accompany output frames and attachment checkpoints so alert state survives replay eviction. `TerminalConnection` forwards advancing counters through the WebView bridge in wire order, independently of the terminal render queue; only rendered output advances output acknowledgements. `WindowGateway` owns per-window unread acknowledgements. Native foreground selection clears the indicator. Unchanged session/catalog polls and repeated scene observations do not publish window changes; preview recovery still runs on each catalog result. Scene identity metadata is written only when its encoded reference changes. Each terminal controller anchors its chime to its native scene using the player’s [scene-anchored spatial experience](https://developer.apple.com/documentation/audiotoolbox/spatializing-sound-from-a-uiscene). Reattachment restores unread state silently. Inactive scenes blur xterm so focus-aware programs receive DEC focus-out; attachment and write-ownership recovery resend the current focus report when the program enables DEC focus reporting.

The headset and standalone Dictation Lab share ProgressiveSpeech. SpeechCaptureController selects SpeechTranscriber when installed and keeps SFSpeechRecognizer for fallback. Only the legacy engine rotates every 50 seconds. The thread renderer ranks up to 40 vocabulary hints locally and passes them through the native window bridge. Only on-device requests receive hints. SpeechSpelling restores selected technical spellings locally before draft persistence.

Terminal and Codex thread dictation share a native hold-to-talk overlay and a controller-owned two-second cancellation window after final transcription. The centered draft lifts in front of its window, × cancels, and acknowledged delivery emits a click and border pulse. WindowGateway routes the same voice intent to terminal input or to a Codex turn using the active thread viewer. Recognition pauses and task rotation preserve the draft until release. A held microphone continues through a route outage. Disconnect or backgrounding cancels the countdown and preserves unsent text. TerminalVoiceController checkpoints recognized terminal and thread text in protected, backup-excluded app storage keyed by host, window and mode. Relaunch restores only paused drafts. Cancellation and delivery drain pending writes and remove the draft before a request can leave the headset. The standalone Voice Playground target references the same native voice sources and substitutes local delivery.

`SpeechCaptureWorker` serializes audio and speech-framework startup/teardown off the main actor. Cancellation invalidates a capture attempt immediately, including while hardware startup is blocked; late stop/finalize requests cannot affect a replacement attempt. Only value snapshots cross back to `SpeechCaptureController`. Audio levels are throttled before scheduling UI work and publish through a separate meter observed only by the listening waveform, keeping terminal scenes and transcript layout out of the frame-update path. All five bars measure adjacent slices of the newest 20 ms of audio rather than retaining older callbacks; capture adds no smoothing envelope. While listening, a display-paced timeline interpolates between measurements with a 12 ms attack and 40 ms release; new samples retarget from the current height without jumps. Reduce Motion uses the measurements directly without the animation timeline. Bounded timing summaries report actual audio I/O/tap buffering and UI handoff without recording audio or energy levels. The delivery click is prepared and played on its own serial queue, keeping audio setup off the main actor; delivery and feedback timings share the command ID.

Dictation carries a command ID. A retried request is deduplicated within the most recent 1,000 input commands for that session. IDs cannot be reused with different text.

`terminal-text-input.ts` handles committed hardware text when WebKit omits `keypress`. It observes xterm’s public `onKey` event to suppress duplicate `beforeinput` delivery, forwards through `Terminal.input` and the existing ownership-aware transport, and leaves composition events and screen-reader editing with xterm. Pending strokes clear on keyup, blur, and composition boundaries; listeners detach with the terminal document. Native key normalization supplies missing codes for named terminal keys and Control combinations, preserving modifiers while xterm owns sequence encoding.

## Vision client ownership

Paths below are relative to `apps/vision-client/SlopZooka/SlopZooka`.

| File                                                              | Responsibility                                                                                                                             |
| ----------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| `WindowGateway.swift`                                             | Window intent, session launch/end, content resolution, reload, and recovery; starts the shared client from any restored scene |
| `WindowPersistence.swift`                                         | Layout synchronization and the pending local outbox                                                                                        |
| `WindowScene.swift`                                               | Native scene actions and lifecycle; permanent discards record close intent, disconnect/background events update presence                   |
| `CompanionClient.swift`                                          | Mac discovery, accepted host identity, pairing, connection state, refresh lifetime, and typed native control requests                         |
| `LauncherState.swift`                                             | Shared repo browsing and launch state                                                                                                   |
| `CompanionWebView.swift`                                          | `TerminalSessionController` and the terminal WebView bridge                                                                                |
| `BugReportView.swift` / `BugReportState.swift` | Native voice composition and explicit review from the terminal menu; rejected reviews can be renewed, uncertain submissions cannot be retried |
| `TerminalVoiceController.swift` / `SpeechCaptureController.swift` | Shared terminal, naming, and local-composition voice state with one microphone owner                                                                                                   |

`CompanionClient.swift` owns discovery, accepted routes, pairing, connection state, and native HTTP requests. Any scene can start it through `WindowGateway`, independently of the launcher. Views observe the client; the gateway consumes session snapshots for window recovery. Control callers pass stable host IDs. Health/protocol checks accept a route, and route revisions reject late replies even when an address changes away and back. Replacement routes can refresh while an old request is stalled; network failures publish reconnecting state until a request succeeds.

Each Mac has one shared frontend catalog and poll, independent of session polling and other Macs. Launcher and worktree views read that catalog without local copies or timers. Concurrent reads coalesce; URL edits refresh the shared catalog and supersede older reads. Both poll types use the same client-lifetime loop.

Pairing credentials are keyed by host ID in Keychain. Separate trusted-origin bindings restrict where those credentials may be sent; a matching ID from unauthenticated discovery or health never authorizes a new origin. Successful legacy authentication migrates the existing origin credential. A new origin requires explicit pairing until an authenticated transport can establish route trust. Pairing uses the accepted route and saves credentials only while that selection is current.

The client's injected request exchange exercises the production routes, bodies, timeouts, authentication, and decoding in native checks. Response models contain only consumed fields and use standard JSON decoding; unused Mac metadata is ignored. Control and terminal content use a route-owned native transport described below. Arbitrary preview WebView networking remains separate and is available only on qualified Local Network routes. Window intent, persistence conflicts, and process lifetime stay with their existing owners.

`LauncherState` represents its mutually exclusive repo operations with one operation value. Worktree commands share their operation guard, error handling, and catalog refresh. Repo and worktree catalogs use `CatalogState<Value>` and one loader; loaded data is part of the state, with no separately maintained arrays or counts. Connection changes reset catalogs and cancel their shared parent task. The three catalogs load concurrently, independently of window recovery; connection and request identities reject superseded results.

`WindowGateway` owns pending launches. It allocates an ID before repo preparation and retains it by Mac, repo action and tool. Once the workspace is known, Repos, Worktrees and Threads can complete the same request. Success retires the entry for all three. The Mac checks the optional `requestId` in the Git queue and saves its signature with the worktree in the atomic index. Retries reuse the worktree and conflicting requests get HTTP 409. The terminal or thread service receives the same ID. See [launch retry verification](../verification/launch/README.md) for bounds.

`WindowGateway` keeps one ephemeral state record per window: stable reference, terminal or preview content, native presence, notifications, errors, and pending work. The record owns reload and unavailable-session cleanup, including invalidating pending renames. Its reload revision also versions preview resolution, replacing a separate refresh list. Newer resolutions replace cancelled work immediately and reject late results and cleanup; the current payload remains available during reload. Durable intent remains solely in `WindowPersistence`.

New window kinds and lifecycle behavior extend the existing gateway and persistence path. Persist stable content identifiers; resolve URLs, tokens, and trust material when needed. visionOS owns physical placement. See [AGENTS.md](../AGENTS.md) for the full window invariants.

## Companion transport

`CompanionClient` owns selected method and accepted identity; `CompanionTransportRoute` owns one ephemeral loopback origin, URLSession, and native streams. With transport-v1 companions, native APIs and the terminal WebView (including its assets and WebSocket) use this origin, retaining the existing xterm connection state machine. Older companions keep their LAN origin so preview certificate names remain compatible; their control URLSession is still route-owned. Local Network forwards to the existing Mac HTTP listener. Direct uses certificate-authenticated TLS 1.3 and the native peer ingress. Loopback credentials are in memory, revoked on retirement, and never stored as trusted Keychain origins or window URLs.

`packages/transport/NativeStream.swift` supplies bounded, independently backpressured byte streams for both apps. Its mutable state is confined to one dispatch queue, explicitly separate from the UI's main actor. `apps/mac-companion/src/companion-transport.ts` owns the optional native helper's lifetime, private backend ingress, TLS identity, retries and renewal; `native/TransportHost.swift` owns peer-aware listening and per-socket interface admission. It forwards to existing handlers and never owns sessions or reimplements domain APIs. The helper requires macOS 15+ for memory-only TLS identity import. Packaged and development builds include it; absent/unavailable helpers leave Local Network functional.

Control, pairing, and diagnostics delivery share `CompanionClient.send` and the explicit route's `exchange`; retired routes reject further sends. The static origin map supplies only WebView credential bindings and never selects a URLSession. Request tracing stays above delivery, so diagnostics uploads do not trace themselves.

Native byte streams expose one metadata callback, not a logging subsystem. Headset observations enter injected `AppLog`; helper observations cross bounded, versioned stdout frames and enter the companion's scoped `transport` logger. Listener lifetime, helper recovery, method changes, the first admitted peer interface, and first failures per finite stream stage are logged; successful channels and repeated failures are summarized on listener retirement. No per-packet events or payloads. Waiting byte channels fail to their existing request/WebSocket owner, which decides whether a retry is safe. EOF from either endpoint ends a fixed HTTP/WebSocket channel after forwarding final bytes; both native connections are released. Independent half-close tunnels are outside this adapter’s contract. HTTP and terminal upgrade diagnostics attribute the actual accepting ingress.

Manual method changes retire documents and old requests before connecting again. `WindowGateway` clears live payloads while preserving scene and desired-layout identities. `presentation.ts` supplies a per-request availability result to frontend catalogs and enforces the same result on Open. It uses the accepting ingress, not caller-supplied route claims. An old frontend's `transport: direct` means a direct URL and does not mean a peer connection. The initial peer route disables arbitrary web previews. The gateway also consults this catalog capability during restoration: known unavailable content keeps its window intent and reason without repeatedly calling Open; later availability allows resolution. Optional missing availability fields retain known legacy Local Network behavior.

Direct's CA is learned only over an already authenticated Local Network route and stored against host identity. A matching discovery ID never grants credentials to an unverified peer. No silent cross-method fallback, generic arbitrary-port proxy, second terminal protocol, new window persistence owner, or media multiplexing through JSON is introduced. The [physical acceptance results](../.plans/2026-11-10-transport-device-results.md) establish AWDL admission and headset terminal use after a listener fix, and record a historical recovery-log discrepancy. The [local recovery follow-up](../.plans/2026-11-10-transport-recovery-followup.md) reproduces and fixes an EOF stall with two real WKWebViews. A [later headset rerun](../.plans/2026-11-10-native-preview-device-results.md#direct-recovery-functional-pass-bounded-idle-recovery-not-established) confirmed fresh input in both terminals after a helper restart without a method toggle; focus-related reconnect flashes leave unattended recovery timing unqualified. Travel, sleep/wake, media throughput, and bounded recovery for every window remain separate qualification.

## Threads

`codex-threads.ts` owns bounded Codex App Server readers for saved history,
search, and excerpts. `thread-http.ts` projects those reads and local Claude
Code Agent SDK history into the shared types in
`packages/protocol/src/threads.ts`. Codex and Claude own their storage
formats. The older Codex metadata routes retain compatibility with existing
clients. Terminal resume revalidates the thread and original folder on the Mac,
then uses the existing session service to reuse a running resume for the same
provider, thread, and CLI configuration. Nested folders keep their original working directory
and share the enclosing checkout’s ID. Folders outside the catalog use a stable
directory-derived worktree ID without creating a Git worktree record. Their
shell requests resolve through the existing service-owned session. Codex
terminal resumes on the headset keep the pairing-bound preview registration
used by normal terminal launches.

`codex-live.ts` owns a single App Server connection and a bounded live projection
in the retained session service. The launcher’s **Running** tab reads retained
PTYs and attached Codex writers from the existing session snapshot. Selecting
a row opens its stable target through the window gateway. Sending from a saved
thread acquires the Codex writer when available. An external writer conflict
leaves the draft available for retry or branching. Both viewers share the
retained writer. Only the local turn controls busy state and interrupts. Explicit terminal resumes already carry their
thread ID. A fresh CLI's launch record has none, so after Codex refuses a writer
attachment, the retained service can check whether the thread's lock descriptor
belongs to one of its PTY process trees. Codex remains the authority on whether
writing is allowed. Terminal attribution requires an unambiguous process
match. An older retained service keeps its existing
behavior until restarted. The service serializes launch and send intent, owns
upstream approvals, and reconciles completed items over deltas. It validates
interrupts against the running turn ID. A versioned snapshot includes typed
commentary, tool activity, unfinished answer text, and pending approvals. Viewers send the last
revision in an authenticated HTTP long poll. A response can carry the latest
snapshot or indicate that no update arrived. A viewer that disconnects releases
its poll, and the runtime has an independent lifetime. The same paired HTTP
routing works over Local Network and Direct. Updates and controls do not go
through the terminal stream or a second LAN listener.

The same poll falls back to `saved-codex.ts` when no local writer is attached.
It checks file metadata from the path supplied by Codex before requesting turns,
coalesces concurrent reads, and returns a new revision only for a changed snapshot.
An absent path falls back to a timed refresh. The Mac keeps one idle read-only
process for up to 15 seconds. Nothing tails or parses the transcript.
A separate App Server can report an unfinished turn as interrupted. Recent writes
with no answer or duration allow up to 30 seconds of inferred activity after the
last write. Long pauses may temporarily look interrupted. This affects only
presentation. Both sources use the same timeline, keyed rows and animation rules.

The Codex App Server owns the name. `codex-names.ts` projects `thread.name`
or an unpersisted prompt preview, coalesces metadata reads for five seconds
and confirms `thread/name/set` with a readback. A rename never calls resume
or replays a mutation. The companion resolves session names at the HTTP
boundary so retained PTYs cannot override Desktop edits. A title digest in
each viewer’s revision exposes metadata-only changes without touching a
writer, transcript or layout. A headset editor sends its expected thread ID
and a mismatched terminal binding rejects the write.

The Mac menu requests `headset-handoff.ts` through the private desktop pipe
only while open. `WindowLayoutStore` records Mac receipt times for opens,
focus and accepted headset actions alongside each client's layout. The times
do not change its revision or leave the Mac. Closing a window removes its
timestamp. The menu joins desired targets to the current service snapshot
and reads saved titles without subscribing. It fills up to six places from
the newest candidates, skipping missing chats in up to four batches of six.
An open request rechecks the exact selected IDs across the current layout,
so a later focus event cannot change the selection. Only the private handoff
query asks for outstanding approval or question flags. It never sends the
contents of those requests or extends a writer’s lifetime. The session service can associate
a CLI with a single observed writer descriptor in its process tree and Codex home.
A newly observed chat takes precedence for naming after a switch. The original
launch ID remains available for retry deduplication.
Ambiguous terminals retain their own session ID. Session listings reuse a
five-second sample. Menu actions and renames request a fresh one. Service
health checks skip this inspection.

Six tabs can exhaust both saved-history readers and the browser's HTTP/1.1
connections. Up to eight saved reads can wait three seconds for one of four
readers. The companion allows three browser polls to block on a live update.
Additional polls check the current revision immediately, leaving connections
available for input. Native viewers use a separate connection pool.
Browser tab icons use existing snapshots and terminal notification events.
They require no extra subscription. Hidden terminal tabs resolve their
initial session title and defer routine title refreshes until visible.

Clicks check the service instance and current targets again. Each browser
link redeems an origin-bound, single-use dashboard ticket before navigating
to the server-selected chat or terminal. **Move to Codex** is an explicit
private service operation bound to an idle run revision. It rejects racing
turns and waits for `thread/closed` after unsubscribing before returning a
Desktop link. It never calls End Session. The deep link requests navigation
only. A different app can still acquire the writer during the switch.

The dashboard serves the Threads renderer and the headset bundles those same
generated assets. `ThreadWindowView.swift` binds the document to its
gateway-resolved thread and bridges a small set of typed requests to
`CompanionClient`. The web document does not hold pairing credentials. Window
layouts store the host and stable provider/thread identity. Switching routes
lets the existing client resolve the accepted transport, while TypeScript
retains scroll and disclosure state.

Thread activity carries typed icon references derived from connector IDs or
public web hosts. The transcript and Sources panel share an icon renderer.
Both devices resolve those references through the paired companion, which
reads app branding from App Server and looks up public-site favicons by domain.
The companion caches bounded downloads. The transcript can render before its
icons arrive, using built-in glyphs for tool categories. The projection keeps
Codex's running-summary labels as timeline markers. The renderer groups
following activity under those labels, using a current plan step when a live
turn has yet to publish a summary. History reads request full items on a
separate App Server reader so their labels survive reattachment.

MCP icon references
identify the server and tool. The companion discovers branding on a short-lived
App Server reader, independent of live turn execution, and prefers tool icons
over server icons for each theme. It accepts bounded inline images and HTTPS
images from the configured server origin or an existing trusted asset host.

On visionOS, the thread ornament gets its title from authenticated snapshots
through `WindowGateway`. The gateway rejects stale viewer IDs and late title
updates after a rename. Codex titles in chat and linked terminal ornaments
share a voice-only button. It starts the same SpeechTranscriber capture as
dictation, with pause-to-save and the current chat’s vocabulary hints when
available. The WebKit document hides its browser header and owns the Details
panel. The ornament toggles that panel and shows the reported connection and
panel state. The thread window is bound to one identity and the launcher
opens other threads through the gateway. Each native viewer observes
approval IDs from the same authenticated snapshots it gives the transcript. The
first snapshot establishes a silent baseline. New IDs update the ornament and
can play the shared scene-anchored window chime when enabled.
Thread approvals and terminal notifications render the same native attention
border. Each view drives it from its own alert state.

The launcher publishes repository names and the stable Mac ID to an App Group
file for the Project Shortcut widget. The extension reads that file to populate
the picker. Tapping the widget routes a host-scoped repository link to Projects
in the launcher. Any workspace launch still follows the normal gateway path.

The thread renderer loads math, syntax highlighting, and diagrams only when a
message needs them. The Mac renders PDF pages with its bundled Core Graphics
helper and sends the same page images to both clients. `thread-artifacts.ts` scopes local resolution
to the owning chat's generated outputs and visualization directory. The
authenticated thread API returns bounded media, file data, and spreadsheet
drafts. Browser HTML previews use short-lived authenticated document URLs.
The headset serves the same prepared HTML through a window-local WebKit URL
scheme handler. Both use an opaque-origin script sandbox with a separate
content policy. Only the bundled transcript can invoke the native request
bridge.

## Native diagnostics

`apps/shared/Diagnostics.swift` owns the scoped `AppLog` facade, recent-entry ring, and bounded native outbox. `apps/shared/NativeLogFile.swift` is the serial Mac file writer; fresh segments avoid tail repair, with pruning only when opening a segment. Only the debug panel observes its published recent-entry ring; routing and delivery state do not publish changes. `CompanionClient` uploads host-scoped batches through existing pairing credentials; first-party terminal WebViews forward events through a validated main-frame bridge. Both native targets compile the shared runtime directly, without depending on another application’s source folder. Diagnostics use an additive versioned envelope and a shared fixture in `packages/protocol`, independently of the terminal protocol version.

## Design history

The [original product brief](archive/PLAN.md) and [v0 implementation plan](archive/EXEC_PLAN.md) record early decisions and superseded terminology. They are historical context. Current behavior is documented here and in the usage guides; feature-specific plans live in [`.plans`](../.plans).

## Native window previews

Experimental window capture reuses the frontend catalog, authenticated companion
route, Preview scene, `WindowGateway`, and existing layout schema. A preview stores
an observed source ID; URLs, pairing credentials, media tickets, and geometry never
enter its durable layout record. Native reload retires the old viewer before
resolving fresh content. `WindowScene` owns aspect requests and per-scene geometry
preferences, independently of encoded pixel resolution.

`window-previews.ts` owns a narrowly signed native capture child and its bounded
control IPC. `WindowHost.swift` enumerates sources and grants short-lived, single-use
loopback tickets. `WindowCaptureViewer.swift` captures ScreenCaptureKit output and
hardware H.264 for each independent viewer. It never launches/quits source apps,
injects input, or owns PTYs. Provider restart invalidates source IDs rather than
matching by title. Closing the last viewer releases that viewer's capture resources.
The current implementation has one capture/encoder per viewer, capped at eight;
hardware capacity at that limit is not qualified.

The default frontend catalog probes Screen Recording without requesting access.
The permission command runs only on explicit user action and leaves the provider
responsive while macOS handles the prompt. A request or Settings acknowledgment
does not grant capture. The next catalog reads actual capture availability.

Control replies use the existing HTTP authentication. One fixed HTTP upgrade
forwards opaque binary media between the accepted route and native provider, using
Node stream backpressure; it is not an arbitrary-port proxy or JSON video path.
`packages/media` supplies the bounded versioned packet parser, frame-credit and
keyframe rules, VideoToolbox adapter, and native receiver. Each viewer permits two
outstanding frames and a one-second ACK/encode deadline. Waiting/idle heartbeats
receive separate acknowledgements, which cannot grant frame credit; silent viewers
are closed after two seconds even when the source is static. Receiver enqueue acknowledgements
are not proof of physical display. A stalled renderer drops its old connection
instead of replaying a backlog. Native flow control stays separate from terminal
flow control. Native video uses this same route on Local Network and Direct: the catalog and
Open depend on capture state, not connection method. The peer ingress forwards
the same authenticated binary upgrade; no separate media transport or endpoint
is introduced. A [physical check](../.plans/2026-11-10-direct-native-video-results.md) passed two
Direct streams, real terminal input, app restart and LAN return. Capacity, travel,
sleep/wake and measured display latency remain unqualified.

The provider emits bounded lifecycle summaries into the companion's existing
`window-previews` logger. No image data, window titles, user input, or media tickets
are logged. `NativePreviewModel` owns only its live receiver/decoder and three bounded
reconnect attempts. Route retirement cancels its channels. Source/permission failure
requires the displayed repair action; it does not create another window registry or
restart policy for the source application.

Native capture provider callbacks run outside request-local log context because
the provider outlives its first catalog call. Bridge open/close events carry the
actual accepting route and a connection ID through the same injected logger.
Provider media summaries remain route-neutral; they must not inherit the route
of whichever request happened to start the child.

### Terminal preview intent adapter

`preview-control.ts` is a stateless adapter over the authenticated frontend catalog
and client-scoped window-layout API. `preview-mcp.ts` exposes its four operations
through SDK stdio. Explicit local companion identity, pairing credential and headset
client binding stay in a private operator configuration; model arguments contain
only observed source IDs, preview IDs and names. Automatic terminal launch-context
provisioning remains a later integration step.

Remote close is reconciled only after successful `WindowPersistence` synchronization,
using the fetched layout plus pending local intent. `WindowGateway` retires payloads,
cancels resolves and asks `WindowScene` to dismiss; failed reads and disconnects never
imply close. A close observed while no scene can present is delivered when a presenter
attaches. Optional window `name` metadata participates in persistence equality, while
`WindowReference` hashing/equality uses stable host/content identity so archived scenes
with old labels cannot discard renamed replacements. Names render through gateway
state without changing the video reload revision.

Preview MCP is user-requested, not an automatic preview policy. Availability uses
short-lived per-client challenges inside the existing window-layout route owner.
The next normal layout response carries the challenge; WindowPersistence asks the
gateway's current presenter state and replies through CompanionClient. A matching
response completes the pending check; timeout, stale IDs, and other clients do not.
Checks are coalesced per client and bounded to 64 outstanding clients; readiness is
never cached or persisted. The adapter checks again immediately before each CAS
write and does not enqueue offline intent. Readiness is not a visibility receipt.

## Experimental coordinator

`coordinator.ts` hosts an opt-in ephemeral Pi conversation inside the existing HTTP
companion. Authenticated `coordinator-http.ts` routes capture a headset client and
destination. Worktree creation/naming and window intent reuse existing owners;
`preview-control.ts` can present an existing terminal through the same readiness
and layout boundary. The headset's compact voice utility scene owns only display state. Gateway-owned
`CoordinatorState` holds ephemeral context and responses. `WindowGateway` routes
its open/reveal intent; `WindowScene` uses a constant scene value for singleton
presentation, following the launcher utility pattern. It is not a fake terminal
or another durable layout registry. The existing microphone/hold controller routes
an explicit coordinator command destination to the same API, preserving command
IDs and context through retries; terminal input retains its separate destination.

The retained session service owns `codex-workers.ts`: a private app-server and
ordinary remote TUI for each new coordinated Codex thread. `codex-rpc.ts` adapts
native queue/steer/interrupt and approvals without terminal prompt injection.
HTTP restarts discard Pi history but keep these workers and PTYs. Explicit
session end closes the owned backend. The optional `installed-cua.ts` adapter
uses the installed native runtime and its live guidance; it provides no delegated
browser authority. See [usage and experimental limits](coordinator.md).


Coordinator conversation history is ephemeral Mac-owned presentation data, bounded
by the existing request limit. One entry per request ID owns the captured target,
coordinator reply and delivery correlations. The same entry confirms retries.
Worker snapshots are read when projecting status. The headset holds only an uncertain
pending submission locally. Model tool-history compaction carries earlier exchange
excerpts forward. This is not a durable job scheduler or another window registry.
Coordinator window context reads the existing client-partitioned layout and joins
session/source metadata; it must distinguish desired content windows from Mac
capture sources and physical scene visibility. Terminal naming uses the session
service; native preview naming uses the existing revision-checked layout adapter.
Foreground terminal notification acknowledgement uses the existing scene observation
at `WindowGateway.observe`; it never writes layout or terminal process intent.

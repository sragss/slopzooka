# Repository guidance

SlopZooka is a macOS companion and visionOS client for spatial coding. For a
first boot, follow the [Mac-only quickstart](README.md#mac-only-quickstart) and
verify `/health` before asking for credentials or headset setup. Read
[CONTRIBUTING.md](CONTRIBUTING.md) for development and verification, and
[docs/architecture.md](docs/architecture.md) for the source map and ownership.
Historical plans in `docs/archive` are context, not current requirements.

## Working conventions

- [Roll Dev](CONTRIBUTING.md#run-the-companion) with `pnpm dev:roll` from any worktree.
  Use `--mac` for Mac-only checks. Use physical devices only on explicit request.
  Keep one slopzooka and one slopzooka-dev. Never install per-branch copies,
  reuse Prod for development, or restart the session service during a roll.
  On interruption rerun the same command. Never replay uncertain agent input.
  Check for **Ask SlopZooka configured** on every roll (`devAsk: configured`
  in Dev health). Dev automatically selects the private development profile
  unless overridden. If unavailable, report the warning and follow
  [Ask setup](docs/coordinator.md#dev-rolls). Never copy a key from Prod,
  print credentials, send a test prompt or restart the service to pass this check.

- Keep process and workspace ownership on the Mac. Headset views request intent
  and render state; terminal processes belong to the session service.
- Use the standalone [Terminal Controls Lab](prototypes/terminal-controls/AGENTS.md)
  to try launcher and headset terminal UX changes before integrating them.
- Use the [shared corner shapes](docs/architecture.md#corners) for both visible
  surfaces and their hover and hit areas.
- Edit browser sources in `apps/mac-companion/src`, then regenerate the checked-in
  assets with `pnpm build:harness`. Do not hand-edit bundled JavaScript.
- Start Threads rendering work on the Mac. Use the visual lab for the cases
  below and the [dashboard](CONTRIBUTING.md#debug-threads-rendering) for other
  content, dashboard navigation, artifacts and live data.
- Keep shared protocol changes compatible with the Swift client and update the
  relevant regression coverage and fixtures.
- Update the relevant usage guide for user-facing changes.
- Keep the README concise and user-facing: the product pitch, a short setup path,
  and links. Use plain, fun language with a touch of sarcasm. Put detailed usage
  in the relevant guide, development commands in CONTRIBUTING, and ownership rules here.

## Visual iteration

Use the local `slopzooka_lab` MCP tools. If unavailable, run the CLI from the
repo root. For one-off visual issues, [compose a temporary fixture](CONTRIBUTING.md#on-demand-inspection).
Avoid permanent presets or pixel tests for individual styling details.

- [Launcher](CONTRIBUTING.md#native-launcher) — start with `launcher.repos` or the affected tab.
- [Dictation and reloads](CONTRIBUTING.md#terminal-dictation) — try `terminal.voice-long`,
  the submit captures or `terminal.recovery`.
- [Threads in WebKit](CONTRIBUTING.md#threads-question-cards) — use
  `threads.pending-question` or `threads.question-retry`. Check suspect widths explicitly.

1. **Before editing**, pin a sweep with `lab_start` or
   `pnpm lab start voice terminal --voice countdown --progress 1 --sweep --focus countdown`.
   Keep the simulator warm. Use `--voice submit --focus submitPulse` for the window border.
2. For native edits, use `lab_review` with `{"experiment":"voice","size":"compact"}`
   or `pnpm lab review voice --size compact --check`. Focus on the affected size.
   **Before handoff**, omit the size to verify the entire sweep against the original
   baseline. Use full reviews for Threads. Inspect findings and images relevant to the change.
   Use `lab_inspect` to list targets or zoom saved
   images without a rerun. Reserve `--corners` for new or changed shapes, clipping,
   or suspected outline alignment issues. Skip it for routine reviews.
3. For an active draft, exercise Cancel with `lab_cancel`. For hit targets or the
   actions menu, run [background probes](CONTRIBUTING.md#simulator-gaze-and-pinch-probes)
   one at a time with `lab_probe`. Inspect hover and post-pinch together. Leave
   Mac focus and the cursor untouched. Check real speech, comfort and placement on device.
4. Report coverage and open findings. Use `lab_stop` or `pnpm lab stop` after native work.
   Reuse experiments while editing. At handoff, finish your scratch runs with
   `lab_finish` or `pnpm lab finish <name>`. Keep shared evidence at stable paths.
   Never trim another task's baselines or linked images based on age alone.

For lab performance changes, [run the benchmark](CONTRIBUTING.md#benchmark-the-native-lab)
before and after. Require matching late frames and `pnpm lab bench --parity`
against installed builds when changing hot reload or capture timing.

## Logging

Use the existing scoped logger: Node components receive
`diagnostics.logger("component")`, browser components use `browserLog("component")`,
and native components use `AppLog("component")`. Bind stable IDs with `child` and
record named events with structured metadata. Components do not own log storage;
keep writer setup at process bootstrap and preserve the bounded diagnostics pipeline.
Never log raw input, transcripts, credentials, request bodies, or environment dumps.
Summarize high-volume traffic. See [Logging](CONTRIBUTING.md#logging) for error
handling, correlation, and incident-capture privacy rules.

## Window architecture

Route all terminal/preview window lifecycle decisions through `WindowGateway.swift`.
It is the sole gateway for opening, closing, content reload, session launch/end,
payload resolution, and restoration. Views request intent and render its state;
they must not register payloads, construct gateway URLs, or maintain another list
of windows. Keep native `openWindow` / `dismissWindow` calls in `WindowScene.swift`.

Persistence has one owner on each side:

- `apps/mac-companion/src/window-layout.ts` owns durable desired window layouts,
  partitioned by the existing client ID. Saves are atomic and revision checked.
- `WindowPersistence.swift` synchronizes that layout and persists only pending
  local changes until acknowledged. Rebase pending intent after conflicts; never
  replace a fetched layout with an old local snapshot.
- `WindowScene.swift` adapts native scene presence and permanent discard events.
  Disconnect, background, focus loss, and `onDisappear` are observations, not close
  commands. System-restored windows resolve through the same gateway as new ones.

Persist stable host/content identifiers. Resolve URLs, gateway tokens, and trust
material when needed; never put them in window records. Physical placement belongs
to visionOS. Per-scene view preferences can use `SceneStorage`. PTY lifetime remains
independent of windows and belongs to `SessionManager` on the Mac.

For new window kinds or lifecycle behavior, extend this boundary and its schema
rather than adding a parallel persistence or routing mechanism. Keep the TypeScript
and Swift window schemas compatible. Preserve scene IDs and values when possible.

## Verification

Verify changes with `pnpm lint`, `pnpm test:vision-state`, `pnpm test:lab`, `pnpm typecheck`,
`pnpm test`, `pnpm test:terminal-keyboard`, `pnpm format:check`, `pnpm build:harness`, and a
visionOS simulator build as documented in [CONTRIBUTING.md](CONTRIBUTING.md#verify).
Window persistence tests must cover late replies, explicit close versus disconnect,
recovery without the launcher, and avoiding duplicate process creation.
Real-device validation is needed for placement across Xcode installs and system
close/room-lock behavior; simulator compilation does not establish those guarantees.

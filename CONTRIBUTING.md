# Development

[Back to README](README.md) · [Architecture](docs/architecture.md) · [Agent guidance](AGENTS.md)

## Prerequisites

Use macOS, Node.js 22+, pnpm 10.28.0 (pinned in `package.json`), and Xcode.
Install the visionOS SDK for headset builds. CI uses Xcode 26.3 (Swift 6.2),
and local development also supports Xcode 27.2 (Swift 6.4). Native checks
require Xcode command-line tools. HTTPS fixtures require `openssl`. See the
[Mac-only quickstart](README.md#mac-only-quickstart) for boot and
[optional integrations](docs/mac-companion.md#optional-integrations) for credentials.

```sh
pnpm install
pnpm setup:swiftlint
```

`setup:swiftlint` downloads the pinned macOS SwiftLint release into the ignored
`.build/swiftlint` directory and verifies its SHA-256 checksum. Run it again after
updating the version in `.swiftlint.yml` and the archive checksum in
`scripts/install-swiftlint.mjs`. TypeScript lint dependencies are pinned in
`package.json` and `pnpm-lock.yaml`.

## Run the companion

From the root of any worktree, run one command.

```sh
pnpm dev:roll
```

This builds the current checkout, including local edits, and replaces the same
**SlopZooka Dev** Mac app and visionOS simulator app. Install a visionOS runtime
in Xcode first. Open Simulator and select **SlopZooka Dev** to see the launcher.
Use the **DEV** menu on the Mac to open the dashboard or get the pairing code.
Pair once over Local Network. Look for the orange DEV badge in every Dev window.

| | slopzooka | slopzooka-dev |
| --- | --- | --- |
| Mac app | SlopZooka | ~/Applications/SlopZooka Dev.app |
| Home | `~/.slopzooka` | `~/.slopzooka-dev` |
| Dashboard | [7777](http://localhost:7777/dashboard) | [7780](http://localhost:7780/dashboard) |
| Discovery | `_slopzooka._tcp` | `_slopzooka-dev._tcp` |

- **Mac only** — `pnpm dev:roll --mac` updates just the menu and HTTP host.
  The older `pnpm dev:companion` is an alias for this. Use the full command to bring both apps up to date.
- **Physical headset** — only when explicitly requested, use
  `DEVELOPMENT_TEAM=<team> pnpm dev:roll --device <device-id>` with the
  [Dev signing setup](docs/vision-pro.md#build-and-run-on-vision-pro).
  This targets that device in place of the simulator. Never uninstall to update.
- **Optimized visionOS client** — add `--release` to either simulator or headset
  rolls to test Swift and Metal performance with the same Dev app, widget and
  pairing. For example, `pnpm dev:roll --release` targets the simulator. Omit
  the flag to return to Debug.
- **Signing** — use a consistent Mac identity (see [signing](docs/mac-companion.md#signing-and-distribution)).
  Dev disables Direct and the shared Portless alias. Use the Mac's LAN address and port 7780 for manual pairing.

### Ask SlopZooka on Dev

Every roll checks Ask on the Mac, including `--mac` and resumed installs.
Look for **Ask SlopZooka configured** or check `devAsk` in Dev health.
The host automatically finds the [private development profile](docs/coordinator.md#dev-rolls).
A warning leaves the rest of Dev usable. Report it when handing off a roll.

### Rolling with work in flight

Leave the Dev session service running. Each roll replaces the menu and HTTP
process, then installs the client in place. A short disconnect is expected.
The command checks the host and service identity and reports the retained PID.
Check `curl -fsS http://localhost:7780/health` for `devBuild`, `sessionServiceAvailable`
and `serviceInstanceId`. A retained older engine keeps running old engine code.
Only after work has drained, use **Settings → Restart Session Service** to adopt
engine changes. This ends sessions. Keep active checkouts on disk.

If interrupted, **rerun the exact same command**. One install runs at a time.
Before staging completes it rebuilds. After staging it finishes the recorded
build, even from a different checkout. Run again for newer edits.

If the service died during the install, the same command checks that the old
process is gone and its lock is free before starting a replacement. A live
but unreachable service or a different owner stops the roll. Inspect Dev logs
before intervening. Never delete the lock or edit the pending install record.

- **Codex and Claude Code** — Open Threads and review the saved history and
  worktree. Lost terminals and unfinished commands stay interrupted. A tool
  may already have changed files. Decide what still needs doing before sending
  a new request.
- **Coordinated workers** — Dev reconnects to surviving workers and checks their
  native queues. Check the worker status first. A separate history reader can
  show an active worker as interrupted. If a worker is unavailable, inspect it
  before starting anything else. The installer never resubmits its work.

Prod and Dev have independent services, pairings, layouts and preview destinations.
Agent CLIs can still see the same history on disk. Keep a single writer per
thread across the desktop app, Prod and Dev. Use separate threads for parallel work.
Leave any legacy worktree host alone until its work drains. Never move a live
home, copy credentials, or run a second companion against either home.

## Reload browser content

Use the visual lab for quick iteration. For integrated checks, roll the updated
bundle and use **Reload Content** or **Reload All Window Content** to refresh
existing scenes. A source watcher cannot update a signed app's bundled files.

## Visual lab

Use the lab for the launcher, terminal dictation and Threads question cards.
It runs locally with synthetic fixtures, without pairing, accounts, a
companion or a headset. Use macOS, Xcode and `pnpm install --frozen-lockfile`.
Native scenarios also need a visionOS 26.2 or newer Simulator runtime.
A cold boot can take a minute or more. Keep the same simulator running
while you iterate.

### Agent workflow

[Project configuration](.codex/config.toml) registers the local
`slopzooka_lab` stdio MCP server for Codex. For another client, launch
`node scripts/lab-mcp.mjs` from the repo root with a tool timeout long enough
for a cold simulator. The CLI below works immediately if an existing agent
session hasn't loaded the project tools. Both interfaces use the same results.

1. Before editing, call `lab_start` with an experiment name and a scenario.
   For example, use `{"experiment":"card","scenario":"threads.pending-question","sweep":true}`.
   Each experiment has its own baseline. Names start with a lowercase letter
   and allow lowercase letters, numbers and dashes (48 characters maximum).
2. For native sweeps, start with a focused `lab_review` such as
   `{"experiment":"voice","size":"compact"}`. The first sweep ends at compact
   so the first edit can reuse the mounted view. Only a size in the baseline
   can be selected. A focused result lists every unchecked size.
   For the final check and for every Threads edit, omit the size. This
   verifies the pinned experiment, even after many single-size reviews.
3. Inspect the measurements and inline images. The original is on the left.
   Set `"previous":true` to compare against the latest review **of each size**,
   falling back to its baseline. Cancel and spatial probes leave the comparison
   history alone. Up to three preview groups prioritize failures and fixes.
   The report links to all captured images. An unchanged replay still shows
   a representative view.
4. Use [saved results](#results-and-comparisons) to reopen captures without
   the simulator. Report coverage and findings. Use `lab_stop` after native work.

The CLI accepts `--check` to fail on any measured layout finding, including
those outside the screenshot selection. MCP returns findings with the images
so agents can inspect broken baselines. Build or readiness errors fail the
tool and leave the previous result available.

### On-demand inspection

For a visual question, compose the state you need from the production controls.
Use synthetic text only. The experiment saves its inputs locally and reuses
them on every review, including single-size reviews.

```sh
pnpm lab start draft terminal --voice countdown --progress 1 --text "Ready to send" --sweep --focus countdown
pnpm lab inspect draft --size compact
pnpm lab inspect draft --size compact --focus countdown --overlay --zoom 2
pnpm lab review draft --size compact --focus countdown --check
pnpm lab review draft --check
```

With MCP, pass `{"experiment":"draft","scenario":"terminal","voice":"countdown","progress":1,"text":"Ready to send","sweep":true,"focus":"countdown"}`
to `lab_start`. The same inspection options work on `lab_review` and `lab_inspect`.
For a disposable CLI capture, use `pnpm lab show terminal --voice listening --text "A short draft"`
and `pnpm lab inspect --focus transcript`.

- Plain `inspect` lists available targets from the capture. Use `--focus` with a name
  or an exact rectangle in screenshot pixels, e.g. `--focus 1400,780,160,160`
  (left, top, width, height). Omit the target to zoom the window.
- For a new shape or suspected clipping, try `pnpm lab inspect draft --focus countdown --corners`
  on a saved capture. This optional view shows all four corners at 3×.
  `--zoom 1` through `--zoom 8` magnifies the original pixels. `--overlay`
  draws a dashed frame guide. Reviews show reference and current side by side.
  Inspecting saved images works after `lab stop` and leaves the baseline untouched.
- Named native crops estimate where measured SwiftUI frames land in the
  default centered camera, calibrated on the visionOS 27 simulator. Check the
  original if a guide looks off.
  Only the underlying layout measurements and full captures drive checks.

Use `--text` (up to 4096 UTF-8 bytes) with `terminal --voice` and one of
`listening`, `partial`, `medium`, `long`, `countdown` or `submit`. For countdown and submit, `--progress`
sets the fraction of the draft outline or the fraction of peak pulse opacity
from 0 to 1. Try `pnpm lab show launcher --repos 30 --width 850` for a custom
Repos list (0–100 repos). Launcher widths from 760 to 1400 points override the
width of one size and preserve its height.

### Native launcher

Use `lab_start` with `{"experiment":"repos","scenario":"launcher.repos","sweep":true}`
and `lab_review` with `{"experiment":"repos"}`, or run the same experiment
from the repo root.

```sh
pnpm lab start repos launcher.repos --sweep
pnpm lab start names launcher.long-names --size compact
# Iterate on RepoRowView.swift at one size, then check both full baselines.
pnpm lab review repos --size compact --check
pnpm lab review repos --check
pnpm lab review names --check
pnpm lab stop
```

The lab renders the production SwiftUI launcher with offline catalogs.
Choose `launcher.repos`, `launcher.worktrees`, `launcher.threads`,
`launcher.running` or `launcher.frontends` for a tab. Append `-loading` to any
of these five scenarios to hold its first response open, for example
`pnpm lab start cold launcher.threads-loading --sweep`. Compare the first row
and pinned controls with the populated tab at the same size. Use `launcher.empty`
for no repos and `launcher.long-names` for long repo and branch names.
`launcher.threads` shows the native list. For a question inside a thread,
use the [WebKit scenarios](#threads-question-cards).

Use `--size` for one window, `--sizes compact,production` for a pair or
`--sweep` for all three. The sizes are compact (760 × 500 pt, the default),
production (910 × 580 pt) and expanded (1200 × 800 pt).
The report compares sidebar width, list dimensions, the gap between the title
and connection button, and first visible row dimensions. It flags overlaps
and overflow while allowing vertical scrolling. Inspect the PNGs for
truncation and alignment.
For manual browsing choose **Lab Controls → Show Launcher** in the
[standalone lab](prototypes/terminal-controls/README.md#install-and-run).
Verify live catalogs, workspace changes and window launches in SlopZooka.

### Terminal dictation

```sh
pnpm lab start voice terminal.voice-long --sweep
# Edit TerminalWindowSurface.swift or TerminalVoiceControls.swift.
pnpm lab review voice --size compact --check
# Repeat for each edit. Drop --size to verify the full baseline.
pnpm lab review voice --check
pnpm lab act cancel --experiment voice --check
pnpm lab stop
```

This builds the [standalone Terminal Lab](prototypes/terminal-controls/README.md#capture-a-dictation-layout).
The app and lab share the terminal toolbar, menu, title editor, status, attention
border, voice controls, controller and asset catalog. The lab supplies scripted
speech, a simulated terminal and offline actions. Try `terminal.voice-partial`, `terminal.voice-idle`,
`terminal.voice-preparing`, `terminal.voice-listening` or `terminal.voice-denied`.
Use `--size compact` (default), `--sizes compact,production` or `--sweep` for
compact, production and expanded. A batch shares one simulator setup and
build. The checks cover window clipping, the top fade, minimum target sizes,
square bounds and collisions among the toolbar, microphone, Cancel and draft.
A negative `clearancePt` means the button’s
circular hit target intersects the draft.

Compare `terminal.voice-medium` with `terminal.voice-long` to check when the
first line starts fading. For submit outlines, run the following captures.

```sh
pnpm lab start stroke terminal --voice countdown --sweep --focus countdown --corners --check
pnpm lab start pulse terminal --voice submit --sweep --focus submitPulse --corners --check
pnpm lab start glass codex --sweep --focus submitPulse --corners --check
```

By default the lab holds the real draft stroke at 96.5% and the window pulse at peak
opacity in separate captures. The pulse requires one acknowledged offline
delivery. Compare the outline with the container at all four corners.
The Codex fixture mounts the shared thread voice overlay on system glass
over synthetic terminal content. Changing window style relaunches the lab.
Use the manual lab to check animation timing.

For window reloads, try `pnpm lab start restore terminal.recovery --sweep`.
Compare with `terminal.pairing` for the inactive state without Retry.
Use `terminal.connecting` and `terminal.disconnected` to check how the same
glass view sits over terminal content. The lab checks that the notice fits
the window and clears the controls. Recovery replaces the toolbar entirely.

`lab_cancel` replays the named preset and triggers the mounted SwiftUI Cancel
button through its button configuration. It requires the matching activation,
an idle controller, an empty draft and zero delivery attempts. The action keeps findings from both
before and after dismissal and leaves the comparison baseline intact. Check
gaze targeting and physical pinch delivery on the headset.

### Simulator gaze and pinch probes

Run a probe when changing a hit area, hover effect, overlay or the Session
actions popover. Use a single-size terminal experiment for quick iterations.
Each command replays the fixture in this worktree’s headless simulator.

```sh
pnpm lab start targets terminal.voice-long
for target in cancel actions; do
  for point in center edge near snap outside; do
    pnpm lab probe "$target" --experiment targets --point "$point" --check
  done
done
pnpm lab stop
```

The MCP equivalent is `lab_probe` with
`{"experiment":"targets","target":"actions","point":"center"}`.
The Mac helper sends gaze and pinch directly to the simulator. It uses
Xcode 27’s private SimulatorKit interface and requires a visionOS 27 runtime.
We verified Xcode 27.2 with visionOS 27.0.
Xcode updates may require a helper update. If the interface is unavailable,
the probe fails without falling back to desktop input.

Four temporary marks map SwiftUI points to simulator pixels. A calibration
layer records the first pinch and disappears on release. The probe compares
resting and hover screenshots to measure the highlight’s area and alignment.
It then pinches at the same point on the actual UI and checks the delivered
tap and the resulting button action. After release, the probe moves simulator
gaze away from the window so later captures start without a highlight.

The `center` and `edge` samples require a matching highlight and a cleared
draft or visible popover. Every probe requires zero delivery attempts.
The edge samples stay fixed at 50 pt from Cancel’s center (beyond its
44 pt glass radius) and 22 pt from the Session actions center, even if
the rendered target shrinks.

At `near` (10 pt beyond the intended circle) and `snap` (25 pt beyond),
hover and activation must agree. The simulator sometimes snaps to a nearby
target. At 25 pt on visionOS 27.0 we observed a miss on compact and an
edge snap on production and expanded. For a hit, calibration must land at
the requested point and the actual pinch must land at the nearest design
edge. At `outside` (32 pt beyond), neither control may respond. All misses
must land at the requested point. The tolerance is 2 pt. Missing events fail.

The report retains the hover pair and post-pinch capture separately from
reviews. These are samples of simulator behavior. Check actual eye tracking,
pinch precision and comfort on a headset.

### Native reloads and verification

Launcher and terminal experiments share a dedicated simulator for this
worktree. Leave it running between edits. On Apple silicon, the runner can
reload SwiftUI in the open window. It compiles only the active surface's
views, reuses already loaded versions and starts each capture with fresh
fixtures. The lab models and services live in `LabSupport.framework`.

For most fresh SwiftUI edits the lab asks Swift to erase opaque view types
in the reload module. This reduces code generation for deeply nested views.
`launcher.worktrees` keeps the original types because erasure changes the
height SwiftUI estimates for offscreen rows in its pinned sections. Opening
Worktrees after a launcher edit can therefore trigger one more compile.
Installed builds and production targets keep their normal compiler settings.
For changes to view identity, state or transitions, also check the installed
build with reload disabled.

Project, resource, support framework and toolchain changes require a full
Xcode build. The runner also rebuilds if reload is unavailable or the cache
reaches 12 modules. To verify an edit with reload disabled, run
`SLZ_LAB_RELOAD=0 pnpm lab review repos --check` with your experiment name.
Also [build the production client](#verify) before shipping.

The first record in the JSON report includes build and capture timings.
For a fresh edit, `timings.moduleBuildMs` includes compilation and linking.
Simulator container lookup runs concurrently, so those durations overlap.
Exclude `moduleCacheHit`, unchanged replays and full builds when timing
fresh edits. On relaunch,
`timings.startup.estimatedLaunchToInitMs` measures the time from invoking
`simctl launch` to app initialization, including a small reply polling delay.
The remaining startup durations cover SwiftUI mounting, request delivery,
applying the fixture and waiting for stable layout.

The runner waits for the matching request, the requested window size and
240 ms of stable SwiftUI geometry. A reload of the same compact fixture adds
100 ms for `terminal.voice-long` or no extra delay for `launcher.repos`.
This requires a match with the last acknowledged capture. Unchanged replays
keep their 100 ms wait. Other reloads, launches, resizes and actions get
400 ms. Inspect the full PNG if the center crop misses part of the window.
Measurements are in window points.
See [physical checks](#physical-vision-pro-checks) for actual
gaze, speech, touch targets, placement and audio.

### Benchmark the native lab

```sh
pnpm lab bench
pnpm lab bench --parity
pnpm lab bench terminal.voice-long --samples 3 --settle 400
pnpm --silent lab bench launcher.repos --samples 3 --json
```

Run on an Apple silicon Mac with reloads enabled. The default runs three
samples each of compact dictation and Repos. Use `--samples` to request one
to six. The runner holds the simulator lock and edits a private snapshot of
the current sources, including local changes. It keeps the worktree's
published experiments intact. Use `pnpm lab stop` after the last run.

Compare medians and ranges on the same machine. Each sample times a fresh
SwiftUI edit, undo to the installed app's original view, redo from the
compiled module cache, unchanged replay and saved report inspection. Times
include the Node CLI, capture and preview generation. They exclude pnpm,
initial setup and the extra verification screenshots.

To test a different wait after layout, pass `--settle` in milliseconds
(0–400). It applies only to the benchmark's reloads. Each timed capture is
checked against a second screenshot of the same mounted view at least 400 ms
later. The runner also verifies geometry, the actual reload path, visible
edits, the restored original and the cached result. Invalid samples fail
the command and are excluded from medians. Reports and evidence of failed
comparisons live in `.build/lab/bench`. A failed layout check leaves the
completed samples, findings and the failing screenshot in the report.

Use `--parity` to check the last fresh compact edit of each benchmarked
scenario against a full Xcode build, install and launch with reload disabled.
This runs outside the timed loop. Both captures must use identical sources,
scenario, size and simulator. Every reported frame must match within 0.01 pt,
and the full screenshots must pass the same pixel comparison as the late
frames. A mismatch fails the command and saves both images.

### Threads question cards

```sh
pnpm lab start card threads.pending-question --sweep
pnpm lab start retry threads.question-retry --appearance light --width 620
# Edit apps/mac-companion/src/thread-view/ui.css, then repeat as needed.
pnpm lab review card --check
pnpm lab review retry --previous
pnpm lab start narrow threads.pending-question --sweep --min 540 --max 580 --step 1
```

The lab builds the production Threads assets in an ignored directory and loads
them in offscreen Mac WebKit with the test bridge and the native microphone
clearance. It reuses the compiled driver and captures all requested widths
in one process. The default is dark mode at 480, 620 and 820 CSS pixels wide
and 620 high. Pass up to eight distinct widths from 320 to 2400. Retry selects
an option and submits it, then drops the first reply and checks the selection
and enabled Send button. After capturing the error, it retries and verifies
that the request ID stays the same and the question disappears.
Positive `sendPastEdgePx` means Send extends beyond the right edge of its
card. `controlOverflowPx` measures the largest overflow of any visible
question control on any side. The lab independently checks the card and Send
against the viewport, horizontal document overflow, the composer bottom and
microphone clearance. It checks controls for overlap and uses WebKit’s
`elementFromPoint` to verify the center of each enabled control receives input.
Sweeps and preview ranking use the same findings and
`maxViolationPx`. System scrollbar settings can affect these measurements.

A sweep measures widths from 320 through 1200 by default in 40 px steps.
It includes 480, 620 and 820 when in range. It narrows observed changes in
card placement, height, button wrapping and overflow toward adjacent pixels.
It captures up to eight initial PNGs, including the worst observed failure.
A review remeasures saved widths and can include one more image for a new
failure. It also checks empty-response placeholder clipping. Only sampled
widths are covered. Use explicit widths or a finer step for a suspected gap.
Ranges accept up to 120 intervals with up to 64 extra probes per run and
256 total measurements across a replay.

For stylesheet edits the lab reuses the JS when the bundle inputs, dependency
lock and output bytes match. The lab leaves the checked-in assets alone. Still regenerate them with
`pnpm build:harness` after editing browser sources. Verify the native bridge,
ornaments and actual microphone in the app when relevant.

### Results and comparisons

Image comparisons use the full resolution before cropping. A single pixel
changing by more than two levels in an 8-bit color or alpha channel counts.
Smaller changes count when their signed sum reaches 64 levels in either
direction on one channel in an 8 × 8 pixel tile.
This keeps isolated rendering noise out of preview selection. The
`visual` entry on a matched record reports the changed pixel count before
filtering, the largest channel difference and the final decision. A small
localized difference also gets a magnified before/after crop. An image
change alone is expected during editing. Layout findings still fail
`--check` even when the images look the same.

Use `lab_list` or `pnpm lab experiments` for last activity, latest verdict
and disk usage. Use `lab_inspect` or `pnpm lab inspect` for saved captures.

```sh
pnpm lab inspect voice
pnpm lab inspect voice --run baseline --size production
pnpm lab inspect voice --run review --size compact
pnpm lab inspect voice --run previous
pnpm lab inspect voice --run cancel
pnpm lab inspect voice --run tap-actions.edge --size expanded
pnpm lab inspect card --run review --width 480
```

`latest` includes actions. `review` and `previous` select ordinary reviews
for the requested size. The first review's predecessor is the baseline.
Select captured WebKit widths only. MCP keeps hover and post-pinch pairs
together within its image budget. Inspect one size if the response omits a pair.

Named experiments live under `.build/lab/experiments`. Each keeps a baseline,
six recent reviews, the last two reviews of each size if older, the latest
Cancel and one capture per probe target and point. Reuse one experiment
per fixture. At handoff use `lab_finish` or `pnpm lab finish <name>` to
remove your scratch captures. Copy images you plan to share to
`.build/lab-dogfood/<task>` first, or retain the experiment if others need
to reopen it. Preserve active, linked and unfamiliar experiments.

Different names can run concurrently. Native commands share a single
simulator lock. A busy command
fails without changing either baseline. Use `pnpm --silent lab review card --json`
to get the full report, including source identity, timings, records and any
sweep samples. Timing in a report excludes client startup and transport.

For a quick comparison, `pnpm lab show <scenario>` (alias `run`) replaces the
unnamed baseline. `pnpm lab compare` pairs every requested size against it.
The lab keeps that baseline and the twelve latest unnamed runs in `.build/lab/runs`.

If you already edited the code, use `pnpm lab compare <scenario> --against HEAD`
or another trusted Git revision. Threads uses the revision's committed
web assets with today's bridge fixture. Terminal Lab builds that revision's
project and requires a compatible lab control channel. Neither changes your
checkout. If a native run fails, retry it or use `pnpm lab stop` to remove
just that worktree's simulator.

## Debug Threads rendering

For the two question states, start with the [visual lab](#visual-lab).

For other rendering bugs, start with **Threads** in the paired Mac dashboard. The browser and the visionOS
WebView use the same generated renderer, so you can reproduce transcript, activity,
Markdown, and artifact rendering bugs in desktop WebKit with the same thread.
For interactive artifacts, choose **Run preview** and exercise the affected controls.

[Roll Dev](#run-the-companion) after changes and refresh the Threads page.
Verify changes to the Swift bridge,
native window controls, or the native artifact URL scheme in the native client.

### Stress saved thread following

Run `pnpm test` for the history reader and HTTP races and `pnpm test:vision-state`
for the real WebKit handoff. The renderer check keeps a reference to a running
animation across live, read-only and live snapshots. Recreating a matching row
still fails the identity check.

For a manual comparison, open the same long Desktop chat in two Dev viewers.
In Desktop, start a turn with commentary, several commands and a final table.
Stay at the bottom in one viewer. In the other, load older messages, expand
activity and scroll back. Disconnect and reopen one viewer during the turn.
Compare both with a fresh load after completion. Check item order, a single
final answer, collapsed activity, retained scroll position in the uninterrupted
viewer and no enabled Stop button. Expect batches between Codex saves. Repeat
with an interrupted turn and a quiet command longer than 30 seconds to check
the activity timeout. Keep Desktop as the only writer throughout.

## Make changes

Use the [architecture map](docs/architecture.md) to find the owner of the behavior you are changing. Keep lifecycle logic in that owner. In particular, preserve the [window invariants](AGENTS.md#window-architecture) and keep the TypeScript and Swift schemas compatible.

Edit browser sources in `apps/mac-companion/src`, then run `pnpm build:harness`. The browser assets under `apps/mac-companion/public` are checked in; commit regenerated output with source changes. `build:harness` builds the dashboard, terminal renderer, and desktop bug-report page.

Run `pnpm format` for TypeScript formatting. Add regression coverage for behavior changes, especially reconnects, cancellation, persistence, and process lifetime. Document user-facing changes in the relevant guide; keep the README focused on getting started.

Prefer tests through real HTTP, files, PTYs, and WebKit. Substitute external
services, hardware, or scheduling only where needed to exercise failures and
races. Avoid homemade DOM replicas and repeated assertions already covered by
an integration check. Keep regressions for ownership, cancellation, and recovery.

Run `pnpm lint` for both languages, or `pnpm lint:ts` / `pnpm lint:swift`
individually. CI runs both and fails on warnings. The `companion` check requires
all companion jobs to pass, including the Mac-only suites and package smoke
test. See the [CI timing audit](docs/ci-performance.md) for the job split and
measurement method.

ESLint uses the recommended JavaScript and TypeScript correctness rules, with additional promise,
`await`, and exhaustive-switch checks on companion and shared protocol sources.
Tests use the recommended rules without typed linting and allow `any` for test
doubles; unused arguments and caught errors can be prefixed with `_`. SwiftLint
uses the explicit correctness-rule list in `.swiftlint.yml` for both native apps
and their shared runtime, including image accessibility and private SwiftUI state. A custom rule keeps the
headset's native window actions in `WindowScene.swift`; `lint:swift` also checks
that rule against allowed and rejected examples. Both production Swift builds
enable complete concurrency checking and treat Swift compiler warnings as errors.
Generated browser assets are excluded. Keep formatting with Prettier, and document
intentional rule exceptions at the relevant line rather than disabling checks
across a file.

### Logging

Use a scoped logger at the existing behavior owner. Node processes create one
runtime with `createDiagnostics`; components receive `diagnostics.logger("component")`.
Only process bootstrap and diagnostics routes access `diagnostics.store`.
Browser components use `browserLog("component")`; native components use
`AppLog("component")`. Bind stable IDs with `child`, use named events and structured
flat scalar metadata, and pass `Error` values directly. Use `logError` for unknown
catch values; rich errors retain name, message, stack, code, and bounded causes.
Node request boundaries establish action/request correlation with `logContext.run`;
scoped loggers read that context. Native `AppLog.operation` records duration and
outcome and carries its action ID through native requests. Never log raw
input, transcripts, credentials, request bodies, or environment dumps. Summarize
high-volume traffic rather than adding events to every output/ack/input frame.

The diagnostic envelope and native bridge fixture live in `packages/protocol`.
`pnpm test` exercises storage, intake, redaction, clock observations, bootstrap failures, and incident export;
`pnpm test:vision-state` also checks native buffering and authenticated retries.
Both native apps compile the UI-independent runtime and file sink in `apps/shared`.
Only the debug panel observes `NativeDiagnostics.recentEntries`. Outbox routing,
clock calibration, and delivery do not publish UI updates. Both Node and native
writers begin fresh segments after startup or write failure, reserve a whole
segment’s capacity, and prune only when opening a segment. The native file actor
serializes disk work off the main actor. Logs always belong to `SLOPZOOKA_HOME/logs`.

The headset bug reporter is a native voice composer using the shared microphone
controller. Pauses preserve its draft; review and public submission are separate
explicit actions. Keep the public projection in `bug-report-draft.ts` explicit:
user text, incident time, report ID, and validated build/runtime fingerprints.
Never serialize a capture wholesale into an issue URL or body. Paired native
requests prepare a bounded, expiring draft; submission references exactly that
draft and caches the result to avoid retrying uncertain GitHub writes. The native
flow keeps rejected requests separate from uncertain writes: expiry and auth
rejections require fresh review; cancellation/timeouts cannot rearm submission.
Account verification and issue creation share one credential snapshot. GitHub
credentials stay on the Mac. The desktop browser flow uses GitHub’s composer;
`bug-report.ts` saves/links the authenticated local snapshot. Neither flow uploads
logs. Test with fake GitHub writers; never create real issues in regression checks.

## Verify

From the repository root:

```sh
pnpm lint
pnpm typecheck
pnpm test
pnpm test:vision-state --model-replays
pnpm test:lab
pnpm test:terminal-keyboard
pnpm format:check
pnpm build:harness
git diff --exit-code -- apps/mac-companion/public
xcodebuild -project apps/vision-client/SlopZooka/SlopZooka.xcodeproj \
  -scheme SlopZooka -sdk xrsimulator -configuration Debug \
  -destination 'generic/platform=visionOS Simulator' \
  -derivedDataPath /tmp/slz-derived CODE_SIGNING_ALLOWED=NO build
```

| Check                         | Coverage                                                                                                                                                                                      |
| ----------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `pnpm lint`                   | TypeScript sources and tests, shared protocol sources, and both native apps; correctness checks without formatting or size limits                                                               |
| `pnpm test`                   | Companion integration tests with temporary homes, real PTYs, and isolated HTTP/HTTPS/WebSocket fixtures; authentication, replay, process cleanup, workspace mutations, frontend lifecycle, and native HTTP/WebSocket/TLS transport, EOF cleanup, and two real WebKit terminals reconnecting to isolated PTYs |
| `pnpm test:vision-state`      | Native launcher, window gateway/persistence, voice (including utterance boundaries and task rotation), immersion, and zoom state checks on macOS                                              |
| `pnpm test:lab`               | Command selection, simulator ownership, request freshness, launcher geometry, dictation state, and real offscreen WebKit screenshots and comparison. Does not boot a simulator. |
| `pnpm test:terminal-keyboard` | Real WebKit input, renderer zoom and resize, scrollback and terminal mouse reporting, and preview back/forward history |
| `pnpm format:check`           | TypeScript sources and companion tests                                                                                                                                                        |
| `pnpm build:harness`          | Regenerate browser assets; the subsequent diff check detects uncommitted output                                                                                                               |
| visionOS simulator build      | Compile the full headset app                                                                                                                                                                  |

CI runs the [model checks and implementation replays](verification/README.md) with Java, TLC and temporary loopback services. The full run also checks that each replay catches a specific fault in a temporary Swift build. Use `pnpm test:launch-model` for a focused run against the original sources.

The macOS WebKit fixtures in `pnpm test` and `pnpm test:terminal-keyboard` run
offscreen by default. To show the windows during a debugging run, use
`SLOPZOOKA_TEST_SHOW_WINDOWS=1 pnpm test` or
`SLOPZOOKA_TEST_SHOW_WINDOWS=1 pnpm test:terminal-keyboard`.

Tests do not modify your live Portless registry, workspaces, or GitHub repositories. Closing repository creation cancels waiting; it cannot undo a repository already created on GitHub.

For Mac app packaging or supervision changes, also run:

```sh
pnpm build:mac-app
pnpm test:mac-app
```

CI opts into ad-hoc signing with `SLOPZOOKA_SIGN_IDENTITY=-`. Local builds normally use a certificate; see [Mac signing](docs/mac-companion.md#signing-and-distribution). The packaged-app checks use an isolated home and port; they do not enable login startup or modify your live companion. They verify the signed bundle, assets, PTY runtime, supervision, session survival across UI/HTTP restarts, and startup timeout handling.

### Check a Dev roll without a headset

1. In the **DEV** dashboard, open a disposable shell and run
   `echo "start $$"; sleep 180; echo "done $$"`. Record the PID and
   `serviceInstanceId` from Dev health.
2. Run `pnpm dev:roll` from another checkout. To check interruption recovery,
   interrupt the installer after staging and rerun the same command. Leave
   the session service and the shell alone.
3. Check that the menu, dashboard and simulator show DEV. The build ID should
   change, the service ID should stay the same, and the original shell should
   print one completion with the same PID. End only that test shell.

### Physical Vision Pro checks

When a device pass is requested, follow the [Dev signing setup](docs/vision-pro.md#build-and-run-on-vision-pro)
and [roll Dev](#run-the-companion) to that device. Verify the DEV marks on the
app, widget, launcher, terminal, thread, preview and Ask windows before testing.

For an isolated Mac notification check, run `pnpm test:terminal-notifications`.
This builds a small native app around the production terminal renderer, WebView
bridge, notification state, and a real PTY. A synthetic focus-aware program emits
BEL, OSC 9, and OSC 777; checks cover native unread state, accepted chime playback,
selection, inactive reload, silent reconnect recovery, and retaining one process.
It uses a temporary home and loopback server, with no agent API calls or live sessions.
Use `pnpm test:terminal-notifications --interactive` to keep its window open and
try **Background**, **Focus**, **Bell**, and **Reload**. Closing the window cleans
up its companion and PTY. `--baseline <git-ref>` loads that revision's controller
and renderer for a before/after comparison; revision `e37ad81` reproduces the missing focus-out.
The Mac probe cannot establish visionOS audio direction or physical room behavior.

Simulator compilation and macOS state tests do not establish device behavior. Before relying on a headset release, verify:

- Pair; open an agent and a shell in one workspace; close/reopen windows; sleep/wake during output.
- Type through Mac Virtual Display immediately after opening, switching, and recovering terminals. Check capitals/Caps Lock, shifted punctuation, Control-C, Shift-Tab, modified arrows, and delivered function/navigation keys. Request and dismiss the floating keyboard, then repeat.
- In a focused terminal, select output and press Command-C, paste it into another terminal with Command-V, and verify that Command-A selects the terminal buffer. Repeat with both a directly connected keyboard and Mac Virtual Display keyboard sharing.
- With both a directly connected keyboard and Mac Virtual Display keyboard sharing, use Option+Up (Alt+Up) in Codex and Shift+Tab in Claude Code; check Option+Return, combinations of Shift/Control/Option with arrows, and key repeat with the floating keyboard requested and dismissed.
- Rebuild over the existing installation; recover without the launcher; check system close, room lock, and placement. visionOS owns placement, so reopening content does not guarantee its previous position.
- After a cold launch, hold the terminal microphone and check that the window stays responsive during startup and that the waveform follows speech smoothly. Continue across pauses and the 50-second recognition handoff (including any clipped words); no Send button should appear during recording. Dictate beyond the card's height and check that new words remain at the bottom, earlier lines fade at the top, and scrolling back still works. Release and check the two-second border fill, cancellation using the mic-sized × above the microphone, and delivery click/pulse. Try a quick tap and release during preparation or a permission prompt. Switch terminals; deny permission; interrupt the connection during countdown/send; background/sleep and resume; stop capture from Settings in normal and immersive modes.
- Open Next.js/Vite apps with HMR, authentication, and cross-service requests. Validate LAN certificate trust and framework origin policies.
- Put two terminals on opposite sides of the room; emit `printf '\a'` in each. Check that each chime comes from its own window, its orange border clears when selected, and reconnect/reload does not repeat the sound. Repeat while dictating.
- In the terminal’s **…** popover, gaze at each row and zoom button, then pinch near its center and edges. Check that highlights stay on one rounded target and neighboring actions do not fire. Open **Report a Bug**, verify voice starts after the popover closes, and cancel without publishing. Repeat in immersive mode and with a disconnected terminal; a terminal on another accepted Mac must capture from its own Mac.
- Check physical wrist tracking and comfort in immersive mode.

### Voice Playground

The standalone [Voice Playground](docs/voice-playground.md) exercises hold-to-talk,
the two-second cancel countdown, and delivery feedback without pairing. Its
Xcode target references the production voice sources directly and routes delivery
to a local message list, so UI refinements stay identical in both apps.

```sh
pnpm test:voice-demo
xcodebuild -project apps/voice-ux-demo/VoicePlayground.xcodeproj \
  -scheme VoicePlayground -sdk xrsimulator -configuration Debug \
  -destination 'generic/platform=visionOS Simulator' \
  -derivedDataPath /tmp/slz-voice-playground CODE_SIGNING_ALLOWED=NO build
```

To install on a development headset, open the demo project in Xcode, select your
signing team and headset, and run the VoicePlayground scheme. Its bundle ID is
separate from SlopZooka. Grant the demo microphone and speech permissions before
trying the first hold. `pnpm lint` includes the demo's Swift sources; the state
checks cover final transcript corrections, empty holds, countdown cancellation,
stale callbacks, and the full two-second delay. Sound, gesture feel, and comfort
still need the headset pass.

### Terminal Lab

The standalone [Terminal Lab](prototypes/terminal-controls/README.md) compares
launcher layouts, terminal controls and dictation with simulated sessions. The guide
covers installation, scenario controls, and model checks.

### Native window preview development

The experimental capture provider is built by `pnpm dev:roll` and Mac app
packaging. The frontend catalog starts it on demand. Use an isolated companion
home/port for development. A development shell's Screen Recording grant does
not establish the final signed app's grant.

`pnpm test:vision-state` includes bounded media protocol and real loopback receiver
checks. `pnpm test:native-video` additionally exercises hardware H.264 encoding and
real VideoToolbox decoding across portrait/landscape changes; run it on a Mac with
an available hardware encoder. These checks do not capture a desktop, open Mac
permission prompts, or install anything on a headset. See the
[native preview plan](.plans/2026-11-10-native-preview-implementation.md) for the
separate signed-app/device gate. Packaging and simulator builds alone cannot
establish capture permission attribution, perceived latency, or scene sizing.

On a clean macOS test account, install the signed app and use a paired headset.
Verify that opening Frontends does not prompt, then choose **Request Access** and
deny it. Verify **Open Mac Settings**, grant access, and quit and reopen the app
if macOS asks. **Check Again** should show available windows and a selected
window should stream. Revoke access while streaming and repeat setup from the
affected preview. Repeat after an in-place signed update and check the Mac menu
shortcut, the locked Mac message, and the Local Network and Direct routes.

### Coordinator development

See [the coordinator guide](docs/coordinator.md) for private opt-in configuration.
The normal regression suite does not call a live model or control the desktop.
For an explicitly authorized live Mac smoke using a disposable workspace:

```sh
pnpm --filter @slz/mac-companion exec tsx ../../scripts/coordinator/mac-smoke.mts
```

The optional native fixture mode controls a real Mac window; its environment,
packaged build paths and isolated headset procedure are documented in the
[coordinator device gate](.plans/2026-11-17-coordinator-implementation.md).
Prepare signed artifacts with `scripts/coordinator/prepare.mjs`; this does not
install a headset app or disturb the installed companion. Keep real-model results
and transcripts in the generated private local directories, not repository logs.

# SlopZooka Terminal Lab

Terminal Lab is a standalone visionOS app for trying SlopZooka’s launcher
and terminal controls with sample projects and simulated sessions. A separate
controls window lets you switch scenarios. The Home View name is **SlopZooka
Terminal Lab** and the bundle ID is `com.samragsdale.SlopZooka.TerminalLab`.

## Capture a launcher layout

From the repo root, run `pnpm lab start repos launcher.repos --sweep` before
editing. Pick a fresh name for each experiment. See the [launcher guide](../../CONTRIBUTING.md#native-launcher)
for tabs, edge cases and sizes. For a question inside a thread, use
[Mac WebKit](../../CONTRIBUTING.md#threads-question-cards).

## Capture a dictation layout

Start with `pnpm lab start voice terminal.voice-long --sweep`. The
[dictation guide](../../CONTRIBUTING.md#terminal-dictation) covers draft,
submit and recovery captures and the mounted Cancel action. Use
[simulator gaze and pinch](../../CONTRIBUTING.md#simulator-gaze-and-pinch-probes)
to test hover and hit areas.

## Repeat captures

Keep the simulator running between edits. Use `pnpm lab review voice --check`
with your experiment name to compare images and measurements. Run
`pnpm lab stop` when done. See the [agent workflow](../../CONTRIBUTING.md#agent-workflow)
for MCP tools and [native verification](../../CONTRIBUTING.md#native-reloads-and-verification)
for hot reload and timing.

Only the automated simulator uses the local control channel. The driver matches
the active view and request IDs before accepting settled geometry. It exchanges
files in the app’s Documents directory without a network connection or transcript text.

## Install and run

1. Open [TerminalLab.xcodeproj](TerminalLab.xcodeproj) in Xcode 26.3 or later.
2. Select the **TerminalLab** scheme and a visionOS 26.2 or later simulator or
   development-enabled Apple Vision Pro.
3. For a headset, select your team under the target’s **Signing & Capabilities**.
   If your team needs a different bundle identifier, give the lab its own.
   Run with **⌘R**. The lab has its own container and can be installed alongside
   SlopZooka and the Connection Lab.

To build and launch from the repository root with a single simulator booted:

```sh
xcodebuild -project prototypes/terminal-controls/TerminalLab.xcodeproj \
  -scheme TerminalLab -sdk xrsimulator -configuration Debug \
  -destination 'generic/platform=visionOS Simulator' \
  -derivedDataPath /tmp/slz-terminal-lab CODE_SIGNING_ALLOWED=NO build

xcrun simctl install booted /tmp/slz-terminal-lab/Build/Products/Debug-xrsimulator/TerminalLab.app
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab \
  --controls
```

Use **Lab Controls** below the terminal to open the separate controls window.
The lab requests placement beside the terminal. You can move either window.
The terminal updates live as you change the arrangement, dictation treatment,
or size. **Show Terminal** reopens it after a close.
**Reset Scenario** restores the sample session, output, and zoom while keeping
the selected experiment and size.

Choose **Lab Controls → Show Launcher** to browse the production launcher
views with local fixtures. Actions stay offline. Use SlopZooka to test live
sessions, workspace changes and window launches.

For a repeatable starting view, pass the exact picker labels with
`--arrangement`, `--dictation`, `--size`, `--session`, or `--voice`.
Use `--popover actions` or `--popover frontends` to open a popover at launch.
The same arguments work under **Edit Scheme → Run → Arguments**.

```sh
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab \
  --size Compact --arrangement 'Bottom input dock' \
  --dictation 'Tap to review' --voice 'Partial transcript'
```

## Compare controls

| Arrangement | What to look for |
| --- | --- |
| **Menu left, controls right** (default) | The top-left menu starts with Zoom, Previews, Show Terminal Keyboard, Ask SlopZooka, and Open Launcher. Full-size raised-hand Interrupt and red-square Stop circles sit at top right. Compare whether the extra step to previews is worth the simpler chrome. |
| **Original toolbar** | The globe and frontend count sit at top left. Ellipsis, keyboard, labeled Interrupt, and red End sit at top right. End is quick to find and occupies prime space beside routine controls. |
| **Grouped input** | Keyboard and Interrupt share a glass capsule with separate gaze targets. End moves into Session actions. Compare the ease of switching input actions and the visibility of End. |
| **Quiet toolbar** | Interrupt and Session actions remain visible. Keyboard and End move into the popover. Compare the extra step for keyboard against the extra room at compact widths. |
| **Bottom input dock** | Keyboard and Interrupt move to a native ornament beneath the terminal. End is in Session actions. Compare the shorter eye movement from the prompt against the added vertical footprint and distance from top-right actions. |

The dictation treatment is independent. **Hold and release** uses the
production bottom-right mic, centered draft, partial transcript, and two-second
cancelable send. Hold again during the countdown to add speech. Both treatments
give the transcript the space formerly used by the status bar. The mic-sized
X above the mic cancels any open dictation draft, including during the countdown
or review. The countdown uses a progress outline around the transcript. **Tap to review**
keeps the draft near the bottom edge. Tap the mic a second time to review, then
resume, cancel, or send explicitly. Compare how much output stays visible, how
easy the active state is to understand, and the extra action required to send.

| Scenario | How to exercise it |
| --- | --- |
| Connected, read only, connecting, disconnected, failed, ended, reconnect, invalid URL | Change **Terminal**. Compare input availability, the WebView-style read-only badge, center connection notice, failure/ended status, Session Details, and recovery. Reload simulates a brief reconnect. |
| Frontends | Open Previews in the top-left menu or use the globe in other layouts. Switch the catalog between available, empty, starting/stopped, restricted on Direct, and discovery warning. Open a sample frontend window. |
| Terminal actions | Use zoom and reset, keyboard entry, Interrupt, New Shell, Reload Content, Ask SlopZooka, Open Launcher, Session Details, Report a Bug, Close Window, and the End confirmation. Tap the title’s worktree or window segment to try voice naming. |
| Voice | Stage preparation, empty listening, partial or long transcript, release countdown, microphone denial, or failed delivery and Retry. Switch to Disconnected during a draft or countdown, then reconnect. **Start simulated hold** and **Release simulated hold** in Lab Controls are handy for mouse-only testing. |
| Window and notifications | Use Compact (680 × 510), Production (1280 × 832), or Expanded (1480 × 920). Turn on an unread notification and select the terminal to clear it. |

## Implementation and verification

The app and lab share [TerminalWindowSurface.swift](../../apps/vision-client/SlopZooka/SlopZooka/TerminalWindowSurface.swift),
including the title editor, toolbar, menu, session details, status and
notification overlays. The lab links the same asset catalog, zoom controls,
hold-to-dictate overlay, voice controller and send sound. The terminal
body is SwiftUI fixture text in production colors and zoom steps. It accepts
local input and displays simulated output. New Shell switches that fixture to
shell content in the same terminal window. The lab’s coordinator,
preview, and report are local simulations. The lab uses scripted speech through
the production controller’s capture interface, so it needs no microphone,
pairing, companion, PTY, or publishing access. It exercises native popovers,
focus, sheets, hover treatments, and ornaments. Real speech, WebKit input
ownership, gaze and pinch comfort, VoiceOver, spatial placement, and signed
device installation require physical-device checks.

`LabTerminalWindow.swift` supplies offline actions and manual toolbar variants.
The arrow and Return buttons record the key in Last Action. The scrollback
toggles exercise the menu settings without driving a live terminal.
`FixtureSurfaces.swift` owns the terminal text and alternate dictation UI.
`LabModel.swift` owns fixtures and simulated responses. To update the checked-in
Xcode project after moving or adding files, run
`xcodegen generate --spec prototypes/terminal-controls/project.yml`.

Run `pnpm test:lab` from the repository root for the offline launcher and
terminal model checks, command tests and WebKit regressions. These checks
run on the Mac. Use the simulator commands above to verify mounted buttons
and geometry in the rendered SwiftUI views.

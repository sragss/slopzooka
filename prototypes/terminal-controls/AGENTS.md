# Terminal Controls Lab

Follow the [repo visual workflow](../../AGENTS.md#visual-iteration) from the
repo root. Pick the [launcher tab](../../CONTRIBUTING.md#native-launcher) or
[dictation, submit or recovery state](../../CONTRIBUTING.md#terminal-dictation)
that exercises the change. For state, view identity or transitions, also
[verify the full build](../../CONTRIBUTING.md#native-reloads-and-verification)
with `SLZ_LAB_RELOAD=0 pnpm lab review voice --check` using your experiment name.

Use the [manual lab](README.md#install-and-run) for animation timing, gaze and
placement on a headset. Keep networking, real windows and process lifecycle
in the production app.

Edit [TerminalWindowSurface.swift](../../apps/vision-client/SlopZooka/SlopZooka/TerminalWindowSurface.swift)
for the default toolbar, menu and window overlays. The app and the lab share
this view, title editor, asset catalog and voice controls. Keep simulated
content, manual toolbar variants and offline actions in the lab. Keep live
WebView input and gateway calls in `TerminalWindowView`. Add probes to the
visible targets, inside any outer offset or padding. Verify a layout check
by deliberately breaking the layout and confirming that the restored view passes.

Run XcodeGen with `xcodegen generate --spec prototypes/terminal-controls/project.yml`
after adding or moving project files. Leave the lab out of production targets.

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

## Try Voice magic

Run the **Voice Magic** scheme in `TerminalLab.xcodeproj` to watch a 30-second
tour in mixed immersion. It draws and recalls a Comet, gathers Fireflies,
sends a Waveform and finishes with the Orb. The lab simulates speech and
delivers only to an offline fixture. It never needs the mic or a Mac session.
Allow hand tracking on Vision Pro to use your own fingers after the tour.

Choose **Stop tour** to take over, or **Play all** to run it again. Pick an
effect, look into the dark area and pinch for at least a second. Move your
hand and release. Pinch again during the two-second flight to catch it.
Use **Clear** to discard a practice draft. Turn off **Practice stage** in
**Lab Controls** to try the same effect on the fixture terminal.

### Compare particles

Choose **Compare** (the split square in a compact window) for six passes
with the same Orb, simulated voice and pinch path. Watch the still hold,
the reversal at the far end of the loop and the final approach to the terminal.
Use the lower-right menu between holds to pick a renderer, then **Play all**
to try it across all four effects. A comparison restores your previous choices.

To go straight to the comparison, run

```sh
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab --compare-renderers
```

| Renderer | What to look for |
| --- | --- |
| Classic | Reference RealityKit emitter with a small layered core. |
| Flow | 2,048 Metal-generated sparks. Changes in voice level travel along the trail. |
| Filaments | 22 continuous ribbons. Slow down and watch the loose strands wind back into the spiral. |
| Plasma | Follow a spark around the star, through the vortex or along a petal. Check that it dims behind denser gas. |
| Aurora | Points of light climb a folded curtain from the gold edge to the violet tips. |
| Ink | Red plumes roll over in opposite directions. Look for flashes of gold along their edges. |

### Watch currents

Choose **Stop tour**, open the lower-right particle menu and choose **Watch currents**.
Plasma, Aurora and Ink each get the same seven seconds of simulated speech
with a fixed pinch. Watch the currents during the quiet opening,
then look for six pulses. Each wave keeps traveling after its syllable
ends. The orb then flies to the practice terminal. The lab restores your
previous selection when the tour finishes.

```sh
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab --volume-flow
```

For a movement test on Vision Pro, pick one of the three particle styles,
hold the pinch and move your hand in a short arc. The fluid should follow
with a slight delay and settle back around the pinch when you stop.

### Inspect Plasma

Stop the tour and open the lower-right particle menu. Choose **Plasma** to
set **Shape** and **Color**. Choose **Star** and **Solar** to reveal
**Solar look**. Choose **Eclipse** to reveal **Eclipse color**. The Eclipse
orbit and the **Solar Star tours** use your chosen color when playing
Eclipse. Running a comparison leaves your choices intact.

- **Compare shapes** runs Star, Vortex and Bloom in their automatic colors.
  Watch for the opening in Vortex and for Bloom to open with the speech meter.
- **Compare colors** plays Solar, Glacier, Orchid and Jade on your chosen shape.
  Both comparisons use the same seven seconds of simulated speech at 2.45×,
  followed by the flight into the practice terminal.
- **Compare solar looks** replays the first five seconds of the same orbit
  and simulated speech at 2.8× with Classic, Photosphere, Eclipse and
  Magnetar. Follow each star into the terminal and compare the light
  racing around the edges.
- **Watch Eclipse orbit** follows a tilted loop at 2.25×. The star spins
  independently while the lab shows a full turn around it. The terminal
  and the room stay still. Watch the crown collapse, then follow both
  streams as the upward flick turns into a send. Use `--actual-size` with
  `--eclipse-orbit` to check the regular pinch size.
- **Compare Eclipse colors** replays that ten-second orbit, simulated speech
  and flick in Gold, Tide, Blood Moon and Opal. Follow each color from the
  crown into the stream and the ripple around the window.
  Add `--actual-size` to `--eclipse-colors` for the regular pinch size.
- **Watch solar pinch** shows the star forming at 2.3×. The first pinch waits
  1.3 seconds before speech. Follow a wisp around the ember as the star lights
  up. On the second pinch, speech starts almost immediately. A catch halfway
  through the flight brings back the same star without replaying its birth.
- **Watch solar flares** starts with two quiet seconds. Look for small arches
  moving above the surface. Four simulated phrases launch taller flares as the
  view orbits the turning star. Follow a knot of gas from one foot of the arch
  to the other. The last flare settles before release at 14 seconds.
- **Watch solar inertia** shows the star at its normal size. Follow the
  bright center as it stretches behind the pinch, catches up at a sudden
  stop and swings through a tilted reversal. The last flick ends in a send.
- **Watch solar flick** releases from the same spot three times. Compare a
  still release with a flick up and right, then one to the left and away.
  Watch the outer strands leave the turning star and reach the terminal
  ahead of it. A ripple spreads from the icon and splits at the bottom
  edge. Follow the two sparks around the corners. They should meet above
  the controls as the last wisps spiral in.
- **Watch solar trails** sweeps the star sideways, draws a tilted loop and
  flicks it diagonally in silence. Watch the strands follow the bend and
  flow back into the star at each stop. The last sweep ends in mid-motion
  so you can check the transition to the terminal.
- **Watch solar release** sends a star from the left, then from the right.
  Watch the leading strands reach the terminal icon while the core is still near the
  pinch. The second pass grabs the star back halfway through the countdown.
  The ripple should stop, then start fresh on the next impact. Only the
  completed send gets a confirmation sound.
- **Inspect Plasma** eases in to 3.35×. At four seconds, time freezes and
  the shape turns through 360° over nine seconds. Follow a bright knot behind
  the shape and back. Look for sudden jumps as fine strands turn toward you.
  The currents start moving again, then the view pulls back for the flight.

With TerminalLab installed, run one rehearsal at a time. To override the
saved look for one launch, append `-immersiveVoiceSolarLook Magnetar` to
an individual solar rehearsal such as `--solar-flick`.

```sh
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab --plasma-shapes
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab --plasma-colors
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab --solar-looks
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab --solar-pinch
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab --solar-flares
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab --solar-inertia
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab --solar-flick
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab --eclipse-orbit --actual-size
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab --eclipse-colors
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab --solar-trails
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab --solar-release
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab --plasma-orbit
```

### Verify volume rendering

The GPU tests in `pnpm test:lab` run on the Mac when Metal is available.
They check mesh bounds, texture coordinates, arrival, depth occupancy and
alignment after a half-turn. They also check that light stays fixed in the
gas when the viewer moves, that a dense cloud dims the arcs and that a
speech wave bends and brightens them. A stereo test projects the gas from two viewpoints
64 mm apart and verifies that the near and far layers shift in opposite directions.
With the view and voice level fixed, motion checks compare the distribution
of light at consecutive 90 Hz timestamps, after 0.6 seconds and on replay.
The close-up check tracks the central region at 20 cm and compares changes
over one and two frames to catch flicker that reverses on every frame.
The stream checks exercise all three shapes and five color settings. They
compare the gas with and without particle light and check that the opaque
core blocks it, speech excites it and a replay leaves no stale light.
For Solar Star, the tests subtract a quiet frame and track the distance
of the extra particle light from the center at launch, crest and return.
They also check that expired flares leave the quiet image unchanged.
Pinch checks isolate the incoming wisps, measure their depth and distance
from the core, and check for a brightness jump when the last wisp fades.
Motion checks measure lag, settling and release at 60 and 90 Hz, including
gaps in hand tracking and delays in speech recognition. Metal checks compare
the leading and trailing gas, track flow through depth and verify that
flare roots stay near the surface.
Trail checks follow a bent path through the volume, measure the taper and
return, and verify that the surface lights up on the side the gas hits.
Release checks measure the taper from different angles, verify that both
gas and particles follow the bend through depth, and check that light
behind the star survives until the tail drains. Replays cover flicks
with different recognition delays, early recalls and arrival. Impact checks
sample the ripple at the icon, along both edges and around all four corners
of compact and expanded terminals.
Run them alone with `xcrun swift prototypes/terminal-controls/tests/ParticleChecks.swift`.
Check both bright and dark backgrounds on a headset before judging contrast,
and move your head sideways to compare depth. GPU checks on the Mac can't
predict the headset's frame time.

#### Why these renderers

- **Movement.** [Pixar's animation work on *Elio*](https://research.pixar.com/docs/2025.SiggraphTalks.LCA.pdf#page=2)
  uses waves moving through a shape to suggest speech. Flow carries a short
  history of meter values along with hand positions, so a syllable reaches
  the tip before the tail. [Bridson and colleagues' curl-noise work](https://www.cs.ubc.ca/~rbridson/docs/bridson-siggraph2007-curlnoise.pdf)
  inspired the shared currents. Here two scales of a trigonometric flow field
  bend nearby sparks together.
- **Shape.** [Niagara's renderers](https://dev.epicgames.com/documentation/unreal-engine/render-module-reference-for-niagara-effects-in-unreal-engine)
  separate the simulation from how particles are drawn. The lab keeps one
  hold and flight controller and compares soft textured quads with continuous
  strips. The strips keep a readable outline during a quick turn.
- **Depth.** Plasma, Aurora and Ink use [view-aligned volume rendering](https://developer.nvidia.com/gpugems/gpugems/part-vi-beyond-triangles/chapter-39-volume-rendering-techniques).
  Metal evaluates a 3D field in orb coordinates and integrates emission and
  [absorption](https://pbr-book.org/4ed/Volume_Scattering/Transmittance).
  Aurora and Ink sample five points in each of 32 layers at 192 × 192.
  Plasma samples four points in each of 48 layers at 256 × 256. Photosphere,
  Eclipse uses 224 × 224 and Magnetar uses 320 × 320. Their two smaller mip levels average
  light with premultiplied alpha to preserve thin filaments at a distance. Half the
  samples on each axis cover the central 35% of the diameter. An 8 × 8 grid
  on each layer maps those samples back to their physical positions. Keep
  the knots in `PlasmaAtlas` aligned with `stellarPosition` in the Metal shader.
  A tracked head pose guides sampling. RealityKit projects the resulting mesh
  independently into each eye. The finest highlights still need a headset check.
  [RealityKit's Metal interop](https://developer.apple.com/documentation/realitykit/generating-interactive-geometry-with-realitykit)
  lets the GPU write directly to the mesh or texture used by the scene.
- **Particles in gas.** Like [Houdini's volume advection](https://www.sidefx.com/docs/houdini/nodes/dop/popadvectbyvolumes.html),
  a velocity field steers nearby particles together. Metal reconstructs
  65,536 short paths from their age and a fixed seed each frame. The gas
  and particles share the ring and petal geometry. The shape, voice wave
  and hand motion all affect where the light lands.
- **Solar Star.** Half of the original stream groups form eight small arcs that run
  continuously. The rest carry up to four overlapping 1.44-second flares.
  The audio meter sets each flare's strength during its first 120 ms.
  The same curved path guides the particles and lights the gas along the
  arch. Both ends sit just beneath the moving surface.
- **Solar looks.** An additional 32,768 particles trace spicules on Photosphere
  and Eclipse or orbit in Magnetar's equatorial sheet. The lighting grid
  estimates absorption toward the core and along each descending flare.
  [Solar Orbiter](https://www.esa.int/media-collection-pro/the-sun-s-fluffy-corona-in-exquisite-detail)
  and the [Inouye Solar Telescope](https://nso.edu/press-release/magnetic-curtains-on-the-sun-nsf-inouye-solar-telescope-reveals-ultra-fine-striations-in-solar-surface/)
  informed the bright and dark streaks. On visionOS 27, test the short-range
  [physical space light](https://developer.apple.com/videos/play/wwdc2026/279/?time=433)
  near a desk. The simulator can't verify lighting in your room.
- **Waveform.** Look for three strings pinned at the pinch and the window
  center. Sweep sideways, then stop. Only the middles should overshoot.
  The far bead repeats the voice pulse 0.66 seconds later. Add
  `--wrist-picker` to `--magic-tour` to open the immersive wrist controls with offline
  targets. Add `--hand-guides` alongside `--wrist-picker` to check the guide
  colors and wrist connector against a fixed simulator pose. At the default
  simulator viewpoint, the control row should span about 22% of the image
  width with Voice Magic enabled. If it spans about 35%, check for added
  depth from stacking RealityViews. Keep a single immersive RealityView. On the headset, compare the green
  system markers with the wrist and index dots while holding still.
  Look at Launcher or a terminal and pinch to toggle its Opened
  label. Try the chevron, effect tile, both arrow rows and Done. The simulator
  uses a fixed pose. Check forearm placement and direct touch on the headset.
- **Eclipse light and sound.** Follow the stream to the front of the pane.
  The window should pick up a soft glow without a copy of the star.
  On visionOS 27, a downward
  spotlight projects a 128 × 128 texture sampled from the underside of
  the rotating gas field. The nearby desk should brighten as the crown
  opens. Two mono sources follow the
  draining core and the stream tip in RealityKit. Recall or cancel during
  flight to check that both stop and the separate success cue stays silent.
- **Eclipse fingertips.** On Vision Pro, use a manual hold with **Eclipse**.
  Try each hand and rotate the pinch during a sustained word. The colored
  highlights should stay on the fingers while the gas stretches. Check
  that they clear on release or loss of tracking. The lab's automatic
  tours have no tracked finger joints. Mac tests use a synthetic pinch to
  check the mesh, speech pulses and alignment independently of passthrough.
- **Solar pinch.** Eight currents carry another 65,536 particles into the
  star's existing 48 layers. The volume starts wider to fit the incoming
  wisps. As the core grows, the volume contracts to its usual size. Once the
  star has formed, the extra particles stop running for the rest of the hold.
- **Solar inertia.** A damped spring lets the visible center lag the filtered
  pinch by up to 3 mm. Different columns of gas shear at different rates.
  Metal carries the flare particles with each column and uses the inverse
  deformation to sample the gas, lighting and trail occlusion.
- **Solar flick.** A quick release carries the last measured velocity into
  the flight, even while recognition finishes. The coast is capped at 18 cm
  and shorter close to the terminal. The two-second countdown still sets
  the arrival time. Tracking jumps and re-grabs clear the stored velocity.
- **Solar trails.** While the pinch moves, the release volume traces up to
  20.5 cm of its recent path in the room. Twenty points guide the particles
  around bends. At a stop, the path shortens from the far end and a pulse
  of light travels back into the star. During a flick the path keeps
  recording the turn, then follows the escaping gas into the terminal.
- **Solar release.** The star stretches along the tangent of a curve set
  by the flick. A sheet of gas and 49,152 particles follow that curve.
  Another 49,152 particles trace the trailing wisps while the two overlap.
  They share a volume with 32 layers of 160 × 320 samples, fitted around
  both the bend and the tail. The star and the stream reuse one particle
  buffer and update together.
- **Solar impact.** The first stream to reach the marker starts a Metal
  color effect on the terminal surface. The marker and ripple share the
  same window coordinates. Distance along the rounded edges sets the
  position of each spark. The send deadline keeps them in step with the
  gas through a resize. The receipt flash still waits for delivery.
- **Shimmer.** [Mip-Splatting](https://niujinshuchong.github.io/mip-splatting/)
  motivated filtering each footprint for its local texel size. [StopThePop](https://r4dl.github.io/StopThePop/)
  explores how changing depth order can cause visible jumps. Here each
  particle paints a small ellipse along the stream, sharing its light
  between two layers along the viewing ray. Two fixed-point channels in a
  12 MiB private buffer keep accumulation independent of thread order.
  Only Plasma allocates that buffer. The atlas pass combines particle light
  with the gas before applying the selected palette and exposure.
- **Light.** A 64³ grid stores emission and absorption. A second, 48³ grid
  estimates how much light gets through from the core or rim. Six samples
  along a widening path soften the shadows. Two mip levels approximate
  nearby color bleeding, inspired by [Wrenninge and colleagues' work on volumetric scattering](https://history.siggraph.org/wp-content/uploads/2022/10/2015-Talks-Wrenninge_Art-Directable-Multiple-Volumetric-Scattering.pdf).
  The sparks and arcs trace through the first grid toward the tracked head
  center. They share a command buffer with the gas so they move together
  even if the renderer skips a frame.

### Replay the effect tour

To replay on a booted simulator with TerminalLab installed, run

```sh
xcrun simctl launch --terminate-running-process booted com.samragsdale.SlopZooka.TerminalLab --magic-tour
```

The tour drives the real dictation controller, window target and RealityKit
effects. It supplies a repeatable hand path and an animated speech meter.
Check for one sound and one ripple per landing, including after the Comet
recall. Run `pnpm test:lab` for flight and recall checks at 24, 60, 90 and
120 updates per second. Real fingertip alignment, hand occlusion and comfort
still need a headset.

### Try the fixture terminal

Select **Lab Controls → Dictation → Voice magic**. The window version gathers
light beside the mic. Choose **Enter immersive mode** to try the same fingertip
tracking and flight as SlopZooka with simulated speech. Allow hand tracking
on Vision Pro. Use **Exit immersive mode** in Lab Controls to return.

1. Pinch the mic and hold until the scripted words appear. Move your hand.
   The orb should stay between your thumb and index finger, even if you look away.
2. Release. The orb should arc to the bottom center of the terminal. Try moving
   the terminal, switching hands between holds, and trying a compact window.
3. Hold the mic again before arrival to recall the orb, or tap **×** to discard.
   Check **Stage voice → Delivery error and Retry** for a silent failure and one
   confirmation on success. Reduce Motion suppresses the flight.

For a simulator run, launch with `--controls --dictation 'Voice magic' --immersive`.
Use **Start simulated hold** and **Release simulated hold**. To replay a complete
flight, use `--dictation 'Voice magic' --immersive --voice 'Release countdown'`.
This staged scenario holds for four seconds before release. The simulator
substitutes a looping pinch path in front of the window.
Without immersion the lab keeps its window
effect for comparison. The [Lumos AR renderer](https://github.com/ardov/lumos-ar/blob/bbd3f9a45a24abc51ee496de8cd3170dfba9a055/native/draw.h)
inspired the luminous core, specks and trail.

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
cancelable send. Hold again during the countdown to add speech. All three treatments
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

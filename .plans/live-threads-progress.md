# Live threads implementation progress

Worktree branch `codex/live-threads` builds the first slice described in [the design plan](2026-11-30-native-thread-timeline.md).

- [x] Create the isolated worktree from main and review gateway, authentication, Direct, LAN, and retained service boundaries.
- [x] Add a shared thread contract, retained Codex execution, and Claude local history and native resume.
- [x] Add the Threads launcher, one renderer, and native thread-window restoration.
- [x] Verify live multi-viewer recovery and native Claude resume with isolated providers.
- [x] Revise the shared UI against the supplied Codex screenshot and verify both appearances in WebKit.
- [ ] Check physical Vision Pro interaction, sleep/wake, and peer reconnection.

## Integration with main

The integrated worktree is `codex/live-threads-main`, based on `origin/main` at
`f908a50`. The sidebar uses its existing Threads entry and search field for the
shared catalog. Codex rows keep repository metadata, and terminal resume retains
the pairing-bound preview route. Project Shortcut opens the selected repo and its
worktrees in the existing launcher. The connection-code popover keeps the
four-digit pairing flow. The original feature worktree remains available.

## Physical headset feedback

- **Threads row gaze targets.** The visible row and its gaze hit areas feel misaligned on the physical headset. The trailing ellipsis circle overlaps the card's right edge and gets clipped. The ellipsis should sit fully inside the card, with its circle appearing only when the user looks at the control.
- **Layout to review.** In `ThreadsLauncher.rows`, the card surface wraps the title button, age label, and menu. The title button defines its own rectangular hit shape, and the icon-only menu sits at the card's trailing edge without a dedicated inset. Verify the title and menu remain separate targets and that the gaze highlights fit inside the card.

- **Opening a saved Codex thread returns 404.** Observed on the physical Vision Pro over Local Network on port 7796. Window layout saved successfully. The transcript GET and subsequent retries returned 404. The catalog still includes the thread as pinned. A Mac API check returned 404 for that thread and 200 for the live test thread. The App Server list scoped by thread ID returned a different row, and the direct metadata read also failed. Switched the saved-thread path to exact `thread/read` followed by paged turns. The previously failing real thread returned 200 with six turns, and the live test thread still returned 200.

- **Row controls.** The updated device build uses separate gaze targets for the thread and its trailing menu. The opener includes the age label, and the inset menu draws its circle on gaze. Installed on the physical headset and awaiting visual confirmation.
- **Worktrees test data.** The disposable workspace record omitted the repository fields required by the Swift decoder. Added those fields in the test companion data. The Mac verified listing, reopening, and starting a shell in the test workspace.
- **Existing writer on a saved thread.** The first send from the headset reached the companion over LAN. The App Server returned a writer conflict on resume, before turn submission. A separate reader reported `notLoaded` with `canAcceptDirectInput: null`, the same values it reported for the live test thread. Browsing alone did not reveal external ownership.

- **Explicit write attachment.** Saved threads now open for reading and show **Enable writing** when the retained service supports it. Verified the user’s desktop-owned thread returned a conflict and stayed readable. The disposable thread enabled the composer without starting a turn. Installed the updated test build on the Vision Pro.
- **Prompt file metadata.** Six examples in the local chat put the file listing and `## My request:` in the same introductory text part, with inline image payloads in separate parts. Treat the listing as display metadata only after recognizing the complete generated wrapper. Keep file labels separate from the prompt and use the actual structured attachment references for previews.

### Prompt attachments in Codex storage

The local rollout stores a user message as typed response parts (`input_text`
and separate `input_image` entries). The history index
(`thread_history_1.sqlite`, `thread_items.item_json`) stores the same prompts
as App Server `userMessage` items. Seven screenshot examples in this chat had
a text part with the file heading and request, zero annotated text spans, and
one to three separate `localImage` parts. For thumbnails, use the typed image
parts exposed by the App Server. The file heading and request boundary require
recognizing the generated wrapper when present. The App Server can prepend a
newline that the original stored text part lacks.

The separate `state_5.sqlite` `thread_attachments` table also has an App Server
interface, `thread/attachment/list`. It returned a browser preview for this
chat. Other local entries include pull requests and worktrees. Keep those
thread-level attachments separate from the files associated with a user prompt.
Production integration should use the App Server projection instead of opening
the internal databases.

## Implementation notes

The retained Mac session service owns one Codex App Server connection. The paired HTTP API uses revisioned, bounded snapshots with cancellable long polling over both existing transports. The headset bundles the dashboard's generated renderer and sends typed requests through its current accepted route. Claude Code reads local history through the SDK and resumes with the installed CLI via the session service.

The focused integration test passed with two paired viewers, live text and approval catch-up after the HTTP layer was replaced, single-owner approval resolution, and one native Claude PTY across concurrent resumes. The visionOS simulator build also passed. The release build and test commands are recorded below. The physical headset pass remains open.

## Screenshot analysis and implementation

The supplied dark capture is 2,962 × 3,178 pixels. The main column spans roughly x=973–2,003, or 35% of the wide canvas. The long user prompts occupy roughly 70% of that column and align to its right edge. Answers, activity, code blocks, and the composer share the left edge. The title sits at the outer window edge. The change/source panel and turn markers sit outside the conversation measure. The composer spans about 1,030 × 138 pixels and sits 18 pixels above the bottom edge. Representative dark samples put the canvas at RGB 25/24/23, the code surface at 43/42/41, and the composer at 53/52/52. Converting the reference’s embedded display profile to sRGB preserves those neutral samples. The prompt and stop colors change on conversion, to about RGB 23/62/118 and 43/103/197 respectively. The code header and control row separate actions from content within their surfaces. These are image measurements. App zoom and the source component tree are unknown.

- **Reading order.** The canvas is almost flat. User prompts have the strongest fill. Agent commentary and answers use the canvas directly. Activity labels have lower contrast and compact icons, which lets the eye follow the answer while keeping tool work easy to inspect. The transcript uses a capped measure, narrower right-aligned prompts, and the same grid line for the composer. The dashboard list can be hidden from the header.
- **Activity and delivery.** Live commentary reads as prose, with short tool disclosures in the original event order. Finished turns fold contiguous activity into an elapsed-work disclosure and leave final text visible. Opening a tool group during the turn keeps the merged disclosure open at completion. The App Server adapter uses the message phase and item events to drive this state change. The screenshot establishes the visible behavior. It does not establish the Codex desktop implementation.
- **Component surfaces.** Fenced Markdown uses a language header, a scrollable monospaced body, and Copy. Standalone delivery links get a larger target. The attached screenshot also shows thumbnails of actual tool outputs and a separate changes/sources panel. Durable artifact references, authenticated media retrieval, typed source and change summaries, and provider capabilities will be needed for those components. The current projection carries the finite text and tool summaries it can render directly.
- **Composer.** The anchored message field and compact action row stay in place during streaming. Stop is scoped to the current running turn ID and routed through the retained service. A stale viewer cannot stop a subsequent turn. The Mac dashboard and SwiftUI wrapper share the control and its state transitions.
- **Appearance.** The reference is dark only. Light uses the same surface roles, layout, and contrast hierarchy with independently chosen light values. The shared Tailwind build uses near-neutral canvas, code, and composer surfaces with native appearance switching. Blue is concentrated in prompts, links, and enabled primary controls. Activity, inactive controls, and the catalog selection use neutral tones. The composer and activity rows take less vertical space than the first pass. All fixture captures use synthetic text and no external imagery.

WebKit captures of the bundled renderer: [live light](evidence/live-threads/live-light.png) · [live dark](evidence/live-threads/live-dark.png) · [completed light](evidence/live-threads/conversation-light.png) · [completed dark](evidence/live-threads/conversation-dark.png).

## Codex Preview Gallery inventory

The local chat **Codex Preview Gallery** has a single final answer that combines three mechanisms. The transcript and files were checked directly. The supplied images show the Codex presentation. The additional captures show the saved standalone simulator and the SlopZooka renderer in WebKit.

| Surface | What the gallery uses | SlopZooka boundary |
| --- | --- | --- |
| Rich Markdown | A normal Markdown table, a fenced Mermaid diagram and Python block, and display math delimited by `$$`. | Handle in the shared renderer. Tables now use native table semantics, horizontal row rules, and class-based alignment under the existing CSP. Mermaid, math, and language-aware token colors are separate renderer work. |
| Regular and wide HTML | Both use the same visualization reference with a path and optional width. The slider is custom HTML. The waterfall is HTML that imports a versioned widget. | Normalize the reference into a typed preview descriptor. Width is a layout preference. The interactive document needs an isolated origin with its own navigation and permission boundary. |
| Still image, GIF, video, and audio | All four use Markdown image syntax pointing at local files. The file kind determines the surface. The MP3 and MP4 files are present. | Resolve approved media IDs on the Mac. Use image or native playback controls in the same transcript and send bytes through paired routes with range support for seeking. |
| File viewers and browser | Markdown links point to actual local files or a loopback web app. Tool calls separately queued desktop viewer tabs. An artifact session edited the workbook. | Resolve file IDs independently of edit sessions. Route explicit window opens through the existing gateway. The current arbitrary web preview policy constrains browser previews over Direct. A local listener address in a Mac transcript cannot be treated as a headset URL. |

The standalone simulator and the in-chat simulator show different progress-bar colors for the same state. The standalone harness has its own theme. A screenshot cannot establish that the imported waterfall, editable workbook, and local file links all share a renderer.

Do not infer authority to serve files or run HTML from a transcript string. An accepted Mac route establishes the host identity. The Mac still needs to authorize the referenced asset, and a viewer needs an isolated document context for executable HTML. The native window schema should store only stable IDs for anything opened in a window.

Captures: [saved standalone simulator, dark](evidence/preview-gallery/stacking-standalone-dark.png) · [saved standalone simulator, light](evidence/preview-gallery/stacking-standalone-light.png) · [SlopZooka table and code, dark](evidence/preview-gallery/thread-table-dark.png) · [SlopZooka table and code, light](evidence/preview-gallery/thread-table-light.png).

## Rich preview implementation

- The shared renderer now handles Mermaid, display math, known syntax
  languages, inline image/GIF/audio/video, and regular and wide interactive
  previews. The main transcript bundle loads the diagram, math and syntax
  engines on demand. The Mac renders bounded PDF pages with Core Graphics.
- Markdown, PDF, DOCX, PPTX, XLSX, TeX, and generated browser HTML open in a
  thread-local sheet. DOCX and PPTX render as paged PDF and require LibreOffice
  on the Mac. Spreadsheet changes are preview drafts with a bounded formula
  subset. TeX source can appear beside an existing PDF of the same basename.
  The renderer does not compile arbitrary TeX.
- Generated asset lookup is tied to the owning Codex chat and accepts paths
  within its managed output and visualization directories. HTML runs after an
  explicit action in an iframe with an opaque origin and a separate CSP. Browser
  documents stay behind the pairing check. visionOS uses a window-local WebKit
  scheme for the sandbox and the accepted route for fetching its contents.
- Actual gallery assets verified the file resolver, MP4 and MP3 metadata
  loading, the slider at 36 frames and 6.00×, Word conversion, display of slide 2,
  and recalculation from 236 to 268 after changing B4 to 16. The result is a
  local draft and the original workbook stays untouched.

WebKit captures from the actual gallery data: [rich text](evidence/preview-gallery-rich/rich-markdown-dark.png), [interactive waterfall](evidence/preview-gallery-rich/waterfall-dark.png), [paired dashboard](evidence/preview-gallery-rich/dashboard-interactive-dark.png), [inline media](evidence/preview-gallery-rich/inline-media-dark.png), [PDF](evidence/preview-gallery-rich/pdf-light.png), [slide 2](evidence/preview-gallery-rich/slides-dark.png), and [spreadsheet draft](evidence/preview-gallery-rich/spreadsheet-light.png).

## Live tool activity

Commands and file writes carry a short active label until their item completes.
The shared transcript animates only the active label of the current live turn
and follows the system's Reduce Motion preference. Saved history stays still,
and reconnecting pauses the text animation and disables the composer action. Consecutive image views share a disclosure and
small thumbnails. The Mac resolves a thumbnail or full image by the observed
item ID. Public snapshots carry the filename without its Mac path. Concurrent
requests for the same source revision share a resize, with a bounded queue on
the Mac.

[Tool activity capture](evidence/live-threads/tool-activity-dark.png)

## Thread details

The conversation header opens a details panel on both surfaces. On wider
windows the panel has a reserved column. In smaller windows it is a popover.
On visionOS the button and connection indicator now live in a native
upper-right ornament. The WebKit transcript still owns the panel's open state
and reports it back to the ornament. The grid button uses the shared window
gateway to open the launcher separately. Each window stays bound to its original
thread.
The native ornament shows pending approvals from the existing snapshot stream.
The window uses the terminal's orange attention border and the same
scene-anchored chime. The chime defaults on and can be muted in Threads settings.
Git metadata comes from the thread's worktree through the paired API and
counts tracked changes against HEAD. Outputs reuse the transcript's normalized
preview links. Sources use links and recorded local image attachments. Active
work uses the current turn's status and tool descriptions. A persistent
background-process inventory and source editing are outside this panel.

[Dark capture](evidence/live-threads/thread-details-dark.png) · [Light capture](evidence/live-threads/thread-details-light.png)

## Feature follow-ups

- [ ] **Consider ending sessions on close.** An alternative to background
  terminals is to end the process on explicit window close or headset app
  restart and resume Codex from its saved thread next time. Evaluate the loss
  of live commands, shell state, and reconnect recovery before changing the
  lifecycle. Today the launcher’s **Running** tab reopens the retained session.

- [ ] **Open Codex MCP previews beside their originating terminal.** Use the
  originating session ID already sent by the preview MCP to find its terminal
  scene on the paired headset. Request nearby initial placement through the
  existing window gateway and scene adapter. If the terminal scene is absent,
  use normal visionOS placement. Leave user-moved and restored windows where
  visionOS placed them. Verify on a physical headset with two terminals in
  different spots, each opening its own preview.

## Release checks

The launcher has a Project Shortcut widget for room placement. The catalog
comes from the launcher and a tap opens Projects scoped to the selected Mac
and repository. The extension registered on the visionOS simulator, and a
system-opened project link reached the launcher on cold launch. An active
system alert blocked checking the already-open launcher. Validate that path
and physical room placement on the headset.

- The companion suite passed all 79 tests. Lint, TypeScript checking, formatting, native vision-state, terminal keyboard, deterministic asset generation, and the visionOS simulator build passed. The signed Mac package passed its smoke test. The shipped Mac and visionOS bundles contain the same generated thread assets.
- Installed Codex App Server against a loopback model fixture produced one model request, visible partial text, and authoritative final text.
- The paired HTTP integration test covers concurrent submits, viewer and companion replacement, approval races, cross-viewer stop by turn identity, and one native Claude CLI resume across concurrent requests.
- The native transport fixture verifies delayed authenticated thread updates,
  a byte-for-byte 10 MiB artifact with JSON/base64 framing, and release of a
  waiting poll when either route is retired. It then reads the next revision
  after route replacement. The Direct fixture uses pinned TLS on loopback.
  Physical headset radio transitions remain an acceptance check.
- Real Mac WebKit verified local bundle loading, completion and disclosure state, safe Markdown, code Copy, link cards, and bridge sends and interrupts. Five isolated launches measured roughly 0.20–0.28 seconds from starting the local file load to an interactive fixture transcript. That measurement includes fixture data delivery and excludes a real host connection and headset startup.
- The native state tests cover both terminal resume and thread window restoration without the launcher, with explicit close and disconnect treated as different events.
- An initial integration fixture inherited the default Codex installation from the retained service’s filtered environment. Two synthetic threads in the regular Codex home were archived. The retained launcher now carries the deliberately configured Codex home and command. Subsequent fixtures use isolated storage and no live account.

# Vision Pro

[Back to README](../README.md) · [Mac setup](mac-companion.md)

## Build and run on Vision Pro

For development [roll Dev in place](../CONTRIBUTING.md#run-the-companion).
Look for the orange ring around the **SlopZooka Dev** cannon in Home View.
The launcher, widget and windows carry DEV marks. Use the
**DEV** Mac menu and Local Network. For hardware, provision the app
`com.samragsdale.SlopZooka.dev`, its `.LauncherWidget` extension and the
`group.com.samragsdale.SlopZooka.dev` App Group under the same team.
Keep the team and IDs stable across installs.

For Prod, open `apps/vision-client/SlopZooka/SlopZooka.xcodeproj` in Xcode with visionOS
platform support installed. Select the **SlopZooka** scheme. For a quick build
check, choose a Vision Pro simulator. Follow these steps for a physical headset.

1. Pair the headset with Xcode in **Device Hub**. On the headset, enable
   **Settings → Privacy & Security → Developer Mode**, restart when prompted,
   and confirm on the headset. If the option is missing, initiate pairing
   from Xcode first. [Apple’s Developer Mode guide](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
2. Sign in under **Xcode → Settings → Apple Accounts**. In **Signing &
   Capabilities**, enable automatic signing for both **SlopZooka** and
   **LauncherWidget**, choose the same team, and give the targets unique bundle
   IDs under your control, such as `com.example.SlopZooka` and
   `com.example.SlopZooka.LauncherWidget`. [Apple’s device signing guide](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices#set-up-code-signing-for-physical-devices)
3. Register an App Group under your team, such as `group.com.example.SlopZooka`,
   and enable it for both App IDs. Replace the repo’s group identifier with
   yours in [LauncherWidgetShared.entitlements](../apps/vision-client/SlopZooka/LauncherWidgetShared.entitlements)
   and [LauncherWidgetProject.swift](../apps/vision-client/SlopZooka/SlopZooka/LauncherWidgetProject.swift).
   The widget reads the project catalog from that shared container. [Apple’s App Groups guide](https://developer.apple.com/documentation/xcode/configuring-app-groups)
4. Select your physical Vision Pro as the run destination and Run. If Xcode
   offers **Register Device**, use it to include your headset in the
   provisioning profile. [Apple’s device setup guide](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)

## Connect to your Mac

With the companion running, choose a nearby Mac in **Connect to a Mac**, or enter its address manually. The launcher uses the Mac’s computer name. If nearby Macs share a name, the picker also shows their connection addresses. The app tries discovered addresses for the selected Mac in order. If pairing is needed, the launcher opens the number pad. Enter the four-digit code from the matching Mac menu. The headset submits it automatically, stores the pairing in Keychain, and uses the saved connection method on later launches.

The display dismisses after 45 seconds, successful pairing, or an authenticated reconnection by the device that requested it. Late display requests from a recently connected device do not reopen the prompt; other devices can still pair. Repeated display requests are limited to once per minute. Manual host/IP entry remains available behind Enter address manually. A verified IP is never rewritten into an untested hostname.

Pairings are remembered by Mac identity. A new address may need pairing before it can use a saved credential. Pairing errors include the attempted URL. Use **Cancel** to stop a pending connection check or pairing-code submission.

During a connection loss, the launcher keeps your current section and labels worktree status **Last known**. The top-right Mac control shows **Connection interrupted** between attempts and an activity ring while reconnecting. Open it to retry, inspect the address and logs, reload window content, or choose another Mac. A switch clears the previous Mac’s catalogs as soon as the new Mac is accepted. The new catalogs load independently.

## Connection method

In the launcher, open the top-right Mac control and choose **Connection options**. Select **Local Network** (the default) or **Direct to Mac (Experimental)**. Local Network uses the existing Wi-Fi/LAN path and supports web previews. Direct uses a nearby Mac's peer connection, requires macOS 15 or later, and supports control, terminals, and experimental native Mac window previews. Keep Wi-Fi enabled on both devices. Pair once over a trusted Local Network with the updated companion. That connection saves the Mac’s identity and credentials. Direct reuses them and connects without another code or a shared Wi-Fi network. Travel, cold startup without an access point, and sleep/wake still need device qualification.

The choice is remembered for each paired Mac on this headset. A failed Direct connection stays on Direct: use **Try Again** or explicitly choose **Use Local Network**. The app does not silently switch methods. Manual IP/hostname entry belongs to Local Network.

Changing methods reconnects the existing windows while Mac terminals keep running. Web previews show an unavailable placeholder on Direct; their catalog entries remain visible with a reason. A known unavailable preview waits for a supported connection instead of repeatedly trying to open. Switching back reloads still-open previews and may lose unsaved in-page edits. A preview closed while unavailable stays closed. From a disconnected window, choose **Open Launcher**, then open the top-right Mac control to recover.

## Launcher

Dev remembers each window’s last size on this device for the next roll. New
windows use their usual defaults. visionOS still controls room placement and
can constrain the requested size. A shared Mac window keeps its source aspect ratio.

Drag a bottom corner to resize the launcher. The list uses the extra space as you make the window wider or taller.

The app uses a graphite and silver palette. Listening indicators and app icons use soft silver; native controls and the Mac companion dashboard use graphite shades to keep button labels readable. The microphone uses native visionOS glass with a neutral icon when idle and a silver waveform while listening. Motion and status text distinguish listening from idle.

While a list loads for the first time, dim placeholders mark where its rows
will appear. Refreshing a catalog keeps the rows you already have on screen.
If **Running** can’t load sessions, choose **Refresh** to try again. If startup
fails or the Mac needs pairing, open **Connection Settings** from the launcher.
During a connection outage, windows on the same Mac share a connection check
before resuming background updates. They never resend a message as part of that check.

The sidebar remembers your last selection. Use **Settings** for app preferences.

In **Threads**, **Running**, **Repos** and **Worktrees**, search and refresh stay
above the list as you scroll. Search filters the current tab. Select a row to
open it or run its labeled action. The **…** menu on the right holds extra
actions when available.

- **Threads** opens a saved conversation.
- **Repos** creates a new worktree when you tap a repo marked **New Worktree**.
- **Worktrees** opens the selected tool in an existing checkout, including any
  uncommitted edits. The action on each row shows what will open.
- **Running** returns to an existing terminal or active Codex session.

The **Open with** picker stays above the list while you scroll. Choose
**Terminal**, **Claude Code**, **Antigravity CLI**, **OpenCode**, **Codex CLI** or **Codex Chat**.
**New Codex Chat** starts a fresh conversation in that worktree. Tap the
speech bubble beside a worktree to open its saved Codex chat when available.

Tap a repository heading to collapse or expand its worktrees. The heading
and search field stay visible as you scroll. Combine words from the repo,
worktree name, origin, branch or Mac path to narrow the list. Search
includes collapsed groups. Tap **Clear search** to restore the groups you
had open.

Tap **Refresh** after changes in other apps. **Unavailable** means the Mac
could not verify the original checkout. The row stays visible with
launching disabled.

Use the row’s **…** menu for **New Shared Worktree** with the selected tool
or **New Codex Worktree** with Codex CLI. Both start at the current commit
and leave uncommitted edits in the original folder. **Hide in SlopZooka**
only hides the row. See [Worktrees on the Mac](mac-companion.md#worktrees)
for discovery, CLI requirements and ownership.

If a launch loses its reply, retry the same project and tool on the same Mac.
With both apps updated, the launcher reuses the launch ID even if you opened
another project in between. If you finish a Codex launch through **Threads**,
the next tap in **Repos** starts a fresh launch. After restarting the headset
app, check **Running** and **Worktrees** first. **New Shell** always starts a separate session.

**Threads** is a launcher tab for local Codex and Claude Code conversations. Tap
a thread to read it. The page fills the window as you resize it. The transcript
stays centered, and the composer leaves room for the microphone. **Pinned** and **Recent** show five threads each. Choose
**Show more** to reveal the next five in that section. Search covers all threads
in the launcher catalog. Choose **New Codex thread** and a SlopZooka project to send
messages and watch progress live. The composer shows **Stop turn** while Codex
is running. Open that same thread in the Mac dashboard to
watch alongside the headset. Activity can be expanded and running turns survive
closing or reconnecting a viewer. Threads use your selected Local Network or
Direct connection.

When you take off Vision Pro, leave the windows you want to resume open.
On the Mac, choose **Open All in Chrome** below **From Vision Pro** to
pick up as many as six Codex chats and terminals. Losing the connection
keeps those windows on the list. For an idle chat you want to continue in
Desktop, see [Pick up work from Vision Pro](mac-companion.md#pick-up-work-from-vision-pro).

Leave a saved Codex thread open to follow it while Desktop or a terminal
writes. New activity appears in batches as Codex saves it. Scroll up to read
at your own pace or jump to the bottom to follow along. **Saved history**
stays read-only even when a progress indicator is moving.

Use **Enable Writing** to
continue the original when its writer is available. If Codex Desktop or a
terminal holds it, use **Branch Chat** above the composer to continue the saved
history in a new live thread. To isolate the files too, choose **Branch in
New Worktree** in the thread menu or window toolbar. Both actions open a
new window immediately. It shows progress while the Mac prepares the chat,
then displays the fork in place. If the request fails, choose **Retry** in
that window. If an update interrupts the request, the window returns with a
reminder to check **Threads** or retry the original request. It won’t start a
second request on its own. Closing it prevents a late reply from reopening it. The Mac may
still finish creating the chat or checkout. Desktop can hold a writer even
when another chat is selected.

In a writable Codex window, hold the large microphone beside the composer to dictate a prompt.
Release to start the two-second countdown around the draft. Hold again to add
words or tap **×** to cancel. A click and a pulse around the Codex window
confirm the send.
If Codex is working when the countdown finishes, dictation steers that turn.
If the chat is idle, it starts a turn with the thread’s current model. Any
typed draft stays in the composer. Use **Stop** to cancel a running turn.

When you close the final SlopZooka view of a thread, its writer is released
after any running turn finishes. If the Mac dashboard still has that thread
open, it keeps writing enabled. See [Codex Desktop's lock behavior](mac-companion.md#threads)
when taking over a chat from Desktop.

The model picker lists the models and reasoning levels available to the paired Mac.

When more history is available, **Load older messages** appears at the top of
the Codex thread.
Structured questions appear above the composer. In a Codex window, tap
anywhere on a choice to answer immediately. For a group of questions, each
tap advances to the next question and the last tap submits the group.
Choose **Send** for a typed or dictated custom response. In narrow cards,
the response field moves above **Skip** and **Send**.
If the connection drops during submission, you can retry the same answer from
the card. SlopZooka recognizes the retry if the Mac already accepted it.

The empty **Message Codex** field extends across the rounded composer. The
attachment, model and send controls keep their own targets. New replies and
tool groups fade in briefly unless Reduce Motion is on.

Use the plus button or paste to add PNG, JPEG, GIF, or WebP images to a draft.
Hover over or focus a thumbnail to remove it. Sent images open from the
message transcript.

The headset saves unsent **Message Codex** text locally for the same Mac and
thread. Reopening the thread restores the last saved text without sending it.
Erase it or send it successfully to clear the saved copy. Check the transcript
before resending if delivery was uncertain. Reattach files after reopening.
Image-only drafts aren’t saved.

Inline images stay in place while the reply grows. Tap an image to enlarge it.
If the first read fails, the preview tries once more automatically. Use
**Retry preview** if it still can’t load.

Use the row menu's **Resume in Terminal** to continue a Claude Code conversation
with its installed CLI in the original folder. This also works for saved Codex
threads that are available to the terminal. Missing folders still allow reading
saved history. Resuming a thread uses its original CLI regardless of the
**Open with** selection in Repos and Worktrees.

Each thread opens in its own window. The native bar above the window shows
the thread name and connection status. Pinch a Codex title, say the new
name and pause to save it. **Details** shows the repository,
outputs, sources and current activity. The grid button opens the launcher.
In narrow windows, find these actions and branching under **…**.

When a chat is waiting on you, it shows the same orange border as a terminal
alert and **Needs approval** in the ornament. The indicator clears once all
requests are resolved. New requests play the terminal's spatial chime from
the chat window. Turn off **Spatial approval chime** under **Settings → Threads**
to mute it. Existing requests appear silently when you open or restore a window.

Thread messages can show diagrams, math, highlighted code, and local media.
When Codex embeds a PNG, JPEG, GIF, or WebP from the current workspace’s
`.build/` or `outputs/` folder in a reply, tap the image to enlarge it. The
file needs to remain on the Mac where the thread started. Tap
**Run preview** to start an interactive example. Active tool labels shimmer
while their tools run. Tap a running summary to inspect its individual tool
calls. Viewed image thumbnails open at full size. Tool
activity and Sources can show connector logos, custom MCP tool icons, and
public-site favicons.

Codex subagent actions appear in the transcript with an icon and the agent’s
name when available. Tap a group of agents to see each reported status. Active
groups open automatically and remember your choice as results arrive. An
earlier action describes what happened at that point in the conversation.

Local file links open a sheet
in the thread window. The Mac resolves generated files and serves them over the
accepted paired route.

Choose **Repos → New Repo** to create a Git repo on this Mac. It starts on `main` with its first worktree. Open the repo again to create a separate branch and worktree, or use **Worktrees** to return to the first one. Enable **Create on GitHub** only when you want the launcher to create a remote repo immediately. Repo browsing, GitHub owner lookup, and repo avatars use the Mac companion in either connection mode. Your Mac needs GitHub access for those features. Local repos, worktrees, and saved threads remain available if GitHub is unreachable.

**Threads** shows the 25 most recently updated saved Codex threads on the selected Mac. Rows show the thread title, its repo or project folder, and its age in whole minutes, hours, or days. Search titles, folders, or repos, or refresh the list. Select one to resume in its original folder, including folders outside SlopZooka worktrees. Repeated opens reuse its running SlopZooka terminal. Missing folders cannot be resumed. Resumed terminals exit with Codex, and **New Shell** opens a separate shell in the same folder. Codex sessions running in other apps are not tracked here.

Terminal windows keep Interrupt, Stop, and dictation visible. The top-left **…** menu starts with zoom, **Previews**, **Show Terminal Keyboard**, **Ask SlopZooka**, and **Open Launcher**. Shell creation, details, and **Close Window** are farther down the menu.

If Codex opens an **Update available** menu, open **Session Actions (⋯)** in the new terminal. Move the highlight with the arrows in that menu, then tap **Return**. For example, move to **Skip** and confirm to continue with the installed version. Codex owns its update checks and choices, including **Update now**. SlopZooka sends a key only when you press one. The same buttons work in first-run sign-in and trust menus, whose choices can vary by Codex version. If Codex reports that the installed version can no longer start, update it on the Mac and launch again.

Expand **… → Previews** to see the worktree’s apps and discovery notices. Choosing an available app opens its preview in a separate window.

Frontend rows in the launcher and terminal dropdown use the same bordered, rectangular surfaces as repo rows, with compact titles, single-line details, and circular icons. The launcher list sits directly on the page without an extra glass panel. Choose **Add URL** to enter an address in a focused sheet. URL edits update all frontend lists for that Mac together. Windows connected to another Mac keep that Mac's listing; a slow terminal connection does not hold up frontend discovery.

In local browser previews, **Back**, **Forward**, **Reload preview**, and **Close preview** sit to the right of the title, above the page. Look anywhere on an enabled button to highlight its full surface, then pinch to activate it. VoiceOver reads each control by name. Status messages carry the meaning of their adjacent decorative icons.
If a local preview can’t connect, SlopZooka asks the Mac for a fresh gateway address once and keeps the window in place.

### Project Shortcut widget

Open SlopZooka and connect to your Mac at least once to load its projects.
Then open the system **Widgets** app, choose **SlopZooka → Project Shortcut**,
and tap **Add Widget**. Pinch and drag the window bar onto a desk or wall.
Open the widget's **More Options**, choose a **Project**, then tap **Done**.
The picker lists projects from the last connected Mac. On visionOS 27 you
can choose the compact rectangular style or the small square.

Tap the widget to open that repository and its workspaces in the launcher.
**All Projects** returns to the regular list. You can place a different
shortcut in each room. An unconfigured shortcut opens Repos.

## Keyboard and zoom

Selecting a terminal focuses it for hardware typing. Choose **… → Show Terminal Keyboard** to request the full floating keyboard. The request clears when the terminal loses input focus.

With Mac Virtual Display, use the Mac's keyboard and pointer to type in the Vision Pro terminal. Moving the Mac pointer into the terminal and clicking may be necessary to hand off input from the previous window. Pairing SlopZooka connects the terminal to its Mac process. Mac Virtual Display or a keyboard connected to Vision Pro supplies physical keystrokes. [Apple's Mac Virtual Display guide](https://support.apple.com/en-us/118521)

visionOS can still show its compact typing preview with a physical keyboard. Selecting a terminal with an unread alert can clear its badge at the same time the terminal gains input focus. [Apple's keyboard guidance](https://developer.apple.com/design/human-interface-guidelines/keyboards/)

The terminal's **Session Actions** menu has arrow and **Return** buttons that work without keyboard focus. Update the headset app and Mac companion to use these controls. They send input only while the terminal is connected and has keyboard control. If another viewer owns input, close that viewer to release control.

With the terminal focused, select output and press **⌘C** to copy it. **⌘A** selects the terminal buffer, including scrollback. **⌘V** pastes text from the Vision Pro system clipboard into the focused terminal. Update both the headset app and the Mac companion for the terminal selection shortcuts.

Physical **Control-C** sends the terminal interrupt byte through the ordinary input connection. It interrupts the foreground command and keeps the shell/session running. WebKit Control-letter shortcuts (including Control-A/D/E/L/Z) use the same normalization as hardware arrows when the headset omits legacy key codes. Read-only viewers remain read-only; Command/Option modifiers and composition are preserved.

Use the raised-hand **Interrupt** button at the top right to send Escape without changing keyboard focus. The toolbar’s **Stop** button asks for confirmation before ending the session and its attached dev servers. **Close Window** in the actions menu dismisses the window immediately and keeps the session running. WebKit editing events for Return, Backspace, and Delete are routed through the terminal's key handling. Update both apps for separate floating-keyboard control; older companions retain typing focus but may also show the floating keyboard.

Hardware shortcuts preserve Shift, Control, Option/Alt, and Command when WebKit omits legacy key codes, including Shift-Tab, Home/End, Page Up/Down, and F1–F12. Shift/Caps Lock text and punctuation use the committed text from WebKit, including when no `keypress` arrives, without duplicating input already sent by xterm. Committed Option characters retain their native text; dead keys and IME composition remain owned by xterm. Update both apps for these fixes.

**Option+Up** and **Option+Down** reach terminal apps as Alt+Up and Alt+Down. With the terminal focused, visionOS also routes Shift, Option, and Control with arrows and Home/End to xterm, along with Shift+Tab and Option+Return. These include Codex's queue navigation and Claude Code's Shift+Tab mode shortcut. Option-modified typing follows your keyboard layout by default. Turn on **Settings → Terminal → Use Option as Meta** for shortcuts such as Option+B and Option+F in Codex or Claude Code.

Fn/Globe alone sends no terminal bytes. Function or navigation keys produced by Fn work when delivered to the app; macOS/visionOS shortcuts consumed by the system remain system-owned. The terminal keeps xterm’s normal key encoding, so modifiers that its classic protocol cannot distinguish are not assigned invented escape sequences.

Terminal zoom ranges from **10% to 200%**. **Settings → Default terminal zoom** starts at **80%** and persists across app launches. Terminals without a custom zoom follow that default; existing scene zoom preferences are preserved. Reset Zoom applies the current saved default. Use the zoom controls in the actions menu; it stays open for repeated adjustments.

Zoom changes the terminal font size and explicitly refits the emulator and PTY while keeping the web view full size. Older Mac companions without the font-zoom bridge use a scaled logical viewport so their resize observer still refits the terminal. Update both apps for the bounded emulator/PTY grid at extreme zoom.

## Terminal scrollback

On updated headset and Mac builds, look at the terminal text, pinch, and drag down to reveal earlier lines. Pinch to Scroll is on by default when local history is available. It pauses in the alternate screen and when a terminal app asks for mouse reports. Use **Session actions → Disable Pinch to Scroll** to give pinch-drag back to the terminal. Mouse and trackpad wheel scrolling use the existing terminal behavior.

Choose **Session actions → Show Scrollback Strip** for a separate scroll control with VoiceOver page steps. Both preferences are per window. Local history is available in read-only views of running terminals.

Physical headset behavior is still unverified. See the [scrolling investigation and device checklist](terminal-scrolling.md) for platform support and current limits.

## Terminal notifications

Terminal bells (BEL) and desktop notification escapes (OSC 9 and OSC 777) give that terminal an orange border and an **Unread notification** badge. Bring that terminal into the foreground, tap or pinch inside it, use its controls, or type in it to mark the notification read. Selecting another terminal does not clear it. Repeated focus observations, automatic keyboard focus inside an already-active scene, and content reloads do not mark new notifications read. The native transition into the foreground is sufficient; no extra click inside the terminal is required.

New alerts play a short chime anchored to the terminal window's position in the room. Bursts are limited to one chime per second per window. Reconnecting recovers missed notifications silently; replaying output or reloading content does not repeat a chime. Unread state stays with the window during the headset app's lifetime, including content reloads and reconnects.

SlopZooka reports native scene deactivation to terminal programs as focus-out. Codex normally emits notifications only while its terminal is unfocused. Looking or walking away does not necessarily deactivate a visionOS window; if you also want alerts while it retains focus, optionally start Codex with `codex -c 'tui.notification_condition="always"'`. SlopZooka launches Codex normally and does not override its notification settings. See the [Codex TUI settings](https://learn.chatgpt.com/docs/config-file/config-advanced#tui-options).

This handles alerts emitted by the terminal program; it does not infer completion from output text or a process exit. Enable terminal notifications in your coding agent if they are disabled. Update both apps and restart an older Mac session service after ending its sessions to enable alert detection. Test the path from a shell with `printf '\a'`.

## Window names

The header above each terminal shows **repo / worktree / window**. Worktrees default to a short UTC creation timestamp such as **nov-09-2104**. Once the Mac identifies a Codex thread, its saved Codex name appears in the header, wrist menu, launcher, dashboard and Mac menu. An unnamed thread shows a short preview of its first message. A new terminal can still show **codex** or **codex2** until the Mac can identify the thread.

Codex titles are voice-only on Vision Pro. Pinch the title above a chat or a linked terminal, say the name and pause to save. Tap **Save Name** to finish early or **×** to cancel. The new name appears in Codex Desktop too. Earlier terminal nicknames stay local and never replace a saved Codex name.

For a worktree, an unlinked terminal, a web preview or a Mac window preview, pinch the **pencil** beside the name. Type with a keyboard or use the system keyboard's dictation. Choose **Save** or press Return to apply the name. **Cancel**, Escape, or dismissing the editor before saving discards the draft. Failed saves keep the draft for retry. Names allow up to 120 UTF-16 code units. Codex thread and preview names keep interior spaces. Other terminal and worktree names turn whitespace into dashes.

Duplicate labels are allowed. A rename follows the window you edited and keeps its session, preview source, and worktree binding. Terminal names follow the running Mac session across window closures, reconnects, headset rebuilds, and HTTP companion restarts. The launcher, dashboard, and wrist menu show the same terminal names. Preview names belong to this headset's saved window layout and return with restored previews. A clock by the pencil means the preview name is waiting to sync to the Mac. Closing a preview removes its layout entry.

Web preview headers include the repo and worktree when the Mac can match the local server directory to a managed worktree. Mac window previews default to the source app and window title.

## Dictation

SlopZooka shows live words using Apple’s SpeechTranscriber on Vision Pro
when a model is installed for your locale. It requests missing models in
the background. While a model downloads or if your locale is unsupported,
the previous Apple recognizer takes over. That recognizer may need a network
connection if on-device recognition is unavailable. Try a hold before flying.

In a Codex chat, on-device dictation and voice renaming use up to 40
vocabulary hints from that window. The selected model, repository, branch
and title take priority, followed by technical terms from visible messages
and recent turns. Scroll to the
code or message you want to discuss before holding the microphone. Hints help
with names and spelling, but do not guarantee an exact match. SlopZooka also restores familiar spellings like SwiftUI when they appear in the hints. Each hold keeps
its own vocabulary through pauses. Hints are omitted if Apple needs network
recognition. Terminal dictation does not inherit terms from another window.

You can also use [voice naming](#window-names) for worktrees and local terminal names. Pinch the name in the terminal header, speak and pause to save. A worktree rename updates sibling windows and repo listings. Naming works while the terminal renderer reconnects. Send, save, or cancel an existing voice draft before switching voice tasks. Terminal naming uses the Mac session service's rename support. An older running service may need an update and restart after its sessions end.

Look at the large glass microphone at the bottom right of a terminal or thread, then **pinch and hold** while speaking. The transcript floats slightly in front of the window and moves with it. The microphone and **×** stay on the window. Keep holding through pauses or while looking at another window. In narrow windows, the transcript shifts aside to keep the microphone and **×** clear. Long drafts fade at the top edge of the glass as the latest words scroll into view.

Release to finish transcription. A silver line traces the inside edge of the glass draft for **two seconds**, then the message sends with Return. During the countdown, hold the same mic again to append more words, or tap the **×** above the microphone to discard the message. The **×** stays available while the draft can be canceled. The next release starts a fresh countdown. Ask also has a two-second cancel window. A short mechanical click and a pulse around the window confirm delivery. The transcript fades out in place.

Pauses and long recordings keep appending to the same draft while you hold. Long drafts scroll to the newest words at the bottom; older text fades at the top, and you can scroll back to review it. Recording and recognition handoffs keep the same card without a separate Send button. The waveform follows microphone energy with smooth motion between measurements; no audio is retained for this visual feedback. Reduce Motion disables that interpolation. A listening border marks the destination. The same control works in normal and immersive modes, with no automatic head or eye targeting. Renaming and bug reports keep their own save/review controls.

If the Mac disconnects while you’re holding the mic, **keep holding and talking**. If the connection returns before you release, the usual countdown applies. Releasing while offline keeps an unsent draft, even if the Mac reconnects while transcription finishes. A disconnect during the countdown cancels the send and keeps the draft.

Backgrounding the window or interrupting the pinch also pauses dictation. You can use another thread or terminal’s mic while the draft stays in its original window. Once connected, hold and release the original mic to continue and send, or use **×** there to discard only that draft. Listening never resumes on launch or reconnect.

A full headset app update stops recording. When the original terminal or thread returns, its **paused draft** shows the last recognized words saved before the update. Check the end of the draft, then hold the mic to append or tap **×** to discard. Words spoken while the app is closed won’t be captured. The app saves unsent text locally on the headset, excludes it from backups, and removes it when you cancel or delivery starts. It saves no audio. Deleting the app removes these drafts.

Terminal delivery gives a silent connection four seconds per attempt and retries once if the terminal is still available. **Retry** appears when delivery remains unconfirmed and preserves the command ID and destination to avoid duplicate input. Reconnecting never starts the microphone or sends on its own.

## Immersive mode

Select **Immersive** beside the Mac connection in Launcher to enter from any tab. Select **Exit Immersive** in the same spot to leave. In a narrow window, look for the headset icon. Choose your wrist in **Settings → Immersive workspace**. Your room and SlopZooka windows stay visible. Other apps are hidden until you exit. Immersion starts off each launch.

Allow hand tracking, then raise your selected wrist and turn your palm toward you. Look at **Launcher** or a recent terminal and pinch with either hand. You can also touch a button directly. With hand tracking enabled, the menu follows the same hand anchor as the skeleton while you press. Small movements are damped to keep the buttons steady while you poke. The button you first pinched keeps the gesture until you release. Lower your arm or turn it away to hide the menu.

Choose **Position** to change how the controls sit on your arm.

- **Inner** sits just below the wrist crease on the palm side. Try this first with your elbow relaxed.
- **Outer** works like a watch. Turn the back of your hand toward you.
- **Float** opens above your raised wrist on the palm side, leaving your hand visible.

The chevron folds the three recent terminals away or brings them back. **Compact wrist menu** remembers that choice. Terminal dictation temporarily hides the controls. Use the return arrow on the wrist or turn off Immersive mode in Settings to exit. Without hand tracking permission, try touching the buttons on the back of your wrist directly.

### Hand tracking guides in Dev

Dev turns on **Hand tracking guides** at launch. To hide them for the session, turn them off in **Settings → Immersive workspace**. Cyan segments show tracked joints and orange marks estimates. Pink dots mark the tracked thumb and index tips. During a mic hold, pink lines connect them to the orb. The green index dot and skeleton share one visionOS fingertip anchor. The green wrist dot is a separate reference. If fingertip tracking drops out, the skeleton hides until the same anchor returns. Compare the green index marker to the pink index tip while still and after moving. The wrist marker can be hidden by the hand or controls. A white dot marks each wrist and a white line connects the selected wrist to the center of the controls.

These are ARKit estimates. You can see them in a developer recording even when the real room and your hands are missing. The overlay does not save hand poses or start recording.

### Voice Magic

Enable **Voice Magic** in the same section and allow hand tracking. While holding the mic, roll your wrist or twist your pinch to turn the orb. Its light keeps that angle through release. The waveform stays connected to the window. Between holds, tap the tile showing your effect and particles on your wrist. Use the arrows to switch **Effect** and **Particles** independently. Tap the tile again to return to recent terminals. SlopZooka remembers both choices.

In **SlopZooka Dev**, the first Orb starts with **Plasma → Star → Solar → Eclipse → Opal**. A Dev update keeps your previous choices. Use a scratch terminal with a blank editor open for your first try. The mic sends real input with Return after two seconds. Tap **×** during the countdown to discard it.

Look at a terminal mic, pinch and hold, then speak. The light follows the midpoint between your thumb and index finger. If you turn your palm down, it uses the visible tip or estimates the pinch from the tracked joints.

- **Orb** pulses with your voice. Try whispering, then speaking up.
- **Comet** draws a violet ribbon. Trace a loop and let it reel in.
- **Fireflies** trail your hand. Sweep sideways, then stop to let them gather.
- **Waveform** connects your orb to the center of the terminal. Three luminous strings sway as you move and ring when you stop. Each syllable travels down the strings and lights up the bead at the window.

Choose **Particles** to change how the light looks for all four effects. Changes apply on your next hold. The wrist button changes the effect and keeps your particle choice.

- **Flow** is the default. Each syllable sends a pulse through a trail of sparks.
- **Filaments** winds thin strands around your pinch. **Classic** keeps the original small glow.
- **Plasma** lets you pick a **Shape** and **Color**. SlopZooka remembers both when you switch effects.
- **Aurora** sends points of light up a folded green curtain. Follow the gold edge as the tips turn violet.
- **Ink** curls two red plumes around a glowing pearl. Gold flakes catch the light as the plumes roll over.

Try **Orb** with one of the last three. Hold still and move your head a little to see around the folds. Each syllable sends a wave out from the center. Sweep sideways and stop to see the fluid catch up.

For a tiny sun, choose **Plasma → Star → Solar**. Open **Solar look** to pick a star. SlopZooka remembers your pick when you switch away.

- **Classic** keeps the original golden star.
- **Photosphere** has dark, slowly turning sunspots. Watch the tiny jets of gas around the rim.
- **Eclipse** has a dark center and a slowly turning crown. Say a word to light a bead under a rising flare.
- **Magnetar** spins a violet disk around a blue star. Listen for a pause between words and watch the pulses travel up and down the jets.

Choose **Eclipse color** to change the crown and the light it casts. **Gold** is the original. **Tide** has mint flares over deep blue gas. **Blood Moon** has scarlet rays and a copper rim. Try **Opal** and lean to one side to see violet and icy blue slide around the rim. SlopZooka remembers your color when you switch stars.

On visionOS 27 and later, try holding one of the new stars near your desk. It can cast a little colored light on nearby surfaces. With **Eclipse**, look for a shifting pool of light just below the star. The light switches off if the headset gets too warm.

With **Eclipse**, hold the star a little off to one side of the terminal. Flick upward and let go. The crown squeezes in, flashes and spills into two streams that meet in front of the window, at the center for Waveform and near the bottom for other effects. Listen for a low rush at the star and a finer hiss that races ahead to the glass. Both start after recording stops and cut out if you catch the star.

Try a short word, then hold a vowel. The glow pulses with the flares and settles between syllables. Watch your thumb and index finger as a bright arch passes close to one of them. The app draws translucent light over the tracked fingers while visionOS shows your hands in passthrough. The glow clears when you let go or tracking loses a finger. No camera access is required.

Pinch and wait a beat. Wisps of fire curl in from around your fingers and feed a tiny ember. As the mic picks up your first words, they spiral tighter and the star lights up. You can also start talking right away. The effect follows the mic level, so nearby sounds can light the star too.

Pause to watch little loops of fire curl above the surface. Say a few words to launch taller flares. Follow a bright knot up one side of the arch and back down the other. A second syllable can set off another flare before the first one lands.

Keep pinching and sweep your hand sideways. The bright center stays close to your fingertips. The thinner gas peels away in twisting sheets, with some strands racing ahead of others. Stop sharply and the edges keep flowing for a moment.

Try drawing a loop in the air. Thin trails of plasma peel off the star and trace the curve, even when you're quiet. A quick flick draws them out farther. Stop and watch the strands curl back in, leaving a brief glow where they land.

Let go while holding still and the terminal draws the star straight in. Try opening your fingers halfway through a quick sideways flick. The star follows your throw for a beat. As it turns, bright strands peel off and race ahead to the terminal. Watch the wisps behind the star whip around the same bend and spiral in last. You can throw up or away from you, too. It always heads for the same terminal.

When the first strands hit, a ripple spreads from the landing point. Watch it split along the bottom edge and race up both sides of the terminal. The two sparks meet at the top as the last wisps disappear.

You can still catch the star while the edges glow. Hold the same mic again during the countdown to draw it back between your fingers and keep talking. The ripple stops as soon as you catch it.

**Vortex** winds two currents around an open center. Look through it, then move to the side. **Bloom** opens a flower as you speak and sends pollen up the petals.

**Automatic** keeps each shape's original colors. Try **Solar**, **Glacier**, **Orchid** or **Jade** with any shape. The [Voice Magic lab](../prototypes/terminal-controls/README.md#inspect-plasma) can replay the same phrase across shapes or colors and turn your favorite through 360° without sending anything.

Release after words appear to send the draft to that terminal. During the two-second flight, hold the same mic again to add more or tap **×** to discard. Each effect has a confirmation sound that plays with the border pulse on successful delivery.

Keep your hand in view. Losing hand tracking can hide the effect. Only the mic gesture controls sending. If hand tracking is unavailable or Reduce Motion is on, use the normal transcript and countdown. You can turn off Voice Magic and keep the wrist controls.

Want to play without sending anything to a shell? The [Terminal Controls Lab](../prototypes/terminal-controls/README.md#try-voice-magic) has a hands-free tour and a practice stage with simulated speech.

## Terminal lifecycle

Open **Running** in the launcher to return to a terminal or Codex thread on
the selected Mac. The list includes terminals with closed windows and Codex
threads that still hold a native writer, even between turns. Tap a row to
reopen its existing window or session. For a writer held in Codex CLI, use
its terminal row. To read retained output from an exited process, use
**Worktrees → … → Exited Terminals**.

Use **… → End Session** in **Running** to stop a terminal and its attached
dev servers, or to interrupt a Codex turn and end its live session. A Codex
chat remains available in **Threads** after its live session ends.

The terminal’s **…** popover uses separate rounded action rows and circular zoom
buttons, with space between their gaze targets. **Report a Bug** opens a native
voice sheet after the popover closes, including while the terminal is disconnected.

- A worktree is a git worktree. Each worktree can have multiple independent terminal sessions.
- Opening a session attaches a viewer. Closing a window or losing the network detaches it without killing the process.
- Sessions reappear in the launcher after restarting the headset app. Reopening restores the current screen, including the alternate screen used by TUIs.
- **New Shell** adds a terminal to the same worktree. The toolbar’s **Stop** button confirms before explicitly stopping the process and its current descendants. Ending an already exited session removes its retained screen.
- Sessions survive client disconnects and menu/HTTP companion restarts. They do not survive session-service crashes/restarts or Mac reboots. Processes continue running until explicitly ended or the session service stops.
- Terminal viewers retry interrupted connections automatically, including stalled connection attempts. After detecting a restarted Mac companion, the headset refreshes visible terminal content in the same windows. If recovery still stalls, use **Reload Content** in the terminal’s actions menu or **Reload All Window Content** in the launcher’s connection panel; these preserve running sessions.
- If dictation delivery is unconfirmed, tap a mic in another window to review the pending draft. **Retry** sends the same message to its original destination when available. **×** discards the draft and frees the microphone.
- One viewer controls keyboard input and terminal size. Additional viewers are read-only; control transfers when the controlling viewer detaches. Native dictation is an authenticated host command and is ordered with keyboard input.

## Window recovery

The ring around the SlopZooka icon shows when a window is loading. If you
see a warning triangle, follow the message below the icon. **Retry** asks
SlopZooka to load the same window again.

Windows stay tied to the companion that opened them. If you switch companions,
use **Connect to Companion** in a restored window to return to its paired
address. If the address is unavailable, select the original companion in the
launcher. If the window asks you to pair, choose **Open Launcher** and enter
the code from that Mac. The window resumes loading after pairing.

The companion saves the intended set of terminal and preview windows in `SLOPZOOKA_HOME/window-layouts.json`, separately for each headset installation's client ID. Update both apps to use this feature. The headset keeps a small outbox of unacknowledged open/close changes, so a disconnected close or interrupted save can be retried after reconnecting. A native rebuild over the existing installation retains that client ID; deleting the app's data creates a different client.

Every scene can start recovery, including when the launcher is closed. Existing system-restored windows resolve their content again; missing intended windows are opened once. Closing a window updates the saved layout without ending its terminal process. Backgrounding, disconnecting, or rebuilding the headset app does not close the saved windows. HTTP companion restarts preserve sessions. Sessions lost to a session-service restart remain unavailable; recovery never silently launches replacement shells. Preview windows resolve fresh gateway URLs and trust material from the Mac, including after detecting a new HTTP companion instance. Cookies and browser navigation history still belong to the WebView and do not survive native process replacement.

Reloading a preview keeps its current content available while reconnecting. Reloading again, or closing and reopening it, starts fresh recovery without waiting for an older stalled request. Late rename replies cannot restore a terminal whose session has ended.

visionOS owns physical placement and room locking. Recovery preserves content IDs and reuses scenes that visionOS restores. On the first launch after a Dev update, automatic opens wait three seconds from the first active scene. Manual opens still work immediately. **Open Launcher** requests the same launcher each time.

With a single active launcher, SlopZooka suggests placing the first new terminal to its leading side and the first new thread to its trailing side. These are initial placement hints. A reopened window can have a different native session or position. Check placement and lock state on the headset after an install.

## Diagnostics

Native actions, state changes, errors, and terminal WebView events are buffered
locally and uploaded through the existing paired connection to their Mac. Each
Mac receives its own events even when another Mac is selected. The buffer is
limited to 8 MiB in memory; reconnect retries preserve event identity, while an
app restart loses unsent history. Logging does not wait for the network before
performing an action. See [Mac diagnostics](mac-companion.md#diagnostics) for
retention and capturing raw evidence from `SLOPZOOKA_HOME/logs` before logs rotate. The incident timestamp
is an anchor for future bug-report tooling; capture does not filter device events
by it. Only the debug panel observes the shared recent-entry ring, so transport
and outbox state do not invalidate terminal views.

To investigate a missing launcher, find `launcher.open.dispatched` and its
source in the Mac logs. `launcher.open.existing` lists known launcher sessions
at dispatch. Compare the `sceneId` in `scene.attached` across launches to
check for session reuse. Older builds may have left sessions untagged.
Within a launch, join `scene.observed` to the attachment by `presenterId`.
An active phase alone cannot establish visibility, gaze, position or room lock.
Detaching a view can happen without a permanent `scene.discarded` event.

Connection diagnostics include the selected method, route revision, action ID,
and first native failure at each stage (such as TLS setup or admission). Failed
uploads remain queued for that Mac and follow its replacement connection; they
never switch connection methods on their own. After reproducing a disconnected
failure, reconnect before capturing the report so the Mac can collect that
headset's buffered evidence. Repeated byte-channel failures are sampled, so a
quiet log is not evidence that the connection recovered.

For typing lag, note the time, connection method, and whether you are using Mac
Virtual Display keyboard sharing or a keyboard connected directly to Vision Pro.
Terminal diagnostics summarize input delivery, the trip to the Mac's PTY service,
and browser output queues and parsing without recording typed text. Reproduce in
both a quiet shell and a busy terminal, then capture from that terminal's Mac.
See [investigating terminal lag](mac-companion.md#investigating-terminal-lag) for
the measurements and their limits.

In a terminal’s **… → Report a Bug**, a native sheet starts listening with the same
microphone orb used by terminal dictation and title renaming. Pauses keep your
draft. Tap the orb to pause and edit, or **Review Public Report** to finish
transcription and inspect the exact public text. An existing unsent terminal
voice draft is paused and preserved; finish/discard it before dictating the
report, or type the report instead. Denied microphone permission still allows typing.

The terminal’s Mac saves a diagnostic snapshot after the headset attempts to flush
its outbox. Logs stay local. **Create Public Issue** posts to `sragss/slopzooka`
using the Mac’s GitHub credentials, showing the account before submission. Nothing
is published on a pause or when opening the sheet. If credentials or the Mac are
unavailable, **Review on GitHub** opens your prepared public draft in the browser.
Expired reviews and connection/account rejections keep your text and offer **Edit**
or **Review Again**. Re-review refreshes the account and requires another explicit
**Create Public Issue** action. Timeouts, cancellation during submission, and other
uncertain responses keep native resubmission disabled; check existing issues
before using the browser fallback to avoid duplicates. See [bug reports](mac-companion.md#bug-reports) for privacy,
local snapshot access, and retention.

## Mac window previews (experimental)

Open **Frontends → Mac windows** in the launcher. Native window previews are available by default; macOS requires Screen Recording access before listing or sharing windows. Select a window to share its full content, including
any Simulator toolbar. The Mac supplies the aspect ratio, so an iPhone Simulator
can open as a tall preview. The native video surface uses continuous rounded corners, consistent with web previews.
Reload and the actions menu sit above the content,
leaving the bottom resize handles clear. **Close Preview** is in that menu;
closing a preview does not quit the source app or end any terminal.
The preview retries a temporary capture failure on the same Mac window.
Use **Reload** if those attempts run out. Permission, lock and closed-window
messages still identify what needs attention.

Native previews use the selected Local Network or Direct to Mac route. Local
Network capture requires macOS 14+; Direct requires macOS 15+ and prior LAN pairing.
Two simultaneous native streams, app restart and return to LAN have passed a
physical-device check. Direct remains experimental; travel, sleep/wake and capacity
are not yet qualified.

1. In **Mac windows**, choose **Request Access**, then respond to the system prompt on your unlocked Mac.
2. If there is no prompt or you previously denied it, choose **Open Mac Settings**. You can also open **Screen Recording Settings…** from the SlopZooka menu on your Mac. In **System Settings → Privacy & Security → Screen & System Audio Recording**, enable the app shown in the prompt. For a packaged build, use **+** to add your running copy of SlopZooka if it is missing.
3. If macOS asks you to quit and reopen SlopZooka, do so on the Mac. Terminal sessions keep running. Choose **Check Again** on the headset to verify access and refresh the window list. If an existing preview loses permission, its own window offers the same controls.

Screen capture requires Screen Recording permission. Computer-use control has its own permission requirements. Development and ad-hoc builds may need permission again after rebuilding.

These previews carry video. Interact through the Mac app or an agent's existing
Mac computer-use tools. A locked Mac, closed source, revoked permission, or stalled
stream clears the image and reports its state. Temporary stream interruptions get
three bounded reconnect attempts; Reload remains available. After the capture
provider restarts, select the current window again: SlopZooka will not silently
substitute another window with a similar title. Locked-desktop
fallbacks, attention-based quality changes, and automatic app launching are later
steps.

## Experimental voice coordinator

Choose **Ask SlopZooka** in the launcher sidebar or in a terminal’s actions
menu. If access is needed, Ask starts with a dedicated microphone and speech
permission screen. Choose **Enable Microphone** to continue or **Not Now** to
close Ask. Once access is available, hold the microphone, speak, and release
to start the two-second cancel window.

Opening from a terminal carries its worktree context. The same panel remains
usable after closing the launcher. **Stop** cancels the latest request while
keeping its apps and windows. **Details** contains full results and approvals.
See [the coordinator guide](coordinator.md) for setup and current limits.

**End Session** also closes previews opened for that terminal. A shared preview stays open until its last owning session ends. Closing just the terminal window preserves its previews. Independently opened previews and those saved by older builds without a session association are kept.

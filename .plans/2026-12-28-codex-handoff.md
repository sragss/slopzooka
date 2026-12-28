# Codex writer handoff on macOS

December 28, 2026 · [Menu guide](../docs/mac-companion.md#pick-up-work-from-vision-pro) · [Earlier Threads design](2026-11-30-native-thread-timeline.md)

## Recommendation

For a group of headset sessions, use **Open All in Chrome** below **From Vision Pro**.
Keep running turns and CLI processes on the Mac that owns them. Use **Move to
Codex** for an individual idle chat when you want to continue in Desktop and
can accept that Desktop might hold onto it.

## What changed since December 18

Desktop on the test Mac went from 26.1212.21740 to 26.1218.51550. Its bundled
CLI is 0.180.0-alpha.5.1. The standalone CLI went from 0.175.0 to 0.179.0.
A managed 0.180.0 daemon is now running. The installed Desktop still starts
a separate private App Server. During inspection that process had 66 writer
lock files open. Idle chats can contribute to that count. The presence of a
shared daemon tells us little about which server owns a given conversation.

The [0.180.0 release](https://github.com/openai/codex/releases/tag/rust-v0.180.0)
still has an [exclusive writer per saved rollout](https://github.com/openai/codex/blob/rust-v0.180.0/codex-rs/rollout/src/writer_lock.rs).
I found no supported takeover request in the
[App Server protocol](https://github.com/openai/codex/blob/main/codex-rs/app-server-protocol/schema/json/ClientRequest.json).
The owner can unsubscribe its own connection. The default unload delay starts
after the final subscription goes away. Finishing a turn or selecting another
chat does not establish that condition. See the
[App Server documentation](https://learn.chatgpt.com/docs/app-server).

All five previously tracked reports remained open when checked.

| Issue | What matters here |
| --- | --- |
| [#37403](https://github.com/openai/codex/issues/37403#issuecomment-7960367434) | A local reader can report `notLoaded` while another process holds the writer. |
| [#40134](https://github.com/openai/codex/issues/40134) | Connecting Desktop to an externally managed App Server remains a request. |
| [#41014](https://github.com/openai/codex/issues/41014) | The macOS Desktop launch configuration can prevent using the local daemon. |
| [#56378](https://github.com/openai/codex/issues/56378) | The explicit-unsubscribe patch is an independent experiment. |
| [#56357](https://github.com/openai/codex/issues/56357) | Desktop, CLI and Remote clients can still use competing servers. |

Two newer reports match this workflow closely. [#69341](https://github.com/openai/codex/issues/69341)
covers a terminal-started chat on macOS. [#70061](https://github.com/openai/codex/issues/70061)
asks for an explicit per-chat release action in Desktop. Both remain open.
[SlopZooka PR #106](https://github.com/sragss/slopzooka/pull/106) lets viewers
follow saved history while a different app writes.

## Local evidence

These checks used synthetic conversations, disposable homes, and a loopback
model stub. They did not move any real conversations.

- **Two independent App Servers.** Started the bundled binary and the managed
  daemon binary separately over stdio with unload delay set to zero. After a
  completed turn the other process reported `notLoaded` on read and rejected
  resume with an active writer error in both directions. After the owner
  unsubscribed the exact same ID resumed in 7 and 18 ms across the two trials.
  A separate run observed `thread/closed` and the lock file disappearing.
- **Six attached chats.** Ran the SlopZooka live service code against the
  standalone CLI. The bundled runtime could not resume the selected chat until
  SlopZooka released it. The verified switch took 24 ms and preserved its ID.
  The other five remained exclusively writable by SlopZooka. These are
  backend observations. They exclude launching or navigating a GUI.
- **Browser handoff.** A fresh Chrome profile and separate WebKit views each
  opened five chats and one retained terminal through distinct one-use links.
  Each reached the requested session and rendered. No prompt, interruption or
  extra terminal was needed.
- **Six saved chats.** Concurrent reads initially hit the four-reader ceiling
  and retried. A bounded queue allowed all six tabs to load without a history
  error while retaining that ceiling.
- **Six attached Chrome tabs.** Six idle HTTP/1.1 polls delayed a local health
  request by 2,692 ms. Limiting concurrent blocking browser polls to three
  brought the same check down to 2 ms on the next run. Timing will vary by
  machine and workload.

## Interpreting the menu

The list reflects up to six desired headset windows, ordered by the Mac's
receipt of opens, focus changes and accepted headset actions. Background
polls never count. The menu shows the last headset interaction time. A question
bubble marks an open question and a bell marks a pending approval. A saved row
that launches Desktop says **Opens in Codex**. A change in focus between
selection and opening cannot replace the selected threads with different
ones. Closing a window removes its listing when the Mac receives
the change. A disconnection leaves it intact. On the current service a clean
last-viewer close has a two-second grace period. A lost viewer can leave an
idle chat attached for about ten minutes. A running turn takes precedence.

A saved chat may still have an external writer. A resumed terminal has a known
thread ID. A fresh CLI might have none or several. A single observed writer in
the terminal's process tree helps identify it. An ambiguous terminal keeps its
exact PTY link. Ended sessions and ordinary returns to a shell drop out.
Custom wrappers and shared daemon processes can obscure this distinction.

Desktop supports [local thread links](https://developers.openai.com/codex/app/commands/#deep-links).
The installed app's navigation code prefers an existing window and can
create one if necessary. The Mac can detect a rejected launch and fall back
to Chrome. It cannot verify that Desktop displayed the chat or acquired the
writer after accepting the URL. The release and the next resume are separate
operations. No lock files are changed by SlopZooka.

## Remaining checks

Use a disposable chat to verify visible Desktop window reuse, then attempt
the return trip while Desktop stays open. On device, verify focus order,
headset battery loss, and closing a window before disconnecting. Check
Mac sleep and wake with the laptop workflow. No Mac service can run turns
while the machine is asleep. Unsent drafts remain on the originating device.

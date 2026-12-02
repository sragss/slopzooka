# Terminal command retry

A successful PTY write can precede a dropped HTTP acknowledgement. The next explicit retry should keep the command ID, destination, and text. While the same session still remembers that ID, the Mac should acknowledge the retry with one submission to the PTY.

TLC checks one retained command, one session, and at most two attempts. Its replay loses the first acknowledgement after the PTY write, then retries and accepts the second reply. The Swift replay exercises the production voice controller and companion client with synthetic recognition and a held HTTP response. A loopback adapter forwards the request to the real Mac session service. The replay compares attempt and retry state plus the service's PTY submission count after each event. A shell barrier also checks that the command's side effect occurred once.

The guarantee is scoped to the live session and its retained command IDs. Command ID eviction, session service loss, microphone behavior, real network scheduling, and terminal rendering are outside this model. A matching reply can acknowledge submission to the PTY, and the synthetic shell check verifies the concrete test command's effect.

Run `pnpm test:terminal-command-model` on macOS with Java and Xcode command-line tools. Native CI reuses the existing Swift executable and pinned TLC jar. See [verification and upstream references](../README.md).

To check regression sensitivity, temporarily remove the deduplication branch in `SessionManager.paste`. The replay fails on retry because it observes two PTY submissions. Restore the branch after the check.

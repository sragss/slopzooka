# Window layout model and replay

## Why we use it

The headset keeps pending open and close intent. The Mac holds the durable desired layout for each client. A save can succeed on the Mac while its reply is delayed or lost. A newer headset close can arrive during that save, and a revision conflict can require fetching and rebasing onto a different Mac layout. These independent events create orderings that are easy to miss in hand-written tests.

The existing Swift fixture increments the revision on every successful PUT. The Mac keeps the revision on an unchanged save. Both behaviors can appear consistent within their own tests. The replay uses the real layout protocol on both sides so the shared expectation runs against the same revision behavior as the product.

## What it checks

TLC exhaustively checks the bounded model with two window IDs, one client, up to three revisions, and one in-flight save. It checks that an older successful save preserves a newer close and that a revision conflict preserves the Mac layout. It also emits two fixed schedules from those same transitions:

- Open a window, let the Mac save it, close it on the headset before delivering the acknowledgement, then restart and flush the close.
- Lose a committed reply, restart and retry the same layout without advancing its revision, then race a close save against a different window opening. Retry the conflict and retain the other window.

The native replay uses production `WindowPersistence` and `CompanionClient`, isolated UserDefaults, a loopback HTTP listener running the real Express layout routes, and a real `WindowLayoutStore` backed by temporary files. The transport holds requests and replies at the trace boundaries. After each event, the replay compares effective headset windows, persisted intent for the edited window, Mac window IDs and revision, and the status and contents of any in-flight save.

This can catch regressions that resurrect a closed window, lose a pending close on restart, overwrite an unrelated window after a conflict, or advance a revision on a duplicate save. It also gives changes to either implementation a shared set of expected results.

## Limits and maintenance

The exhaustive check covers the model's declared bounds and actions. The implementation check exercises the two emitted schedules. A rule missing from both can pass, and replay coverage grows as we add new schedules for meaningful races. Build new cases around an explicit user-visible invariant and check that reintroducing the faulty behavior makes the replay fail.

This model covers open and close persistence. Renames, preview ownership, host switching, transport authentication, and parallel synchronization by different clients have their own behavior and tests. The restart step recreates the Swift persistence object with the same UserDefaults. Crash consistency under a power loss, visionOS placement and scene callbacks, and PTY lifetime require their respective storage, integration, or device tests.

## Run it

Run `pnpm test:window-layout-model` on macOS with Java and the Xcode command-line tools. The runner downloads the pinned TLC jar and verifies its SHA-256 checksum. Set `TLA2TOOLS_JAR` to an absolute path to reuse a trusted local copy. CI runs the replay using the already compiled `WindowGatewayChecks` binary, so it adds no second Swift build.

To check sensitivity to the late-save regression, temporarily remove the equality guard from the acknowledgement loop for `changes` in `WindowPersistence.synchronize`. The replay fails at `newer_close`, step 5, because the old acknowledgement clears the newer close. Restore the guard after the run.

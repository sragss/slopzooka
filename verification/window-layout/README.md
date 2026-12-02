# Window layout model and replay

## Why we use it

The headset keeps pending open and close intent. The Mac holds the durable desired layout for each client. A save can succeed on the Mac while its reply is delayed or lost. A newer headset close can arrive during that save, and a revision conflict can require fetching and rebasing onto a different Mac layout. These independent events create orderings that are easy to miss in hand-written tests.

The existing Swift fixture increments the revision on every successful PUT. The Mac keeps the revision on an unchanged save. Both behaviors can appear consistent within their own tests. The replay uses the real layout protocol on both sides so the shared expectation runs against the same revision behavior as the product.

## What it checks

TLC exhaustively checks the bounded model with two window IDs, one client, up to three revisions, and one in-flight save. It checks that an older successful save preserves a newer close and that a revision conflict preserves the Mac layout. It also emits two fixed schedules from those same transitions:

- Open a window, let the Mac save it, close it on the headset before delivering the acknowledgement, then restart and flush the close.
- Lose a committed reply, restart and retry the same layout without advancing its revision, then race a close save against a different window opening. Retry the conflict and retain the other window.

TLC also emits the reachable transition graph from the invariant check. The runner generates paths through depth six and chooses up to 24 by coverage of events, adjacent event pairs, and save outcomes after different remote-open orders. The selection is deterministic. It visits distinct histories that converge on the same model state, which matters when the implementation retains information the model abstracts away. Both fixed schedules still run in CI.

The replay uses production Swift `WindowPersistence` and `CompanionClient`, isolated UserDefaults, a loopback HTTP listener running the real Express layout routes, and a production `WindowLayoutStore` backed by temporary files. The transport holds requests and replies at the trace boundaries. After each event, the replay compares effective headset windows, persisted intent for both IDs, Mac window IDs and revision, and the status and contents of any in-flight save.

The expanded check found a revision mismatch. A pending headset open followed by two remote opens in reverse ID order left the Mac with the same windows Swift submitted in sorted order. The Mac treated the permutation as a write, advancing the revision from 2 to 3. That could reject a concurrent writer holding revision 2. The Mac now compares records by ID, so a reorder keeps the revision and a change to a record still advances it.

## Limits and maintenance

The exhaustive check covers the model's declared bounds and actions. The implementation check samples paths that avoid repeating an abstract state and finish with no outstanding save. It can miss deeper or repeated cycles, unmodeled actions, and behavior hidden by the compared fields. Keep longer regression paths as fixed schedules when their ordering matters. Verify that restoring the faulty implementation causes the replay to fail.

This model covers open and close persistence. Renames, preview ownership, host switching, transport authentication, and parallel synchronization by different clients have their own behavior and tests. The restart step recreates the Swift persistence object with the same UserDefaults. Crash consistency under a power loss, visionOS placement and scene callbacks, and PTY lifetime require their respective storage, integration, or device tests.

## Run it

Run `pnpm test:window-layout-model` on macOS with Java and the Xcode command-line tools. The runner downloads the pinned TLC jar and verifies its SHA-256 checksum. Set `TLA2TOOLS_JAR` to an absolute path to reuse a trusted local copy. CI reuses the compiled `WindowGatewayChecks` binary and the graph from the invariant check. Run `SLOPZOOKA_LAYOUT_EXPLORE=wide pnpm test:window-layout-model` locally to search through depth eight and replay up to 192 generated paths. The runner reports the number of paths considered and the number replayed.

To check sensitivity to the late-save regression, temporarily remove the equality guard from the acknowledgement loop for `changes` in `WindowPersistence.synchronize`. The replay fails at `newer_close`, step 5, because the old acknowledgement clears the newer close. Restore the guard after the run.

To check sensitivity to the reorder regression, restore the order-sensitive array comparison in `WindowLayoutStore.put`. The generated `open(a) → remoteOpen(b) → remoteOpen(a) → begin → commit → deliver` path fails at the commit.

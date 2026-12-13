# Launch retries

Run `pnpm test:launch-model` with Java and Xcode. The full CI replay suite includes this check.

A launch starts before worktree preparation. A retry for the same Mac, repo action and tool must reuse that identity through session creation. Losing either reply must leave at most one worktree and one session. Only an acknowledged session can open a window.

[LaunchRetry.tla](LaunchRetry.tla) checks two projects on one Mac with one tool. Each serialized attempt either loses a reply after a commit or succeeds. The model permits two losses per project. Progress assumes the user keeps retrying, the Mac retains committed results and the final attempt receives both replies. Crashes during Git or remote repo creation, app restarts, expired session records and physical window placement are outside these bounds.

TLC records the order of attempts so schedules that reach the same state remain distinct. The [Swift replay](../../apps/vision-client/tests/LaunchReplay.swift) runs all 362 complete schedules against the production launcher, client and gateway with simulated Mac responses. Each step checks preparation requests, worktrees, sessions and window opens. Each project must use one distinct ID across both stages.

The [loopback replay](../../apps/mac-companion/test/launch-replay.ts) also exercises real Git worktrees and terminals in a temporary home. A loses its session reply. B loses its worktree reply, then succeeds. A retries. Before the fix this produced two worktrees for each project and two terminals for A.

The [full suite](../README.md) injects a different failure. A loses its worktree reply and B succeeds before A retries. Forgetting A’s pending ID creates a second worktree. The original four-attempt example alone missed this regression.

A separate [gateway test](../../apps/vision-client/tests/WindowGatewayChecks.swift) covers switching tabs. A successful retry through Threads must retire the request started in Repos. A later repo launch gets a fresh ID. The model ends at acknowledgement and covers one entry point.

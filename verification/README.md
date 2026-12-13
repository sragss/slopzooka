# Model checking and implementation replay

Use TLA+ when independent events can arrive in several orders. TLC checks all reachable states within the model's bounds. Implementation replays check only the schedules and observations listed below. Use direct regression tests for behavior a single example captures well.

Run `pnpm test:vision-state --model-replays` on macOS with Java and Xcode. The suite compiles the app sources and a second binary with [four deliberate faults](../scripts/model-regressions.mjs) in temporary copies. Each replay must pass against the original and fail with its specific mismatch against the second binary. Compilation errors, timeouts and unrelated failures fail the suite.

| Model | Production replay | Fault the replay must detect |
| --- | --- | --- |
| [Launch retries](launch/README.md) | All 362 completed schedules in Swift, one also with Git and PTYs | Forget another project's pending worktree request |
| [Window layout](window-layout/README.md) | Two fixed schedules and up to 24 generated paths by default | Let an old save acknowledgement clear a newer close |
| [Route replacement](window-route/README.md) | One endpoint change and return with a reply in flight | Compare addresses instead of route generations |
| [Terminal commands](terminal-command/README.md) | One lost acknowledgement and a retry against a real PTY | Allocate a new command ID on retry |

When changing a model, keep the fault and its expected failure in the [replay runner](../apps/mac-companion/test/window-layout-replay.ts) aligned with the behavior being checked. The build stops if a source edit no longer matches exactly once.

## Upstream references

Poncho’s [conversation handoff verification](https://github.com/Merit-Systems/poncho2/tree/6747a4cc/verification/conversation) informed the replay approach.

- [TLA+ by Example](https://learning.tlapl.us/) teaches specifications and runs TLC in the browser.
- [Specifying Systems and the TLA+ video course](https://lamport.org/tla/learning.html) explain how to choose states, actions, and properties.
- [TLA+ tools and TLC](https://github.com/tlaplus/tlaplus) contains the upstream model checker. This repo uses the checksum-pinned [TLC 1.7.4 release](https://github.com/tlaplus/tlaplus/releases/tag/v1.7.4).

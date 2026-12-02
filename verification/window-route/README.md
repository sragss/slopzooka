# Window route replacement

A route can move away from a Mac endpoint and then return to the same address while a request is outstanding. Each accepted route has its own generation. A reply from the first generation should be rejected even after the address matches again.

TLC explores up to three route generations with one pending request. The replay sends a terminal rename through the real Swift WindowGateway and CompanionClient, holds its reply in the injected transport, accepts two replacement routes, and explicitly reloads the terminal. It then delivers the old reply and a current reply. The check compares route generation, the terminal document's endpoint and scene identity, and whether each reply was accepted. Old-route cancellation and preserving the native scene are independently observable.

The accepted route and session snapshots are fixtures. Bonjour discovery, TLS, preview URL resolution, and visionOS rendering remain covered by their integration or device checks. The replay covers one schedule and one terminal. The bounded model explores other orders of its own abstract actions.

Run `pnpm test:window-route-model` on macOS with Java and Xcode command-line tools. Native CI runs both window replays with the existing Swift binary and one pinned TLC jar. See [verification and upstream references](../README.md).

To check regression sensitivity, temporarily remove the generation check following the successful response in `CompanionClient.request`. The replay fails because the old reply is accepted after the endpoint is selected again. Restore the check afterward.

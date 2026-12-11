# Model checking and implementation replay

Use a bounded TLA+ model for rules that depend on the order of independent events. TLC checks all reachable states within the model's bounds. A small set of traces then drives production code and compares observable results after each event. Keep the safety rule explicit and verify that restoring the faulty behavior makes the check fail. This also exposes discrepancies between fixtures and production.

Start with [window layout synchronization](window-layout/README.md), [route replacement](window-route/README.md), or [terminal command retry](terminal-command/README.md).

## Inspiration and agent workflow

Lauren Tan (@poteto) described using coding agents to draw statecharts and build formal verification around high-risk subsystem behavior. She uses TLA+ and TLC to explore state and event ordering, then runs the application to confirm whether a finding applies to the implementation. [Original commentary](https://x.com/poteto/status/2112736749281759566) · [Follow-up on model drift and empirical checks](https://x.com/poteto/status/2118419507685544058)

The upstream pstack skills are [`/create-formal-verification-skill`](https://github.com/cursor/plugins/blob/main/pstack/skills/create-formal-verification-skill/SKILL.md) for choosing and setting up a check and [`/statechart`](https://github.com/cursor/plugins/blob/main/pstack/skills/statechart/SKILL.md) for visualizing modeled behavior. Poncho's [conversation handoff verification](https://github.com/Merit-Systems/poncho2/tree/6747a4cc/verification/conversation) is the local precedent for the CI replay adapter.

## Upstream references

- [TLA+ by Example](https://learning.tlapl.us/) teaches specifications and runs TLC in the browser.
- [Specifying Systems and the TLA+ video course](https://lamport.org/tla/learning.html) explain how to choose states, actions, and properties.
- [TLA+ tools and TLC](https://github.com/tlaplus/tlaplus) contains the upstream model checker. This repo uses the checksum-pinned [TLC 1.7.4 release](https://github.com/tlaplus/tlaplus/releases/tag/v1.7.4).

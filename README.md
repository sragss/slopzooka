# SlopZooka

**Coding agents. All over your room.**

Run Codex, Claude Code, OpenCode, and regular shells in Apple Vision Pro, with live web previews right beside them. Your Mac does the work. You arrange the chaos.

Apparently one screen full of agents wasn't enough.

- **Spread out.** Put terminals and previews wherever you want. Each worktree has its own branch, so repos can run side by side.
- **See what they built.** Local web apps show up automatically. Open a preview next to the agent working on it.
- **Just say it.** Dictate a prompt, pause to think, then send. A keyboard works too.
- **Come back later.** Close a window or disconnect. Your sessions keep running on your Mac.

## Mac-only quickstart

On macOS with Node.js 22+, pnpm 10.28.0, and Xcode installed, run these commands from the repo root.

```sh
pnpm install --frozen-lockfile
pnpm dev:companion
```

In another terminal, run `curl -fsS http://localhost:7777/health`. Look for
`"ok":true` and `"sessionServiceAvailable":true`. Open
[the dashboard](http://localhost:7777/dashboard) and enter the four-digit code
printed by the companion. The dashboard can start with an empty repo catalog.
This path needs no `.env`, API keys, Apple sign-in, or headset.

If a companion is already running, use the
[isolated development setup](CONTRIBUTING.md#run-the-companion).

## Try it on Vision Pro

1. [Build and open the Mac menu-bar app](docs/mac-companion.md#build-and-install). Install and sign in to your preferred agent CLI if you want to use it.
2. [Sign and run the Vision Pro app from Xcode](docs/vision-pro.md#build-and-run-on-vision-pro).
3. On the same trusted local network, [pair with the code on your Mac](docs/vision-pro.md#connect-to-your-mac) and make yourself some room.

[Web previews](docs/frontends.md) · [Contributing](CONTRIBUTING.md)

# TokenMeter

A lightweight, native macOS desktop widget & menu bar app (Swift 6 + SwiftUI + Swift Charts, zero external dependencies) that tracks your local AI coding agent usage, API-equivalent spend, session counts, and GitHub output in one glance.

## Supported Sources
- **Claude Code** (`~/.claude/projects/`, plus automatic discovery of extra `~/.claude*/projects/`, `CLAUDE_CONFIG_DIR`, and T3 multi-account `claudeAgent` instances)
- **Antigravity (AGY)** (`~/.gemini/antigravity/brain/`)
- **Cursor** (IDE `state.vscdb` + CLI `~/.cursor/chats/`, with optional exact server billing via `WorkosCursorSessionToken` in Settings)
- **Codex CLI** (`~/.codex/sessions/`, plus `CODEX_HOME` and T3 `codex` instances — auto-hidden if not installed)
- **Pi** (`~/.pi/agent/sessions/`, tracking local MLX/GGUF models at `$0` with a `local` badge — auto-hidden if not installed)
- **GitHub** (commits, PRs opened, PRs merged, PRs reviewed, and `+added / -deleted` lines via your locally authenticated `gh` CLI)

## Features
- **Timeframes**: `1D`, `7D`, `30D`, `90D`, `ALL` (with `1D` default in the menu bar, configurable independently)
- **Views**: switch stacked chart & breakdown between **App** and **Model**, and between **currency** and **tokens**
- **Multi-currency**: auto-detects `USD`, `SEK (kr)`, `EUR`, or `GBP` from your macOS locale, with live FX rates (Frankfurter)
- **Native desktop widget**: pinned behind normal app windows, draggable anywhere, remembers position, optional Launch at Login
- **Durable history**: archives parsed per-file stats in `~/Library/Application Support/TokenMeter/usage-history.json`, so deleting or cleaning old conversations in Claude/AGY/Codex/Pi never erases your token & spend history

## Install (macOS 15+, Apple Silicon)

1. Download `TokenMeter.dmg` or `TokenMeter.zip` from [Releases](https://github.com/JaimeVidal/daily-dev-tracker/releases).
2. Drag `TokenMeter.app` into `/Applications`.
3. Because the binary is ad-hoc signed (not Apple-notarized), clear the quarantine attribute once before opening:
   ```bash
   xattr -cr /Applications/TokenMeter.app
   ```
4. Open **TokenMeter**.

## Build from Source

Requires macOS 15+ and Xcode Command Line Tools (`xcode-select --install`).

```bash
# Run unit tests
swift run TokenMeterTests

# Build & install TokenMeter.app
./scripts/build-app.sh

# Package TokenMeter.dmg & TokenMeter.zip
./scripts/package-share.sh
```

## License

MIT — see [LICENSE](LICENSE).

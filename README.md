# QuotaBar

A lightweight native macOS menu bar app (SwiftUI + AppKit, macOS 13+) that monitors your **Claude**, **Antigravity**, and **Codex** usage quotas and reset countdowns in one place.

## Features

- **Live Menu Bar Readout**: Displays compact usage percentages for all three providers side-by-side (`C 42% · A 18% · X 65%`), highest usage only, or icon-only mode.
- **5-Hour & Weekly Progress Bars**: Color-coded gauges (green, orange at 75%+, red at 90%+) with live reset countdowns.
- **Resilient Local Data Sources**:
  - **Claude**: Reads your Claude Code OAuth token from macOS Keychain (`Claude Code-credentials`), `~/.claude/.credentials.json`, or `CLAUDE_CODE_OAUTH_TOKEN`, and queries Anthropic's OAuth usage endpoint (`https://api.anthropic.com/api/oauth/usage`).
  - **Antigravity**: Auto-discovers running Antigravity Desktop App / IDE / `agy` local language servers (`RetrieveUserQuotaSummary` with `GetUserStatus` fallback), plus `agy` Keychain fallback to Cloud Code quota summary.
  - **Codex**: Connects to `codex app-server` over JSON-RPC (`account/read` + `account/rateLimits/read`), with automatic fallback to `~/.codex/auth.json` + ChatGPT `wham/usage`.
- **Privacy-First**: Runs 100% locally on your Mac with no third-party servers or analytics.
- **Built-in Controls**: Toggle providers, switch between Used % and Remaining %, configure refresh interval (1m / 3m / 5m / 15m / Manual), copy a plain-text summary, and enable Launch at Login.

## Build & Install (macOS 13+)

Requires Xcode Command Line Tools (`xcode-select --install`). Zero external packages or runtimes needed.

```bash
git clone https://github.com/Jashuvo/QuotaBar.git
cd QuotaBar
chmod +x build_and_install.sh
./build_and_install.sh --install
```

To build `dist/QuotaBar.app` without copying to `/Applications`:

```bash
./build_and_install.sh
open dist/QuotaBar.app
```

## Keyboard Shortcuts

- `⌘⇧U` — Toggle QuotaBar popover from anywhere
- `⌘R` — Refresh all providers
- `⌘P` — Toggle detachable Floating Mini-HUD
- `Esc` — Close popover
- Right-click menu bar item — Instant menu for Refresh, Floating HUD, and Menu Bar Style (**Stats Stacked**, **Swiss Monochrome**, **Battery Capsules**, **Dual Bars**, **Most Used Only**)

## Privacy

- Runs 100% locally on your Mac with zero telemetry, analytics, or external servers.
- Reuses your existing local Desktop or CLI sign-ins; credentials are never logged or exported.
- Local usage history and cached percentages stay strictly in `~/Library/Application Support/QuotaBar/`.

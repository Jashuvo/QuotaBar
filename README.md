<div align="center">

# QuotaBar

**Live AI usage limits and reset countdowns in your macOS menu bar.**

Track **Claude**, **Antigravity**, and **Codex** at a glance — native SwiftUI + AppKit, zero Electron, 100% local.

`macOS 13+` · `Native Swift` · `100% Local` · `MIT License`

<br />

![QuotaBar Overview](screenshots/overview.jpg)

</div>

## Highlights

- **Menu Bar at a Glance** — Choose from **Stats Stacked**, **Swiss Monochrome**, **Battery Capsules**, **Dual Bars**, or **Most Used Only** styles.
- **Desktop-First & Multi-Account** — Reads active sessions directly from **Claude Desktop**, **Antigravity (`agy`)**, and **Codex**, with automatic multi-account detection.
- **Bottleneck-Aware Fuel Gauges** — Surfaces your true remaining capacity across both 5-hour and weekly windows so a maxed weekly quota never hides behind a fresh session.
- **Usage Trends & Export** — Interactive 5H / 7D scrubbing chart, per-provider summary cards, CSV export, and reset alerts (80%, 95%, and quota reset).
- **Floating Mini-HUD** — Detach an always-on-top glass HUD (`⌘P`) or toggle QuotaBar from anywhere (`⌘⇧U`).

## More Views

| Usage Trends | Settings |
| :---: | :---: |
| ![QuotaBar Trends](screenshots/trends.jpg) | ![QuotaBar Settings](screenshots/settings.jpg) |
| *5H / 7D interactive chart & CSV export* | *Providers, menu bar styles & alerts* |

## Supported Providers

| Provider | Connection | Windows |
| :--- | :--- | :--- |
| **Claude** | Claude Desktop active session + Claude Code CLI OAuth fallback | 5-Hour · Weekly |
| **Antigravity** | `agy` CLI, local language server discovery, and IDE/Keychain fallback | 5-Hour · Weekly |
| **Codex** | `codex app-server` JSON-RPC + local Codex OAuth fallback | Session · Weekly |

## Install

Requires macOS 13+ and Xcode Command Line Tools (`xcode-select --install`). Zero external dependencies.

```bash
git clone https://github.com/Jashuvo/QuotaBar.git
cd QuotaBar
chmod +x build_and_install.sh
./build_and_install.sh --install
```

<details>
<summary>Build without installing to /Applications</summary>

```bash
./build_and_install.sh
open dist/QuotaBar.app
```

</details>

## Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘⇧U` | Toggle QuotaBar popover from anywhere |
| `⌘R` | Refresh all providers |
| `⌘P` | Toggle detachable Floating Mini-HUD |
| `Esc` | Close popover |
| **Right-click menu bar** | Switch menu bar style, refresh, or open Floating HUD |

## Privacy

- **Zero telemetry** — No analytics, tracking, or external servers.
- **Local sessions only** — Reuses your existing Desktop/CLI sign-ins; credentials are never logged or exported.
- **On-device history** — Usage history stays strictly in your local macOS Application Support folder.

## License

Released under the [MIT License](LICENSE).

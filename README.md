<div align="center">

<img src="Docs/icon.png" width="128" height="128" alt="frpBar icon">

# frpBar

**A native macOS menu-bar app for [`frpc`](https://github.com/fatedier/frp) — see your tunnels at a glance, start / stop / restart frpc, and edit `frpc.toml` visually. No Xcode required.**

[![CI](https://github.com/fejxc/frpBar/actions/workflows/ci.yml/badge.svg)](https://github.com/fejxc/frpBar/actions/workflows/ci.yml)
[![Release](https://github.com/fejxc/frpBar/actions/workflows/release.yml/badge.svg)](https://github.com/fejxc/frpBar/actions/workflows/release.yml)
[![Latest release](https://img.shields.io/github/v/release/fejxc/frpBar?label=download)](https://github.com/fejxc/frpBar/releases)
![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-black)
![License](https://img.shields.io/badge/license-MIT-green)

[English](README.md) · [简体中文](README.zh-CN.md)

</div>

---

## Why

[frp](https://github.com/fatedier/frp) is a great reverse proxy, but on a Mac it usually means a Terminal window running `./frpc -c frpc.toml` that you forget about until the tunnel is down. frpBar turns the client into a proper macOS citizen: one icon in the menu bar that tells you whether everything is fine, a panel that shows every proxy, and a config editor that doesn't make you hand-edit TOML.

It only manages the **client** (`frpc`). The server side (`frps`) is out of scope.

## Screenshots

| Status panel | Visual config editor | Diff before writing |
|:---:|:---:|:---:|
| <img src="Docs/screenshot-panel.png" alt="Status panel"> | <img src="Docs/screenshot-editor.png" alt="Config editor"> | <img src="Docs/screenshot-diff.png" alt="Diff preview"> |

## Features

- **Menu-bar icon = status** — 🟢 all proxies running · 🟠 a proxy failed · 🔵 frpc is running but its admin API isn't reachable yet · ⚪ frpc not running · 🔴 not logged in to the server / auth error / broken config
- **Status panel** — server address, every proxy with `local → remote` address, state and error message, PID, and whether frpc was started by frpBar or elsewhere; the last log line for managed instances
- **Start / stop / restart** — frpc runs as a child process with logs in `~/Library/Logs/frpBar/`; externally started instances are detected and (after confirmation) terminated
- **Log viewer** — tail of the frpc log, polling noise filtered out
- **Multiple configs** — switch between every `*.toml` next to `frpc` (`frpc.toml`, `frpc-visitor.toml`, …)
- **Visual config editor** — edit `serverAddr`, auth, proxies and visitors in a form; **only the lines you changed are rewritten** — comments, ordering and fields the UI doesn't model are preserved byte-for-byte. Port ranges and unique names are validated, the result is checked with `frpc verify`, you preview a line diff before writing, and the original file is backed up
- **One-click admin API** — writes `webServer.*` into `frpc.toml` (bound to `127.0.0.1`, random password, config backed up first)
- **Start at login** — register frpBar as a login item, and optionally have it start frpc automatically, so tunnels survive a reboot
- **No Xcode** — builds with Command Line Tools (`swiftc`) alone; ships as a Universal binary (Apple Silicon + Intel)

## Install

### Download

Grab `frpBar-<version>-macos-universal.zip` from [Releases](https://github.com/fejxc/frpBar/releases), unzip it and move `frpBar.app` to `/Applications` (or `~/Applications`), then launch it.

The app is **ad-hoc signed** (no Apple Developer certificate, not notarized), so macOS shows a warning on first launch: right-click the app → **Open**, or run `xattr -dr com.apple.quarantine /Applications/frpBar.app` once.

### Build from source

Requirements: macOS 13+, Command Line Tools (`xcode-select --install`), and the `frpc` binary (0.59 or later) somewhere on your machine.

```bash
git clone https://github.com/fejxc/frpBar.git
cd frpBar
./build.sh              # build/frpBar.app
./build.sh --install    # build, install to ~/Applications and launch
./build.sh --universal  # Universal .app + build/dist/frpBar-<version>-macos-universal.zip (+ .sha256)
./build.sh --selftest   # compile and run the Core-layer test suite
```

`FRPBAR_ARCH=x86_64 ./build.sh` cross-compiles a single-architecture build.

## Quick start

1. Put `frpc` next to your `frpc.toml` (or install it in `/opt/homebrew/bin`, `/usr/local/bin`, …).
2. Launch frpBar; it finds `frpc.toml` automatically (`~/frp*/frpc.toml`, `~/.config/frp/`, `/opt/homebrew/etc/frp/`, `/usr/local/etc/frp/`, `/etc/frp/`) — or pick a file in **Settings → Config file**.
3. Click **Start**. For per-proxy status, open **Settings → Admin API → one-click enable**; frpBar backs up `frpc.toml`, adds a `webServer.*` block bound to `127.0.0.1` with a random password, and restarts frpc.

The icon in the menu bar can be hidden by menu-bar managers such as Ice; mark frpBar as "always shown" there if you don't see it.

## Menu-bar colors

| Color | Meaning |
|---|---|
| 🟢 Green | frpc is running and every proxy is up |
| 🟠 Orange | frpc is running, but at least one proxy is not running or reported an error |
| 🔵 Blue | frpc is running, but its admin API isn't reachable (still starting, or not enabled in the config) |
| ⚪ Grey | frpc is not running |
| 🔴 Red | frpc is running but hasn't logged in to the server, the admin API returned 401, or the config can't be read |

## Visual config editor

Open **Settings → Edit config file…**.

| Section | Editable fields |
|---|---|
| Server | `serverAddr`, `serverPort`, `user`, `auth.method`, `auth.token`, `loginFailExit` |
| `[[proxies]]` | `name`, `type`, `localIP`, `localPort`, `remotePort`, `customDomains`, `subdomain`, `secretKey`, `plugin` — add / delete entries |
| `[[visitors]]` | `name`, `type`, `serverName`, `secretKey`, `bindAddr`, `bindPort` — add / delete entries |

How your file is treated:

- **Only changed lines are rewritten.** Comments, key order, blank lines and fields the editor doesn't model (`transport.*`, `healthCheck.*`, `webServer.*`, …) are kept verbatim; those extra fields are listed read-only at the bottom of each card.
- **Validation before writing** — port ranges, non-empty and unique names, then `frpc verify -c` on a temporary copy (frpc itself rejects unknown fields).
- **Diff preview** — added / removed lines with line numbers; nothing is written until you confirm.
- **Automatic backup** — `frpc.toml.bak-<yyyyMMdd-HHmmss>` next to the file; if frpc is running you're asked whether to restart it so the new config takes effect.

Fields outside the list above (OIDC options, plugin sub-options, transport settings) must still be edited by hand in the TOML file.

## Start at login

Two switches in **Settings → App**:

- **登录时自动启动 frpBar** registers frpBar as a macOS login item (`SMAppService`).
- **启动 frpBar 时自动启动 frpc** starts frpc (managed) when frpBar launches and finds it not running.

With both on, logging in after a reboot restores the tunnel automatically. The login item is tied to the app's code signature; after rebuilding and reinstalling from source the switch may need to be turned on again (the editor tells you when that happens).

## How it works

- Status comes from frpc's built-in **admin API** (`GET /api/status` with optional Basic Auth), polled every 2 s over `127.0.0.1`. frpc 0.59 reports no traffic statistics and no visitor state, so frpBar doesn't show them either; visitors are listed from the config file.
- frpc instances started elsewhere are found with `libproc` (executable path, cwd and arguments via `KERN_PROCARGS2`) and matched on the fully resolved config path.
- The config editor is a line-oriented TOML editor (`Sources/Core/TomlDocumentEditor.swift`): it locates the span of each value and rewrites just that span, so the rest of the file is untouched.

## Development

```
Sources/Core/   No-UI layer: TOML parsing, config model, admin API client, process manager, monitor, editor
Sources/App/    SwiftUI menu-bar app (MenuBarExtra), panel, settings, log view, editor UI
Tests/          ./build.sh --selftest — top-level self-test (main.swift) plus test helpers
scripts/        App icon generator (AppKit)
build.sh        build / --install / --universal / --selftest / --icon
.github/        CI (build + self-test) and Release (universal zip + GitHub release) workflows
Docs/           Screenshots used in the READMEs
```

`FRPBAR_PREVIEW=1 ./build/frpBar.app/Contents/MacOS/frpBar` shows the panel as a normal window — handy for iterating on the UI without clicking the menu bar.

## Security notes

- frpBar collects nothing and uploads nothing. Status is read from frpc's local admin API; logs stay in `~/Library/Logs/frpBar/`.
- The admin API is bound to `127.0.0.1` only and uses a random password that lives solely in `frpc.toml`.
- Config edits are backed up first and never written without a confirmation.
- frpc processes that frpBar didn't start are only terminated after an explicit confirmation.
- The app is ad-hoc signed; build it yourself with `./build.sh --install` if you prefer to trust your own toolchain.

## Known limitations

- No traffic / connection counts (not exposed by frpc 0.59's status API).
- Visitor (`stcp` / `xtcp`) runtime state isn't reported by frpc; visitors are shown from the config only.
- A frpc started from a Terminal without the admin API is only detectable as "running"; per-proxy details need the admin API enabled and a restart.
- The log page only covers instances started by frpBar.

## Uninstall

1. Turn off **登录时自动启动 frpBar** in Settings, then quit frpBar.
2. Delete `~/Applications/frpBar.app` (or wherever you put it).
3. Remove frpBar from **System Settings → General → Login Items** if it's still listed.
4. Optionally delete `~/Library/Logs/frpBar/`.

## Contributing

Issues and pull requests are welcome — bugs, UX ideas, translations, and field coverage for the config editor are all good places to start. Before opening a PR, run `./build.sh --selftest` and make sure it passes; CI runs the same suite on every push.

## License

[MIT](LICENSE) © 2026 fejxc.

frpBar talks to [frp](https://github.com/fatedier/frp) but does not bundle it; frp is Apache-2.0 licensed and must be installed separately.

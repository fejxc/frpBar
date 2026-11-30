<div align="center">

<img src="Docs/icon.png" width="128" height="128" alt="frpBar 图标">

# frpBar

**macOS 菜单栏上的 [`frpc`](https://github.com/fatedier/frp) 客户端：一眼看清隧道状态，一键启停 frpc，还能可视化编辑 `frpc.toml`。无需 Xcode。**

[![CI](https://github.com/fejxc/frpBar/actions/workflows/ci.yml/badge.svg)](https://github.com/fejxc/frpBar/actions/workflows/ci.yml)
[![Release](https://github.com/fejxc/frpBar/actions/workflows/release.yml/badge.svg)](https://github.com/fejxc/frpBar/actions/workflows/release.yml)
[![最新版本](https://img.shields.io/github/v/release/fejxc/frpBar?label=下载)](https://github.com/fejxc/frpBar/releases)
![平台](https://img.shields.io/badge/platform-macOS%2013%2B-black)
![许可证](https://img.shields.io/badge/license-MIT-green)

[English](README.md) · [简体中文](README.zh-CN.md)

</div>

---

## 为什么做这个

[frp](https://github.com/fatedier/frp) 很好用，但在 Mac 上它往往意味着一个开着 `./frpc -c frpc.toml` 的终端窗口——直到隧道断了你才想起来。frpBar 把客户端变成一个正经的 macOS 应用：菜单栏一个图标告诉你一切是否正常，面板列出每条代理，配置文件也不用再手改 TOML。

它只管理 **客户端**（`frpc`），服务端 `frps` 不在范围内。

## 截图

| 状态面板 | 可视化配置编辑器 | 写入前 diff 预览 |
|:---:|:---:|:---:|
| <img src="Docs/screenshot-panel.png" alt="状态面板"> | <img src="Docs/screenshot-editor.png" alt="配置编辑器"> | <img src="Docs/screenshot-diff.png" alt="diff 预览"> |

## 功能特性

- **菜单栏图标即状态** — 🟢 全部代理正常 · 🟠 有代理异常 · 🔵 frpc 运行中但管理接口暂不可达 · ⚪ frpc 未运行 · 🔴 未登录服务器 / 认证失败 / 配置不可用
- **状态面板** — 服务器地址；每条代理的 本地 → 远程 地址、状态、错误信息；PID，以及 frpc 是由 frpBar 托管还是外部启动；托管实例显示最近一行日志
- **启动 / 停止 / 重启** — frpc 作为子进程运行，日志写入 `~/Library/Logs/frpBar/`；外部启动的实例会被识别，确认后可终止
- **日志页** — frpc 日志末尾，过滤掉轮询噪音
- **多配置切换** — 在 `frpc` 所在目录的各个 `*.toml` 之间切换（`frpc.toml`、`frpc-visitor.toml`…）
- **可视化配置编辑器** — 用表单编辑 `serverAddr`、认证、代理和 visitor；**只重写你改过的行**——注释、顺序和界面没建模的字段逐字节保留。保存前校验端口范围与名称唯一性、用 `frpc verify` 预检、逐行 diff 预览确认，并自动备份原文件
- **一键开启管理接口** — 向 `frpc.toml` 写入 `webServer.*`（仅绑定 `127.0.0.1`、随机密码、写入前备份）
- **开机自启** — 注册为登录项，并可在启动时自动拉起 frpc，重启后隧道自动恢复
- **无需 Xcode** — 只用 Command Line Tools（`swiftc`）即可构建；发布 Universal 二进制（Apple Silicon + Intel）

## 安装

### 下载

在 [Releases](https://github.com/fejxc/frpBar/releases) 下载 `frpBar-<版本>-macos-universal.zip`，解压后把 `frpBar.app` 拖到 `/Applications`（或 `~/Applications`），打开即可。

应用为 **ad-hoc 签名**（没有 Apple 开发者证书、未公证），首次打开 macOS 会提示：右键 → **打开**，或先执行一次 `xattr -dr com.apple.quarantine /Applications/frpBar.app`。

### 从源码构建

环境要求：macOS 13+、Command Line Tools（`xcode-select --install`）、`frpc` 可执行文件（0.59 或更新）。

```bash
git clone https://github.com/fejxc/frpBar.git
cd frpBar
./build.sh              # 编译 build/frpBar.app
./build.sh --install    # 编译、安装到 ~/Applications 并启动
./build.sh --universal  # Universal .app + build/dist/frpBar-<版本>-macos-universal.zip（+ .sha256）
./build.sh --selftest   # 编译并运行核心层自检
```

`FRPBAR_ARCH=x86_64 ./build.sh` 可交叉编译单架构版本。

## 快速开始

1. 把 `frpc` 放在 `frpc.toml` 同目录（或安装到 `/opt/homebrew/bin`、`/usr/local/bin` 等）。
2. 打开 frpBar，它会自动查找 `frpc.toml`（`~/frp*/frpc.toml`、`~/.config/frp/`、`/opt/homebrew/etc/frp/`、`/usr/local/etc/frp/`、`/etc/frp/`）；也可以在 **设置 → 配置文件** 中手动选择。
3. 点击 **启动**。想看到每条代理的状态，请在 **设置 → 管理接口 → 一键开启**：frpBar 会备份 `frpc.toml`，写入仅绑定 `127.0.0.1`、带随机密码的 `webServer.*`，然后重启 frpc。

菜单栏图标可能被 Ice 之类的菜单栏管理工具收起，在那里把 frpBar 设为"始终显示"即可。

## 菜单栏颜色

| 颜色 | 含义 |
|---|---|
| 🟢 绿色 | frpc 运行中，全部代理正常 |
| 🟠 橙色 | frpc 运行中，但有代理未运行或报错 |
| 🔵 蓝色 | frpc 运行中，但管理接口不可达（正在启动，或配置中未开启） |
| ⚪ 灰色 | frpc 未运行 |
| 🔴 红色 | frpc 运行中但尚未登录服务器、管理接口返回 401，或配置无法读取 |

## 可视化配置编辑器

入口：**设置 → 编辑配置文件…**

| 区域 | 可编辑字段 |
|---|---|
| 服务器 | `serverAddr`、`serverPort`、`user`、`auth.method`、`auth.token`、`loginFailExit` |
| `[[proxies]]` | `name`、`type`、`localIP`、`localPort`、`remotePort`、`customDomains`、`subdomain`、`secretKey`、`plugin`，可新增 / 删除 |
| `[[visitors]]` | `name`、`type`、`serverName`、`secretKey`、`bindAddr`、`bindPort`，可新增 / 删除 |

你的文件会这样被对待：

- **只重写改动过的行。** 注释、字段顺序、空行以及编辑器未建模的字段（`transport.*`、`healthCheck.*`、`webServer.*` 等）原样保留；这些字段会在每张卡片底部只读列出。
- **写入前校验** — 端口范围、名称非空且唯一，再用临时副本跑 `frpc verify -c`（frpc 自己会拒绝未知字段）。
- **diff 预览** — 带行号的增删行，确认后才会写入。
- **自动备份** — 同目录下的 `frpc.toml.bak-<yyyyMMdd-HHmmss>`；若 frpc 正在运行，会询问是否重启以生效。

上表之外的字段（OIDC 参数、plugin 子项、transport 设置）仍需手动修改 TOML。

## 开机自启

**设置 → 应用** 里有两个开关：

- **登录时自动启动 frpBar**：把 frpBar 注册为 macOS 登录项（`SMAppService`）。
- **启动 frpBar 时自动启动 frpc**：frpBar 启动后若发现 frpc 未运行则自动托管启动。

两项同时打开，重启登录后隧道自动恢复。登录项与应用的代码签名绑定；从源码重新编译安装后可能需要重新打开开关（设置里会提示）。

## 工作原理

- 状态来自 frpc 自带的 **管理接口**（`GET /api/status`，可选 Basic Auth），每 2 秒通过 `127.0.0.1` 轮询一次。frpc 0.59 不提供流量统计，也不上报 visitor 状态，所以 frpBar 也不显示；visitor 仅按配置文件列出。
- 外部启动的 frpc 实例通过 `libproc`（可执行文件路径、工作目录、`KERN_PROCARGS2` 参数）识别，按解析后的完整配置路径匹配。
- 配置编辑器是一个面向行的 TOML 编辑器（`Sources/Core/TomlDocumentEditor.swift`）：定位每个值的文本区间，只替换该区间，文件其余部分不动。

## 开发

```
Sources/Core/   无 UI 层：TOML 解析、配置模型、管理接口客户端、进程管理、监控、编辑器
Sources/App/    SwiftUI 菜单栏应用（MenuBarExtra）：面板、设置、日志、编辑器界面
Tests/          ./build.sh --selftest —— 顶层自检（main.swift）与测试辅助
scripts/        应用图标生成脚本（AppKit）
build.sh        build / --install / --universal / --selftest / --icon
.github/        CI（构建 + 自检）与 Release（Universal zip + GitHub Release）工作流
Docs/           README 中使用的截图
```

`FRPBAR_PREVIEW=1 ./build/frpBar.app/Contents/MacOS/frpBar` 会把面板显示成普通窗口，方便不点菜单栏就能调试界面。

## 安全说明

- frpBar 不收集、不上传任何数据；状态只来自本机 frpc 管理接口，日志只保存在 `~/Library/Logs/frpBar/`。
- 管理接口仅监听 `127.0.0.1`，随机密码只保存在 `frpc.toml` 中。
- 配置修改前自动备份，且必须经你确认才会写入。
- 不是由 frpBar 启动的 frpc 进程，只会在明确确认后终止。
- 应用为 ad-hoc 签名；更信任自己的工具链的话，用 `./build.sh --install` 自行构建即可。

## 已知限制

- 不显示流量 / 连接数（frpc 0.59 状态接口不提供）。
- visitor（stcp / xtcp）运行状态 frpc 不上报，仅按配置文件展示。
- 终端手动启动且未开启管理接口的 frpc 只能识别为"运行中"，看不到各代理详情；需开启管理接口并重启。
- 日志页只覆盖由 frpBar 启动的实例。

## 卸载

1. 在设置中关闭 **登录时自动启动 frpBar**，然后退出 frpBar。
2. 删除 `~/Applications/frpBar.app`（或你放置的位置）。
3. 若 **系统设置 → 通用 → 登录项** 中仍有 frpBar，手动移除。
4. 按需删除 `~/Library/Logs/frpBar/`。

## 参与贡献

欢迎提 Issue 和 PR——bug、交互建议、翻译、配置编辑器的字段覆盖都是很好的切入点。提 PR 前请运行 `./build.sh --selftest` 并确保通过；CI 每次推送都会跑同一套自检。

## 许可证

[MIT](LICENSE) © 2026 fejxc

frpBar 只与 [frp](https://github.com/fatedier/frp) 交互、并不打包它；frp 采用 Apache-2.0 许可证，需另行安装。

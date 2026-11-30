# frpBar

macOS 菜单栏上的 **frpc**（frp 客户端）图形界面：实时查看服务器与各代理的状态，一键启动 / 停止 / 重启 frpc，切换配置文件，支持开机自启。只用 Xcode Command Line Tools 即可构建，**不需要 Xcode**。

> frpBar 只管理 frpc **客户端**；服务端 frps 请另行部署，不在本工具范围内。

## 功能特性

- **菜单栏图标即状态**（颜色一目了然）：
  - 🟢 **绿色**：frpc 运行中，且全部代理正常
  - 🟠 **橙色**：frpc 运行中，但有代理未运行 / 报错
  - 🔵 **蓝色**：frpc 运行中，但管理接口暂不可达（例如正在启动）
  - ⚪ **灰色**：frpc 未运行
  - 🔴 **红色**：frpc 运行中，但未登录到服务器 / 管理接口认证失败 / 配置不可用
- **状态面板**：服务器地址；代理列表（名称、类型、本地 → 远程地址、状态、错误信息）；frpc 进程 PID 与启动方式（**托管** = 由 frpBar 启动，**外部启动** = 其它方式启动）；最近一行日志（仅托管实例）
- **操作按钮**：启动 / 停止 / 重启 / 日志 / 设置
- **日志页**：实时查看 `~/Library/Logs/frpBar/<配置名>.log` 的末尾内容（仅 frpBar 启动的实例会产生日志）
- **多配置切换**：设置中的配置文件选择器列出配置目录下全部 `*.toml`（`frps*.toml` 除外），也可通过"选择…"打开任意配置文件、在 Finder 中显示，并显示 frpc 程序路径
- **可视化编辑配置**：在 设置 → 配置文件 → **编辑配置文件…** 中用表单修改服务器、代理与 visitor，保存前逐行预览改动（见下文"可视化编辑配置"）
- **一键开启管理接口**：见下文"开启管理接口"
- **应用设置**：**登录时自动启动 frpBar**（macOS 登录项）；**启动 frpBar 时自动启动 frpc**（两项一起开启，重启/重新登录后隧道自动恢复）；可选的 **"退出 frpBar 时同时停止 frpc"**

## 环境要求

- macOS 13.0 或更高版本（默认编译为 Apple Silicon `arm64`）
- Xcode Command Line Tools（`xcode-select --install`），含 `swiftc` 6.0 或更新版本
- frp 0.59 的 `frpc` 可执行文件（放在配置文件所在目录，或 `/opt/homebrew/bin`、`/usr/local/bin`、`/usr/bin`、`/opt/local/bin` 之一）

## 构建与安装

```bash
cd frpBar
./build.sh              # 编译到 build/frpBar.app（自动生成图标并做 ad-hoc 签名）
./build.sh --install    # 编译并安装到 ~/Applications/frpBar.app，然后启动
./build.sh --selftest   # 编译并运行核心逻辑自检（Sources/Core + Tests/main.swift）
./build.sh --icon       # 仅重新生成图标（build/icon.iconset）
```

- `--install` 会先让正在运行的 frpBar 退出，再用 `ditto` 覆盖安装并重新打开；脚本可反复执行。
- 直接运行 `build/frpBar.app` 也可以，无需安装。
- `--selftest` 之后的参数会原样转发给自检程序，例如 `./build.sh --selftest --config /path/frpc.toml`；自检程序也支持用环境变量 `FRPBAR_CONFIG` 指定配置文件。
- 调试用：`FRPBAR_PREVIEW=1 ./build/frpBar.app/Contents/MacOS/frpBar` 会把面板额外显示成一个普通窗口，方便不点菜单栏就能预览。

## 使用说明

1. 点击菜单栏图标打开面板；图标颜色含义见上文"功能特性"。
2. 面板顶部显示当前连接的服务器地址，下方是代理列表（名称、类型、本地 → 远程地址、状态、错误信息），以及 frpc 的 PID、启动方式和最近一行日志。
3. 底部按钮：**启动** / **停止** / **重启** / **日志** / **设置**。
4. **设置** 包含四部分：
   - **配置文件**：在配置目录下的各个 `*.toml` 之间切换，"选择…"可打开任意配置文件，并可在 Finder 中显示、查看 frpc 程序路径；**编辑配置文件…** 打开可视化编辑器（见下文"可视化编辑配置"）。
   - **管理接口**：显示状态，可一键开启（见下文）。
   - **应用**：**登录时自动启动 frpBar**（登录项）与 **启动 frpBar 时自动启动 frpc** 两个开关——同时打开后，开机登录即自动恢复隧道；可选的 **"退出 frpBar 时同时停止 frpc"** 开关。
   - **日志**：日志目录（可一键打开）。版本号显示在设置页右上角。

### 配置文件与 frpc 的查找顺序

- **配置文件**：环境变量 `FRPBAR_CONFIG` → 上次在设置中保存的路径 → 自动扫描 `~/frp*/frpc.toml`（取最近修改的一个）→ `~/.config/frp/frpc.toml` → `/opt/homebrew/etc/frp/frpc.toml` → `/usr/local/etc/frp/frpc.toml` → `/etc/frp/frpc.toml`
- **frpc 程序**：配置文件同目录下的 `frpc` → `/opt/homebrew/bin/frpc` → `/usr/local/bin/frpc` → `/usr/bin/frpc` → `/opt/local/bin/frpc`
- 两者都可以在设置中手动指定。

## 开启管理接口（推荐）

frpBar 通过 frpc 自带的管理接口（admin API）读取实时代理状态。在设置 → **管理接口** 中点击**一键开启**后，frpBar 会：

1. 先把当前 `frpc.toml` 备份为 `frpc.toml.bak-<yyyyMMdd-HHmmss>`；
2. 在第一个 `[[proxies]]` 之前插入：

   ```toml
   webServer.addr = "127.0.0.1"
   webServer.port = <从 7400 起第一个空闲端口>
   webServer.user = "admin"
   webServer.password = "<24 位随机密码>"
   ```

3. 让你选择 **"写入并重启 frpc"** 或 **"仅写入配置"**。

- 管理接口只绑定 `127.0.0.1`，本机以外的机器无法访问；随机密码**只保存在 `frpc.toml` 中**。
- 如果配置使用的是旧版的 `adminAddr / adminPort / adminUser / adminPwd` 字段，一键开启会拒绝并给出提示，请先手动改为 `webServer.*` 写法。

## 可视化编辑配置

在 设置 → 配置文件 → **编辑配置文件…** 中，可以用表单修改当前 `frpc.toml`，而不必手动改 TOML。

**可编辑的内容**

- **服务器**：`serverAddr` / `serverPort` / `user` / `auth.method` / `auth.token` / `loginFailExit`
- **代理 `[[proxies]]`**：`name` / `type` / `localIP` / `localPort` / `remotePort` / `customDomains` / `subdomain` / `secretKey` / `plugin`，可新增、删除
- **visitor `[[visitors]]`**：`name` / `type` / `serverName` / `secretKey` / `bindAddr` / `bindPort`，可新增、删除

**保留原样的保证**

- 编辑器**只改写被修改的那一行**；注释、字段顺序、以及未在界面中出现的字段（如 `transport.*`、`healthCheck.*`）都原样保留。
- 编辑器不建模的字段会在每张卡片底部以"其他字段（原样保留）"列出，只读显示、不会被改动。

**保存流程**

1. 保存前检查：端口必须在有效范围内；代理名不能为空且必须唯一；最后用 `frpc verify -c` 校验整份配置。
2. 检查通过后显示**逐行 diff 预览**（新增 / 删除行高亮），需要你确认才会写入。
3. 写入前自动备份为 `frpc.toml.bak-<yyyyMMdd-HHmmss>`。
4. 保存后如果 frpc 正在运行，会询问是否重启以使改动生效。

## 安全说明

- frpBar 不收集、不上传任何数据；状态信息只来自本机 frpc 的管理接口，日志只保存在本机 `~/Library/Logs/frpBar/`。
- 管理接口仅监听 `127.0.0.1`，并使用随机密码；写入前会自动备份原配置。
- 应用为本地 **ad-hoc 签名**（无开发者证书、未公证）。本机构建并安装的副本可直接打开；若把 `.app` 拷贝到其他电脑，首次打开需右键选择"打开"。
- 对不是由 frpBar 启动的 frpc 进程，只有在你确认后才会终止（按可执行文件路径 + 配置文件完整路径匹配，相对路径按进程工作目录解析）。

## 卸载

1. 在设置中关闭 **登录时自动启动 frpBar**，然后退出 frpBar。
2. 删除 `~/Applications/frpBar.app`。
3. 如"系统设置 → 通用 → 登录项"中仍残留 frpBar，手动移除即可。
4. 如不再需要，可删除日志目录 `~/Library/Logs/frpBar/`。

## 已知限制

- frpc 0.59 的状态接口**不提供流量统计**，因此 frpBar 不显示流量 / 连接数。
- frpc 的状态接口**不汇报 visitor（stcp / xtcp 访问端）的状态**；visitor 仅按配置文件列出，状态标记为 `visitor`。
- 在终端手动启动、且未开启管理接口的 frpc，只能被识别为"运行中"，看不到各代理的详情；此时点击 **停止**，frpBar 会按"进程名 + 配置文件路径"匹配，并在确认后终止它。
- 日志页只对由 frpBar 启动的实例有效；外部启动的 frpc 没有可供查看的日志。
- 编辑器不覆盖 frpc 的全部字段（例如 oidc 认证、`transport`、`healthCheck`、`plugin` 的子项），这些字段需要手动修改 TOML；它们在编辑器中只读显示，且不会被改动。

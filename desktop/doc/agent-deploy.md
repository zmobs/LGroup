# 无头 Agent 部署（Linux systemd / macOS launchd / Windows 计划任务）

> 运行时是纯 Dart 单包 `agent/`：协议、连接、能力、控制面都在 `agent/lib/src/`，
> 能力通过 `AgentCapability` 注入。结构说明见 `AGENTS.md`，后续包拆分设计见
> [headless-agent-architecture.md](./headless-agent-architecture.md)。

## 1. 前提

- 不依赖 Flutter、不需要桌面会话；Linux 与 macOS 都跑同一个 Dart worker。
- Linux 需要先在主终端生成配对码，再用 `dobuilder-agent pair` 配对。
- macOS 有两条凭据来源（见 §4）：**自配对**（`install --pair`，写 `~/.dobuilder-agent`，
  不需要钥匙串也不需要 App），或**复用 Flutter 分身的凭据**（读
  `~/Library/Application Support/LGroup/agent/chat/credentials.json` 里的
  `mek:v1:` 密文，用同目录的 `dobuilder-keychain` 解出 Token，不重新配对）。
- 名额能力由主终端「终端名额 → 能力」配置；服务端在派发（含离线补发）时校验。

## 2. 构建

```bash
# Linux（在目标机器或同架构 Linux 上）
bash tool/build_agent_linux.sh          # dist/linux/dobuilder-agent

# macOS（在对应架构的 Mac 上）
bash tool/build_agent_macos.sh          # dist/macos/dobuilder-agent + dist/macos/dobuilder-keychain
```

`dart compile exe` 不支持交叉编译：Apple Silicon 产出 arm64，Intel Mac 产出 x86_64。
macOS worker 默认从自身所在目录找 `dobuilder-keychain`，两者必须放在一起；也可用
`DOBUILDER_KEYCHAIN_HELPER` 指定路径。

也可以直接取 CI 产物：打 `v*` tag 或手动 dispatch `.github/workflows/build-agents.yml`，
Linux job 会把三个文件打进 `LGroup-Agent-linux-<sha>.tar.gz`（附 `.sha256`）上传到
Release tag `satellite-artifacts`，解压得到 `dobuilder-agent/` 目录：

```bash
tar -xzf LGroup-Agent-linux-<sha>.tar.gz
ls dobuilder-agent/   # dobuilder-agent / dobuilder-runtime / libdobuilder_qjs.so
```

三个文件解压后保持同目录即可交付给 `agent/deploy/install.sh`：它把
`dobuilder-runtime` 装到主程序同目录（`RuntimeClient` 按可执行文件同级查找），
把 `libdobuilder_qjs.so` 装到 `/usr/local/lib/dobuilder/` 并由 systemd 单元通过
`DOBUILDER_QJS_LIB` 指向。手动部署时同样要求 sidecar 与主程序同目录。

### 版本上报（判断「设备是不是旧构建」）

分身是编译产物，装到目标机后代码就冻住了；只报 `pubspec.yaml` 的语义版本
（一直是 `0.1.0`）时，主终端无法判断某台设备落后多少。所以握手帧里的
`device.version` 上报的是 `AgentBuildInfo.label`：

```
0.1.0+01e348c.20261213          # 提交号 + 构建日期（UTC）
0.1.0+01e348c.20261213-dirty    # 构建时工作区有未提交改动
0.1.0                           # 未注入（直接 dart run / 跑测试）
```

- 构建脚本用 `dart compile exe -DDOBUILDER_BUILD_SHA=... -DDOBUILDER_BUILD_TIME=... -DDOBUILDER_BUILD_DIRTY=...`
  把信息编进二进制，**不要绕过脚本手敲 `dart compile exe`**，否则设备上报的永远是裸 `0.1.0`。
- 服务端 `terminals.version` / `device_bots.version` 只存 32 字符，标签在
  `agent/lib/src/build_info.dart` 里先自己收口，避免被截成半截。
- 主终端「终端平台」页展开设备卡片、`dobuilder-agent status`、
  `device.runtime.status` 都会带这个标签；排查先看它，再决定要不要重新构建设备。
- 只想看版本时用 `dobuilder-agent version [--json]`：不读配置、不连云端，永远退出 0；
  `--json` 字段与握手帧 `device.version` 同源（`version` / `semanticVersion` / `commit` /
  `builtAt` / `dirty` / `platform` / `dart`），适合巡检脚本。
- 主终端本机可运行 `dobuilder-version check` 一次巡检所有分身与最新产物的对齐，
  见 [satellite-version-check.md](satellite-version-check.md)。

## 3. Linux：systemd

```bash
# 安装二进制、systemd 单元与运行用户
sudo bash agent/deploy/install.sh \
  --binary dist/linux/dobuilder-agent \
  --passphrase-file /path/to/passphrase \
  --rw-path /srv/myapp            # 可选，可重复：业务目录写入放权

# 用主终端生成的配对码配对（一次性）
sudo -u dobuilder /usr/local/bin/dobuilder-agent pair '<配对串>' \
  --name "$(hostname)" --passphrase-file /etc/dobuilder-agent/passphrase

sudo systemctl enable --now dobuilder-agent
sudo journalctl -u dobuilder-agent -f
```

- Hub 模式可在 `install.sh` 同时传 `--hub-id <Hub ID> --hub-key <base64 Ed25519 公钥> [--hub-key-id <keyId>]`，
  安装脚本会自动执行 `dobuilder-agent hub pair` 写入 `<实例目录>/hub/pin.json`；还可选透传
  `--relay-url/--relay-token`、`--backup-enabled/--backup-url/--backup-token/--backup-interval`、
  `--blob-stage-url/--blob-stage-token/--blob-stage-threshold`（写入 systemd drop-in
  `DOBUILDER_HUB_*` 环境变量）。macOS `deploy/macos/install.sh` 与 Windows `deploy/windows/install.ps1`
  支持同名参数（Windows 为 `-HubId/-HubKey/-RelayUrl/...`）。

- 默认配置目录 `/var/lib/dobuilder-agent`，运行用户 `dobuilder`。
- 单元文件见 [agent/deploy/dobuilder-agent.service](../agent/deploy/dobuilder-agent.service)；
  `Restart=on-failure`，干净退出不会被反复拉起。
- 凭据口令可来自 `DOBUILDER_AGENT_PASSPHRASE`、`--passphrase-file` 或 systemd
  `LoadCredential=`。口令只用于加密本地凭据文件，不是登录密码。
- `--rw-path` 只追加 systemd 的 `ReadWritePaths`，unit 仍保持
  `ProtectSystem=strict` / `ProtectHome=true`；目录的 Unix 属主或 ACL 仍要允许
  `dobuilder` 读写。省略该参数时，除实例目录外的系统路径全部只读。

### 3.1 `runtime.shell`（默认开启，Linux / macOS / Windows）

分身默认注册 `runtime.shell`：聊天室里可以派发一段 shell 脚本，在分身本机
执行并回传 `exitCode / stdout / stderr`。

- **审批由名额策略决定**：`confirm` 逐次转 `approval=user`；`auto` 需要复核器
  给出 `approve` 且名额允许自动批准写操作（`allowWriteAuto`），高风险不放行，
  通过后转 `approval=llm`；`trust` 转 `approval=trusted`。复核失败 / 超时一律
  回落到人工确认。daemon 侧只接受 `user` / `llm` / `trusted`，空审批、`none`、
  `denied` 一律拒绝。
- **平台默认解释器**：Linux `bash` / `sh`；macOS `zsh` / `bash` / `sh`；
  Windows `pwsh` → `powershell` → `cmd` 依次回退。也可以用 `interpreter`
  参数显式指定，但必须在 `shell.interpreters` 白名单内。
- **不提权**：Linux 以 `dobuilder` 身份运行，unit 带 `NoNewPrivileges=true`；
  macOS / Windows 同样以启动 daemon 的系统用户身份运行，没有 sudo / 管理员提权。
  root / 管理员动作仍走平台各自的窄范围授权方式（见 §7 权限说明）。
- **目录边界**：`cwd` 必须是已注册工程（`dobuilder-agent project add`）、实例目录，
  或 `runtime_policy.json` 的 `shell.roots`；路径经过规范化，`..` 与 symlink
  逃逸会被拒绝。
  注意：`cwd` 只约束起点，脚本内部仍可 `cd`；Linux 真正的写边界是
  `ProtectSystem=strict` + `ReadWritePaths` + 目录 Unix 权限，macOS / Windows
  则依赖运行用户的文件系统权限。不要把它当成文件系统沙盒。
- **限额**：脚本 64 KB、默认超时 180 s（上限 30 min）、stdout/stderr 各 64 KB。
- **关闭方式**：`runtime_policy.json` 写 `{"shell":{"enabled":false}}` 后重启服务；
  `runtimeEnabled=false` 也会一并关闭 `runtime.*` 与 `runtime.shell`。

```json
{
  "shell": {
    "enabled": true,
    "interpreters": ["bash", "sh"],
    "defaultTimeoutMs": 180000,
    "roots": ["/srv/myapp"]
  }
}
```

> `interpreters` 不写时按运行平台取默认值；Windows 部署请用
> `["pwsh", "powershell", "cmd"]`，macOS 可用 `["zsh", "bash", "sh"]`。


`runtime_policy.json` 放在实例目录（默认 `/var/lib/dobuilder-agent`），改完要重启
worker 才生效；策略快照会随握手帧上报给主终端复核器。

## 4. macOS：launchd worker

macOS 的推荐形态不是常驻 Flutter App，而是后台 Dart worker。凭据有两条来源，
安装时明确选一条，`install` 不会自动混用：

### 4.1 没有 Flutter 分身的机器（worker 自配对）

```bash
bash tool/build_agent_macos.sh        # 产出 worker + 钥匙串助手

bash tool/manage_agent_service.sh install \
  --pair 'dobuilder://pair?u=…&c=428137' \
  --passphrase-file ~/.config/dobuilder/agent-passphrase
```

- worker 自己把凭据写进 `~/.dobuilder-agent/credentials.json`；默认用同目录
  `credentials.key`（0600）做 AES-GCM，传 `--passphrase-file` 则改用 PBKDF2 + 口令。
  口令文件权限自己管好（建议 600）。`credentials.key` 丢失后旧密文不可解，
  只能重新配对。
- **不需要钥匙串、不需要 Flutter、不需要桌面会话**——这是「干净 Mac」的默认路径。
- 配对码 5 分钟有效；配对失败直接退出，**不会**写 plist，避免留一个连不上、
  被 launchd 反复拉起的常驻服务。

### 4.2 这台机器之前用 Flutter 分身配过（复用 App 凭据）

```bash
bash tool/build_agent_macos.sh
bash tool/manage_agent_service.sh install          # 发现 App 凭据就自动复用
bash tool/manage_agent_service.sh install --use-app-credentials   # 显式强制
```

- 读取 `~/Library/Application Support/LGroup/agent/chat/credentials.json` 的
  `mek:v1:` 密文，借同目录的 `dobuilder-keychain` 解出 Token；不重新配对、不占新名额，
  worker 与 Flutter 分身共用同一个终端身份。
- 只有这条路需要钥匙串助手；plist 里的 `DOBUILDER_KEYCHAIN_HELPER` 也只在此时写入。

两条路互斥：同一个终端名额同一时刻只能挂一条 `role=agent` 连接。`install` 会先卸载
旧 job 并退出正在运行的 Flutter 分身，再按选定模式重写 plist；`status` 会显示当前
plist 用的是哪一种凭据。

`install` 的共同行为：

- 安装 LaunchAgent `~/Library/LaunchAgents/com.dobuilder.agent.keepalive.plist`；
- 启动 worker，固定带 `--config-dir`（worker 自己的实例目录 `~/.dobuilder-agent`）、
  `--control-socket`（`~/.dobuilder-agent/worker.sock`）与 `--log-buffer 200`；
- 登录自启由 `RunAtLoad` 负责，异常退出由 `KeepAlive` 拉起，干净退出（0）不复活；
- 不要用 `sudo` 运行：LaunchAgent 属于登录用户，root 会把 plist 与凭据写到 `/var/root` 下。

日常命令：

```bash
bash tool/manage_agent_service.sh status
bash tool/manage_agent_service.sh restart
bash tool/manage_agent_service.sh uninstall   # 停服务，切回 Flutter 分身
```

控制面（需要 worker 以 `--control-socket` 启动）。daemon 会在 socket 同目录写
`worker.sock.token`（0600），`ctl` 与 Flutter UI 自动读取；跨机器或脚本直连时用
`DOBUILDER_AGENT_CONTROL_TOKEN` 覆盖。没有正确令牌的请求返回 `unauthorized`。

```bash
SOCK="$HOME/.dobuilder-agent/worker.sock"
dist/macos/dobuilder-agent ctl ping   --socket "$SOCK"
dist/macos/dobuilder-agent ctl status --socket "$SOCK"
dist/macos/dobuilder-agent ctl tasks  --socket "$SOCK" --limit 20 --scope all
dist/macos/dobuilder-agent ctl logs.tail --socket "$SOCK" --limit 100
dist/macos/dobuilder-agent ctl capabilities.list --socket "$SOCK"
dist/macos/dobuilder-agent ctl capabilities.invoke --socket "$SOCK" --id device.info --args '{}'
# 写能力必须显式确认（否则 daemon 返回 confirmation_required）：
dist/macos/dobuilder-agent ctl capabilities.invoke --socket "$SOCK" --id system.power --args '{"action":"lock"}' --confirmed
dist/macos/dobuilder-agent ctl shutdown --socket "$SOCK"
```

聊天投影（`serve` 默认承载；`--no-chat` 关闭）：

```bash
dist/macos/dobuilder-agent ctl chat.status   --socket "$SOCK"
dist/macos/dobuilder-agent ctl chat.snapshot --socket "$SOCK" --limit 20
dist/macos/dobuilder-agent ctl chat.history  --socket "$SOCK" --limit 30
dist/macos/dobuilder-agent ctl chat.send     --socket "$SOCK" --text "在吗" --client-id cli_001
dist/macos/dobuilder-agent ctl chat.read     --socket "$SOCK" --seq 42
dist/macos/dobuilder-agent ctl chat.selectGroup --socket "$SOCK" --group g_123   # 省略 --group 回默认群
dist/macos/dobuilder-agent ctl chat.members  --socket "$SOCK"
dist/macos/dobuilder-agent ctl chat.upload   --socket "$SOCK" --path /tmp/a.png --topic g_123
dist/macos/dobuilder-agent ctl chat.download --socket "$SOCK" --url /files/a.png --target /tmp/b.png
```

MCP 侧另有三个只读工具（`chat_status` / `chat_members` / `chat_history`），
由 `dobuilder-agent mcp` 经同一个控制面读取，供主终端的大模型查房间。

- worker 默认与执行连接**共用一条 socket**：auth 帧声明 `roles: ['agent','chat']`，
  聊天不再单独建 WebSocket。新版 Flutter 分身检测到 daemon 后经控制面读写聊天，
  不会再自建第二条 `role=chat`；只有**旧版分身**（< 2026-12-12）才会和 worker 抢同一个
  成员身份，那种场景用 `--no-chat` 启动 worker（合并连接只声明 `agent`）。
- 没有 UI 订阅时，worker 会对新消息发系统通知（macOS `osascript` / Linux `notify-send`）。
- `chat.history` 会先触发一次翻页（最多等 2 秒）再返回快照。
- 日志：`~/Library/Application Support/LGroup/agent/logs`。
- 复用 App 凭据时不需要重新配对，也不占额外名额（worker 与 Flutter 分身共用同一个终端身份）；
  自配对（§4.1）则是一个全新的终端名额，等价于多接了一台分身。
- 想回到 UI 形态：先 `manage_agent_service.sh uninstall`，再打开 Flutter 分身
  （自配对模式下 Flutter 分身仍是另一台设备，需要各自在终端平台页准备名额）。

### 4.3 同机多实例（`--instance`）

默认的 launchd label、systemd 单元、目录和 `worker.sock` 都是单例：一台机器想再跑一个
分身（另一个账号 / 房间 / 用途）时，不加隔离就会互相覆盖凭据、工程注册表和控制面。
`--instance <名称>` 把这些一次性分开：

| | 默认实例 | 命名实例 `ops` |
|---|---|---|
| 目录 | `/var/lib/dobuilder-agent`、`~/.dobuilder-agent` | `<默认目录>/instances/ops` |
| 控制面 | `<目录>/worker.sock` | `.../instances/ops/worker.sock` |
| systemd 单元 | `dobuilder-agent` | `dobuilder-agent-ops` |
| launchd label | `com.dobuilder.agent.keepalive` | `com.dobuilder.agent.ops.keepalive` |
| 控制面令牌 | `<目录>/worker.sock.token` | `.../instances/ops/worker.sock.token` |

同一实例目录只允许一个 `serve`：启动时会对 `agent.lock` 加独占锁，重复启动直接退出。

注意 `DOBUILDER_AGENT_CONTROL_SOCKET`、`DOBUILDER_AGENT_TOKEN`、
`DOBUILDER_AGENT_CREDENTIAL_FILE` 都是**进程级全局变量**，不随 `--instance` 区分；
多实例部署时不要用它们给不同实例注入值，改用 `--control-socket` / `--credentials-file`
或各实例自己的 systemd 单元环境。

```bash
# Linux
sudo bash agent/deploy/install.sh --binary dist/linux/dobuilder-agent --instance ops
sudo -u dobuilder /usr/local/bin/dobuilder-agent pair '<配对串>' \
  --instance ops --config-dir /var/lib/dobuilder-agent/instances/ops
sudo systemctl start dobuilder-agent-ops

# macOS（命名实例必须自己配对，不能复用 Flutter 分身的 App 凭据）
bash tool/manage_agent_service.sh install --instance ops --pair '<配对串>'
bash tool/manage_agent_service.sh status --instance ops
```

CLI 的每一条命令都认 `--instance`（也可用环境变量 `DOBUILDER_AGENT_INSTANCE`）：

```bash
DOBUILDER_AGENT_INSTANCE=ops dobuilder-agent status
dobuilder-agent ctl tasks --instance ops --limit 20
dobuilder-agent project add ~/code/foo --instance ops
```

- 实例名只允许小写字母、数字与 `.` `_` `-`（最长 32 位）：它要进目录名、
  launchd label 与 systemd 单元名。
- 命名实例**不能**复用 App 凭据：一个终端名额只能挂一条 `role=agent`，复用会跟
  Flutter 分身抢同一身份，安装脚本会直接拒绝。
- Flutter 分身默认用 `<主数据目录>/agent`（自己的偏好与聊天凭据，不碰 worker 的
  `config.json`）。要让 UI 和某个 worker 实例共用一套目录，给 UI 的启动环境加
  `DOBUILDER_AGENT_CONFIG_DIR` / `DOBUILDER_AGENT_INSTANCE`；UI 的偏好写在
  `ui.json`，控制面探测也按同一实例找 `worker.sock`。
- `--config-dir` 语义不变：它就是实例的基础目录，`--instance` 只是在它下面再分一层。
  不带 `--instance` 时路径与旧版完全一致，老部署不用改。
- 从旧版升级后**重跑一次 `install`**：控制面 socket 会从
  `~/Library/Application Support/LGroup/agent/worker.sock` 迁到
  `~/.dobuilder-agent/worker.sock`（UI 按后者探测 daemon）。`status` 发现旧位置还有
  socket 时会提示重装。

### 4.4 目录布局与运行时工作区（沙盒）

```text
<实例根>/                         # /var/lib/dobuilder-agent 或 ~/.dobuilder-agent
  config.json                     # 配对信息（终端身份，UI 不写）
  credentials.json                # Token（默认本机密钥加密；可选口令加密）
  credentials.key                 # 本机加密密钥（0600；丢失后需重新配对）
  state.json                      # 连接状态快照
  ui.json                         # Flutter 分身的偏好（仅 UI 目录会出现）
  worker.sock                     # 控制面
  worker.sock.token               # 控制面鉴权令牌（0600；daemon 自动生成）
  runtime_policy.json             # 本机策略：命令白名单、限额、默认 cwd、hostApi 开关
  logs/agent.log                  # 追加日志（2 MB 轮转为 agent.previous.log）
  runtime/
    projects.json                 # project add 注册的工程（也是路径 jail 的根）
    runs/<runId>/                 # script.js / meta.json / result.json / changes.json / backup
    workspaces/<runId>/           # 本次运行的工作目录（沙盒）
  sandbox/                        # cap invoke / app.sandbox.file.* 的文件区
    temp/                         # 临时文件（7 天自动清理，写入时惰性淘汰）
    persist/                      # 长期文件（不自动删；不加密、不进备份）
```

`runtime.run` 每次执行都会建一个 `runtime/workspaces/<runId>/`，**它就是脚本的默认 cwd**：

- 相对路径的 `fs.*` / `exec.*` 默认落在这里；要操作工程请显式传 `cwd`（或走
  `app.project.*` / `git.*` 这类按工程寻址的能力）。清单里的 `workingDirectory`
  仍然是工程内相对路径，不受影响。
- 工作区里的写**不写** `changes.json`、不做写前快照、不参与 `runtime.rollback`：
  它是草稿区，回滚只回滚工程里的改动。
- 结果里带 `workspace` 字段（dry-run 也会给「真正执行会用的目录」，但不会创建）；
  `runtime.replay` 会生成新的 runId 与新的工作区。
- 淘汰与 runs 同策略：最多 50 个，另受 `runtime_policy.json` 的
  `limits.workspaceBytes`（默认 200 MB）约束；当前这次运行的始终保留。
- 想回到「默认 cwd 就是第一个工程」的旧行为：`runtime_policy.json` 里写
  `{"defaultCwd": "project"}`。写错/不写都按更安全的 `workspace` 处理。

`sandbox/temp` 与 `sandbox/persist` 是**跨 run 的文件区**（见
`doc/agent-host-api.md` §5.2）：`temp` 每次文件操作时惰性清理，默认 7 天过期、
最多 200 个 / 20 MiB；`persist` 不自动删，最多 500 个 / 20 MiB。两者都不进
`changes.json`、不参与回滚、不进备份，也不能用来存密钥。

## 5. Windows：构建、安装与登录自启

### 5.1 构建

```powershell
powershell -NoProfile -File tool/build_agent_windows.ps1
# dist/windows/dobuilder-agent.exe
# dist/windows/dobuilder-runtime.exe
# dist/windows/libdobuilder_qjs.dll
```

`dart compile exe` 不能交叉编译，必须在 Windows 上构建。QuickJS 原生库需要
Visual Studio 2019 16.7+（C++ 工作负载，`/experimental:c11atomics`）；没有 MSVC 时
用 `-SkipQuickJs` 只出两个 exe，`runtime.*` 会按 `not_installed` 报错。

CI：`build-agents.yml` 的 `windows` job 产出 `LGroup-Agent-windows-<sha>.zip`
（两个 exe + dll + 安装脚本 + `SHA256SUMS`），上传 Release `satellite-artifacts`，
供按 SHA 复用。

### 5.2 安装与自启

```powershell
powershell -NoProfile -File agent/deploy/windows/install.ps1 `
  -Binary .\dist\windows -Start
```

- 二进制装到 `%LOCALAPPDATA%\Programs\DoBuilderAgent`。
- 数据目录默认 `%LOCALAPPDATA%\DoBuilderAgent`；首次启动会把旧的
  `%USERPROFILE%\.dobuilder-agent` 复制过来（不删旧目录，写
  `.migrated-from-legacy` 标记防止重复）。
- 注册计划任务 `DoBuilderAgent`（命名实例为 `DoBuilderAgent-<name>`）：
  **用户登录时启动**，失败重启 3 次（1 分钟间隔）。**不装 Windows 服务**：
  服务运行在 Session 0，没有交互桌面，`system.input`、`native.screen.capture`
  与桌面会话探测都会失效。
- `-NoAutostart` 只装二进制；`uninstall.ps1` 注销任务并停进程，`-Purge` 才删配置。

配对：

```powershell
& "$env:LOCALAPPDATA\Programs\DoBuilderAgent\dobuilder-agent.exe" pair '<配对串>'
& "$env:LOCALAPPDATA\Programs\DoBuilderAgent\dobuilder-agent.exe" ctl status --config-dir "$env:LOCALAPPDATA\DoBuilderAgent"
```

### 5.3 控制面（与 Unix 的区别）

| 项 | Unix | Windows |
|---|---|---|
| 传输 | Unix domain socket | 回环 TCP（只绑 `127.0.0.1`） |
| 标记文件 | `worker.sock` | `worker.port`（JSON：port/pid/protocol/startedAt） |
| 令牌文件 | `worker.sock.token` | `worker.port.token` |
| 协议 | 换行 JSON + 首帧 token | 相同 |

地址覆盖顺序：`--control-socket PATH` → `DOBUILDER_AGENT_CONTROL_ENDPOINT`（新）→
`DOBUILDER_AGENT_CONTROL_SOCKET`（旧，按 Unix 路径解释）→ 实例根目录探测。
`ctl` 与 `cap` 都支持 `--config-dir` / `--instance`，和 `status` 一致。

> 为什么不用命名管道：`dart:io` 没有命名管道 API，只能 FFI 包
> `CreateNamedPipeW` 并自己桥接按行读写与订阅推送；回环 TCP 复用现有
> `ServerSocket`/`Socket` 与令牌鉴权，代价只是多一个端口文件。

### 5.4 凭据保护

- 目录/文件 ACL 用 `icacls /inheritance:r /grant:r "<用户>"` 收紧到当前用户。
- `credentials.key` 用 DPAPI（CurrentUser scope）包裹成 `dpapi:v1:<base64>`；
  不可用时退回 base64 + ACL，历史 base64 密钥仍可读。
- 换 Windows 账户或重装系统后 DPAPI 密文不可解，需要重新配对（与 macOS
  钥匙串换机同义）。

## 6. 自检

```bash
# Linux
dobuilder-agent status
dobuilder-agent ctl status --socket /var/lib/dobuilder-agent/worker.sock

# macOS
SOCK="$HOME/.dobuilder-agent/worker.sock"
dist/macos/dobuilder-agent status
dist/macos/dobuilder-agent ctl status --socket "$SOCK"
```

`status` 读本地 `state.json`（不连云端）；`ctl status` 查运行中的 worker。
macOS 的 `system.metrics` 用 `sysctl` / `vm_stat` 采样，CPU 使用率按 1 分钟负载 / 核数估算。

主终端侧另有一条跨设备自检：`dobuilder-version check`（读主终端凭据，列出账号下
所有分身版本与最新产物的 SHA 差异），见
[satellite-version-check.md](satellite-version-check.md)。

## 7. 能力

- 主终端在「终端名额 → 能力」勾选后，服务端在派发与离线补发前校验；worker 执行前
  再按本机注入的能力表校验一次。
- 写能力（`app.invoke` / `automation.run` / `reminder.create`）按名额审批模式把关：
  `confirm` 需要主终端在聊天室确认；`auto` 由主终端复核器给出 `approve` 后放行，
  写操作还要求名额打开「允许自动批准写操作」；`trust` 直接放行。红线动作
  （`app.invoke` / `app.open` / `automation.run` / `project.push`）仍在执行端确认。
- `app.status` / `app.open` 由 `agent/lib/src/app_capability.dart` 注册，数据源是
  `packages/app_core`；`app.open` 只接受目录里 `launchable=true` 的应用 id（当前为微信），
  daemon 侧没有本机确认 UI，闸门是服务端审批模式。
- `reminder.create` 已由 daemon 实现：落盘到 `<实例目录>/reminders/reminders.json`
  （与 Flutter 提醒中心共用 `reminder_core`），进程内定时触发并通过 `notify-send` /
  `osascript` 发系统通知；`serve` 启动时重新挂载未到期的 timer，停机期间到点的提醒
  在启动后 1 秒补发。触发后先通知再 ack，重启不会重复（发通知后崩溃的窗口除外）。
- `plugin.invoke` 已由 daemon 实现：内置 `logs / tail` 与 `network / public_ip`。
  daemon 把日志追加到 `<实例目录>/logs/agent.log`（超过 2 MB 轮转为
  `agent.previous.log`），`logs.tail` 读这个文件；`serve --log-buffer <N>` 只额外
  保留内存缓冲，已不再是读日志的前提。`network.public_ip` 依次请求
  `ipwho.is`、`ipinfo.io`，全部失败时返回不可用与失败原因。
- 空配置表示不额外限制，按 worker/Flutter 分身上报的能力执行。
- `role=agent` 握手帧会带上 `runtimePolicy`（jail roots、`exec.run` 命令白名单、
  解释器白名单、`allowForcePush`、限额），主终端复核器据此判断脚本是否越出 jail；
  改了 `runtime_policy.json` 要等 worker 重连才会刷新快照。
- 审批前主终端会发只读 `preflight` 帧，worker 用 `runtime.check` 编译脚本并返回
  `ops` / `risks` / 语法错误，同时附带最近 5 个工程的 git 状态（分支 / ahead / behind /
  dirty）；还会用 `runtime.dryrun` 预演脚本，返回 `{grade, summary, ops}`（L0–L3，
  写文件/命令/推送分别标记可逆性）；回滚前可用 `runtime.inspect` 读取某次 run 的
  `changes.json`（只返回路径/类型/字节数），不返回文件内容。预检不落任务、不发聊天消息，
  6 秒无回包按不可用处理。

## 8. 升级、吊销与重签

- **在线升级（推荐入口）**：`dobuilder-agent upgrade` 用本实例的终端凭据查最新产物
  （`/api/artifacts/latest`）、换下载票据（`/api/artifacts/ticket`，已配对设备免配对码）、
  下载到 `<实例目录>/updates/<sha7>/` 并校验 SHA256，然后尝试解压；成功后再由包内安装脚本
  替换并重启。`--check` 只比对提交号（有更新退出 1，脚本可直接用）；`--json` 给自动化。
  它**不会自我覆盖运行中的二进制**：Windows 上 exe 被占用、Linux 上替换需要 sudo，
  所以最后一步始终打印该平台的确切命令；摘要缺失或校验失败直接拒绝落盘（fail-closed）。
- **手工升级**：替换二进制后重启服务。
  - Linux：`systemctl restart dobuilder-agent`
  - macOS：`bash tool/manage_agent_service.sh restart`
  - Windows：重跑 `install.ps1 ... -Start`（会停任务、替换、重启）
- **吊销**：主终端「终端名额 → 解绑/停用」，worker 下一次认证失败后停止接新任务。
- **重新签发**：主终端生成新 Token（只显示一次）后，在 Flutter 分身里重新配对或更新
  凭据文件；macOS worker 复用分身凭据，更新后重启 worker。没有推送通道。
- **轮换口令**：`dobuilder-agent rekey --passphrase-file <新口令文件>`。

## 9. 已知限制

- macOS worker 复用 Flutter 分身凭据，因此必须先安装并配对一次 Flutter 分身；
  纯 Linux 没有这个前置条件。
- 钥匙串助手与 worker 必须同目录（或用 `DOBUILDER_KEYCHAIN_HELPER` 指定）。
- macOS 采样与 launchd 行为未在 CI 覆盖；首次部署请用 `ctl status` 与日志确认。
- 任务记录只存在内存，重启后由服务端重新下发；`state.json` 只存连接状态。
- **目录 jail 不是操作系统沙盒**：`runtime/workspaces` 与路径校验只约束 `fs.*`
  的路径参数；`exec.run` 放行的命令（git / node / flutter …）仍以运行 worker 的
  用户身份执行，参数里照样能碰到 jail 外的文件。真要隔离网络/文件系统，得上
  macOS `sandbox-exec` 或 Linux `bwrap`/nsjail，目前没做。
- 命名实例与默认实例共用同一个运行用户（Linux 上是 `dobuilder`），隔离只在目录层面：
  两个实例互相看得到对方的文件，但不共享凭据、工程注册表、运行记录与 socket。

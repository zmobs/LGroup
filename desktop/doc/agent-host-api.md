# 分身宿主 API（Host API）方案

状态：**Phase 1 已实施（2026-12-13）**。本文是 agent 侧能力收口的架构基线，后续迁移以本文为准。

## 1. 要解决的问题

同一个能力现在有两个实现位置：

- Flutter 分身在 `lib/services/chat/bot_capabilities.dart` 里自己实现并执行；
- 无头 daemon 在 `agent/lib/src/` 里另有一套 `AgentCapabilities`，外加 `runtime.*` 脚本宿主。

结果是：同一个「关机」「打开网址」要写两遍，能力表漂移（`doc/satellite-cli-first-consolidation.md` §1.2），而且运行时脚本能碰到的只有 `fs/git/exec/project`，系统级能力（电源、输入、剪贴板）没有统一的落点。

目标：**能力只在 agent 实现一次**；聊天工具与运行时脚本共用同一份声明、同一份实现、同一套平台/权限元数据。

## 2. 分层

```
L3  脚本 / 自动化任务      ← 主终端写 JS，或用户保存的任务
L2  聊天能力（capability）  ← 模型直接调用的动词：system.power / system.open_url
L1  宿主 API（host op）     ← 系统资源级原语：os.power.shutdown / os.open_url / os.info
L0  QuickJS                ← 只提供语言与沙箱
```

- **L1 是唯一实现层**：平台命令、权限、参数校验、错误归一都在这里。
- **L2 是薄包装**：一个能力可以把参数映射到一个或多个 op（`system.power` → 4 个 `os.power.*`），负责 Schema、风险级别、是否写操作。
- **L3 只能调用 `scriptable` 的 op**；写操作默认不进脚本。

## 3. 代码结构

```
agent/lib/src/host_api/
├─ host_api.dart              # HostApiOp / HostApiCapability / HostApiRegistry / 异常
├─ system_ops.dart            # os.info / os.power.* / os.open_url / os.clipboard.* / os.input.type
├─ windows_keyboard.dart      # user32!SendInput（Unicode 键盘输入）
├─ app_launch_ops.dart        # app.launch：owner 登记的可启动程序清单
└─ host_api_capabilities.dart # 把注册表包装成 AgentCapability
```

可启动程序清单的模型与存储已下沉到纯 Dart 包 `packages/app_core/lib/src/launch_targets.dart`：Flutter 侧
`<数据目录>/chat/launch_targets.json`、daemon 侧 `<实例目录>/launch_targets.json` 共用同一份格式与校验。

### 3.1 `HostApiOp`

| 字段 | 说明 |
|---|---|
| `id` | 稳定 id，例如 `os.power.shutdown`；运行时 op 名与脚本路径共用这套命名 |
| `description` / `parameters` | 与聊天能力同一份 JSON Schema |
| `run` | `Future<Object?> Function(HostApiContext, Map<String, dynamic>)` |
| `write` | 是否改动本机状态；只读模式下会被注册表拒绝 |
| `risk` | `standard` / `sensitive`（与服务端 `risk` 同义） |
| `platforms` | 空集 = 全平台；否则按 `Platform.operatingSystem` 过滤 |
| `permission` | 需要的系统权限（如 macOS 辅助功能），只用于提示与文档 |
| `scriptable` | 兼容字段；脚本暴露面现在以 `scriptPath` 与能力描述符的 `exposures.script` 为准 |

### 3.2 `HostApiCapability`

聊天能力声明：`id`、`description`、`parameters`、`resolve(args) → HostApiCall(opId, args)`、`write`、`risk`、`platforms`。参数不合法时抛 `HostApiException`，由包装层转成 `CapabilityException`。

### 3.3 `HostApiRegistry`

- 注册时拒绝重复 op / 重复能力；
- `execute(id, args, mode)` 统一校验：op 存在、平台支持、只读模式下拒绝写 op；
- `scriptableOps` / `capabilities` 都按当前平台过滤。

### 3.4 canonical 能力目录

`packages/capability_core` 把上面的 op、聊天能力、应用目录与插件动作投影成一份
canonical 目录，命名空间五个：`os.*` / `builtin.*` / `app.*` / `plugin.*` / `native.*`。

- daemon 侧：`buildSystemCapabilityHost()`（`agent/lib/src/capability/capability_host_builder.dart`）
  产出 `CapabilityHost`，`capabilities.catalog` 控制面命令与 `cap` CLI 都读它；
- 脚本侧：prelude 只包含「当前可用且 `exposures.script`」的能力；
- 文档侧：`dobuilder-agent cap docs` 生成 Markdown / LLM tools / MCP / JSON / prompt，
  参考文档 `doc/capabilities.generated.md` 与 `doc/capabilities.prompt.md` 由 CI `--check` 守漂移。

旧 id（`device.info` / `system.open_url` / `system.clipboard.*` / `notify` / `system.input`）
作为别名保留；`system.power` 与 `plugin.invoke` 是复合能力，继续由聊天入口承载。

### 3.5 有状态能力与会话

`native.*` 里依赖用户交互或原生资源的能力（首个是 `native.screen.capture.interactive`）
标 `stateful: true`，不能在 `cap invoke` 里一次等结果：

- `capability_core`：`CapabilitySession` / `CapabilitySessions` 记账，描述符可选
  `CapabilitySessionHandler`（start / status / stop）；`CapabilityHost` 提供
  `startSession / sessionStatus / stopSession / listSessions / closeSessions`；
- 控制面：`capabilities.session.start|status|stop|list`；
- CLI：`cap session start|status|stop|list`，会话只存在于 daemon 里；本地单次进程返回
  `daemon_required`，直接 `cap invoke` 有状态能力返回 `session_required`；
- daemon 退出前调用 `capabilityHost.closeSessions()`，不把子进程留给下一个实例；
- 文档由描述符生成「会话与有状态能力」一节，CLI 与 LLM 读同一份。

## 4. 两条使用路径

### 4.1 聊天能力

`buildCliCapabilities()`（`agent/lib/src/capability_set.dart`）里追加：

```dart
...hostApiCapabilities(hostApis ?? buildSystemHostApis()),
```

daemon 的 `AgentCapabilities` 因此直接获得 `system.power` / `system.open_url`，上报的 `spec` 与 Flutter 侧同名同构；执行时仍然经过服务端审批与能力白名单。

### 4.2 运行时脚本

`RuntimeEngine(hostApis: ...)` 在宿主调用分发前查注册表：

- 能力描述符里没有 `script` 暴露面的 op 直接返回 `forbidden`；
- 写 op 仍要求 `mode=write`，并且必须命中任务审批令牌（`writeOps`）；
- 只读 op 正常执行，结果包成 `{ok: true, data}`。

分发统一走 `CapabilityHost.invoke`（`packages/capability_core`），可用性、暴露面与审批只维护一份。
暴露面按入口区分：控制面（本机 owner，Unix socket + 实例令牌）按 `cli` 计，运行时脚本按
`script` 计，远程任务派发在 `HeadlessRuntime` 里按 `remote` 计（`remote` 未声明或
`native.*` 未放开 `allowNativeRemote` 时直接失败；有 canonical 宿主但找不到描述符时
fail-closed），不再有「声明了 remote 却没人校验」的入口。

`runtime.run(mode=write)` 与 `runtime.rollback` / `runtime.replay` 在能力层额外要求
审批标记：远程任务读 `task.approval`（`user` / `trusted` / `llm`），本机 CLI 读
`--confirmed`。没有审批标记时直接拒绝，不会把请求下发给 sidecar。

sidecar 入口 `agent/bin/runtime_exec.dart` 构造 `buildSystemHostApis()`，prelude 由
`buildRuntimePreludeFromCapabilities(capabilityHost)` 生成：模板自带 `fs` / `exec` / `project` /
`git` / `log` / `sleep`，系统级 `app.os.*` 只包含「当前可用且声明了 `exposures.script`」的能力
（判据在 `capability_core`，prelude 不再自己算一遍）。**当前只有只读的
`os.info` 进脚本**；电源、打开网址、剪贴板、键盘输入只作为聊天能力存在，避免「一次脚本
审批连续执行多步写操作」绕开逐次确认。

## 5. 读写与确认规则

| 类型 | 进脚本 | 聊天入口 | 确认 |
|---|---|---|---|
| 只读 op（`os.info`） | ✅ | 可选 | 不需要 |
| 敏感只读（`os.clipboard.read`） | ❌ | ✅ | 服务端按 sensitive 处理，替身不能派发 |
| 敏感读 + 本机资源（`native.screen.capture`） | ❌ | ❌（走 `cap` / 控制面） | 本机确认；`remote` 需策略放开 |
| 低风险写 op | ❌ | ✅ | 服务端审批；Flutter 侧另有本机确认 |
| 破坏性写 op（电源、注销） | ❌ | ✅ | 服务端审批；Flutter 侧 `everyTimeConfirm` |

以后如果要让写操作进脚本，必须先做「任务审批令牌」：宿主（服务端审批 / 本机确认）在审批通过后把允许的写 op 随任务下发（`writeOps`），sidecar 只放行白名单内的 op，其余写调用返回 `unconfirmed`。机制已经在协议与校验层就位，能力描述符里这类能力的审批方式标成 `ApprovalPolicy.token`（缺令牌直接拒绝），但当前没有任何写 op 对脚本开放。

### 5.2 任务审批令牌（协议落点）

- `RuntimeRequest` 增加 `writeOps`：本次任务审批通过后允许脚本调用的写 op 列表；
  由宿主（服务端审批 / 本机确认）下发，sidecar 只验证不签发。
- `HostApiRegistry.execute(..., grantedWriteOps:)`：写 op 不在白名单时返回
  `unconfirmed`；聊天能力路径不传该参数（动作本身就是确认过的能力）。
- 当前只有 `sandbox.*` 的文件写 op 对脚本开放（审批方式是 `localOrServer`）；
  其余写 op（电源、剪贴板、原生、应用）仍然不进脚本，服务端接入时只需在任务
  审批通过后填 `writeOps`。

### 5.1 本机策略（`runtime_policy.json` 的 `hostApi` 段）

```json
{
  "hostApi": {
    "os.info": true,
    "os.clipboard.read": false
  }
}
```

- 键是 op id，值是布尔；**只有显式 `false` 才关闭**，没写的默认开启；
- 关闭后：`HostApiRegistry.execute` 抛 `disabled`，`scriptableOps` 与
  `capabilities` 都不会再列出它（一个能力的所有 op 都被关掉时，能力整体不上报）；
- sidecar 与 daemon 的 `serve` / `mcp` 都从同一个文件读取，运行时与聊天入口保持一致；
- 文件损坏 / 类型不对时退回默认（全部开启），并在 `runtime.run` 的日志里提示。

### 5.2 文件沙盒（`sandbox.*`）

给 CLI 与运行时脚本一个受限的文件区，解决「存一个临时文件 / 存一份长期明文文件」，
不开放任意路径的 `fs.*`：

- 根目录固定在 `<实例目录>/sandbox/{temp,persist}/`，与 `runtime/workspaces` 分开：
  工作区随 run 淘汰，沙盒跨 run 保留；
- `path` 必须是相对路径；绝对路径、盘符/UNC、`..`、反斜杠、符号链接、Windows
  保留名一律返回 `invalid_arguments`；
- 能力清单：`sandbox.file.write|append|read|list|stat|delete`，脚本入口是
  `app.sandbox.file.<op>({...})`；
- 暴露面只有 `cli / script / ui`：**不进远程派发**；
- 写操作（write/append/delete）审批为 `localOrServer`：CLI 传 `--confirmed`，
  脚本由父进程下发 `writeOps` 令牌，两者都能走通（`ApprovalPolicy.token` 只适合脚本，
  会把 CLI 挡死）；
- 限额（`agent/lib/src/sandbox/sandbox_store.dart`）：单文件 1 MiB、单次读 1 MiB
  （超出截断）、`temp` 7 天过期 + 200 个 / 20 MiB、`persist` 500 个 / 20 MiB；
- 文件不加密、不进备份；要存密钥请走 vault / 凭据存储，不要放进 `persist`。

```bash
dobuilder-agent cap invoke sandbox.file.write \
  --args '{"scope":"temp","path":"notes/a.txt","text":"hello"}' --confirmed
dobuilder-agent cap invoke sandbox.file.read --args '{"path":"notes/a.txt"}'
```

## 6. 平台与权限

- 命令按平台分支：Windows（`shutdown /s|/r /t`、`/a`、`/l`、`rundll32`、`SendInput`）、macOS（AppleScript + CGSession + keystroke）、Linux（`shutdown -h|-r|-c` / `loginctl` / `xclip` / `xdotool`）。
- `device.info` 在 Linux / macOS 上额外返回内存总量与根分区容量（`/proc/meminfo`、`sysctl hw.memsize`、`df -kP /`）；读不到就省略字段，不影响其他信息。
- 电源/会话命令统一在 `packages/app_core/lib/src/system_power.dart` 构造，Flutter 与 daemon 共用同一份平台分支与延迟规则，只有执行与回执文案各自保留。
- 平台不支持的 op 不会出现在 `scriptableOps` / `capabilities` 里，也不会被上报。
- daemon 以 launchd / systemd 用户服务运行时，macOS 的 AppleScript / 键盘输入需要「自动化 / System Events」与「辅助功能」权限；Linux 的关机需要 root 或 polkit，剪贴板/输入需要 `xclip` / `xdotool`；失败原因原样进回执。
- Windows 的键盘输入走 `user32!SendInput` + `KEYEVENTF_UNICODE`（`windows_keyboard.dart`），不依赖 PowerShell，中文可直接键入；只在 x64 上启用，其他架构返回明确失败。
- 截图（`native.screen.capture`）是 headless 实现：Windows 用 PowerShell + `System.Drawing.CopyFromScreen`（先 `SetProcessDPIAware`，按虚拟桌面 / 显示器序号 / 区域抓），macOS 用 `/usr/sbin/screencapture`，Linux 依次尝试 `grim` / `spectacle` / `gnome-screenshot`。声明 `requiresDesktopSession` 与 `screen-recording` 权限：macOS 用 `CGPreflightScreenCaptureAccess` 探测，无桌面会话返回 `no_desktop_session`，Linux 缺少截图命令返回 `not_installed`。

## 7. 新增一个系统能力的步骤

1. 在 `system_ops.dart` 注册 `HostApiOp`（id、Schema、平台、权限、`write`、`scriptable`）；
2. 如需聊天入口，注册 `HostApiCapability` 并写 `resolve`；
3. 平台命令集中在 `system_ops.dart`，不要散落到能力或运行时；
4. 补测试：命令形状（注入 `SystemCommandRunner`）、平台过滤、只读拒绝、失败回执；
5. 如果 `scriptable`，同时更新 `runtime_prelude.dart` 的 `app.*` 面；
6. 更新 `agent/test/capability_baseline_test.dart` 的能力基线。

## 8. 迁移路线

| 阶段 | 内容 | 状态 |
|---|---|---|
| Phase 1 | 注册表 + `os.info` / `os.power.*` / `os.open_url` / `os.clipboard.*` / `os.input.type` + 对应聊天能力（`device.info` / `system.power` / `system.open_url` / `system.clipboard.read` / `system.clipboard.write` / `system.input`），以及 `app.launch`（清单存储在 `app_core`）；运行时接 `os.info` | 已完成 |
| Phase 2 | `runtime_policy.json` per-op 开关（`hostApi` 段）；prelude 从注册表生成；写操作确认令牌 | per-op 开关与 prelude 生成已完成；确认令牌待做 |
| Phase 3 | 把 Flutter 侧能力逐步搬进注册表（`device.info`、`backup.status`、`reminder.create`、`notify`、`plugin.invoke`、`app.invoke`） | `device.info`、`notify`（Linux/macOS）、`reminder.create`、`plugin.invoke`（logs.tail / network.public_ip）已迁入；`backup.status`、`app.invoke` 按既有决策不迁 |
| Phase 4 | UI 只做客户端：控制面增加 `capabilities.invoke` 或统一走聊天派发，Flutter 不再自建执行路径 | `capabilities.list` / `capabilities.invoke`、控制台「本机能力」入口已落地；Flutter 侧剩余能力迁移与删除自建路径待做 |

Phase 1 是**过渡态**：Flutter 侧仍保留自己的执行路径（`BotCapabilities`），但电源命令已经下沉到 `app_core`，daemon 与 Flutter 共用同一份平台分支；Phase 3/4 完成后 Flutter 只留 UI 入口。

## 9. 验收

```
cd agent && dart pub get && dart format --output=none --set-exit-if-changed . \
  && dart analyze && dart test
```

新增用例：

- `agent/test/host_api_test.dart`：注册表语义、平台过滤、只读拒绝、命令形状、能力包装、脚本 `app.os.info()`；
- `agent/test/capability_baseline_test.dart`：daemon 基线新增 `system.power` / `system.open_url`，并断言 `os.info` 不是聊天能力。

## 10. 能力对照（Flutter 分身 / daemon）

截至 2026-12-14；✅ = 已实现并上报，— = 不存在。改这张表前先看两边的注册表
（Flutter `BotCapabilities` + 能力目录、daemon `buildCliCapabilities`），不要只改文档。

| 能力 | Flutter | daemon | 备注 |
|---|---|---|---|
| `device.info` | ✅ | ✅ | daemon 由 `os.info` 提供，含内存/根分区 |
| `system.metrics` | ✅ | ✅ | daemon 只有 Linux 采样，其他平台带 note |
| `project.list` / `git.status` | ✅ | ✅ | 各读自己的工程数据 |
| `backup.status` | ✅ | — | 主力端数据层，不搬 |
| `diary.read` | ✅ | — | daemon 是 `diary.list/get/search` |
| `diary.list` / `get` / `search` | — | ✅ | 同一份日记数据的两种读法 |
| `tasks.list` / `device.runtime.status` | ✅ | ✅ | |
| `notify` | ✅ | ✅ | daemon 仅 Linux/macOS |
| `reminder.create` | ✅ | ✅ | 共用 `reminder_core`；daemon 进程内定时触发 |
| `app.status` / `app.open` | ✅ | ✅ | 共用 `packages/app_core` |
| `app.launch` | ✅ | ✅ | 可启动清单共用 `app_core` 存储 |
| `app.invoke` | ✅ | — | 按 B 决策不进 daemon |
| `automation.run` / `project.push` | ✅ | — | 按 B 决策；daemon 用 runtime 脚本覆盖 |
| `github.repo.create` | ✅ | — | 仅主力端 |
| `system.power` / `system.open_url` | ✅ | ✅ | 命令共用 `app_core` 构造器 |
| `system.clipboard.read` / `write` | — | ✅ | Flutter 侧尚未迁 |
| `system.input` | — | ✅ | Flutter 侧尚未迁 |
| `plugin.invoke` | ✅ | ✅ | daemon 目前只有 `logs.tail` / `network.public_ip` |
| `plugin.logs.tail` / `plugin.network.public_ip` | — | ✅ | canonical 动作 id；元数据共用 `plugin_core` 的 `PluginActionDescriptor` |
| `script.run` | ✅ | — | daemon 用 `runtime.*` |
| `system.processes` / `network.info` / `system.software` | ✅ | — | 隐私只读，daemon 未迁 |
| `runtime.run/check/dryrun/rollback/replay` | — | ✅ | 脚本通道 |
| `music.list` / `get` | — | ✅ | Flutter 走插件页 |

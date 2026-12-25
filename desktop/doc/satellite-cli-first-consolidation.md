# 分身 CLI 优先收敛方案

> 状态：方案（待评审，2026-12-12）。本文只解决「执行内核收敛」，不替代
> [satellite-runtime-engine-plan.md](./satellite-runtime-engine-plan.md) 的运行时引擎设计。
> 修订：2026-12-12 对照 `81358a3` 的 `0415f7a`（alwaysConfirm 不可被服务端 approval 绕过）
> 与 `forceAll` 不放行 sensitive 两项修复，更新 §1.2 / §3 / P1 / §6 / §8；
> 拉取至 `a604704` 后同步行号，并登记终端平台收口与调度器/P1-6~P1-8 修复对实施的影响。
> 实施：P0 已实施（能力基线守护、配置权威源与 runtimeEnabled 回归）；
> P1 无阻塞部分已收尾（`project.list` / `git.status` 已迁入 daemon，读 daemon 自己的
> `runtime/projects.json`；runtime 通道覆盖已验收；其余能力因 daemon 缺宿主依赖暂缓，
> 见 §4）。P2 已实施且默认形态不变（`embeddedExecutionEnabled` 默认 true，控制台
> 配对转交 daemon，收敛形态给出引导）。P1 剩余均为待拍板项（§8）或依赖 P3 的宿主注入。
> 决策：§8 第 5 条已拍板选 B —— `automation.run` / `project.push` / `app.invoke`
> 三项不迁入 daemon；`project.push` 与 `app.invoke` 由 runtime 脚本覆盖，
> `automation.run` 无对等脚本能力，登记为已知缺口（见 §4 / §6 / §8）。
> 目标：让 `dobuilder-agent serve` 成为分身**唯一**执行宿主；CLI 与 Flutter UI
> 都退成前端，不再各有一套能力表和 `role=agent` 连接。
> 2026-12-13：产物侧决策已收敛——分身产物按「平台 + 种类」分开（`agent` 必需、
> `app` 可选），macOS 无头 agent 已由 CI 产出（S1，见 §5 P3）；S2 自配对路径代码已改、
> 待 Mac 真机验证；分发部分另见 §10。
> 关联：[agent-deploy.md](./agent-deploy.md)、[headless-agent-architecture.md](./headless-agent-architecture.md)、
> [satellite-runtime-engine-handoff.md](./satellite-runtime-engine-handoff.md)。

## 0. 结论

1. **方向合理，但要正确定义「CLI 为主」**：指的是「以无界面 worker 为唯一执行内核」，
   不是「把界面能力硬搬成命令行」。CLI 是前端和托管入口，UI 也是前端。
2. **当前不是这样实现的**：`agent/` 与 Flutter 各有一套执行宿主和能力表，
   靠探测 `worker.sock` 做互斥，能力集不对等。
3. **先对齐能力，再收敛执行**：直接去掉 UI 执行路径会让
   `reminder.create` / `app.invoke` / `plugin.invoke` / `project.push` /
   `automation.run` / `notify` / `script.run` 等动作从设备档案里消失。
4. **UI 保留但降权**：继续承担聊天（`role=chat`）、任务控制台、本机工程浏览；
   不再自建 `role=agent`，不再执行任务。
5. **Windows 是前置阻塞**：控制面目前是 Unix socket，Windows 上 UI 仍是唯一执行宿主；
   全平台 CLI 优先必须先补 Windows 控制面。

## 1. 现状盘点（以 2026-12-12 的 main 为准）

### 1.1 两条执行路径

| 路径 | 入口 | 能力注册处 | 连接身份 |
| --- | --- | --- | --- |
| CLI / 常驻 worker | `agent/bin/dobuilder_agent.dart` → `runCli` → `serve` | `agent/lib/src/cli.dart:276`（`AgentCapabilities`） | `role=agent` |
| Flutter 分身 UI | `lib/main_agent.dart` → `AgentRuntime` → `RemoteBotAgent` | `lib/services/agent/agent_runtime.dart:250`（`BotCapabilities`） | `role=agent` + 独立的 `role=chat` |

两条路径都调用 `AgentCapabilities.execute` 语义下的白名单校验，但**不是同一张表**。
`AgentRuntime.start()` 先探测 `worker.sock`：发现 daemon 就把自己降级成只读控制台
（`lib/services/agent/agent_runtime.dart:269`），不再建 `role=agent`，也不提供取消/重试；
运行中发现则每 20 秒轮询后切换。这套互斥有效，但本质是两个宿主之间的约定，
不是结构上的保证。

### 1.2 能力对照

| 能力组 | CLI `serve` | Flutter UI | 备注 |
| --- | --- | --- | --- |
| `tasks.list` / `device.runtime.status` / `system.metrics` | 有（内置） | 有 | 任务快照已共用 `packages/task_core` 契约（2026-12-14），不再各写一份；运行态仍是各自实现 |
| `diary.list` / `diary.get` / `diary.search` | 有 | 无（UI 侧是旧动作 `diary.read`） | 同上 |
| `music.list` / `music.get` | 有 | 无 | — |
| `runtime.run` / `check` / `rollback` / `replay` | 有（`runtimeEnabled` 开关） | 无 | 运行时引擎的落点 |
| `project.list` / `git.status` / `project.push` | 无（CLI `project add/list/remove` 只是本机注册表） | 有 | 迁移重点 |
| `reminder.create` / `notify` / `automation.run` | 无 | 有 | 迁移重点 |
| `app.status` / `app.open` | 有（`app_capability.dart`，数据源 `packages/app_core`） | 有 | 2026-12-12 已迁入/新增 |
| `app.invoke` / `plugin.invoke` / `script.run` | 无 | 有 | 迁移重点；`app.invoke` 按 B 决策不迁 |
| `system.processes` / `network.info` / `system.software`（sensitive） | 无 | 声明在 `BotCapabilities` 表里 | 远端 `0415f7a` 后 `forceAll` 只放行非 sensitive，分身端这些能力默认关闭，迁移时不能直接放开 |
| `device.info` / `backup.status` | 无 | 声明在 `BotCapabilities` 表里 | 组合根未注入对应数据层，是否实际可用需逐一核对 |

结论：**主终端看到的设备能力取决于哪条路径恰好在跑**，这是收敛要解决的核心问题。

### 1.3 共用部分

Flutter 侧已经直接引用 `package:dobuilder_agent` 的 `AgentControlClient`
（`lib/services/agent/agent_daemon_bridge.dart:6`），控制面协议没有重复实现。
`AgentCapability` 本身设计成「声明 + 执行器 + 宿主注入依赖」，适合承接 UI 侧动作。

## 2. 为什么以 CLI / daemon 为主

- 分身是无人值守执行节点：没有 LLM、不持有主力端数据、只跑结构化任务；
  常驻 GUI 引入桌面会话、窗口、钥匙串弹窗等额外故障面。
- 消除竞态：单内核后 UI 结构上不具备执行能力，不需要靠 socket 探测防抢任务。
- 消除能力漂移：`spec` 上报与实际执行共用 `AgentCapabilities` 一张表。
- 运维统一：日志、重启策略、凭据轮换、ctl 都在 worker 侧；
  `doc/agent-deploy.md` 的 launchd / systemd 方案已就位。
- 产物边界清晰：Mac 分身构建仍产出 Flutter App，但它只是可选宿主，不再是能力载体。

## 3. 目标架构

```
launchd / systemd
  └─ dobuilder-agent serve                 唯一 role=agent，唯一能力表
       ├─ AgentCapabilities                所有 action 在这里注册一次
       ├─ AgentWsClient / HeadlessRuntime  协议、心跳、白名单、回报
       ├─ dobuilder-runtime sidecar        QuickJS 运行时（见 runtime 引擎方案）
       └─ worker.sock 控制面
            ├─ CLI 前端：pair / ctl / status / mcp
            └─ Flutter 前端：任务控制台 · role=chat 聊天 · 本机工程浏览
```

约束：

- 只有 `serve` 能建立 `role=agent`；`RemoteBotAgent` 的执行路径最终从分身 UI 移除。
- UI 的 `role=chat` 保留，用于展示房间历史与人工发消息；成员名册里仍是「人」的身份。
- 控制面是所有前端的唯一读写入口：状态、任务、日志、配对、显示名。
- 写操作审批（§8 第 5 条已拍板选 B）：
  - 三项结构化写能力 `automation.run` / `project.push` / `app.invoke` **不迁入 daemon**，
    不在 daemon 能力表注册。`project.push` 由 runtime 脚本 `app.git.push` 覆盖，
    `app.invoke` 由 runtime 脚本 `app.exec` 覆盖；两者沿用 `runtime.*` 的服务端前置审批，
    服务端放行后才投递，daemon 不弹窗、不等待。
  - 安全取舍已明示：远端 `0415f7a` 起 `BotWritePolicy.canSkipLocalConfirm` 要求这三项
    即使 approval 非空也要在执行端再确认一次；选 B 后 daemon 不再提供这三项，
    等价能力走 runtime 通道，只保留服务端审批 + 策略文件白名单，**没有执行端二次确认**。
    这是为省去确认卡协议主动接受的降级，不再承诺「不可被服务端 approval 单点绕过」。
  - `automation.run` 在 runtime 宿主能力里没有对应项（只有 `fs.*` / `project.*` / `git.*` /
    `exec.*` / `log` / `sleep`），无法用脚本等价覆盖；选 B 后这项能力在 daemon 形态不可用，
    作为已知缺口登记，见 §4 / §6。

## 4. 能力对齐清单

迁移原则：纯逻辑留在 `agent/`，平台依赖（通知、钥匙串、应用调用、工程路径）通过
`AgentCapabilities` 构造参数注入；同一 action id 只在一处注册。

| 动作 | 现状位置 | 迁移目标 | 备注 |
| --- | --- | --- | --- |
| `project.list` / `git.status` | `lib/services/project_capability_service.dart` | `agent/lib/src/project_capability.dart` 扩展 | **P1 已迁入**：骨架早已实现，本轮接入 `buildCliCapabilities`，数据源用 daemon 的 `ProjectRegistry`（`runtime/projects.json`）+ `GitReader`，纯只读；与 UI 工程页读的 `agent/projects/` 是两套独立数据 |
| `reminder.create` / `notify` | `lib/services/dashboard/.../reminder_service.dart`、`AgentNotifier` | `agent/lib/src/reminder_capability.dart` + 宿主注入 `ReminderSink` | 相对时间解析已有纯 Dart 实现 |
| `project.push` | `lib/services/project_capability_service.dart` | 不迁入 daemon（B 决策） | 由 runtime 脚本 `app.git.push` 覆盖；禁 force，受策略白名单约束 |
| `app.invoke` | `lib/services/apps/*` | 不迁入 daemon（B 决策） | 由 runtime 脚本 `app.exec` 覆盖；受策略白名单约束 |
| `automation.run` | `lib/services/automation/task_scheduler.dart` | 不迁入 daemon（B 决策，已知缺口） | runtime 无 `automation` 宿主能力，脚本无法等价覆盖；daemon 形态下这项不可用 |
| `app.status` | `lib/services/apps/*` | `agent/lib/src/app_capability.dart`（已迁入） | 应用目录在 `packages/app_core`，Flutter 与 daemon 共用同一份 |
| `app.open` | 新增 | `agent/lib/src/app_capability.dart` + `BotCapabilities` | 只接受 `launchable` 应用 id；Flutter 侧 alwaysConfirm，daemon 走服务端审批 |
| `plugin.invoke` | `lib/services/plugins/plugin_actions.dart` | `PluginActionRegistry` 注入 | — |
| `script.run` / `system.*` / `device.info` / `backup.status` | `lib/services/chat/bot_capabilities.dart` | 逐一判定：迁移 / 删除 / 由 runtime 脚本覆盖 | 不把主力端数据层搬进 agent |
| `diary.read` | UI 旧动作 | 统一到 `diary.*` 查询 ID | 与服务端能力名对齐，避免双名并存 |

验收时以「迁移前后 `ctl status` 的 `capabilities` 集合差异」为准，
除明确废弃项外不允许减少。

## 5. 分阶段实施

### P0：盘点与护栏（不改行为）— 已实施

- [x] 固化本文 §1.2 的能力对照为守护测试：`agent/test/capability_baseline_test.dart`
      冻结 daemon 能力基线（含 sensitive 默认关闭、UI 侧执行类动作尚未迁入）；
      `test/agent_runtime_test.dart` 断言控制台模式下能力快照只认 daemon，不认 UI 本地表。
      两处装配点已收口到 `buildCliCapabilities`，避免 `serve` / `mcp` 能力漂移。
- [x] 明确配置权威源：daemon 的 `AgentConfigStore` 为运行态唯一来源；
      UI 的 `AgentSettings` 只保留 role=chat 地址与本机展示偏好，显示名修改走 `settings.set`。
      修复 `settings.set` 重建 `AgentConfig` 时丢掉 `runtimeEnabled` 的隐患
      （改为 `AgentConfig.withDisplayName`），并补往返测试。
- [x] 补 `runtimeEnabled=false` 场景的回归测试：基线测试断言 `runtime.*` 不进入能力/写能力清单；
      `runtimeEnabled=true` 时 runtime 能力单内核注册且 spec 写标记与 `writeActionIds` 一致。

### P1：能力迁移（行为不变；写能力按 B 决策不迁）

- [x] `project.list` / `git.status` 迁入 daemon：`agent/lib/src/capability_set.dart`
      的 `buildCliCapabilities` 统一装配 `ProjectCapability`，注入 daemon 自己的
      `ProjectRegistry`（`runtime/projects.json`）+ `GitReader`，`serve` / `mcp` 两处
      共用同一装配点。守护测试断言两项在 daemon 能力表且为只读，并走统一白名单执行。
- [ ] 其余 UI 动作暂缓迁移，理由是 daemon 侧缺宿主依赖，强行注册会变成
      「能力表有但执行失败」，违反行为不变；逐项如下：
  - `reminder.create`：agent 侧只有纯 Dart 解析内核（`ReminderCapability`），
    daemon 无提醒持久化（`ReminderSink`）与到点触发调度；UI 侧依赖 SQLite + Timer。
  - `notify`：依赖系统通知通道，headless worker 无 UI 可投递。
  - `app.status`：依赖宿主应用注册表，agent 侧无对应数据层。
  - `plugin.invoke`：agent 侧骨架已实现，但 daemon 未注入任何 `PluginActionSpec`
    （注册表为空），注册后无可调用动作。
  - `script.run` / `device.info` / `backup.status`：主力端数据层，不搬进 agent；
    `script.run` 的能力已由 `runtime.run` 覆盖。
  这些项保留在 UI 侧，待 P2/P3 补齐宿主注入或控制面后再迁。
- [x] `automation.run` / `project.push` / `app.invoke` 按 B 决策不迁入 daemon，
      **不建控制面确认卡与回执协议**；`HeadlessRuntime` 维持现状（只看 `allowedCapabilities`）。
      守护测试已把这三项"不进 daemon 能力表"冻结为断言。
- [x] 验证 runtime 通道覆盖（B 相对 A 的主要验收点）：
      `agent/test/capability_baseline_test.dart` 的 B 验收用例用纯 Dart 静态扫描
      （`scanRuntimeOps`）固化映射——`app.git.push` → `git.push`、`app.exec.run` → `exec.run`
      均被识别为 danger op，两项不在 daemon 能力表，`automation.run` 因 runtime 无对应
      宿主能力成为已知缺口；真实执行侧的 force-push 守卫、命令/解释器白名单、策略文件
      `runtime_policy.json` 由 `runtime_security_test.dart` / `runtime_policy_file_test.dart`
      覆盖（本机未配 `DOBUILDER_QJS_LIB` 时脚本用例跳过，CI 上执行）。
- [ ] `automation.run` 缺口处置：确认 daemon 形态下允许该能力缺失，
      或后续单独立项给 runtime 补 `automation` 宿主能力（本方案不含）。
- [ ] 核对 UI 声明但未注入数据层的动作，逐项决定迁移或废弃，并记录理由。
- [ ] 迁移期间两套能力可以同时注册（同 id 以 agent 侧为准），但禁止两条 `role=agent`。

### P2：执行收敛（macOS / Linux 先做）— 已实施（默认形态不变）

- [x] `AgentRuntime` 增加 `embeddedExecutionEnabled` 开关，**P2 默认保持 `true`**
      （行为不变，P4 才关闭）。发现 daemon 时无条件走控制台；关闭且无 daemon 时
      不建 `role=agent`，`status` 回报不在线、能力表为空。内嵌执行与收敛形态
      共用 daemon 轮询，daemon 后启动仍会自动切控制台。
- [x] 控制面 UI 前端操作：`AgentDaemonBridge.claimPairing` 发 `pair.claim`；
      配对界面在控制台模式直接提交配对串给 daemon，不再提示去命令行。
      如实提示 `restartRequired`：daemon 运行中连接绑定旧身份，需重启才生效；
      UI 的 `role=chat` 读另一份凭据，不随这次配对切换。`pair()` 本地语义不变。
- [x] 收敛形态（开关关且无 daemon）在主壳与设置页显示「未检测到 daemon、执行已暂停」
      引导，启动 `dobuilder-agent serve` 后自动切控制台，不再静默退化成执行宿主。
- [x] **daemon 硬依赖（2026-12-16）**：收敛形态不再保留「只能聊天」——无 daemon 时
      `chatController` 为 `null`，整个窗口进入不可用错误态，显示稳定错误码
      （`AGENT_DAEMON_NOT_RUNNING` / `AGENT_DAEMON_UNREACHABLE`）、候选控制面地址与
      失败原因，并可手动「重新检测」；聊天、任务、能力入口全部关闭，本地配对同时被拒。
      剩下 20 秒轮询 + 自动恢复。实现文件：`lib/services/agent/agent_runtime.dart`、
      `agent_daemon_bridge.dart`、`lib/screens/agent/agent_app.dart`；
      测试 `test/agent_runtime_test.dart`、`test/agent_app_test.dart`。
  实现文件：`lib/services/agent/agent_runtime.dart`、`agent_daemon_bridge.dart`、
  `lib/screens/agent/agent_pairing_view.dart`、`agent_app.dart`；测试 `test/agent_runtime_test.dart`。

### P3：平台补齐（S1 已落地）

**产物命名以「平台 + 种类」为准**，`agent` 是分身本体（每平台必需），`app` 只是可选前端：

| 产物 | asset | 内容 |
| --- | --- | --- |
| macOS `app` | `LGroup-Agent-macos-<sha>.zip` | Flutter 分身界面（可选形态，沿用旧名，`build_macos.sh` 按 SHA 复用） |
| macOS `agent` | `LGroup-Agent-macos-headless-<sha>.zip` | `dobuilder-agent` + `dobuilder-keychain`，解压为 `dobuilder-agent/` 目录 |
| Linux `agent` | `LGroup-Agent-linux-<sha>.tar.gz` | `dobuilder-agent` + `dobuilder-runtime` + `libdobuilder_qjs.so` |

- [x] **S1 macOS 无头产物进 CI**（2026-12-13）：`build-agents.yml` 的 macos job 在改
      pubspec **之前**先跑 `tool/build_agent_macos.sh`（工作区干净 → 版本标签是
      `0.1.0+<sha>.<date>` 而不是 `-dirty`），校验后打成
      `LGroup-Agent-macos-headless-<sha>.zip` + `.sha256`，与 App 产物同 Release、
      同 SHA。Linux runner 固定 `ubuntu-22.04`：`dart compile exe` 与 QuickJS 都在
      runner 上编译，产物绑 runner 的 glibc（2.35 即 Linux 分身最低支持基线），
      不能跟着 `ubuntu-latest` 漂。
      **已知缺口**：macOS 侧没有 QuickJS sidecar 构建（`build_quickjs_linux.sh` 只有
      Linux 版），CI 出的 macOS 无头包不含 `dobuilder-runtime` / `libdobuilder_qjs.so`，
      `runtime.*` 能力在 macOS worker 上仍不可用；补 macOS QuickJS 需单独立项。
- [ ] **S2 自配对路径（无 UI 也能装）**——**代码已改（2026-12-13），待 Mac 真机验证**：
      `manage_agent_service.sh install` 新增 `--pair <配对串|6位码>` 与 `--passphrase-file`：
      先跑 `dobuilder-agent pair` 把凭据落盘到 `~/.dobuilder-agent`（不碰钥匙串、不依赖
      Flutter），成功后才写 plist 并 `launchctl`；配对失败直接退出，不留一个连不上的常驻服务。
      `--use-app-credentials` 保留为「这台机器之前用 App 配过」的可选模式，默认仍是
      「有 App 凭据就复用它」；`status` 显示当前凭据来源；`sudo` 运行直接拒绝；
      plist 生成做了 XML 转义，`--passphrase-file` 路径带 `& < >` 也不会破坏 plist。
      验证点：全新 Mac 只跑 `build_agent_macos.sh` + `install --pair …` → `ctl status`
      有终端身份、主终端「终端平台」页出现该设备。
- [ ] 部署文档更新：默认形态改为 worker 常驻，UI 装不装都行
      （现有 `doc/agent-deploy.md` 仍以「先装 App 配对」为前提）。
- [x] Windows 控制面改为 TCP：`ControlEndpoint` 抽象 + 回环 `127.0.0.1:0` + `worker.port`，
      `AgentDaemonBridge.detect` 去掉了 Windows 短路（2026-12-16）。
- [x] Windows 分身平台已置为 `ready`（2026-12-20，`server/src/platforms.ts` /
      `agent_platforms.dart`），只出无头 worker，见 `doc/windows-agent-plan.md` §10.1。

### P4：默认形态切换

> 前置：S2（P3）必须在真机上验证过「全新 Mac / Linux 不经 UI 就能配对 + 常驻」，
> 否则翻默认等于让没装 daemon 的机器失去执行能力。

- [ ] `embeddedExecutionEnabled` 默认关闭；保留 `--allow-embedded` 逃生开关与回滚路径。
- [ ] 更新 `AGENTS.md` / `doc/README.md` / 架构文档，声明 Flutter 分身不再是执行宿主。
- [ ] 跑完整门禁：`tool/check.ps1`（Windows）、`agent` job、Mac 分身 release 构建。

## 6. 验收标准

1. 同一台机器在服务端只出现一条 `role=agent` 连接；关掉 UI 窗口任务继续执行。
2. `ctl status` 的 `capabilities`、`writeCapabilities` 与 UI 设置页显示一致，
   且与主终端设备档案一致。
3. 迁移前后能力集合对比无意外缺失（B 决策明确不迁的三项与 §4 暂缓项除外）；
   `project.list` / `git.status` 已在 daemon 能力表且只读，读 daemon 自己的
   `runtime/projects.json`；`reminder.create` / `notify` / `app.status` /
   `plugin.invoke` 暂缓迁移（daemon 缺宿主依赖，理由见 §4）；
   `automation.run` / `project.push` / `app.invoke` 不在 daemon 能力表，
   `project.push` / `app.invoke` 可由 runtime 脚本覆盖；
   `automation.run` 缺失已作为已知缺口登记；sensitive 能力在分身端仍默认关闭。
4. macOS launchd 与 Linux systemd 均可独立完成配对 → 收任务 → 回报全流程。
5. Windows 上 UI 不再自建 `role=agent`（P3 完成后）。
6. 代码门禁全绿；Mac `bash scripts/build_macos.sh` 产出
   `dist/macos/release/LGroup Agent.app`。

## 7. 风险与回滚

| 风险 | 缓解 |
| --- | --- |
| 能力迁移期间设备档案短暂缺能力 | 双注册过渡；同 id 以 agent 侧为准；按 §4 清单逐项验收 |
| 三项写能力无执行端二次确认（B 决策接受） | daemon 不注册这三项；`project.push` / `app.invoke` 走 runtime 通道，受服务端审批 + 策略白名单约束；`automation.run` 缺失已登记 |
| 旧 approval 绕过漏洞被误认为仍受保护 | 文档明示 B 的安全降级；`0415f7a` 的 `canSkipLocalConfirm` 仍作用于保留在 UI 的写动作，不应用到 daemon |
| Windows 控制面阻塞 | Mac / Linux 先行；Windows 保持现状直到 P3 完成 |
| 首次配对体验退化 | `pair` 命令一键化 + 部署文档给出两条凭据路径（自配对 / 复用 App 凭据），见 §8 第 4 条 |
| 配置双源导致显示名 / Worker 地址不一致 | 运行态以 daemon 为权威，UI 只写控制面 |
| 用户依赖「无 worker 也能执行」 | P4 前保留 `embeddedExecutionEnabled`，必要时一键回滚 |

回滚：把 `embeddedExecutionEnabled` 打开即恢复 UI 内嵌执行（P2 之前的行为）；
能力迁移按提交逐项 revert，禁止整包回滚已迁移的能力实现。

## 8. 待拍板事项

1. 是否接受「无 daemon 时 UI 默认不执行任务」作为终态（P4 的行为变化）。
2. UI 侧 `backup.status` / `diary.read` 等旧动作：统一到新查询 ID，还是直接废弃。
3. Windows 控制面选命名管道还是 TCP；是否在本方案内一并完成。
4. ~~首次配对是否允许 daemon 直接读写分身钥匙串，还是保留 UI 中转一次~~
   **已拍板（2026-12-13）：默认走 daemon 自配对**，钥匙串这条路只是兼容旧机器的可选项。
   理由：`pair` 本来就能把凭据写进 daemon 自己的配置目录（`--passphrase-file` 可加密），
   无 UI 的 Mac 因此**不需要**给 `dobuilder-keychain` 加 `create-master-key`；
   `--use-app-credentials` 保留给「这台机器过去用 App 配过、不想再占一个名额」的场景。
   代价：两套凭据互不共享，走哪条路要在部署时明确（文档写清，不做自动探测）。
5. ~~结构化写能力迁到 daemon 后执行端确认走哪条链路~~ **已拍板（2026-12-12）：选 B，三项不迁。
   ** `automation.run` / `project.push` / `app.invoke` 不在 daemon 注册；
   `project.push` / `app.invoke` 由 runtime 脚本覆盖（只有服务端审批 + 策略白名单，无执行端二次确认），
   `automation.run` 因 runtime 无对应能力成为已知缺口。此决策放弃 A 的执行端确认卡，
   接受安全边界的单点化；若日后要恢复，按 revert 本决策重新走 A 的协议设计。
   遗留：`automation.run` 是补 runtime 宿主能力还是正式废弃，需另行拍板。

## 9. 关联文档

- [satellite-runtime-engine-plan.md](./satellite-runtime-engine-plan.md)：运行时引擎与脚本能力，
  本文的能力迁移与其 P3「UI 控制面化」是同一收敛目标的两面。
- [headless-agent-architecture.md](./headless-agent-architecture.md)：更远的包拆分设计稿，
  本文不要求拆包，只在现有 `agent/` 单包内收敛。
- [agent-deploy.md](./agent-deploy.md)：worker 安装、配对与运维命令。

## 10. 后续：产物分发（S3，另立文档）

原始需求：CI 构建完把产物传到自有服务端，主力端在终端列表看到「产物是否就绪」，
别的平台装分身不必再本地构建。2026-12-13 已定的边界：

1. **产物矩阵**：`agent` 每平台必需、`app` 仅 macOS（可选前端），见 §5 P3 的表。
2. **只保留最新版**：索引按 `(platform, arch, kind)` 一行存当前最新；不提供历史版本下载，
   设备侧回滚靠本地保留上一版，不靠服务端历史。
3. **不允许匿名下载**：已配对设备用终端凭据拉最新；**未配对设备用配对码换一次性下载票据**
   （只校验 `pairing_codes` 有效、不消耗码），装完再用同一个码 `pair`——
   否则「没装任何东西的新设备」在配对前拿不到安装包。
4. **存储不经 Worker 请求体**：CI 直传 R2（S3 兼容 API），Worker 只做索引查询与流式下载，
   避免 `MAX_FILE_BYTES` 与 Cloudflare 请求体上限卡住 macOS 包。
5. **两类通道职责不同，不要合并**：`satellite-artifacts`（按 SHA 精确匹配，供开发机复用）
   与「最新版分发通道」并存；后者不能让 `build_macos.sh` 的按 SHA 复用失效。
6. **Linux 基线随镜像走**：索引里记 `runnerImage`（当前 `ubuntu-22.04` / glibc 2.35），
   换镜像就是换最低支持发行版，必须当成兼容性决策。

实施顺序：S2（自配对，§5 P3）→ S3（索引 + 票据 + 下载 + 列表展示）→ S4（P4 默认切换，
需 S2 真机验证通过）。

### 10.1 服务端契约（S3 第一步，已实现）

代码在 `server/src/artifacts.ts`，路由按 `/api/artifacts` 前缀转发：

| 方法 | 路径 | 鉴权 | 说明 |
| --- | --- | --- | --- |
| `PUT` | `/api/artifacts/upload?platform=&arch=&kind=&sha=&file=` | `ARTIFACT_TOKEN`（回退 `ADMIN_TOKEN`） | CI 用 `curl -T` 直传；Worker 流式写 R2 并覆盖该组合的 `latest.json`。可选头 `x-artifact-sha256` / `x-artifact-built-at` / `x-artifact-runner` / `x-artifact-version`（构建标签 `0.1.0+<sha7>.<yyyyMMdd>`，与二进制内 `AgentBuildInfo.label` 同源，由包旁 `BUILD_INFO.json` 提供） |
| `GET` | `/api/artifacts/latest[?platform=&arch=&kind=]` | 终端凭据 | 已配对设备查「当前最新是什么」（返回 `{artifacts:[…]}`） |
| `POST` | `/api/artifacts/ticket` | 配对码，或已配对设备的终端凭据 | 请求体 `{code, platform, arch?, kind?}`；配对码**只校验、不消耗**，发 30 分钟票据。已配对设备（`x-terminal-id` / `x-terminal-token`）可省 `code`，供 `dobuilder-agent upgrade` 使用 |
| `GET` | `/api/artifacts/download?t=` | 票据 | 流式下载，响应带 `x-artifact-sha256` 与 `content-disposition` |
| `GET` | `/api/artifacts/install.sh` | 无（公开引导脚本） | Linux / macOS 一键安装引导脚本，`cache-control: no-store`；参数 `--server --code --platform [--arch]` |
| `GET` | `/api/artifacts/install.ps1` | 无（公开引导脚本） | Windows PowerShell 一键安装引导脚本，参数 `-Server -Code -Platform -Arch` |
| `GET` | `/api/artifacts/builds[?platform=&arch=&kind=&limit=]` | 管理员（owner 会话 / `ADMIN_TOKEN`） | 构建记录 + 当前最新产物，供管理台「分身产物」分区只读展示；`limit` 默认 100、上限 500 |
| `POST` | `/api/artifacts/builds/backfill[?platform=&arch=&kind=]` | 管理员（同上） | 把当前最新产物补写成构建记录（`storage=index`），幂等 upsert |

其中配对码有效期 30 分钟（`PAIR_CODE_TTL_MS = 30 * 60 * 1000`），安装票据有效期 10 分钟。

构建记录（迁移 `0043_satellite_builds.sql`）：上传成功后在写 `latest.json` 的同时插一行
`satellite_builds`（`platform, arch, kind, sha, short_sha, file, size, sha256, built_at,
runner, storage, uploaded_at, uploaded_by`），同组合同 sha 重传是 upsert。**它只做审计**：
分发仍只服务每个组合的最新一版，历史不提供下载入口；管理台展示历史，设备版本对比仍在
主终端「终端平台」页。表缺失或写入失败不影响上传本身（只告警）。

一键安装流程（`install.sh` / `install.ps1`）：校验参数与平台 → 用配对码 `POST /api/artifacts/ticket`
换票据（不消耗码）→ `GET /api/artifacts/download?t=` 下载最新产物 → 校验 `x-artifact-sha256` /
`SHA256SUMS` → 解压到临时目录 → 调用包内安装脚本（Linux systemd / macOS LaunchAgent /
Windows 登录计划任务）→ 执行 `dobuilder-agent pair` 写入凭据 → 启动常驻服务。
包结构：macOS 无头 zip 解压为 `dobuilder-agent/`（含 `install.sh`、worker、钥匙串助手、`power/`）；
Linux tar.gz 含 `install.sh`、`dobuilder-agent.service`、`power/`；Windows zip 为平铺
exe/dll + `install.ps1` / `uninstall.ps1` / `SHA256SUMS`。

存储与边界：

- 布局：`artifacts/<platform>/<arch>/<kind>/latest.json` + `artifacts/<platform>/<arch>/<kind>/<sha>/<file>`；
  **每个组合一份索引**，避免 CI 并行上传时总索引读-改-写互相覆盖。
- 组合白名单在 `artifacts.ts` 的 `COMBOS`，未知组合直接 400；`file` 只允许字母数字与 `._-`，
  防止路径穿越。
- 单文件上限默认 100MB（`MAX_ARTIFACT_BYTES`）。macOS App 包若超限，改用 R2 直传 S3 API。
- 「只保留最新版」指**对外只服务最新**；旧 SHA 的对象先留在桶里（票据可能还在用），
  回收靠 R2 生命周期规则，不在请求路径里删对象。
- 部署增量：建桶 `dobuilder-artifacts`、`wrangler secret put ARTIFACT_TOKEN`、跑 0015 迁移。

已接 CI：`scripts/upload_artifact.sh` + 两个 job 的 `Publish to artifact server` 步骤
（macOS 传 `agent` 与 `app`，Linux 传 `agent`；配好仓库 Variables `DOBUILDER_SERVER_URL`
与 Secrets `ARTIFACT_TOKEN` 才执行，未配置整步跳过，`continue-on-error` 不回滚构建）。

产物索引客户端在 `core/satellite_core/lib/src/artifact_index_client.dart`；主力端终端页用它
（最多 5 分钟缓存）在新建 / 编辑分身实例时选择预期产物并记录到实例 `extra` 的
`artifact.platform / artifact.arch / artifact.kind / artifact.sha`，列表与弹窗只做不一致提示
（`checkExpectedArtifact`），不做严格锁定（见 `doc/terminal-management.md`）。

仍待做：设备升级入口（设备侧下载 → 校验 → 原子替换 → 重启，macOS 还要解 quarantine；
服务端契约已具备）、S2 真机验证、S4 默认切换。

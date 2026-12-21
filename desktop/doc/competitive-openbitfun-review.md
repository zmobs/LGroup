# OpenBitFun 竞品审查：多终端能力与远程关机

审查对象：[openBitFun/OpenBitFun](https://github.com/openBitFun/OpenBitFun)（Rust workspace + NSH UI，`main` 分支，2026-12-18 抓取）。

审查目的：对比"调用多台终端设备能力"的产品模型，重点回答"对方怎么实现远程关机"，并据此列出 DoBuilder 当前的不足与改造建议。

> 说明：本仓库约 390 MB，完整克隆与 tarball 下载在本机网络下均中断，结论基于 GitHub API 抓取的仓库文档与分层 `AGENTS.md`、以及 `docs/architecture/**` 原文。凡属架构推断的地方都已标注「推断」。

---

## 1. 结论摘要

1. **竞品没有"远程关机"这个专用能力。** 它没有 power / system 类 crate，`computer-use` 明确写明「锁屏主机不唤醒、不解锁」。电源操作在它那里等价于「远程 Agent 在目标机上执行一条 shell 命令」，安全性完全由**权限信箱 + 审批策略**保证，而不是由"关机"这个动作本身的元数据保证。
2. 它的核心竞争力不在"动作多"，而在**分布式运行时的可靠性契约**：目标端持有 job / 会话 / 权限信箱 / 事件日志，控制端只做提交与按 cursor 观察；目标离线直接失败、不排队；提交响应丢失有 `submission_unknown` 可对账；目标重启**不重放** prompt，避免工具副作用重复。
3. DoBuilder 的方向（专用能力 + 双重白名单 + 两段人工确认 + 参数级 schema）**在可限制性上强于竞品的通用 shell**，这次远程关机卡死也印证了这一点：问题不在"要不要专用能力"，而在**确认链路的持久性、失败可见性、能力协商**这三块做薄了。
4. 最该补的五件事（按优先级）：
   - P0 确认状态要**持久、幂等、可跨重启恢复**（现在是服务端消息 + 内存 `Map` + 客户端内存 `Completer`）。
   - P0 **禁止假成功**要成为全仓规则（macOS detached 那类问题已修，但缺规则化与测试守护）。
   - P0 **把执行前提做成能力上报**（helper 是否可用、是否锁屏、是否有任务在跑），否则主终端与模型只能盲发。
   - P1 **写操作幂等键与重放窗口持久化**，避免分身重启后重复执行关机这类不可逆动作。
   - P1 **审计**：关机/重启要有独立的持久事件记录，而不是只活在聊天回执与日志里。

---

## 2. 竞品架构速览

### 2.1 分层与形态

Rust workspace，依赖自上而下六层（`AGENTS-CN.md`）：

| 层 | 路径 | 负责 |
|---|---|---|
| 1 接口与入口 | `src/apps/*`、`src/nsh-ui` | 桌面 / CLI / 移动 / 浏览器 / 服务端宿主 |
| 2 产品组装 | `src/crates/assembly` | 能力选择、product-full 接线 |
| 3 适配层 | `src/crates/adapters` | 协议、transport、IPC、AI provider |
| 4 服务实现 | `src/crates/services` | OS、文件、终端、remote、进程、会话持久化 |
| 5 执行原语 | `src/crates/execution` | Agent Runtime、工具契约、工具执行、Computer Use 策略 |
| 6 稳定契约 | `src/crates/contracts` | DTO、事件形状、runtime port、产品领域契约 |

产品模型是一句话：**"OpenBitFun 是一个分布式 Agent runtime，只有一个显示与操作界面。"**（`AGENTS-CN.md#远程场景`）

- **Runtime 节点**（桌面端、CLI）跑 Agent runtime 并作为对等 fleet entry；
- **纯前端客户端**（浏览器、移动 App、IM Bot）不拥有 runtime，可操作账号下任意 runtime；
- **云端 superagent** 是不拥有工作区 runtime 的控制面节点。

### 2.2 远程四场景（每次改动都要覆盖）

| 场景 | 含义 | 关键入口 |
|---|---|---|
| 远程工作区 | 工作区在 SSH / 跳板机 / Docker，文件与子进程在那一侧 | `remote-workspace-transport.md` |
| 远程控制 | 手机 Link / 浏览器 HTTPS 网关 / IM Bot 操作所有 runtime | `unified-client-architecture.md` |
| Fleet 设备上下文 | `fleet_call {target, command, args}` 路由到所属设备执行 | `peer-device-mode.md` |
| Dispatch 分离任务 | 提交任务后控制端可断开，目标端持有 job / 会话 / 权限信箱 | `detached-task-dispatch.md` |

四条共同规则（对我们直接适用）：

1. **远程路径与功能一起设计**——默认"同机可用"的能力算未完成。
2. **不支持要显式暴露**——屏蔽入口或返回明确 unsupported；「静默回落本地、假成功、空载荷、通用错误都算回归」。
3. **阻塞式交互必须可远程应答**——权限确认、对话框、选择器要经 dialog / 权限信箱送达当前操作端，否则远程控制与 Dispatch 会死锁。
4. **要能扛断线**——可恢复 cursor + 幂等变更，不依赖"客户端恰好在线"。

### 2.3 三层审批策略（`detached-task-dispatch.md#Approval and supervision`）

每次提交必须显式指定一种策略：

- `auto`：沿用 Runtime 的自动审批元数据（云端 superagent 默认，目标可用 `superagent.allowAutoApproval` 关掉）；
- `reject-and-report`：需要确认时**失败关闭**（fail closed）；
- `remote`：禁用继承的自动审批，权限提示进目标端信箱，`status` 暴露、`answer` 落一条 user-sourced 答复后才恢复执行。

两条关键性质：

- 权限答复与追加消息是 **target-owned mailbox**，对控制端重试幂等，且**不依赖最初提交的那条连接**；
- 用户提问另有 `user_question_mailbox_v1`，回答有幂等语义，超时未答按 `expired` 拒绝迟到答案。

### 2.4 失败规则（`detached-task-dispatch.md#Failure rules`）

- 目标缺失或离线：**submit 直接失败，Relay 不排队**；
- 目标缺行为能力：preflight 阶段失败，不建持久 job；
- 提交响应丢失：`submission_unknown`，靠 status 或幂等重试与目标端持久真相对账；
- 目标重启后 React 已接受 turn：**不重放 prompt**（重放可能重复工具副作用），保留会话供手动恢复；
- 发现 PID 与 worker 命令行不匹配：不再发信号，直接判失败，避免孤儿任务。

---

## 3. 对方怎么实现"远程关机"

### 3.1 事实：没有专门的关机能力

- `src/crates/services` 下的 crate 清单里没有任何 power / system / device-control crate：`computer-use`、`services-core`、`services-integrations`、`link`、`remote-desktop`、`terminal`、`relay-service`、`page-function-runtime`、`miniapp-market-service`、两类 legacy migration。
- `computer-use` 的指南明确写着「Locked-host rejection only; never wakes or unlocks the desktop」「The native fixture requires an unlocked desktop… reports a locked screen as inconclusive without waking or unlocking it」。它管的是截屏 / 辅助功能 / 输入，不碰电源。
- 工具层是 `ExecCommand`（命令执行与呈现事实）+ `shell-analysis`（对完整命令做非执行语法分析，供任务约束与权限决策）。`tool-execution` 指南里写明「session state, path IO and permission decisions stay in Core」。

### 3.2 推断：关机的实际路径

在没有专用电源能力的前提下，一条"给 mac mini 关机"的指令会这样走（**推断**，依据上述分层与工具合约）：

```
控制端（桌面/手机/云端 superagent）
  └─ 提交任务 / fleet_call → 目标 runtime（mac mini 上的 OpenBitFun）
       └─ 目标端 Agent Runtime 规划
            └─ ExecCommand: shutdown -h +N  /  osascript / sudo 等
                 └─ permission gate（按策略 auto | reject-and-report | remote）
                      └─ 需要确认：写入目标端权限信箱 → 任意控制端 status 看到 → answer
                           └─ 落幂等答复后才继续执行
       └─ 结果与事件写入目标端事件日志；控制端按 cursor 拉取
```

与我们的差别可以一句话概括：**它是"通用命令 + 通用审批"，我们是"专用能力 + 专用审批"**。两种都能达成目的，但各自缺的东西不同：

| | 竞品（通用 shell） | DoBuilder（专用能力） |
|---|---|---|
| 参数可限制性 | 弱：一条 shell 里什么都能干 | 强：`action` 枚举、`delaySeconds` 10~600 夹取 |
| 审批语义 | 强：三档显式策略 + 目标端信箱 + 幂等答复 | 中：两段人工确认，但状态活在内存与消息表 |
| 失败可见性 | 强：unsupported / device_not_on_link / submission_unknown 都是一等状态 | 弱：本次之前 macOS 关机失败会被吞成"已安排" |
| 能力协商 | 强：behavioral capability + preflight | 弱：能力表里看不出发电机是否可用、是否锁屏 |
| 可审计 | 强：job / 事件日志 / 30 天保留 | 弱：只有聊天回执 + 运行日志 |

结论：**我们不该去抄"用 shell 关机"这条路**，而应把竞品在"通用执行"上做对的可靠性契约，移植到自己的专用能力上。

---

## 4. 逐项对比

| 维度 | OpenBitFun | DoBuilder 现状 | 差距 |
|---|---|---|---|
| 能力模型 | 通用 ExecCommand + 工具组 | `system.power` 等专用 capability，`capability_core` 统一 spec | 我们限制更细，方向正确 |
| 确认位置 | 目标端权限信箱（持久、幂等） | 服务端消息卡 + `botConfirmOrigins`（内存）+ 客户端 `_pendingConfirms`（内存） | **确认状态不持久，重启即丢** |
| 审批策略 | `auto` / `reject-and-report` / `remote` 显式三档 | 服务端复核 auto + 本机 `alwaysConfirm` / `firstConfirmThenGrant` / `alwaysAllow` | 语义接近，但缺"fail closed 显式策略"与统一的策略名 |
| 离线行为 | 直接失败，不排队 | 写操作离线直接失败（只读可 24h 排队） | 一致 |
| 提交响应丢失 | `submission_unknown` + 幂等对账 | 无显式"未知"态；靠 step 超时 | **缺可对账的未知态** |
| 目标重启 | 不重放 prompt，保留会话手动恢复 | `_FinishedTaskReply` 内存重放 | **重放窗口不持久，跨重启可能重复写** |
| 失败语义 | unsupported / refused / not_on_link 一等状态 | 中文 message 字符串为主，缺稳定 code | **错误不可机读**（本次服务端补了 `code:'bot'` 的过期提示） |
| 假成功 | 明令禁止，算回归 | macOS detached 曾谎报成功（本次已修） | **需要规则化 + 测试守护** |
| 能力协商 | behavioral capability + preflight | capability spec + 双重白名单 + `capability_core` 暴露面 | **缺"执行前提"类能力**（helper / 锁屏 / 占用） |
| 可审计 | job 持久化 + 事件日志 + 保留策略 | 聊天回执 + `dobuilder.log` | **缺持久审计** |
| 长任务观察 | cursor + 分页 + 投影缓存 | 单步回执 + 步骤卡 | 粗，但够用 |
| 路径安全 | POSIX 路径约定 + canonical containment | worker 有 workspace jail；Flutter 分身电源走系统命令 | 电源本身是系统级，可接受 |

---

## 5. 我们的不足（按优先级，附代码位置）

### P0-1 确认状态不持久

- 服务端：确认卡是 `messages` 表里的一条 `kind=confirm`；「哪条连接在等这张卡」存在 `botConfirmOrigins`（[server/src/room.ts](file:///d:/DQQ/DoBuilder/server/src/room.ts) 的 `rememberBotConfirmOrigin` / `handleBotConfirmResponse`）——**纯内存**，Room 被驱逐或部署即丢。
- 执行端：`RemoteBotAgent._pendingConfirms` / `_pendingConfirmDetails` 也是内存 `Map`（[remote_bot_agent.dart](file:///d:/DQQ/DoBuilder/packages/app_kit/lib/services/chat/remote_bot_agent.dart)），分身重启后这张卡就再也对不上号。
- 后果：用户点了卡、执行端却已不认识这张卡；或者执行端在等、卡片已被清掉。竞品把权限信箱放在**目标端并持久化**，正是为了消灭这个窗口。

### P0-2 假成功/静默丢弃还没有成为规则

- 已修的两处：macOS `detached osascript` 丢 stderr 后仍回执成功（[system_power.dart](file:///d:/DQQ/DoBuilder/packages/app_kit/lib/services/chat/system_power.dart)）；确认卡过期点击被服务端静默 `return`（[room.ts](file:///d:/DQQ/DoBuilder/server/src/room.ts)）。
- 未覆盖：Linux worker helper 缺失时回退直调 `shutdown`（可读到失败，较好），但 `runtime`/`app.invoke` 等路径仍存在"受理即成功"的表述；建议在 `doc/architecture.md` 立一条硬规则：**任何远程动作的回执必须区分「已受理」与「已执行」**，并在测试里守。

### P0-3 缺"执行前提"能力上报

现在 `system.power` 的 spec 只说"延迟 10~600 秒"，主终端完全不知道目标端：

- 有没有装 `/usr/local/libexec/dobuilder-power`（决定真关机还是 AppleScript）；
- 当前是否锁屏（AppleScript 锁屏时可能失败）；
- 是否正有任务在执行（关机等于强杀）。

竞品的做法是 behavioral capability + preflight：目标端先声明支持什么，缺失就在 preflight 阶段失败。建议在 `capability_core` 的 spec 之外增加一层 `runtime facts`（设备自述），由 `device.runtime.status` 携带，模型与 UI 据此决定是否发关机。

### P0-4 幂等键与重放窗口不持久

`_FinishedTaskReply` 在内存里做"同一 taskId 重放终态"，分身重启后失效；服务端 `taskId` 幂等只在任务未终态时有效。对关机这种不可逆动作，重复执行代价极高。建议把「taskId → 终态回执」落盘（<数据目录>/chat/task_replies.json，带 TTL），与提醒中心的落盘策略一致。

### P1-1 审批策略语义不全

我们有 `alwaysConfirm` / `firstConfirmThenGrant` / `alwaysAllow`，但缺竞品那种显式的 **`reject-and-report`（无人在线时直接失败关闭）**。当前无头 worker 的 `confirmer == null` 已经等价于 fail closed（[bot_capabilities.dart](file:///d:/DQQ/DoBuilder/packages/app_kit/lib/services/chat/bot_capabilities.dart)），但没有暴露成策略名，用户无法预期"我这台无头机会不会直接拒"。

### P1-2 缺持久审计

关机/重启只有一条聊天回执 + 一行日志。建议新增 `device_action_audit`（SQLite）或在提醒中心存储旁记录：谁触发、哪个动作、参数、确认人、执行模式（helper / osascript）、结果、时间。

### P1-3 错误码不统一

服务端与执行端大量用中文 message 表达失败（本次新增了 `code:'bot'` 的过期提示，是例外）。建议给远程动作定义稳定 code（`confirm_expired` / `helper_missing` / `tcc_denied` / `target_locked` / `device_offline`），UI 与日志都读 code。

### P1-4 关机前不检查设备占用

竞品有明确的"锁屏主机不唤醒、不视为可执行"这类状态约束。我们 `system.power` 不判断"是否有正在跑的任务/分身自身是否在服务远程任务"，复核器只能靠模型推理（历史日志里多次就是因此给 `confirm`）。

### P2-1 长任务观察颗粒度

我们用 step 回执 + 步骤卡；对方用可恢复 cursor + 分页投影。短期够用，若以后做"关机后恢复/续跑"再补。

### P2-2 文档漂移守护

竞品把能力表、远程 surface 表、fleet 路由表都做成注册表并配脚本校验（`capabilities:generate`、`check:core-boundaries`）。我们的 `capability_core` 已有 golden 校验（`test/golden/*.json`），可以再把"执行前提"与"错误码"也纳入同一套生成与校验。

---

## 6. 建议改造清单

| 优先级 | 改动 | 落点 |
|---|---|---|
| P0 | 确认结果改为「按 confirmId 持久登记发起方」，服务端落 D1/DO storage，执行端落盘 | `server/src/room.ts`、`remote_bot_agent.dart` |
| P0 | 立"禁止假成功"规则 + 为 macOS/Linux 关机补回执语义测试（已受理 ≠ 已执行） | `doc/architecture.md`、`test/system_power_test.dart` |
| P0 | `device.runtime.status` 增加 power 执行前提：helper 是否存在、锁屏状态、活动任务数 | worker `host_api`、`device_runtime_status` |
| P0 | taskId 终态回执落盘，重启后可重放且不重复执行 | `remote_bot_agent.dart`、`<数据目录>/chat/` |
| P1 | 增加显式审批策略名与 `reject-and-report` 语义（无头默认 fail closed） | `bot_write_policy.dart`、设置页文案 |
| P1 | 关机/重启写持久审计记录 | 新表或复用任务记录 |
| P1 | 远程动作错误码表，UI 与日志统一读 code | `chat_core`、`capability_core` |
| P1 | 关机前占用检查（有活动任务时要求二次确认或拒绝） | `bot_capabilities.dart` 的 power 分支 |
| P2 | 能力文档生成加入"执行前提"与"错误码"两节 | `capability_core` 渲染器 + golden |

### 已落地（2026-12-18）

| 条目 | 落点 |
|---|---|
| P0-1 确认发起终端持久化 | `server/src/room.ts` 新增 `bot_confirm_origins` 表：DO 被驱逐或重新部署后，确认结果仍能路由回发起这张卡的设备，不再依赖内存 socket |
| P0-4 终态回执落盘 | `remote_bot_agent.dart` 写 `chat/finished_task_replies.json`（24 小时 TTL）：分身重启后重发同一 taskId 只重放回执，不重复执行写操作；`stop()` 前先等落盘队列写完，避免覆盖成空表 |
| P1-2 电源操作审计 | `BotCapabilities._appendPowerAudit` 追加 `chat/device_action_audit.jsonl`（1 MiB 轮转），记录动作、参数、结果码、触发者与命令行 |
| P1-3 稳定结果码 | `SystemPowerResult.code`：`scheduled` / `scheduled_via_applescript` / `power_helper_failed` / `system_rejected` / `unsupported_platform` / `cancel_unsupported` / `system_events_denied` / `nothing_pending` / `command_failed` / `done`，随回执下发 |

尚未实施：P0-2（把"禁止假成功"写成硬规则并补测试）、P0-3（执行前提能力上报，需 worker 仓配合）、P1-1（显式 fail-closed 策略名）、P1-4（关机前占用检查）、P2 各项。

---

## 7. 证据清单

竞品（均可在 GitHub 仓库内检索）：

- `AGENTS-CN.md`：分层、远程四场景、跨场景规则（远程路径一起设计、不支持显式暴露、阻塞交互可远程应答、断线可恢复）。
- `docs/architecture/detached-task-dispatch.md`：所有权模型、提交/状态/回答协议、三种审批策略、失败规则、目标重启不重放。
- `docs/architecture/remote-surface-contract.md`：远程命令注册表与 `Unaudited` 禁令（本次未展开）。
- `src/crates/services/AGENTS.md`：服务层 crate 清单（无 power crate）、`computer-use` 职责。
- `src/crates/services/computer-use/AGENTS.md`：OS 权限、控制会话、锁屏不唤醒。
- `src/crates/execution/tool-execution/AGENTS.md`：`ExecCommand` 与 `shell-analysis`，权限决策留在 Core。
- `docs/architecture/product-control-plane.md`：peer 命令需要运行时效果时「由 peer 自己的界面确认，没有可用界面时明确失败并回滚」。

DoBuilder（本文引用的位置）：

- [server/src/room.ts](file:///d:/DQQ/DoBuilder/server/src/room.ts)：审批卡、设备确认卡、`botConfirmOrigins`、`expireConfirms`。
- [remote_bot_agent.dart](file:///d:/DQQ/DoBuilder/packages/app_kit/lib/services/chat/remote_bot_agent.dart)：`_requestWriteConfirm`、`_confirmTimeout`、`_FinishedTaskReply`、`agentStepWaitBudget`。
- [bot_capabilities.dart](file:///d:/DQQ/DoBuilder/packages/app_kit/lib/services/chat/bot_capabilities.dart)：`system.power` 执行分支与写确认。
- [system_power.dart](file:///d:/DQQ/DoBuilder/packages/app_kit/lib/services/chat/system_power.dart)：macOS helper 优先与回退排期。
- [system_power.dart(app_core)](file:///d:/DQQ/DoBuilder/packages/app_core/lib/src/system_power.dart)：命令构造与 helper 路径常量。
- [bot_write_policy.dart](file:///d:/DQQ/DoBuilder/packages/app_kit/lib/services/chat/bot_write_policy.dart)：`alwaysConfirmActionIds` / `everyTimeConfirmActionIds`。

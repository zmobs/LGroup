# 云端聊天室：多终端任务分发与通讯通道

状态：**P1–P4 主体已实现（2026-12-10）**；全量 `tool/check.ps1` 受并发模块的测试隔离问题影响，复跑与端到端联调待做。

> **插件派发边界**：插件能力上报与 `plugin.*` 动作任务只允许桌面主终端；非桌面主终端不接收插件动作（第一阶段不改派发协议，跨端最多读结果 / 发消息让桌面主终端处理）。远程直调插件动作的受控例外属第二阶段，需另写协议规格。唯一口径见 [plugin-host-boundary.md](./plugin-host-boundary.md)。

> **2026-12-11 变更**：自动主题退役。大厅（未选群）`@` 分身时不再静默创建/复用自动主题，任务 `topic_id` 留空、结果与审批卡都回到大厅；显式任务群照旧。模型简化为「大厅（临时起意）+ 任务群（精确上下文）」两种会话，能力完全一致、只有上下文范围不同。存量自动主题在 DO 维护时归档，30 天后按既有级联清理。
>
> **2026-12-11 变更（能力勾选退役）**：名额不再配置能力白名单。本文中涉及「名额能力」「能力勾选」「`capabilities_json`」「`granted`」的段落均视为历史设计；现状是执行端按运行时注册能力，服务端只校验设备上报能力与 owner，写操作由名额 `approvalMode` 控制。详见 [satellite-runtime-engine-plan.md](./satellite-runtime-engine-plan.md)。

定位：**云端聊天室是一个多终端的任务分发 + 通讯通道**。任务面与通讯面共用同一个房间、同一套名额身份和同一个协作主题，但消息语义完全分开。

本方案取代/修正以下旧设计：

- [cross-device-bot-design.md](./cross-device-bot-design.md)：机器人的身份不再绑定终端凭据，也不再要求用户去设置页或 `BOT_DEFS` 配置；
- [topics-and-app-skills-design.md](./topics-and-app-skills-design.md)：保留主题、异步回填与任务中心，但「对话即派发」改为默认行为，不再需要用户手动选动作；
- [dual-artifact-design.md](./dual-artifact-design.md)：「同一台机器装两个产物 = 两条终端记录」不再产生两个机器人；
- [chat-bot-design.md](./chat-bot-design.md)：静态 `BOT_DEFS` 机器人退役，房间不再依赖手写机器人名册。

---

## 0. 一句话模型

> **一个房间、一个主终端、N 个名额。**
> 每个名额 = 一台分身 = **一个机器人（必选）**；可选再开一条**聊天通道**，让它同时以「人」的身份出现在聊天里。
> 名额名 = 机器人名 = 聊天通道名，全房间唯一。
> 只有主终端能 `@机器人` 派发任务；任务由主终端的大模型解析后，变成结构化任务下发。

---

## 1. 术语

| 术语 | 含义 |
|---|---|
| 云端聊天室 / 房间 | 同一个人名下多台终端的通讯与任务通道（界面叫「云端聊天室」，内部 `room`） |
| 主终端 | 房间的服务器 owner，唯一能管理名额、发起任务、确认审批的终端 |
| 名额 / slot | 主终端创建的一等配置对象；一台分身一个名额，稳定 id `slot_<hex>` |
| 机器人 / bot | 名额的任务面；`bot_id = bot_<slotId>`，随名额存在，不随终端凭据变化 |
| 聊天通道 | 名额的可选属性；开启后终端才允许以成员身份连接聊天、收发普通消息 |
| 协作主题 / topic | 任务的上下文容器；消息与任务都挂在主题下 |
| 解析 / parse | 主终端大模型把「@机器人 + 自然语言」翻译成 `{actionId, args}` 的无状态动作 |
| 审批 / approval | 解析结果进入任务前的把关：每次确认 / 主终端 LLM 自动审批 / 完全信任 |
| 无头 Agent | `agent/` 纯 Dart 常驻进程；每个名额必选，只执行结构化任务，不装 LLM |

---

## 2. 对象模型与不变量

```
Room
 ├─ Terminal(主终端) ── 管理 ──> Slot[]
 ├─ Slot（稳定身份，slot_xxx）
 │    ├─ Bot 面（必有）：名称、平台、能力、在线状态、任务
 │    └─ Chat 面（可选）：成员身份、收发普通消息
 └─ Topic（协作主题）── 消息 / 任务
```

**不变量（实现和测试都以此为准）：**

1. 一个名额永远对应一个机器人；**没有无名额的机器人，也没有无机器人的名额**。
2. 名额名唯一，并且同时是机器人名、聊天通道的成员名。
3. 机器人身份由 `slotId` 决定（`bot_<slotId>`），**与 `terminalId` 解耦**；重新配对、换 Token、换进程都不新增机器人。
4. 无头 Agent 必选：没有 Agent 连接的名额只是「未接入 / 离线」，不能变成纯聊天终端。
5. 分身端永不装配 LLM；所有自然语言解析只在主终端发生。
6. 只有主终端能发起任务；其他终端只能走聊天通道。
7. 只有命中 `@机器人` 的消息进入解析；普通消息不过模型。
8. 新名额只能选择「已有无头 Agent 产物」的平台；未实现平台可见但不可建。

---

## 3. 名额

### 3.1 字段

| 字段 | 说明 |
|---|---|
| `id` | `slot_<hex>`，稳定标识 |
| `label` | 名额名 = 机器人名 = 聊天通道名；全房间唯一，1–32 字 |
| `platform` | 平台 id，来自平台目录；决定可配对性与可用能力 |
| `connection` | `dobuilder` / `ssh`，仅作接入方式标记与展示 |
| `chat_enabled` | 是否具备聊天通道；默认 1（存量名额保持现有行为） |
| `approval_mode` | `confirm` / `auto` / `trust`，见 §3.5 |
| `capabilities_json` | 名额能力白名单；空 = 按设备上报执行 |
| `terminal_id` | 当前绑定的终端；NULL = 未接入；重新配对时替换 |
| `revoked_at` | 非空 = 名额已停用/删除 |
| `bot_id` | 派生并落库：`bot_<slotId>`，用于消息与任务引用 |

### 3.2 创建流程

主终端在聊天页「设备抽屉」顶部点「新增名额」，填写：

1. 名称（必填、唯一）；
2. 平台（必填；见 §8，未实现平台置灰不可选）；
3. 连接方式；
4. 聊天通道开关；
5. 审批模式；
6. 能力（可后配）。

创建后机器人立即出现在聊天页的机器人列表里，状态为「未接入」。点「生成配对码」→ 目标设备配对 → 无头 Agent 上线 → 状态变「就绪」。开启聊天通道的设备随后还会以成员身份出现在成员列表。

### 3.3 状态

| 状态 | 条件 | 能否派发 |
|---|---|---|
| 未接入 | `terminal_id` 为空 | 否（解析阶段就明确报错） |
| 离线 | 已绑定，但 Agent 心跳超时 | 只读任务可排队，写任务不排队（沿用现有策略） |
| 就绪 | Agent 在线 | 是 |
| 已停用 | 名额被解绑/停用 | 否，等待重新配对 |
| 已删除 | 名额删除 | 机器人消失；历史消息与任务保留名称快照 |

聊天通道的在线状态与机器人状态分开显示：机器人看 Agent 连接，聊天看 `role=chat` 连接。

### 3.4 聊天通道

- 创建名额时选择是否具备聊天通道；**无头 Agent 始终必选**。
- 开启：终端配对后可建立 `role=chat` 连接，以名额名作为成员名收发普通消息；可 `@成员`，但不能发起任务。
- 关闭：服务端拒绝 `role=chat` 握手（错误码 `chat_disabled`），分身端显示「主终端未开启聊天通道」；机器人照常接任务。
- 名额名由主终端决定，**分身端不再提供「修改我的终端名称」**，避免与机器人名冲突；需要改名请在名额里改。
- 主终端切换聊天通道开关后，服务端立即断开该终端的聊天连接（Agent 连接不受影响）；重新开启后客户端按退避重连。

### 3.5 审批模式

| 模式 | 流程 | 默认适用 |
|---|---|---|
| **每次确认** `confirm` | 解析出 `{actionId,args}` → 聊天里出确认卡（只有主终端能点，默认 10 分钟过期）→ 确认后才派发 | 新名额默认 |
| **自动审批** `auto` | 解析/派发前由主终端复核器（独立 LLM 调用）判断：只读动作通过即直接派发；写操作需名额打开「允许自动批准写操作」且复核 approve，否则降级人工确认卡 | 只读、低风险设备 |
| **完全信任** `trust` | 解析后直接派发；目标端不再弹写操作确认 | 明确信任的设备 |

补充规则：

- **自动审批默认只自动批准只读动作**；写操作按 dry-run 等级收紧：L0/L1 需名额打开「允许自动批准写操作」，L2 还需打开「允许自动批准部分可逆写操作（L2）」，L3 或等级缺失一律人工确认。`runtime.run` 的 read 模式按只读处理：执行端在 read 模式下硬性拒绝写 op，不依赖模型判断。
- **复核器看到的是结构化事实，不是自由聊天**：指令、设备、动作与参数、脚本全文、脚本模式、静态扫描的 `ops/risks`、名额是否允许写自动、目标 daemon 上报的 `runtimePolicy`（jail roots、命令/解释器白名单、`allowForcePush`、限额），以及审批前预检返回的 `runtime.check` 语法/`ops/risks`。目标设备的 git 状态等动态事实仍未纳入；复核器只做「事实之间是否自洽 + 可疑组合」的第二意见。
- **fail-closed**：缺 `verdict`、复核超时、复核解析失败一律转人工；不复核不等于放行。
- 两条派发路径的写操作统一走复核器：`@机器人`（`bot_parse`）与助手 `dispatch_task`（`bot_task_dispatch`）。服务端按 `verdict` + 名额开关决定 `needsApproval`，不再由客户端单方面决定。
- `alwaysConfirmActionIds`（`app.invoke` / `app.open` / `automation.run` / `project.push`）仍在执行端强制确认；替身租约期强制 `confirm`，`allowWriteAuto` 不生效。
- 确认卡内容：名额/设备名、动作、参数、原始指令、审批模式、复核理由与风险级别。
- 确认、拒绝、过期都写审计（谁、何时、模式、动作、结果）；LLM 自动放行在 Worker 日志里记 `[approval]` 行。
- 任务下发时携带 `approval: user | llm | trusted`；目标端看到已批准即**跳过自己的写操作确认**，避免二次确认。
- 手动「派发」入口保留为兜底：人已明确选择动作与参数，视为 `user` 审批，直接派发。

> 实施记录（2026-12-13，P0「审核 subagent」）：复核器 `CommandReviewer`
> （`lib/services/chat/command_reviewer.dart`）复用 `packages/bot_parser` 的审批 prompt
> 与脚本扫描；`bot_parse` 与 `bot_task_dispatch` 两条路径都携带 `verdict / risk / reason`；
> 服务端按「是否只读」（`runtime.run` 看脚本模式）+ `allow_write_auto` 硬判，缺结论转人工；
> 名额编辑器新增「允许自动批准写操作」，迁移见 `server/migrations/0013_slot_allow_write_auto.sql`。
>
> 实施记录（2026-12-13，P1「策略快照」）：daemon 在 `role=agent` 握手帧的 `device` 里上报
> `runtimePolicy`（jail roots / commands / interpreters / allowForcePush / limits），
> 服务端校验限长后落 `device_bots.runtime_policy_json`，随 `bot_parse` 与 `device_status`
> 下发；复核器把它作为事实输入。快照在重连时刷新，改了 `runtime_policy.json` 要重连。
>
> 实施记录（2026-12-13，P1.5「审批前预检」）：新增 `bot_preflight` / `bot_preflight_result`
> 中继帧（`ChatSession.requestPreflight`）；服务端只允许主终端发起、按目标 agent 校验回包，
> 6 秒超时；目标 daemon 用 `runtime.check` 编译脚本并返回 `checkOk` / `checkCode` /
> `checkError` / `ops` / `risks`，并附带最近 5 个工程的 git 状态（branch / ahead / behind /
> dirty / detached）。预检不落任务、不发聊天消息；复核器把预检作为事实，预检失败或语法错误
> 时不允许自动放行写操作。
>
> 实施记录（2026-12-13，P2 第一部分「dry-run + 可逆性分级」）：sidecar 新增
> `mode=dryrun`（`runtime.dryrun` 能力）：读操作真跑，写文件/建目录/删文件/exec/
> git push/fetch/工程能力调用用桩件记录，不落盘、不起进程、不发网络；预检结果里
> 多了 `dryRun = {ok, grade, summary, ops, warnings}`。`grade` 分 L0 只读 / L1 可回滚写 /
> L2 部分可逆 / L3 不可逆；复核器 prompt 按 grade 收紧规则，客户端再加一道硬闸：
> L2/L3 或预演失败一律转人工确认。确认卡展示预演摘要（会写哪些文件、跑哪些命令、
> 能否回滚）。自动放行按等级收紧：L0/L1 走 `allow_write_auto`，L2 还需
> `allow_medium_auto`（迁移 0014），L3/等级缺失永远人工；`runtime.run` 结果里带 `runId`
> 的 bot 消息在主终端上出现「回滚这次运行」按钮：点击时先用只读 `runtime.inspect`
> 预检读取该 run 的 `changes.json`，确认框列出将被覆盖/新建/删除恢复的文件（不返回
> 文件内容），确认后再派发 `runtime.rollback`。

### 3.6 平台

平台是名额的必填属性，决定三件事：

1. 能否生成配对码（有没有无头 Agent 产物）；
2. 名额编辑器里能勾选哪些能力；
3. 主终端解析时能看到哪些动作（不会给 macOS 名额派 Linux 专属动作）。

详见 §8。

---

## 4. 消息与路由

### 4.1 分类

| 输入 | 走向 | 过 LLM |
|---|---|---|
| 主终端 `@机器人 ...` | 任务面：解析 → 审批 → 结构化派发 → 异步回填 | 是 |
| 普通消息 / `@成员` | 通讯面：广播 | 否 |
| 非主终端 `@机器人` | 拒绝：「任务只能由主终端发起」；消息仍作为普通聊天广播 | 否 |
| 机器人自己发的消息 | 广播，不再触发解析 | 否（防循环） |
| 空指令的 `@机器人` | 视为普通消息，不解析 | 否 |

### 4.2 规则

- 机器人名匹配按「最长名称优先」，一条消息只取第一个命中的机器人；多个机器人需求由用户分多条发送（后续可扩展逐条派发）。
- 解析是无状态动作，不落任务表；解析成功后才创建 `bot_tasks` 行。
- 主终端离线、未配置大模型、解析超时：直接失败并回错误卡，不排队（避免过期意图被执行）。
- 目标设备离线：**直接拒绝，不排队**。客户端在 @ 补全里标离线、发送前拦截；服务端在解析前再挡一次（避免白烧模型调用）——排队到设备上线再执行过期意图，比当场失败更糟。
- 普通聊天消息永远不会调用模型；可在「大模型请求」页核对。

---

## 5. 任务生命周期与审批

### 5.1 状态机

```
解析中 parsing
   │  解析成功
   ├── confirm ──> 待审批 pending_approval ──确认──> 已派发 dispatched
   │                    │ 拒绝 ──> rejected
   │                    │ 超时 ──> expired
   ├── auto ─────> 已派发 dispatched（LLM 复核通过）
   │                    │ 复核不通过 ──> pending_approval
   └── trust ────> 已派发 dispatched
已派发 dispatched ──> 执行中 running ──> success / failed / timeout / canceled
```

- 解析失败不建任务；给主终端一条错误消息，保留原文。
- `pending_approval` 任务只有主终端可见、可操作；超过 10 分钟自动过期。
- 结果仍按 `topicId` 回填到对应协作主题，任务卡展示动作、参数、耗时与结果预览。

### 5.2 确认卡

- 复用聊天室确认消息（`kind=confirm`）的通道，新增 `approval` 类型，避免与目标端写确认混淆。
- 卡片显示：`名额名 · 动作 · 参数 · 原始指令 · 风险理由`，按钮「确认执行 / 拒绝」。
- 只有主终端能点；其他终端点击返回「只有主终端能确认」。
- 同一任务只允许一次有效确认；过期后按钮置灰。

### 5.3 目标端写确认

- 现有目标端写确认保留为兜底：只对没有服务端审批标记的旧任务生效。
- 新任务带 `approval` 字段，目标端直接执行，不再单独弹卡。
- 审批权利集中在主终端，目标端只做能力白名单与参数校验。

---

## 6. 服务端设计

### 6.1 D1（长期数据）

`terminal_slots` 增列：

```sql
ALTER TABLE terminal_slots ADD COLUMN chat_enabled INTEGER NOT NULL DEFAULT 1;
ALTER TABLE terminal_slots ADD COLUMN approval_mode TEXT NOT NULL DEFAULT 'confirm';
ALTER TABLE terminal_slots ADD COLUMN bot_id TEXT NOT NULL DEFAULT '';
-- 回填 bot_id = 'bot_' || id，并建唯一索引
```

- `platform` 校验改为平台目录（§8），不再只认 `windows/macos/linux`。
- 名额 CRUD 接口保持 `/api/terminals/slots`，请求/响应增加 `chatEnabled`、`approvalMode`、`botId`。
- 只有主终端可调用（现有 `requireOwnerTerminal` 不变）。

### 6.2 Room DO（房间内运行态）

`device_bots` 调整：

```sql
-- 新库
CREATE TABLE device_bots (
  bot_id                  TEXT PRIMARY KEY,   -- bot_<slotId>
  slot_id                 TEXT NOT NULL UNIQUE,
  terminal_id             TEXT NOT NULL UNIQUE,
  name                    TEXT NOT NULL UNIQUE,
  platform                TEXT NOT NULL DEFAULT '',
  approval_mode           TEXT NOT NULL DEFAULT 'confirm',
  kind                    TEXT NOT NULL DEFAULT 'primary',
  version                 TEXT NOT NULL DEFAULT '',
  capabilities_json       TEXT NOT NULL DEFAULT '[]',
  write_capabilities_json TEXT NOT NULL DEFAULT '[]',
  capability_specs_json   TEXT NOT NULL DEFAULT '[]',
  allowed_requesters_json TEXT NOT NULL DEFAULT '[]',
  online                  INTEGER NOT NULL DEFAULT 0,
  rustdesk_id             TEXT NOT NULL DEFAULT '',
  artifact                TEXT NOT NULL DEFAULT '',
  last_seen_at            INTEGER NOT NULL,
  created_at              INTEGER NOT NULL
);
```

- 旧库通过 `ensureColumn` 增补 `slot_id`、`approval_mode`；机器人身份迁移见 §6.7。
- DO 只保存运行态与路由所需字段；平台目录、名额能力等长期配置仍以 D1 为准。

### 6.3 握手与校验

Worker 在 WebSocket 握手时完成：

1. 校验终端 Token；
2. 用 `terminal_id` 反查 D1 名额；
3. 校验名额未停用、平台可用；
4. `role=chat` 额外校验 `chat_enabled`（主终端豁免），不通过返回 `chat_disabled`；
5. 把 `slotId`、`slotLabel`、`platform`、`chatEnabled`、`approvalMode` 通过内部头/查询参数传给 Room DO。

DO 收到后按 `slotId` upsert 机器人：

- 机器人名、能力、平台以名额为权威；
- `terminal_id` 更新为当前连接；
- 同一 slot 的旧 terminal 记录被替换，不新增机器人。

### 6.4 解析协议（新增）

服务端在收到主终端 `@机器人` 的消息后，不再把自然语言投给目标设备，而是投给**主终端的 Agent 连接**：

```jsonc
// S -> 主终端 Agent
{
  "type": "bot_parse",
  "parseId": "prs_...",
  "targetBotId": "bot_slot_xxx",
  "targetName": "Mac mini",
  "instruction": "查一下 DoBuilder 的 git 状态",
  "context": ["最近聊天记录..."],
  "topicId": "top_...",
  "approvalMode": "confirm",
  "capabilities": [
    {"id": "git.status", "description": "...", "parameters": {}, "write": false}
  ]
}
```

```jsonc
// 主终端 Agent -> S
{
  "type": "bot_parse_result",
  "parseId": "prs_...",
  "actionId": "git.status",
  "args": {},
  "reason": "用户要查指定设备的 git 状态",
  "verdict": "approve"        // auto 模式下由主终端 LLM 复核给出
}
```

- 解析器只能用 `capabilities` 里的动作；无法完成时回 `{error}`。
- `auto` 模式做一次独立复核（同一主终端 LLM，独立提示词），输出 `approve / confirm / reject`；不复用解析调用的结论，避免自证。
- 解析超时 20 秒；失败/超时给主终端错误消息，不建任务。

#### 6.4.1 多步执行（2026-12-15 起的默认路径）

一次 `@分身` 往往不是一条命令能做完的（要先看目录、再按输出换命令）。只解析出
「一个动作」做不到这件事，因此 `bot_parse` 之后的默认路径改成**主终端跑循环、
每步只派一个单动作任务**：

```jsonc
// 主终端 Agent -> S：先声明接手，服务端据此建进度卡
{"type": "bot_parse_result", "parseId": "prs_...", "accepted": true, "runId": "run_..."}

// 主终端 Agent -> S：一步一个动作（审批口径与一次性派发完全一致）
{"type": "bot_agent_step", "runId": "run_...", "stepId": "stp_...",
 "botId": "bot_...", "actionId": "runtime.run",
 "args": {"mode": "write"}, "script": "const r = await app.exec.script(...)",
 "instruction": "看工程目录", "verdict": "approve", "risk": "low", "grade": "L1"}

// S -> 主终端 Agent：受理 / 终态（终态才带 output）
{"type": "bot_agent_step_result", "stepId": "stp_...", "taskId": "tsk_...",
 "status": "success", "output": "...", "error": ""}

// 收尾：最终结论落一条机器人消息；中止走 bot_agent_cancel
{"type": "bot_agent_finish", "runId": "run_...", "text": "..."}
{"type": "bot_agent_cancel", "runId": "run_...", "reason": "执行超时"}
```

- 主终端用 `device_command`（把一条 shell 包成 `runtime.run` 写脚本）和
  `device_action`（结构化能力）两个工具推进，最多 8 轮、整体 65 分钟预算
  （2026-12-19 按代码核对：`remote_bot_agent.dart` 的 `totalBudget`）。
- 中间步骤是**静默任务**：`bot_task` 照常下发、审批照常出卡，但结果不落聊天消息，
  只回 `bot_agent_step_result`；聊天室里只有一张 `card.type = 'agent_run'` 的
  进度卡（聊天页默认折叠，点开看每步），以及最后一条结论消息。
- 服务端把进度卡存在 `messages.card_json`，每步用 `message_update` 刷新；
  `runId` / 步骤状态镜像到 Room 本地 SQLite（`agent_runs` / `agent_steps`，
  终态即删），DO 重启后 `restoreAgentRuns` 恢复在途 run 与 task→step 映射，
  进度卡不再断链（2026-12-19）。
- 审批仍是那一套：`confirm` 每步出确认卡，`auto` 按只读/`allowWriteAuto`/dry-run
  等级判定，`trust` 直接派发。会话工具（`list_messages` 等）不参与这一步。


### 6.5 派发与审批

1. 服务端校验 `actionId` 在目标名额能力内、参数符合 Schema、平台适用；
2. 按 `approval_mode`：
   - `confirm`：建 `pending_approval` 任务 + 确认卡；
   - `auto`：`verdict=approve` 直接建 `dispatched`；`confirm` 转人工；`reject` 回错误；
   - `trust`：直接建 `dispatched`；
3. 任务带 `approval` 字段投给目标终端的 Agent；
4. 目标端执行，`bot_task_status` / `bot_response` 回填；
5. 结果按 `topicId` 回填，更新任务中心。

新增/调整帧：

| 帧 | 方向 | 用途 |
|---|---|---|
| `bot_parse` | S → 主终端 Agent | 请求解析 |
| `bot_parse_result` | 主终端 Agent → S | 返回动作与参数（或 `accepted` 接手多步执行） |
| `bot_agent_step` | 主终端 Agent → S | 多步执行里的一步 |
| `bot_agent_step_result` | S → 主终端 Agent | 该步受理 / 终态与输出 |
| `bot_agent_finish` | 主终端 Agent → S | 多步执行收尾，落最终结论 |
| `bot_agent_cancel` | 主终端 Agent → S | 中止多步执行 |
| `bot_approval` | S → 主终端 | 确认卡（含任务详情、风险理由） |
| `bot_approval_result` | 主终端 → S | 确认 / 拒绝 |
| `chat_disabled` | S → 客户端 | 聊天通道未开启 |

### 6.6 名额同步

- 名额的增删改、聊天通道开关、审批模式变化，由 Worker 写 D1 成功后调用 Room DO 的内部同步接口，推送**完整名额快照**（含 `slotId`、`botId`、`label`、`terminalId`、`chatEnabled`、`approvalMode`、`platform`、`capabilities`）。
- DO 以快照为准 upsert / 删除 `device_bots`；关闭聊天通道时立即断开该终端的 `role=chat` 连接。
- DO 冷启动或首次连接时，Worker 同样推送一次快照，保证运行态与 D1 一致。

### 6.7 迁移

1. **D1**：新增 `chat_enabled=1`、`approval_mode='confirm'`、`bot_id='bot_'||id`；存量行为不变。
2. **DO**：收到名额快照后，按 `terminal_id` 找到旧 `device_bots` 行，把 `bot_id` 改为 `bot_<slotId>`、补 `slot_id`；同一个 slot 的多条旧终端记录合并为一条，保留最新在线/心跳的那条。
3. **没有名额的旧 bot**：标记 `legacy`（可用 `artifact` 或 `slot_id` 为空判断），宽限期 30 天后隐藏，不再参与 `@` 匹配；不再新增同类记录。
4. **旧客户端**：不携带 slot 信息时，Worker 按 `terminal_id` 反查名额兜底；查不到按 legacy 处理，不断线。
5. **静态 `BOT_DEFS`**：停止合并进名册；检测到配置时写一次 warn 日志。若仍需兼容，可只读展示为「公共助手」，不参与派发。

### 6.8 清理

- 删除名额：撤销绑定终端的 Token、断开聊天连接、取消该名额的 `pending_approval` 与排队任务；历史消息/任务保留名称快照。
- 解绑：保留名额和机器人，`terminal_id` 置空，状态「未接入」。
- 重新配对：同名额换新终端，旧终端 Token 失效；机器人 id 不变。
- 机器人掉线：保留记录，状态「离线」；不再有 30 天幽灵机器人。

---

## 7. 客户端与 UI

### 7.1 主终端

- **入口**：终端的唯一入口是侧栏「终端」组的**「终端平台」页**（`lib/screens/terminal_platforms_page.dart`）：每个平台下面列出它的全部实例（名额），未接入 / 待配对 / 离线 / 已停用都在；配对码就地展开在实例行下面。聊天室只负责会话，顶栏只留「在线终端」成员抽屉，设备与名额操作不在聊天室里出现（旧版「终端与机器人」弹窗已删除）。
- **主终端名额固定全能**：能力白名单恒为空（按设备上报的能力执行）、聊天通道常开、审批模式固定「每次确认」，界面只保留「改名称」；解绑/删除/能力配置在服务端也会被拒绝。
- **新增/编辑名额**：名称、平台（目录 + 置灰原因）、连接方式、聊天通道开关、审批模式、能力（按平台过滤）；平台卡片的「新增」预填该平台。
- **名额行**：名称、平台徽标、状态（在线/待配对/未接入/已绑定从未上线/离线/已停用）、聊天通道、审批模式；主操作随状态给唯一正确的那一个：配对、换一条码、重新配对、派发、恢复。
- **配对码面板**：就地在实例行下面展开，6 位大字（三位一组）+ 二维码 + 复制配对串 + 秒级倒计时 + 放大显示；过期原地变「已过期 · 重新生成」。服务端在有效期内回读码本身（见 `doc/cloud-presence.md`）。
- **任务派发**：跟着实例走——在线且设备就绪的实例行给「派发」（`widgets/chat_device_dispatch_dialog.dart`），不再从聊天室弹窗进入。
- **任务卡**：解析中 → 待确认 / 自动批准 / 已派发 → 执行中 → 结果 / 失败；确认卡只有主终端能操作。
- **@ 补全**：分「成员」（聊天通道）与「机器人」（名额）两组，机器人项标注审批模式；非主终端不出现可派发的机器人。
- **设置页**：移除「终端名额」卡片，改为一句指路「终端名额、配对码与凭据都在「终端平台」页」。

### 7.2 分身端

- 无头 Agent 常驻，只执行结构化任务。
- 聊天通道开启：可进「云端」页看历史、人工发消息；名称由名额决定，不提供改名。
- 聊天通道关闭：不建立 `role=chat`；云端页显示「主终端未开启聊天通道」，并说明机器人仍可接任务。
- 不装配任何 LLM，不读取主终端数据。

### 7.3 文案口径

- 界面统一叫「云端聊天室」；内部代码沿用 `chat` / `Chat*`。
- 「名额」在界面上可叫「终端」，但一个终端对应一个机器人；「聊天通道」开关文案要直白说明「开启后这台设备也能在聊天里收发消息」。
- 审批模式文案：`每次确认` / `自动审批` / `完全信任`，完全信任需二次确认并显示风险说明。

---

## 8. 平台与无头 Agent 支持矩阵

### 8.1 平台目录

平台目录是单一真源（建议 `agent/platforms.json`，客户端打包为 asset、服务端校验同一份；若暂时无法共享，则两端各存一份并用测试守 parity）：

```jsonc
{
  "id": "macos",
  "label": "macOS",
  "agentSupport": "ready",        // ready | pending | unavailable
  "installHint": "安装分身 App 后执行 tool/manage_agent_service.sh install",
  "capabilities": ["device.info", "git.status", "app.invoke"]
}
```

### 8.2 当前矩阵

| 平台 | 无头 Agent | 界面表现 |
|---|---|---|
| macOS | 已实现 | 可选，可配对 |
| Linux | 已实现 | 可选，可配对 |
| Windows | 已实现（只有无头 worker，无独立 Flutter 分身 UI） | 可选，可配对 |
| Android | 未实现 | 可见、置灰，提示「无头 Agent 尚未实现」 |
| iOS | 未实现 | 同上 |

规则：

- 新名额只能选择 `agentSupport=ready` 的平台；未实现平台**可见但不可选、不可创建**，不能生成配对码。
- 服务端按目录校验 `platform`；未实现平台拒绝创建/更新/配对。
- 存量名额若落在未实现平台：保留只读展示，标「Agent 未实现」，不能重新生成配对码。
- 设备连接时上报实际 `platform` 与 Agent 版本；与名额声明不一致时，名额行显示「平台不符」警告并记日志，不强行断线。
- 能力目录增加平台适用性；名额编辑器与解析器都按目标平台过滤动作，避免派发目标平台没有的能力。

### 8.3 版本与扩展

- 新增平台只需在目录里加一条并补齐 Agent 产物/安装说明，不改调度逻辑。
- 平台状态随发版更新；客户端与服务端都要能识别未知平台并安全降级（未知 → 不可选）。

---

## 9. 安全与边界

- **派发权限固定**（2026-12-11）：分身只接受主终端调用；主终端不接收其他终端的任务（自派发自机助手除外）。不再有「允许远程助手使用本机」开关或「允许其他成员使用」白名单，非主终端的派发在服务端入口直接拒绝。
- **单点解析**：主终端是唯一 LLM 持有者；主终端离线/未配置模型时任务面不可用，通讯面不受影响。
- **执行端二次校验**：解析结果仍要过服务端能力白名单与目标端校验；模型不能越权。
- **写操作**：审批模式集中把关；`trust` 需显式开启并二次确认；所有审批留审计。
- **提示词注入**：聊天文本可能诱导模型选危险动作；只读动作默认自动，写操作默认人工，必要时可在名额级别禁用某类能力。
- **防循环**：机器人消息不触发解析；同一 `triggerMessageId` 只解析一次（幂等）。
- **限频**：解析与审批按主终端/名额限频，避免刷模型。
- **聊天通道隔离**：关闭聊天通道不影响任务；聊天用户不能借 `@机器人` 派发。
- **数据一致性**：D1 是长期真源，DO 是运行态镜像；名额变更以 Worker 推送快照为准。

---

## 10. 分期与验收

| 阶段 | 内容 | 验收 |
|---|---|---|
| P1 | 平台目录、D1 增列、bot 身份 slot 化、迁移与兼容 | 重新配对不新增机器人；删名额机器人消失；旧客户端仍可连接 |
| P2 | 名额管理迁入聊天页、设置页移除、名册合并、聊天通道生效 | 主终端能在聊天页建/改/删名额；Android 可见不可选；关闭聊天通道后 `role=chat` 被拒 |
| P3 | `bot_parse` 解析链路、三种审批模式、任务卡与确认卡 | `@Mac mini 查 git 状态` 一句话完成解析→审批→派发→回填；普通消息不过模型 |
| P4 | 旧 `device_bots` / `BOT_DEFS` 清理、测试、文档 | 门禁通过；遗留机器人不再出现 |

### 10.1 验收清单

1. 重新配对同一名额，机器人数量不变，旧机器人不再残留。
2. 删除名额后，机器人从名册消失，在途任务取消。
3. 新建名额时 Android / iOS 可见但不可选，并显示原因；服务端同样拒绝。
4. 未实现平台不能生成配对码。
5. 聊天通道关闭：终端无法建立 `role=chat`，但 Agent 仍能接任务；聊天页有明确提示。
6. 只有主终端能 `@机器人`；非主终端得到明确拒绝，且消息按普通聊天处理。
7. 普通消息不触发任何模型请求（在大模型请求页核对）。
8. `@机器人` 只触发一次解析；解析失败/超时有错误卡，不产生空任务。
9. 三种审批模式行为符合 §3.5；确认卡只有主终端能点；超时过期。
10. 任务结果按协作主题回填，任务中心可见发起人/设备/动作/结果。
11. 设备上报平台与名额平台不一致时，名额行显示警告。
12. 宽限期后，没有名额的 legacy 机器人不再出现在 `@` 补全中。

---

## 11. 风险与回滚

| 风险 | 处置 |
|---|---|
| 主终端单点：离线时无法解析 | 明确错误提示；不排队过期意图；通讯面不受影响 |
| D1 与 DO 状态不一致 | 名额快照同步；DO 冷启动拉取；以 D1 为准 |
| 迁移把在线机器人弄丢 | 分两步发版：先服务端兼容新旧 bot id，再切客户端；保留旧字段回退 |
| 模型解析错误/幻觉 | 只允许枚举内动作 + 参数 Schema 校验 + 默认人工确认 |
| 自动审批成本翻倍 | 只对 `auto` 模式做第二次复核；其他模式一次调用 |
| 旧静态 bot 配置残留 | 停止合并并 warn；legacy 展示宽限期后隐藏 |

回滚策略：保留 `device_bots` 旧列与旧 bot id 映射；服务端可通过开关临时回到「按 terminalId 注册机器人」，客户端 UI 可暂时保留旧设置页入口，确认稳定后再删除。

---

## 12. 实施备注

- 服务端改动集中在 `server/src/room.ts`（名册、路由、任务）、`server/src/slots.ts`（名额 CRUD 与平台校验）、`server/src/index.ts`（握手与名额同步）。
- 客户端改动集中在 `lib/screens/chat_page.dart`（消息触发、任务卡）、`lib/widgets/chat_member_sheet.dart`（管理入口）、`lib/services/chat/*`（协议、解析调用）、`lib/widgets/terminal_slots_card.dart`（迁入聊天页后由设置页移除）。
- Agent 改动在 `agent/lib/src/`：新增 `bot_parse` 处理（只解析、不执行），并把审批结果回给服务端；能力/平台清单一并上报。
- 文档落地后，`cross-device-bot-design.md`、`topics-and-app-skills-design.md`、`dual-artifact-design.md` 顶部补一行「部分被 cloud-chat-dispatch-design.md 取代」，避免后续按旧模型实现。

### 12.1 已落地（2026-12-10）

- 服务端：`server/src/platforms.ts` 平台目录；`migrations/0008_slot_bot_identity.sql`；`slots.ts` 的平台校验、`chatEnabled`、`approvalMode`、`botId`、label 唯一与房间同步；`room.ts` 的 slot 化 bot 身份、`/slots/sync`、聊天通道握手校验、`bot_parse` / `bot_parse_result`、三种审批模式与确认卡复用；`BOT_DEFS` 静态 local/remote 机器人退役（cloud 播报保留）。
- 客户端：`lib/core/agent_platforms.dart`；`TerminalSlot` / `ChatBotDef` / `ChatDeviceStatus` / `RemoteBotTask` 新字段；聊天页设备抽屉顶部「管理终端与机器人」入口；设置页名额卡片移除；slot 编辑器的平台置灰、聊天通道、审批模式；主终端 Agent 的解析与独立复核；目标端按 `approval` 跳过二次写确认。
- 测试：`test/chat_models_test.dart`、`test/chat_service_test.dart`、`test/remote_bot_agent_test.dart`、`test/chat_page_test.dart` 已覆盖新模型与解析帧；`test/platform_catalog_parity_test.dart` 守护平台目录两端一致。
- P4 补全：未接入名额在抽屉里显示为「未接入」机器人；派发前审批卡只有主终端能点（`approval` 标记）；旧终端机器人按名额快照迁移/清理；对话派发在发起方任务中心补记录并按进度收尾。
- 全量测试现状：`flutter analyze` 通过；全量 `flutter test` 在 `app_flow_test` 上因并发测试隔离（新 dashboard 模块的全局状态）挂起，该用例单独运行通过；其余 1510 条通过、0 失败。
- 部署顺序：先执行 `cd server && npm run db:migrate:remote`（应用 0008），再发布 Worker，最后发客户端；存量 Windows 名额只能查看，不能生成配对码。`BOT_DEFS` 可以清空，静态机器人不会再参与派发。

# 跨设备机器人设计方案

状态：**P0 已落地**；**P1-a 已落地**（设备自注册、`bots_updated` 广播、设备端授权开关、ACL 默认收紧为仅本机）；**P1-b 已落地**（`automation.run` 写操作、设备上报写能力、owner 本机二次确认、写操作离线不排队、显式白名单编辑）；**P1-c 已落地**（设备助手统一：自注册默认同时下发聊天工具与本机能力，`BOT_DEFS` 默认不再配置静态 local 助手，默认名改为「xxx的助手」）；**P1-d 已落地**（助手身份锁定：每台设备一个，不可改名、不可移除，只开放权限配置）；**P2 最小闭环已落地**（`type=cloud` 的 Cron 定时播报 + admin webhook 触发，不含云端 LLM）；D1 运维视图与云端 LLM 仍待做。本文顺着 `doc/chat-bot-design.md`（P0 已落地的"客户端执行"机器人）扩展，不推翻现有协议。

> 术语：「终端聊天室」指同一个人名下多台终端之间的通讯通道（界面叫「云端聊天室」），单人自用，不是面向多用户的社交群聊。

> 更新（2026-12-10）：机器人身份、名额管理与「自然语言只投目标设备」的交互已由 [cloud-chat-dispatch-design.md](./cloud-chat-dispatch-design.md) 重新定义；本文的协议骨架、能力层与写操作确认仍可参考，但按终端注册机器人、设置页管理名额等不再适用。

关系：

- `doc/chat-bot-design.md`：聊天工具（`list_messages` / `list_members`）的协议说明仍然有效；P1-c 起不再默认单独配置 local bot，而是把这组工具并入设备助手。
- 本文：机器人 = **绑定某台设备的常驻助手**，指令经服务端路由到目标设备，在那里"回答聊天问题或做事"，结果回广播。
- `doc/automation-task-api.md`：设备上"做事"的能力层模板（白名单能力 + 权限 + 审计），本文直接复用其安全模型。

定位方式同前作：一律用「文件 + 符号名」，不写行号。

## 0. 一句话结论与场景

现有机器人**做不到**跨设备执行，原因有三：`ChatService._maybeTriggerBots` 只在发消息者本机触发；`ChatBotRunner` 只读本机内存里的消息/成员且工具全是只读；服务端 `handleBotResponse` 强制 `trigger.from.id === member.id`（谁 @ 谁答）。

目标场景（用户原话落地）：

> Windows 和 Mac 各跑一个 DoBuilder，连同一个终端聊天室。在 Win 上发 `@Mac助手 备份一下项目`，指令被送到 Mac 那台机器，Mac 在本地执行，结果以 bot 身份回到群里，Win 和 Mac 都能看到。

**结论：技术上可行，且不需要重写聊天协议**——需要的是给 bot 增加"归属设备"与"类型"，把 `@` 检测和任务路由放到服务端，并让目标设备有一个常驻执行代理。

## 1. 目标与非目标

目标：

- 一个机器人绑定一台设备（`ownerTerminalId`），@ 它等于把任务派给那台机器；
- 支持多个机器人、分布在多台设备，互不干扰；
- 任务发起后发起方可以离开聊天页；结果仍回到群里；
- 目标设备离线时任务不丢，上线后补做；
- 执行能力受白名单和二次确认约束，不开放任意 `fs` / `exec`。

非目标（本阶段）：

- 不做服务端直接操作用户设备（Worker 无法穿透 NAT，只能靠设备主动建立的 WS 连接）；
- 不做机器人自主决策复杂工作流（LLM 只做"解析指令 → 选能力 → 组织回复"）；
- 不做多设备负载均衡 / 故障转移（一个 bot 只绑一台设备）；
- 不把 LLM 密钥放到服务端（沿用"谁执行谁配 LLM"的隐私约定）。

## 2. 三种机器人类型

直接回应用户提到的"本地机器人 / 云端机器人"设置项。给 `BotDef` 加 `type` 字段，三态：

| type | 执行位置 | 触发方式 | 用途 | 阶段 |
|---|---|---|---|---|
| `local` | 发消息者本机 | 客户端 `_maybeTriggerBots` 本地检测 | 现有只读聊天辅助（总结、列成员） | 已落地 |
| `remote` | `ownerTerminalId` 指定的设备 | **服务端**在 `message` 帧里检测并定向投递 | 跨设备做事（本方案主角） | P0 |
| `cloud` | 服务端 / 独立 Worker | 定时、webhook、服务端事件 | 离线也要响应、群发播报 | P2 最小闭环 |

关键取舍：**不要让客户端自己判断该不该本地跑 remote bot**。客户端名册里仍会收到 remote bot（用于 @ 补全和渲染），但 `chat_page._maybeTriggerBots` 必须过滤掉 `type != 'local'`，否则 Win 会在本地重复跑一遍。@ 路由的单一真源放在服务端。

至于用户场景里"配置两个机器人"：P0 在 `BOT_DEFS` 里写两个对象、分别指定不同 `ownerTerminalId` 即可；P1 上 D1 表 + admin CRUD 后可在应用内配置。

## 3. 数据结构

### 3.1 机器人名册（`server/src/room.ts` 的 `BotDef`）

```ts
interface BotDef {
  id: string;
  name: string;
  systemPrompt: string;
  tools: string[];
  // 新增
  type: 'local' | 'remote' | 'cloud';   // 缺省按 'local'，兼容旧 BOT_DEFS
  ownerTerminalId?: string;             // type=remote 必填
  capabilities?: string[];              // 设备级领域动作 id（与 tools 是两组能力）
  writeCapabilities?: string[];         // 其中会改动本机状态的写操作；离线时不排队
  allowedRequesters?: string[];         // terminalId 白名单；空 = 所有人
  schedule?: string;                    // type=cloud 的 Cron 触发点（P2）
  message?: string;                     // type=cloud 的播报模板（P2）
}

// tools = 房间级聊天工具 id；设备自注册时默认 ['list_messages','list_members']。
// 两组能力都由 owner 的常驻代理执行，但授权/失败语义不同（§8.2、P1-c）。
```

`botDefs()` 解析时要做校验：`type=remote` 却没有 `ownerTerminalId` 的条目**直接丢弃并 `console.warn`**，不能让它变成一台"谁都能冒充的公共 bot"。

### 3.2 任务表（D1，P0 用 DO storage 也行，P1 统一到 D1）

新建 `server/migrations/0005_bot_tasks.sql`（编号按 `migrations/` 现状顺延；`doc/chat-bot-design.md` 的 `0004_bots.sql` 是机器人名册表）。

> P0 实现注：当前 `server/migrations/` 实际只有 `0001`~`0003`，没有 `0004_bots.sql`。P0 没有新增 D1 迁移，任务表直接建在 Room Durable Object 的 SQLite 里（`room.ts` 的 `ensureSchema` 创建 `bot_tasks`，状态额外包含 `expired`）；等 P1 接 D1 名册时再统一编号和迁移。

```sql
CREATE TABLE IF NOT EXISTS bot_tasks (
  id                TEXT PRIMARY KEY,
  bot_id            TEXT NOT NULL,
  trigger_message_id TEXT NOT NULL,
  requester_id      TEXT NOT NULL,
  owner_terminal_id TEXT NOT NULL,
  instruction       TEXT NOT NULL,
  context_json      TEXT NOT NULL DEFAULT '[]',
  status            TEXT NOT NULL,       -- pending|dispatched|running|success|failed|timeout
  result_message_id TEXT,
  error             TEXT,
  created_at        INTEGER NOT NULL,
  updated_at        INTEGER NOT NULL,
  UNIQUE(bot_id, trigger_message_id)
);
CREATE INDEX IF NOT EXISTS idx_bot_tasks_owner
  ON bot_tasks(owner_terminal_id, status);
```

`UNIQUE(bot_id, trigger_message_id)` 是幂等基石：同一条 @ 消息对同一个 bot 永远只有一个任务。

### 3.3 客户端模型（`lib/models/chat_models.dart`）

- `ChatBotDef` 加 `type / ownerTerminalId / capabilities / allowedRequesters`，`tryParse` 对旧数据回落 `local`。
- 新增 `RemoteBotTask`：`taskId / botId / instruction / requesterId / triggerMessageId / context`，`tryParse` 走同一套宽松解析风格。
- `ChatMessageKind` 不改：结果仍以 `kind: 'bot'` 广播，旧客户端自动兼容。
- 结果卡是 `kind: 'bot'` 消息上的可选 `card` 字段（`type / title / subtitle / tone / fields`），由服务端 `humanizeBotResult` 对 `app.status` 生成；`text` 仍是权威正文，旧客户端、CLI 与搜索都靠它。
- 设备档案可带 `apps` 快照（`id / installed / unsupported`，不含绝对路径），服务端落 `device_bots.apps_json`，随 `device_status` 下发，主终端在「终端平台」展开行展示。它只是状态展示，**不参与 `app.open` 白名单判定**。

### 3.4 设备自注册（P1 形态）

产品目标改变：**装一台 DoBuilder 就自动多一个代表该设备的助手**，不需要管理员去服务端改 `BOT_DEFS`。这个助手默认同时具备两组能力：房间级聊天工具（读聊天记录/成员）与本机领域动作（§8）。人通过 UI 操作本机，外部通过 LLM 把文本指令翻成同一套领域动作，两条入口最终落到同一个助手身份上。这是 P1 的主线，取代原计划的「D1 名册 + admin CRUD 手工建 bot」。

注册流程：

- Agent 建立 WS 后，auth 帧附带设备档案：`device: { name, platform, capabilities, writeCapabilities }`；
- 服务端在 `handleAuth` 的 `role === 'agent'` 分支里 upsert 一条设备 bot 记录：`id = bot_<terminalId>`、`type='remote'`、`ownerTerminalId = terminalId`、`name` 默认取「用户名 + 的助手」、`capabilities` / `writeCapabilities` 取上报值，`tools` 默认填 `list_messages` / `list_members`；
- 记录存 Room DO 的 SQLite（与 `bot_tasks` 同库），P1 不强制走 D1；D1 只作为跨房间/运维侧的持久视图；
- 断连**不删记录**，只更新 `online=false / last_seen_at`，否则历史 @ 消息会指向一个不存在的名字；
- `botDefs()` 改为「静态 `BOT_DEFS` + 自注册记录」合并，`ready.bots` 与 @ 路由都读同一份；
- 名册变化时广播全量 `bots_updated` 帧，客户端据此刷新 @ 补全。现在 `ready` 只发一次，新设备上线后其他端看不到它。

```sql
CREATE TABLE IF NOT EXISTS device_bots (
  bot_id            TEXT PRIMARY KEY,   -- bot_<terminalId>
  terminal_id       TEXT NOT NULL UNIQUE,
  name              TEXT NOT NULL UNIQUE,
  platform          TEXT,
  capabilities_json TEXT NOT NULL DEFAULT '[]',
  write_capabilities_json TEXT NOT NULL DEFAULT '[]',
  allowed_requesters_json TEXT NOT NULL DEFAULT '[]',
  online            INTEGER NOT NULL DEFAULT 0,
  last_seen_at      INTEGER NOT NULL,
  created_at        INTEGER NOT NULL
);
```

配套约束：

- **名称唯一且不可改**：@ 是文本匹配，两台机器同名就歧义。名称固定由服务端按「用户名 + 的助手」生成（用户名为空时回落到设备名），冲突时自动加 `-2` 后缀；用户名变化时同步刷新。助手身份属于设备，**不接受用户改别名**。
- **不可移除**：每台设备有且只有一个助手，随设备记录存在。重装换了 terminalId 的旧记录不再提供手动移除入口，由 30 天心跳 TTL 自动从名册隐藏。
- **能力上报不等于授权**：上报的 `capabilities` 只决定「这台设备愿意接哪些动作」，执行端仍需按本地白名单再校验一次，不信服务端。
- **ACL 必须反转**：见 §13 决策 5。

> 实施记录（P1-a）：`room.ts` 已建 `device_bots` 表并在 `handleAuth` 的 agent 分支 upsert；`botDefs()` 改为静态名册 + 设备记录合并；新增 `bots_updated` 广播、`device_config` 帧与 agent 心跳刷新。客户端 `RemoteBotAgent` 上报 `{name, platform, capabilities}`，`ChatService` 解析 `bots_updated` 整体替换名册，聊天页头部菜单新增「本机助手」权限设置。
>
> 实施记录（P1-b）：设备档案追加 `writeCapabilities`，`device_bots` 新增 `write_capabilities_json` 列（启动时自动补列）；`dispatchRemoteBots` 在 owner 离线且该 bot 有写能力时直接回「写操作不支持排队」，不建任务。
>
> 实施记录（P1-b 收尾）：`device_config` 支持显式 `allowedRequesters`——服务端去重后强制并入 owner，空数组等价「仅本机」，要放开所有人仍用 `allowOthers=true`；聊天页「本机助手」弹窗改为总开关 + 成员逐个勾选（已授权但离线的终端按 id 尾号单独列出）。`ChatBotDef` 增加 `source` 字段用于区分设备自注册与静态条目。
>
> 实施记录（能力层修复）：设备 bot 自注册时 `tools` 恒为空——能力只体现在 `capabilities` 上，`botDefs()` 里的 `tools: []` 是有意为之。`ChatBotRunner.generateForRemoteTask` 原来还会再按 `bot.tools` 过滤一次，等于把 `BotCapabilities.toolsFor` 已经解析好的工具全部清空，模型只能回「本机没有可用的设备读取动作」。现在远程路径直接使用已按 `capabilities` 过滤的工具集合（只有本地静态 bot 才走 `toolsForBot`），并在 `test/remote_bot_agent_test.dart` 中断言 `device_info` / `system_metrics` 真的进了请求。以后排查同类问题先看「大模型请求」页（`services/llm/llm_trace.dart`），那里能看到实际下发的 `tools[]`。
>
> 实施记录（P1-c 设备助手）：设备自注册的 `tools` 不再恒为空，服务端默认下发 `list_messages` / `list_members`，与 owner 上报的 `capabilities` 组成两组能力；`RemoteBotAgent` 用 `toolsForRemoteBot` 合并后交给模型，聊天工具读常驻代理已加载的窗口，本机能力工具仍按 `BotCapabilities` 过滤。`BOT_DEFS` 默认改为 `[]`，房间级公共助手（`type=local`）降为可选配置；设备默认名从「用户名 + 的设备机器人」改为「用户名 + 的助手」。聊天页标签改为「本机助手 / 设备助手」，`botContextEnabled` 开关只在存在 local bot 时显示。**P1-c 只合并身份与能力，授权仍按 bot 级 `allowedRequesters`（默认仅 owner）**；按能力分级授权（聊天放开给成员、本机能力仅 owner）留待下一步。
>
> 实施记录（P1-d 身份锁定）：设备助手的身份收敛为「一台设备一个」，服务端不再接受改名（`device_config` 只处理权限字段，`name_auto` 列与迁移一并移除），`bot_remove` 帧与聊天页「设备助手」移除入口删除；名称始终由用户名自动生成，重装留下的旧记录只靠 30 天 TTL 隐藏。聊天页「本机助手」弹窗只保留权限开关与能力设置。

## 4. 端到端时序

```
Win 用户              Win 客户端         Worker Room DO            Mac 常驻 Agent
   |                      |                    |                        |
   |-- @Mac助手 备份项目 -->|                    |                        |
   |                      |-- message 帧 ------>|                        |
   |                      |                    | 扫到 @Mac助手(type=remote)
   |                      |                    | 建 bot_task(status=pending)
   |                      |<-- 普通广播 --------|                        |
   |                      |                    |-- bot_task 帧 --------->|
   |                      |                    |   (定向 owner 连接)      |
   |                      |                    |                        | LLM 解析 + 能力层执行
   |                      |                    |<-- bot_task_status(running)-|
   |                      |                    |<-- bot_response(taskId) --|
   |                      |                    | 校验 owner + taskId
   |                      |                    | insertMessage(kind:bot)
   |<-- 全房广播 bot 消息 ---|<-- 广播 -----------|                        |
```

与现有 P0 的三个关键差异：

1. **@ 检测从客户端搬到服务端**（仅对 `remote` bot）。
2. **回答者从"发起人"变成"owner 设备"**，校验条件反转。
3. **执行者不需要打开聊天页**——由常驻 Agent 完成（见 §8.1）。这反而解除了 P0 "触发者须保持聊天页打开"的限制。

## 5. 协议帧变更

### 5.1 服务端 → owner 设备：`bot_task`（新增）

```jsonc
{
  "type": "bot_task",
  "taskId": "tsk_01J...",
  "botId": "bot_mac_backup",
  "requesterId": "<Win 的 terminalId>",
  "triggerMessageId": "<Win 那条 @ 消息的 id>",
  "instruction": "备份一下项目",
  "context": ["12-05 15:20 张三：下午要发版", "..."]  // 服务端从 messages 表取最近 20 条
}
```

`context` 由服务端随任务下发，**不能依赖 owner 本地已加载的消息窗口**——owner 的 Agent 平时不打开聊天页，本地没有上下文。

### 5.2 owner 设备 → 服务端：`bot_task_status`（新增）

```jsonc
{ "type": "bot_task_status", "taskId": "tsk_...", "status": "running", "note": "正在执行备份" }
```

`status` 只允许 `running | failed | timeout`，`success` 由最终的 `bot_response` 表达，避免双终态。

### 5.3 `bot_response` 扩展

```jsonc
{
  "type": "bot_response",
  "botId": "bot_mac_backup",
  "taskId": "tsk_...",          // 新增，remote 必填
  "replyToId": "<触发消息 id>",
  "text": "已备份到 D:\\backup\\2026-12-05，共 1.2 GB"
}
```

`local` bot 沿用旧格式（无 `taskId`），服务端按 bot 类型分支校验。

### 5.4 `ready` 帧扩展

`ready.bots` 里带新的 `type` 等字段（客户端据此过滤本地触发）；新增 `ready.pendingTasks: RemoteBotTask[]`，供 owner 上线后补做离线期间排队的任务。

### 5.5 发起方反馈

owner 离线时服务端**不落 bot 消息**，只给发起方回一次性提示帧：

```jsonc
{ "type": "error", "code": "bot", "message": "Mac 助手当前离线，指令已排队，等它上线后执行" }
```

走 `ChatService._handleServerError` 已有的 `code == 'bot'` 分支弹 toast，不动连接状态。

### 5.6 设备注册与名册更新（P1，新增）

`auth` 帧在 `role='agent'` 时多带一份设备档案：

```jsonc
{ "type": "auth", "token": "<凭据>", "role": "agent",
  "device": { "name": "MacBook-Pro", "platform": "macos",
              "capabilities": ["project.list","git.status","backup.status","notify"] } }
```

服务端据此 upsert `device_bots`（§3.4），并在名册变化时向全房广播：

```jsonc
{ "type": "bots_updated", "bots": [ /* 与 ready.bots 同构的全量名册 */ ] }
```

客户端收到后直接替换本地名册，刷新 @ 补全与成员面板里的类型徽标；不要做增量合并，避免设备改名/下线时的残留。

设备端修改自己的权限（服务端写库后再广播 `bots_updated`）。助手名称与归属由注册决定，帧里的其余字段一律忽略：

```jsonc
// allowOthers=true 所有人；false 仅本机。与 allowedRequesters 互斥。
{ "type": "device_config", "allowOthers": false }

// 显式名单：服务端去重后强制并入 owner；空数组等价「仅本机」。
{ "type": "device_config", "allowedRequesters": ["term_a", "term_b"] }
```

设备助手不可移除：它属于设备身份，不是管理员或用户可回收的资源。重装留下的旧记录由 30 天心跳 TTL 自动隐藏。

### 5.7 云端机器人触发（P2 最小闭环）

云端 bot 不经过 WebSocket，服务端直接注入消息；名册仍是 `BOT_DEFS` 的单一真源：

```toml
# wrangler.toml
BOT_DEFS = '[{"id":"bot_morning","name":"早报","type":"cloud","schedule":"0 9 * * *","message":"早上好，今天是 {date}。"}]'

[triggers]
crons = ["0 9 * * *"]
```

- **定时**：Worker 的 `scheduled` 事件把 `{cron, slot}` 交给默认房间的 Room DO（`POST /cloud/trigger`）；DO 匹配 `type=cloud` 且 `schedule === cron` 的条目，用 `slot` 生成消息 id，同一触发点重试不会重复播报。
- **webhook**：`POST /admin/api/bots/<id>/trigger[?room=xxx]`，用 `Authorization: Bearer $ADMIN_TOKEN`；只跑指定 bot，每次发一条新消息。
- **模板占位符**：`{date}` / `{time}`（北京时间，Workers 默认 UTC）与 `{room}`；正文按 `MAX_TEXT_LENGTH` 截断，空模板跳过。
- **不做 LLM**：按 §1 的隐私约定不把模型密钥放到服务端，P2 最小闭环只支持固定/模板播报；云端 LLM 需要单独决策。
- **不可代答**：`bot_response` 遇到 `type=cloud` 一律回 `error.code='bot'`，只有服务端的定时/webhook 能产生云端消息。

## 6. 服务端改动清单

全部集中在 Room DO，改动面比 P0 大但可控。

| 文件 / 符号 | 改动 |
|---|---|
| `server/src/room.ts` `BotDef` / `botDefs()` | 加 `type/ownerTerminalId/capabilities/allowedRequesters`，解析校验与旧数据回落 |
| `room.ts` `webSocketMessage` 的 `message` 分支 | 落库广播后调新增的 `dispatchRemoteBots(room, member, text, saved.id)` |
| `room.ts` `dispatchRemoteBots`（新增） | 遍历 `botDefs()`，筛 `type=remote` 且正文含 `@${bot.name}`；检查 `allowedRequesters`；建 `bot_tasks`；用 `state.getWebSockets()` 找 owner 连接（见下）并 `send` 一个 `bot_task` |
| `room.ts` `findOwnerSocket(terminalId)`（新增） | 遍历 `getWebSockets()`，`memberOf(ws).id === terminalId` 且 attachment 的 `role === 'agent'`；找不到返回 null |
| `room.ts` `webSocketMessage` | 加 `bot_task_status` 分支：校验 taskId 存在、owner 匹配、状态合法，更新 `bot_tasks.status` |
| `room.ts` `handleBotResponse` | 按 bot.type 分支：`local` 保持 `trigger.from.id === member.id`；`remote` 改为 `member.id === bot.ownerTerminalId` + taskId 存在且 owner 匹配 + 状态为 `dispatched/running`；幂等 id 改为 `bm_<botId>_<taskId>` |
| `room.ts` `handleAuth` | attachment 记 `role`（`chat` / `agent`）；`ready` 帧给 agent 附 `pendingTasks` |
| `room.ts` `members()` / `broadcast()` | 不改行为；注意 agent 连接也进名册，若不想让 agent 显示成真人，在 `members()` 里过滤 `role==='agent'` |
| `server/src/index.ts` `handleAdmin` / `scheduled` | P2 最小闭环：`scheduled` 把 `{cron, slot}` 交给 Room DO；`POST /admin/api/bots/<id>/trigger` 走 `requireAdmin` 触发一次播报。完整的 bots 增删改查仍待做 |
| `room.ts` `/cloud/trigger`（P2，新增） | 按 `cron`（定时）或 `botId`（webhook）匹配 `type=cloud`；渲染 `{date}/{time}/{room}` 占位符；定时用 `slot` 做消息 id 保证重试不重复播报 |
| `server/wrangler.toml` `[triggers].crons` | 配云端机器人的定时触发点，与 `BOT_DEFS` 里的 `schedule` 字符串精确匹配 |
| `server/migrations/0005_bot_tasks.sql` | 建 `bot_tasks` 表 |
| `server/wrangler.toml` `BOT_DEFS` | 加示例 remote bot：`{"id":"bot_mac_backup","name":"Mac助手","type":"remote","ownerTerminalId":"<先查 /admin/api/terminals 得到 Mac 的 id>","systemPrompt":"...","capabilities":["backup.status","project.list","notify"],"tools":[]}` |
| `room.ts` `handleAuth`（P1） | agent 分支读 `device` 档案，upsert `device_bots`，名册变化时 `broadcast({type:'bots_updated'})` |
| `room.ts` `ensureSchema`（P1） | 建 `device_bots` 表（§3.4） |
| `room.ts` `botDefs()`（P1） | 改为「静态 `BOT_DEFS` + `device_bots` 记录」合并，缺 `ownerTerminalId` 的 remote 条目仍丢弃 |

**定向投递的实现基础已经具备**：`broadcast(payload, except?)` 演示了 `getWebSockets()` + `memberOf(ws)` + `ws.send()` 的写法，`send(ws, payload)` 是单发封装。新增的只是"按 terminalId 找 socket"的筛选条件。若 owner 同一 terminalId 同时开着聊天页和 Agent，会有两个连接——用 `role` 区分，任务只投给 `agent`，避免 UI 端收到无从处理的帧。

## 7. 客户端改动清单

### 7.1 常驻执行代理（关键新增）

P0 的 `ChatService` 由 `chat_page` 持有，`dispose` 即断线——owner 不可能为了响应任务一直开着聊天页。新增 `lib/services/chat/remote_bot_agent.dart`：

- 生命周期跟 App 走，在 `lib/main.dart` 初始化（参照 `AutomationTaskScheduler` 的启动方式）；
- 用 `ChatCredentialsStore` 读本机凭据，独立开一条 WS，auth 帧带 `role: 'agent'`；
- 只处理 `bot_task` / `ready.pendingTasks`，不维护 UI 消息列表；
- 收到任务 → 调执行器 → 回 `bot_task_status` / `bot_response`；
- 断线沿用 `ChatService` 已有的指数退避重连（1/2/4/8/16/30 秒）。

这是整个方案能落地的前提，建议在 P0 第一个做。

### 7.2 其余文件

| 文件 / 符号 | 改动 |
|---|---|
| `lib/screens/chat_page.dart` `_maybeTriggerBots` | 改用 `service.localBots`，remote bot 不在本地跑，由服务端路由 |
| `lib/services/chat/chat_service.dart` `_handleRaw` | 加 `bot_task` 分支转给 Agent；`ready` 解析 `pendingTasks` 与 bot 新字段 |
| `lib/services/chat/remote_bot_agent.dart`（P1） | auth 帧上报 `device` 档案；支持「允许其他成员使用」权限开关 |
| `lib/services/chat/chat_service.dart`（P1） | 解析 `bots_updated` 并整体替换名册，刷新 @ 补全 |
| `lib/services/chat/chat_service.dart` `sendBotResponse` | 加可选 `taskId` 参数 |
| `lib/services/chat/chat_bot_runner.dart` | 抽出"上下文来源"：local 用 `service.messages`，remote 用 task 帧的 `context`；system prompt 增加"你正在远程设备上执行，谨慎使用写操作" |
| `lib/services/chat/bot_capabilities.dart`（新增） | 领域动作注册表：`name → {schema, execute, requiresConfirm}`；动作只从 `bot.capabilities` 里取，类似 `toolsForBot` 的白名单过滤 |
| `lib/widgets/chat_member_sheet.dart` / 设置页 | bot 名册展示类型徽标（本地/远程/云端）与归属设备名；用户可查看/管理自己设备被哪些 bot 绑定 |

### 7.3 Mac 端适配

仓库目前只有 `windows/` 构建目标，`chat_service.dart` 依赖 `dart:io`（P0 文档 §12.2）。要让 Mac 真正成为执行端，需要补 `macos/` runner。`dart:io` 的 `WebSocket`/`File` 在 macOS 可用，`FlutterError`/`PlatformDispatcher` 日志钩子仍适用；`%APPDATA%` 的数据目录默认值（`lib/data/app_config.dart`）要按平台分支（macOS 用 `~/Library/Application Support/DoBuilder`）。这是独立工作量，请单独立项。

## 8. 「做事」能力层与安全边界

用户说"圈 mac 机器人做一些事情"——做事能力是这套方案的价值所在，也是最大的风险面。直接继承 `doc/automation-task-api.md` 的结论：**只提供经过授权、校验、审计的领域动作，不暴露 `fs` / `exec`**。

能力分层：

| 层 | 职责 |
|---|---|
| LLM（owner 本机） | 解析指令 → 选择动作 → 填参数 → 组织自然语言回复 |
| `BotCapabilities` 注册表 | 动作白名单、参数 schema、权限检查、二次确认 |
| 领域动作实现 | 读本机状态 / 触发已保存的自动化任务 / 通知 |

P0 只开放**只读 + 低风险**动作：

- `project.list`：列出本机工程（复用工程数据层）；
- `git.status`：返回某工程 git 状态（复用 `GitStatus` 服务）；
- `backup.status`：查询本机备份状态（复用备份服务）；
- `notify`：给本机发通知。

后续补充的只读动作：

- `device.info`：主机名、操作系统与版本、CPU 型号与核心数、内存总量、固定磁盘容量与剩余、显卡型号/显存/驱动（Windows 的 `AdapterRAM` 是 32 位，超过 4 GB 会截断，显存优先取注册表 `HardwareInformation.qwMemorySize`；macOS 走 `system_profiler`，Linux 走 `lspci`）；
- `system.metrics`：当前 CPU 占用与内存使用（Windows 走一次性 CIM 查询，macOS 走 `top`，Linux 读 `/proc/stat`），Windows 上额外用性能计数器补 GPU 3D 占用与显存使用，取不到就跳过；
- `diary.read(from, to)`：按日期区间只读日记正文（单次最多 31 天，有字符预算）；
- `tasks.list(limit)`：只读任务中心最近执行记录。

隐私类只读动作（默认关闭，见 §8.2）：

- `system.processes(limit, sort)`：占用最高的进程名称、PID、内存与 CPU，**不读命令行**，避免把密钥参数带出去；
- `network.info`：本机网卡地址、默认网关与 DNS，不发起公网探测或端口扫描；
- `system.software(query, limit)`：已安装软件的名称/版本/发布者（Windows 读 Uninstall 注册表，macOS 列 `/Applications`，Linux 走 `dpkg-query`）。

### 8.2 能力开关（owner 设备上的最小权限）

能力清单与默认值集中在 `services/chat/bot_capability_catalog.dart`，开关落在 `<数据目录>/chat/bot_capabilities.json`（`BotCapabilitySettings`）：

- 只保存「用户改过的项」，没改过的按目录默认值走；以后新增能力不会把老配置误当成「全开」或「全关」；
- 分级：`standard`（设备事实/应用只读，默认开）、`sensitive`（本机隐私，默认关）、`write`（默认开但每次本机确认）；
- 关闭的能力**既不上报给服务端，也不进给模型的工具列表**，脚本沙箱同样按开关过滤（`scriptableActionIds`）；
- 开关只在 owner 设备的界面上改（聊天页「本机助手 → 能力设置」），模型和 @ 它的人无权开启；
- 修改后 `RemoteBotAgent.refreshRegistration()` 更新设备档案并重连，服务端在下一次 auth 时刷新设备名册。

### 8.3 只读脚本沙箱（`script.run`）

为了让模型能「举一反三」地组合只读能力，设备端额外提供 `script.run`：在 QuickJS 沙箱里执行模型现场写的 JavaScript，脚本用 `await app.call(op, args)` 调用**已启用的只读动作**，把多次查询合并成一次结果。

安全边界：

- `JsWebApis.none()`：没有 `fetch`、timers 等 Web API；每次执行新建引擎，超时 5 秒、内存 24 MB，执行完立即释放；
- 宿主能力只有 `app.call`，且只放行当前 bot `capabilities` 里声明的、`scriptable` 的只读动作；
- `notify`、`reminder.create`、`automation.run` 与 `script.run` 自身都不进沙箱；写操作仍然只能走独立的、需要 owner 本机确认的领域动作；
- 脚本文本与结果都走 `AppLogger`，结果超过 8 KB 会截断，避免把整份数据倒回终端聊天室。

> 注意：沙箱解决的是「组合与计算」，不会凭空增加系统访问能力；要读取新数据源，仍需先在 `BotCapabilities` 里注册对应的只读动作。

P1-b 落地的写操作：

- `automation.run(taskId)`：**只触发用户预先保存并确认过的自动化任务**，不让 LLM 现场生成脚本（这一点对应 `automation-task-api.md` 的"运行期不再调 LLM"）。执行前校验任务归属（必须是 owner 本机 `AutomationTaskScheduler` 里的任务），并在终端聊天室发一张写操作确认卡片（任意终端点「确认执行」才继续）；结果经 `AutomationTaskRunner` 按 `TaskRecordSource.automation` 写回任务中心。
- `reminder.create(message, in|scheduledAt, tags?, remindDaily?)`：创建本机定时提醒。`in` 支持「5 分钟后」「十分钟后」「2 天后」「1 小时 30 分钟后」等相对表达，设备端解析成绝对时刻后与界面添加共用同一条落库路径；`scheduledAt` 接受 ISO 8601 时间，二者互斥且必须晚于当前时间。执行前在终端聊天室发确认卡片，返回提醒编号、内容与计划时间。
- `system.power(action, delaySeconds?)`：关机 / 重启 / 锁屏 / 注销 / 撤销已排期的电源操作。关机与重启默认延迟 5 秒执行（5~600 秒可调），先返回回执再执行，倒计时内可用 `cancel` 反悔；Windows 与 Linux 有系统级撤销命令，macOS 走 AppleScript 无法撤销。登记在 `alwaysConfirmActionIds` 与 `everyTimeConfirmActionIds`，每次都必须本机确认，复杂任务的 10 分钟免确认窗口也不放行。
- `app.launch(target)`：启动 owner 在「可启动程序」里登记的程序。清单是 `app.launch` 的唯一白名单（`<数据目录>/chat/launch_targets.json`），模型只能传 id 或名称，路径与参数由 owner 决定；每次执行前在终端聊天室发确认卡片。它与 `app.open` 的区别是：`app.open` 只认编译期应用目录里 `launchable=true` 的条目，`app.launch` 认用户自己添加的任意程序。
- `system.open_url(url)`：用默认浏览器打开 `http` / `https` / `mailto` 链接，拒绝 `file:` / `javascript:` / `data:`；Windows 走 `rundll32 url.dll,FileProtocolHandler`，macOS `open`，Linux `xdg-open`，每次执行前必须本机确认。

后续写操作（`backup.run`、`files.write`、启动已注册入口）仍必须满足：

- `capabilities` 显式声明，且同时出现在设备上报的 `writeCapabilities` 里；
- 执行前在终端聊天室发确认卡片，显示"谁触发的 + 要做什么 + 参数"，任意终端点「确认执行」才执行；
- 触发者不能绕过确认（卡片由服务端校验后广播，结果由服务端转发回 owner 代理）；
- 所有动作写 `AppLogger` 与任务记录，可回放。

权限与冒充防护：

- `allowedRequesters` 白名单：P0 默认**放开**给所有已认证终端，可在 bot 里显式填 Win 的 terminalId 收紧（见 §13 决策 1）。不要默认只限 owner——那会让"Win 圈 Mac"这个核心场景直接失效；
- 服务端校验回答者必须是 `bot.ownerTerminalId`，杜绝"Win 冒充 Mac 回答"；
- LLM 密钥只在 owner 机器上，指令和上下文会发给 owner 配的模型服务——沿用 `chat-bot-design.md` §11 的隐私确认，`botConsentAccepted` 对 remote bot 同样适用。

### 8.4 聊天工具（房间级）

P1-c 起，设备助手默认还带 `list_messages` / `list_members` 两个聊天工具，与 `capabilities`（设备动作）是两组能力：

- 数据源：owner 常驻代理自己的 `ChatService`——`ready.history` 最近 50 条 + 之后的实时广播，不是触发者当前翻到的那一段；
- 工具合并：`RemoteBotAgent` 用 `toolsForRemoteBot(bot, chatTools: defaultChatTools, capabilityTools: BotCapabilities.toolsFor(...))` 把两组并起来；服务端 `deviceBotDefs()` 默认下发 `tools: ['list_messages','list_members']`，设备 bot 的 `capabilities` 仍由 owner 上报；
- 上下文：任务帧仍带最近 20 条（`BOT_TASK_CONTEXT_LIMIT`），聊天工具用于按需回看已加载的更多消息；看不到更早记录时要在回复里说明；
- 离线：设备助手通常上报了写能力（`automation.run`），服务端按 bot 粒度处理，owner 离线时连纯聊天请求也会被回绝——这是「助手跟着设备走」的代价；要离线也能聊，只能等云机器人（P2）接服务端 LLM；
- 权限：P1-c 仍是 bot 级 `allowedRequesters`（默认仅 owner）。下一步才拆成「聊天工具对授权成员开放、本机能力仅 owner」的能力级授权；在那之前，放开 `allowedRequesters` 等于同时放开了本机只读能力，UI 文案不能暗示"只放开聊天"。

## 9. 状态机、离线与超时

任务状态流转：

```
pending --(agent 上线/收到 bot_task)--> dispatched --> running --> success
   |                                       |            |
   +--(owner 一直离线)-------------------->+            +--> failed / timeout
```

- **离线排队**：owner 不在线时，只读任务留 `pending`（`expires_at = now + 24h`），给发起方回一次性提示；owner 的 Agent 连上后，`ready.pendingTasks` 只下发未过期的，逐条串行执行。写操作不排队，owner 离线时直接回绝（决策 2）。
- **过期**：`pending` 任务超过 `expires_at` 由服务端标 `expired`，给发起方一次性提示；终端聊天室里的原始消息不受影响。
- **超时**：复用 `ChatBotRunner` 的预算（单请求 25s / 整体 75s / 最多 3 轮）；超时发 `bot_task_status=timeout`，不发 bot 消息；服务端把 task 置 `timeout`。
- **重复投递**：同一 `(bot_id, trigger_message_id)` 只建一条任务，靠 `UNIQUE` 兜底；Agent 重连时服务端会把该 owner 遗留的 `dispatched/running` 重置为 `pending` 再补发（见下条），所以动作实现必须幂等。
- **执行中 Agent 掉线**：task 停在 `running`，服务端在下次 owner 上线时把它重置为 `pending` 并重新下发（写操作动作必须幂等，这是能力层实现约束）。

## 10. 分阶段交付

| 阶段 | 内容 | 验收标准 |
|---|---|---|
| **P0 跑通链路** | type 字段 + `bot_task` 路由 + 常驻 Agent + 校验反转 + 24h TTL + 4 个只读动作（project.list / git.status / backup.status / notify）；`BOT_DEFS` 静态配 ownerTerminalId；ACL 默认放开、可 bot 级收紧 | Win @ Mac助手，Mac 执行并回消息；Win 关掉聊天页也行；Mac 离线有提示、上线补做未过期的任务 |
| **P1-a 设备自注册** | 设备自注册 bot（§3.4）+ `bots_updated` 广播 + 设备端授权开关 + ACL 默认收紧为仅本机 | 新装一台设备不改服务端配置即出现在名册并可被本机 @；他人 @ 未授权的设备被拒 |
| **P1-b 可做事** | 写操作动作（`automation.run`，归属校验 + owner 本机二次确认、不排队；设备上报 `writeCapabilities`）+ 显式白名单编辑 + D1 运维视图 | 授权成员可触发写操作，且 owner 必须在本机确认 |
| **P1-c 设备助手** | 设备自注册默认下发聊天工具（`list_messages` / `list_members`），与 `capabilities` 合并执行；`BOT_DEFS` 默认空、默认名「xxx的助手」、聊天页标签改「本机助手 / 设备助手」 | 单机房间只出现一个助手（设备助手），既能回答聊天问题也能读本机状态 |
| **P1-d 身份锁定** | 助手名称固定跟随用户名，不可改名；删除 `bot_remove` 与移除入口，不可移除；`device_config` 只保留权限字段 | 每台设备只有一个助手，界面只能配权限；重装留下的旧记录到期自动隐藏 |
| **P2 云端机器人** | `type=cloud`，服务端/独立 Worker 常驻，定时与 webhook 触发，走已有 `POST /broadcast` 注入消息 | 不依赖任何设备在线，定时播报可用（最小闭环已落地：Cron + admin webhook + 模板占位符，不含云端 LLM） |

## 11. 测试策略

- **客户端单元测试**：`ChatBotDef.tryParse` 新旧字段；`chat_page._maybeTriggerBots` 对 remote bot 不本地触发；`RemoteBotAgent` 收到 `bot_task` 后按白名单执行；`ChatService` 对 `bot_task` / `ready.pendingTasks` 的解析；`BotCapabilities` 对 `automation.run` 的归属校验、确认拒绝/通过、任务中心来源（`test/bot_capabilities_test.dart`）。P1-c 另加 `toolsForRemoteBot` 的合并/过滤用例与「设备助手没有本机能力时仍拿到聊天工具」用例（`test/chat_bot_runner_test.dart`、`test/remote_bot_agent_test.dart`）。沿用 `test/chat_bot_runner_test.dart` 注入假 `LlmService` 的写法。
- **服务端**：目前没有测试框架（只有 `typecheck`）。P0 靠 `npm run typecheck` + 两台真机手工联调；建议至少加一个脚本模拟 owner 连接，验证定向投递只到 agent 连接。
- **联调脚本**：用两个不同 terminalId 的 WS 客户端（可以是一个 Node 脚本）模拟 Win/Mac，覆盖：正常执行、owner 离线排队后上线补做、非 owner 提交 `bot_response` 被拒、同一 @ 重复提交幂等。
- **设备自注册（P1）**：同一 terminalId 重复连接只更新一条 `device_bots`；两台同名设备注册后名字自动去重且都出现在 `bots_updated` 里；重连后 `online` 状态与 `last_seen_at` 正确；未开「允许其他成员使用」时他人 @ 返回 `error.code='bot'`。
- **云端机器人（P2）**：本地 `wrangler dev --test-scheduled` + 临时 `BOT_DEFS` 验证定时链路（`GET /__scheduled?cron=...` 触发后 `console.log` 出现「云端机器人已播报」）；再用 WS 客户端读 `ready.history` 确认播报正文的 `{date}` / `{time}` / `{room}` 已替换。webhook 用 `POST /admin/api/bots/<id>/trigger` 手工验一次；同一 `slot` 重复触发不应产生第二条消息。

## 12. 风险与约束

| 风险 | 处理 |
|---|---|
| 任意成员可触发 owner 执行 | P0 动作全只读，默认放开 + bot 级 `allowedRequesters` 可选收紧；P1 设备自注册后默认反转为 owner + 显式白名单（见 §13 决策 5），写操作必须 owner 二次确认 |
| 云端机器人被滥用 | 云端播报只由 Cron（匹配 `schedule`）与 admin webhook（需 `ADMIN_TOKEN`）触发；客户端 `bot_response` 对 `type=cloud` 一律拒绝，成员无法代答 |
| 云端 LLM 密钥 | P2 最小闭环不接模型，只做模板播报；接入云端 LLM 需要单独决策密钥托管方式，不能默认塞进 Worker |
| 触发者关掉聊天页 | 跨设备方案下执行在 owner，发起方不需要保持页面打开——这是相对 P0 的改善 |
| owner 必须常驻 App | 常驻 Agent 随 App 启动；若 App 完全退出则不可达，UI 明示"离线"状态 |
| 同 terminalId 多连接 | auth attachment 加 `role`，任务只投 `agent`；`members()` 过滤 agent 不显示成真人 |
| 上下文窗口 | task 帧服务端带最近 20 条，不依赖 owner 本地缓存 |
| 写操作幂等 | Agent 掉线重投时写操作可能重复，动作实现必须幂等；P1 加去重键 |
| Mac 端构建 | 需新增 `macos/` runner 与数据目录分支，独立工作量 |
| bot 名册静态配置 | P0 改 `BOT_DEFS` 要重新 deploy；P1 由设备自注册（§3.4）解决；P1-c 起默认 `BOT_DEFS` 为 `[]`，需要房间级公共助手时再配 `local` / `cloud` bot |
| 自动注册放大攻击面 | 任何人装一个 DoBuilder 就多一个可被 @ 的执行入口；P1 默认 ACL 反转为 owner + 显式白名单（决策 5），写操作仍须 owner 本机确认 |
| 设备名重复 | @ 是文本匹配，重名产生歧义；注册时按 `-2` 后缀自动去重，名称始终由服务端生成且唯一 |
| 重装产生幽灵 bot | 换 terminalId 后旧记录残留；助手身份锁定不可移除，只靠 30 天心跳 TTL 自动从名册隐藏 |

## 13. 决策建议（已拍板）

以下为建议结论，开工前由项目负责人确认；确认后本节即作为实现依据。

> 实施记录：P0 已按决策 1~4 落地——ACL 默认放开（`allowedRequesters` 为空=所有已认证终端，可按 bot 收紧）、`automation.run` 留到 P1 并用 `notify` 验证跨设备闭环、Mac runner 并行推进不阻塞协议、P0 用同一台 Windows 的双实例验证路由。决策 5 已在 P1-a 落地（设备自注册 + ACL 默认仅本机）。P1-b 已按决策 2、3 落地：设备上报 `writeCapabilities`，`automation.run` 执行前在 owner 本机二次确认、任务归属校验、结果写任务中心，owner 离线时写操作直接回绝。

### 决策 1：ACL 默认策略 → P0 默认放开，bot 级收紧

**结论**：P0 默认允许所有已认证终端触发 remote bot；`allowedRequesters` 作为 bot 级可选白名单（填 Win 的 terminalId 即收紧）。P1 引入写操作后，把默认收紧为"仅 owner + 显式白名单"。

**理由**：这个终端聊天室是开放申领的（知道 Worker 地址即可领凭据），"已认证成员"本就不是强身份边界；但 P0 全部是只读动作，被陌生人触发最多泄露本机工程/git 状态，风险低。真正的安全边界在**动作白名单 + owner 二次确认**，不在触发者身份。反过来，若 P0 默认只限 owner，则"Win 圈 Mac"这一核心场景直接失效。

**实现**：`botDefs()` 解析 `allowedRequesters`；`dispatchRemoteBots()` 在命中 @ 后先查白名单，非空且不含 `member.id` 时回 `error.code='bot'`「无权使用该机器人」，不建任务。

### 决策 2：离线任务 TTL → 24 小时；写操作不排队

**结论**：`bot_tasks` 加 `expires_at`。只读任务创建时设为 `now + 24h`；Agent 上线拉 `pendingTasks` 时服务端只返回未过期的，过期任务标 `expired` 并给发起方一次性提示。P1 的写操作动作**不进离线队列**，owner 离线时直接回「写操作不支持排队，请稍后再试」。

**理由**：三天前的一句话突然执行，比"消息还在但任务过期"严重得多，且任务表会无限膨胀。写操作要求 owner 二次确认，owner 离线时无人确认，排队逻辑上不成立。

**实现**：`ready.pendingTasks` 查询加 `AND (expires_at IS NULL OR expires_at > ?)`；`dispatchRemoteBots` 判断 bot 的写能力集合（设备自注册时上报的 `writeCapabilities`，静态 bot 读 `BOT_DEFS`），非空且 owner 离线则回错误。服务端在投递时分不清 LLM 最终会选哪个动作，因此按 bot 粒度的保守策略处理：只要它接了写操作，离线就一律不排队。

### 决策 3：`automation.run` → 不进 P0，用 `notify` 做演示；P1 进

**结论**：P0 的能力集固定为 `project.list` / `git.status` / `backup.status` / `notify`。`automation.run` 放 P1，接入时同时加：任务 ID 归属校验（必须属于 owner 本机）、执行前 owner 二次确认、结果按 `TaskRecordSource` 格式写回任务中心。

**理由**：P0 验证的是链路（路由 / 定向 / 校验反转 / 常驻 Agent），不是能力层。automation 会引入两个新变量（任务是否已保存、脚本是否确认过），且与 bot 的"LLM 现场决策"模型边界容易糊。用 `notify` 在 Mac 上弹一条通知，足以直观证明任务确实在目标设备执行。

**实现（P1-b 已落地）**：`BotCapabilities` 注册 `automation.run`（按任务 id 或名称匹配本机 `AutomationTaskScheduler.records`，找不到直接回绝）；执行前通过 `BotWriteConfirmer` 在终端聊天室发写操作确认卡片（`kind=confirm` 消息，服务端校验 bot/task 归属后广播，任意终端确认后把结果转发回 owner 代理），拒绝或超时则不执行；确认后走 `AutomationTaskScheduler.runNow`，由 `AutomationTaskRunner` 以 `TaskRecordSource.automation` 写回任务中心。设备通过 `writeActionIds` 单独上报写能力，服务端 `device_bots.write_capabilities_json` 落库，owner 离线时直接回「写操作不支持排队」而不建任务。

### 决策 4：Mac 端构建 → 独立并行，不阻塞 P0

**结论**：macOS runner + 数据目录分支 + 签名公证单独立项为"多平台客户端支持"，与机器人方案并行推进。P0 用"同一台 Windows 开两个实例、领两个 terminalId"验证协议；Mac 构建就绪后做真机联调，重点验 `dart:io` 路径、数据目录与文件权限。

**理由**：把平台适配和协议开发绑在一条线上，出问题难定位是协议错还是平台差异。对服务端而言，同机双实例与两台物理机都是两条 WS 连接，协议验证等价。但用户验收环境含 Mac，故不能踢出范围，只能并行前置。

**前置依赖提示**：若 Mac 端要真正执行本机动作，Mac 构建是 P0 真机验收的硬依赖；协议开发不等它，验收排期要等它。

### 决策 5：设备自注册 → P1 主线，ACL 随之反转为默认收紧

**结论**：P1 不再由管理员手工配 bot，改为 Agent 连上即自注册（§3.4），`BOT_DEFS` 只保留服务端自有的 `local` / `cloud` bot（P1-c 起默认连 `local` 也不配，改为设备助手自带聊天工具）。与此同时，ACL 默认策略必须从「放开给所有已认证终端」反转为「仅 owner + 显式白名单」。

**理由**：决策 1 的「默认放开」成立的前提是 bot 由管理员手工创建、数量和归属都受控，被陌生人触发最多泄露一点只读状态。自动注册把这个前提打掉了——任何能领到终端凭据的人装一个 DoBuilder，就等于给终端聊天室贡献了一个可被别人 @ 的执行入口。身份边界没有变强，但入口数量从「管理员审批过的几个」变成「不受控的任意多个」，风险量级不同。因此注册形态一改，ACL 就必须跟着反转，这两件事不能拆开做。

**实现（P1-a 已落地）**：`handleAuth` 的 agent 分支 upsert `device_bots`，默认 `allowedRequesters = [terminalId]`（只有本机自己能 @）；聊天页头部菜单「本机助手」提供「允许其他成员使用」开关，保存时发 `device_config` 帧。`dispatchRemoteBots` 的 ACL 检查逻辑不变，只是默认值的来源从常量变成注册记录。

**实现（P1-b 已落地）**：`device_config` 的 `allowedRequesters` 显式名单会在服务端去重并强制并入 owner；聊天页弹窗可以逐个勾选成员，也可以一键放开给所有人。

**实现（P1-d 已落地）**：助手身份锁定——名称由服务端按用户名生成，`device_config` 只处理权限；`bot_remove` 帧与移除入口删除。

> 与 P0 的关系：P0 已按决策 1 落地且不改动。决策 5 只在设备自注册上线时生效，避免在半自动状态下出现「P0 放开、P1 收紧」的混乱期。

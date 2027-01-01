# 分身任务（App Session）协议

> 状态：**冻结草案（2026-12-31）**，与 `app-session-architecture-plan.md` §3 同口径。
> 适用：Room（lg-server）与 Hub（主终端中心化）共用同一套模型，模型定义放在
> `core/chat_core` / `core/app_core` / `core/runtime_core`，两端只做适配。

## 1. 状态机

```
queued → running(thinking / tool_call / working)
       → waiting_input / waiting_approval   （仍在途，同一会话同时只跑一轮）
       → done / failed / canceled / timeout
```

- `waiting_input`：应用运行中向用户提问，等待交互卡回答。
- `waiting_approval`：应用请求工具/命令权限，等待交互卡允许或拒绝。
- 等待态仍算在途：同一会话/主题不接受新任务；输入框不接收新消息，回答只走交互卡。
- 取消任务时，挂起的交互一并终止并标 `canceled`。

## 2. 任务帧：`bot_task`

服务端派发 → 执行端。在原有字段基础上新增附件清单：

```jsonc
{
  "type": "bot_task",
  "taskId": "tsk_…",
  "topicId": "…",
  "appId": "opencode",
  "actionId": "app.invoke",
  "args": { "instruction": "…", /* 任务级 invokeArgs 已合并 */ },
  "sessionId": "…",              // appSessionId，空串省略
  "attachments": [               // 可选；旧服务端不下发时为空
    { "id": "f_1", "name": "需求.md", "size": 123, "contentType": "text/markdown", "url": "/files/…" }
  ]
}
```

- 附件白名单字段：`id / name / size / contentType / url`；非法条目丢弃，单条消息上限 10 个。
- 执行端把附件下载到 `<workspace>/.lgroup/attachments/<taskId>/<safeName>`，清洗文件名、
  拒绝路径穿越、单文件 90 MB / 总量 180 MB 上限；下载失败以 `attachmentFailed` 显式失败。
- 适配器交接：CLI 支持原生附件参数时直接拼 argv（OpenCode `-f <path>`、Qoder CN
  `--attachment <path>`）；否则把附件清单追加到指令后。
- 上传但未随消息发送的附件不产生任务；消息正文为空时也不派发任务。

## 3. 运行事件：`AppRunEvent`

```jsonc
{
  "seq": 12,                 // 任务内单调递增，服务端丢弃乱序旧帧
  "kind": "phase | assistant_text | tool_call | tool_result | interaction | artifact | result | error",
  "phase": "thinking | tool_call | working",   // kind=phase 时
  "text": "…",               // 阶段性文本 / 摘要（不回灌原始输出与文件内容）
  "tool": "Read",            // tool_call / tool_result
  "summary": "…",            // 短摘要
  "interaction": { /* 见 §4，kind=interaction 时 */ },
  "artifact": { "id": "…", "name": "…", "path": "…", "size": 0, "contentType": "…" },
  "status": "done | failed | canceled | timeout",  // kind=result / error
  "error": "…"
}
```

- 适配器：`core/app_core` 按 `AppInvokeOutputFormat` 把 WorkBuddy `stream-json` /
  OpenCode `--format json` 行事件归一为 `AppRunEvent`。
- 产物：`kind = artifact` 携带 `artifact { id, name, size, contentType, url }`；
  执行端先把本机文件上传到文件仓，服务端只接收带 `url` 的元数据，落库
  `bot_task_artifacts` 并随进度帧/查询/主题 run 下发；客户端进度卡提供下载入口，
  旧数据缺失字段按空处理。
- 传输：worker → 服务端沿用 `bot_task_status(progress)` 通道或新增 `bot_task_event`；
  服务端校验 `seq` 单调、限流截断、落库 `bot_task_events`（按任务保留条数与体积上限），
  并广播给会话可见成员。
- 客户端：`chat_core` 维护运行块模型按事件增量更新；重进会话从事件表恢复时间线；
  旧客户端继续显示 `prog_<taskId>` 终态卡。

## 4. 交互：`AppInteraction`

```jsonc
{
  "interactionId": "int_…",
  "kind": "question | permission",
  "prompt": "…",
  "options": [{ "id": "allow", "label": "允许", "risk": "low" }],
  "multiSelect": false,
  "allowFreeText": false,
  "details": {               // kind=permission 时
    "tool": "Bash",
    "command": "rm -rf build",
    "paths": ["/repo/build"],
    "diffSummary": "…"
  },
  "status": "pending | answered | rejected | expired | canceled",
  "answer": "…",
  "answeredBy": "member_…",
  "answeredAt": 0,
  "expiresAt": 0
}
```

- 上行：适配器识别提问/权限请求 → `interaction` 事件 → 服务端把交互卡落到会话消息
  （`ChatInteractionBody`，独立于写确认卡 `ChatConfirmBody`），任务置为
  `waiting_input`（question）或 `waiting_approval`（permission）。
- 下行帧 `bot_task_input`：

```jsonc
{
  "type": "bot_task_input",
  "taskId": "tsk_…",
  "interactionId": "int_…",
  "answer": "allow",          // 选项 id 或自由文本
  "byId": "member_…"
}
```

- 服务端校验：任务在途、interaction 属于该任务、仍 `pending`、发送者有权限；
  **先答者生效、幂等**；更新卡片状态并广播给其他端；转发给执行端。
- 执行端应答：CLI 支持运行中协议输入（stream-json 控制请求 / 交互式 stdin）则同一进程
  应答；只能非交互运行的 CLI 回退为「终止本轮 → 带原 sessionId + 回答续接」，是否可行按
  应用实测结果声明能力标志。
- 超时：交互独立超时（或任务 TTL），到期自动 `expired` 并通知执行端；取消任务时挂起
  问题一并 `canceled`。Room / Hub → 执行端的过期通知帧为
  `bot_task_interaction_expired { type, taskId, interactionId }`；执行端收到匹配当前
  交互的过期帧后终止本轮进程并回报 `bot_task_status(timeout, note=交互已过期)`，
  服务端/Hub 再走既有终态收尾（关闭其余挂起交互）。
- 执行端应答通道由 `AppInvokeSpec.interactionTransport` 声明：`stdinLine`（写入运行中
  进程 stdin）、`resumeFallback`（终止本轮后带原 `sessionId` 续接并附上回答，最多 2 轮，
  seq 跨轮递增）、`none`（仅展示不承诺应答）；缺省 `stdinLine`。
- 最终回复里的反问不走交互卡，走普通续聊并标「待回复」。
- 与 LGroup 设备写确认卡（`ChatConfirmBody`）是两种卡，互不嵌套触发。

## 5. 附件引用

- 消息帧 `message` 新增可选 `attachments: ChatFile[]`（`{id,name,size,contentType,url}`）。
- 上传接口支持 `defer=1`：只返回文件元数据，不落独立文件消息、不广播；发送时随消息
  `attachments` 一起派发。
- 服务端消息表 `messages.attachments_json`、任务表 `bot_tasks.attachments_json` 落库；
  旧数据为 NULL 时按无附件处理。

## 6. Hub 侧对齐（P6）

Hub 与 Room 共用 `chat_core` 模型，不双写；Hub 启用后以 Hub 为权威。Hub 需补齐：

| 方向 | 帧 / 字段 | 说明 |
|---|---|---|
| 派发 | `remote_agent` 任务 | 收到 topic 消息 → 校验 `invokeArgs`（复用 Dart 校验）→ 组装 `app.invoke` → `HubTaskEngine` 生成 `bot_task`，带 `topicId / appSessionId / invokeArgs / attachments` 经 Link 发到分身 |
| 任务帧 | `bot_task.attachments` | 与 Room 同形状；由 Hub 附件仓（`hub://attachment/<id>`）投递给执行端 |
| 事件 | `AppRunEvent` 投影 | `bot_task_progress` / 事件帧 → topic 运行块；`hub.db` 增加 `task_events(seq)` |
| 交互 | `AppInteraction` + `bot_task_input` | Hub 把交互卡落到 topic 消息，`bot_task_input` 由 Hub 转为执行端输入帧；多端幂等与超时同 Room |
| 消息 | `message.attachments` | `chat.message.send` 接受并落库附件数组；`attachment.put` 后 `uploadFile(deferMessage: true)` 不落文件消息 |
| 状态 | `waiting_input / waiting_approval` | 投影到 `HubChatController` 的运行状态与输入框锁定 |
| 附件仓 | `hub://attachment/<id>` | 执行端按任务下载到工作区；Hub 侧限制大小与白名单字段。当前 Hub 仅透传附件元数据，二进制分块投递（`blob_get_*`）尚未接入执行端，执行端遇到 `hub://` 会显式报下载失败 |

## 7. 兼容与约束

- 旧客户端忽略新帧/新字段；`prog_<taskId>` 终态卡保留；`topic.invokeArgs` 旧数据按默认值执行。
- 高风险参数（`--auto`、`bypass_permissions`、`skipPermissions` 等）必须带
  `x-lgroup.risk` / `requiresConfirm`，确认文案写清风险。
- 参数边界：只接受 Schema 声明的结构化字段，argv 由模板拼装，执行端白名单校验保留，
  不接受任意路径或任意开关字符串。

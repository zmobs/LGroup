# 终端聊天室「智能机器人」设计方案

状态：方案 v2（已按代码核对修订）。**P0 已实施**，P1/P2 未开工。**核心决策：机器人逻辑跑在客户端**（复用 app 已配置的 LLM，服务端只做身份校验与转发）。

> 更新（2026-12-10）：静态 `BOT_DEFS` 机器人与「分身只接受结构化任务、@ 它即报错」的交互已由 [cloud-chat-dispatch-design.md](./cloud-chat-dispatch-design.md) 取代；本文的聊天工具协议（`list_messages` / `list_members`）仍有效。

> 术语：「终端聊天室」指同一个人名下多台终端之间的通讯通道（界面叫「云端聊天室」），单人自用，不是面向多用户的社交群聊。
>
> 现状（P1-c 起）：默认房间不再配置静态 `local` 助手；每台设备由常驻代理注册一个「xxx的助手」，默认同时具备本文的聊天工具（`list_messages` / `list_members`）与 `cross-device-bot-design.md` 的本机能力。本文保留为 `local` 类型（可选房间级公共助手）与聊天工具的协议说明；`BOT_DEFS` 默认值为 `[]`。

已落地的文件：`server/src/room.ts`、`server/src/shared.ts`、`server/wrangler.toml`、`lib/models/chat_models.dart`、`lib/services/llm/llm_service.dart`、`lib/services/chat/chat_service.dart`、`lib/services/chat/chat_bot_runner.dart`（新增）、`lib/screens/chat_page.dart`、`test/chat_models_test.dart`、`test/chat_bot_runner_test.dart`（新增）。

行号会随代码漂移，本文一律用「文件 + 符号名」定位：`lib/services/llm/llm_service.dart` 的 `complete`、`lib/services/chat/chat_service.dart` 的 `sendText` / `_sendRaw` / `_handleRaw`、`lib/models/chat_models.dart` 的 `ChatMessageKind` / `ChatMember.tryParse`、`server/src/room.ts` 的 `webSocketMessage` / `rowToMessage` / `insertMessage` / `handleRecall`、`server/src/shared.ts` 的 `sanitizeAvatar`。

## 0. v2 相对初版的修订

| # | 初版问题 | v2 处理 |
|---|---|---|
| 1 | 协议用 `replyToSeq`，但客户端 `sendText` 不返回 seq，seq 只能从服务端广播里拿到 | 改成 `replyToId`（客户端本地消息 id，服务端按 id 查得到），彻底绕开时序 |
| 2 | 只改 Dart 的 `kind` 枚举，服务端 `rowToMessage` 会把 `bot` 吞成 `text` | 服务端 `ChatMessage.kind` 联合类型与 `rowToMessage` 白名单一并补 `bot`，并由 kind 反推 `isBot` |
| 3 | 说「发消息者在线 2-10s 即可」 | 实际 `ChatService` 由页面持有、页面销毁即断线；约束更正为「聊天页需保持打开」 |
| 4 | 部署写 `flutter build web` | 仓库只有 `windows/` 目标且 `chat_service` 依赖 `dart:io`，发布物是 Windows 包，改为 Windows 发版流程 |
| 5 | bot 头像用 `avatar: "bot"` | 该 id 不在服务端 `sanitizeAvatar` 白名单也不在客户端 `kChatAvatarAssets`，会被打回首字头像；改为 `avatar: ''` + `isBot` 专用渲染，不动白名单 |
| 6 | 服务端无幂等，同一条 @ 可反复提交 | bot 消息 id 由 `(botId, 触发消息 id)` 确定性生成，复用 `insertMessage` 的同 id 去重 |
| 7 | 未提数据外发 | 新增 §11 隐私与数据边界 |
| 8 | 未提整体超时 | 新增 §7.4 时间预算（单请求 25s / 整体 75s / 最多 3 轮） |
| 9 | 工具视野假设等于全部聊天 | 明确 `ready` 只给最近 50 条，工具只能看到已加载窗口，需在 prompt 里声明 |
| 10 | 未提测试与旧客户端兼容 | 补 §12.3 上线顺序与降级、§13 测试影响 |

## 1. 目标

用户在终端聊天室 `@机器人名 指令文本`，机器人：

1. 将指令连同上下文交给 LLM 解析意图；
2. LLM 可调用**工具**（function calling：查历史、列成员等）获取信息；
3. 把最终结果以 bot 身份回复到终端聊天室。

核心体验：像 @同事一样 @bot，它能做事并回到群里汇报。

## 2. 架构决策：客户端执行 vs 服务端执行

| 维度 | 服务端（DO 内） | **客户端（Flutter 内，本方案采用）** |
|---|---|---|
| LLM 配置 | 需 `wrangler secret put` 三份新密钥 | 复用 app 现有 `LlmConfig`，**零新配置** |
| tool-calling 实现 | 新写 TS `callLLMWithTools()`，不复用 Dart | 扩展 `LlmService`，**复用现有代码** |
| bot 工具取数 | DO 直查 SQLite | 走已有 messages / members 缓存 |
| 可用性 | 服务端常驻，离线用户也能被服务 | **触发者需保持聊天页打开直到回复完成**（通常 2-10s，最坏见 §7.4） |
| 多人并发 | 服务端排队 | 各自客户端处理各自的，天然并发 |
| 服务端改动 | room.ts 约 +150L，bot.ts 约 +100L | room.ts 约 +50L（校验 + 注入 + 幂等） |
| 发布 | Worker 重新 deploy | Windows 客户端重新出包（见 §12） |

**选择客户端方案的理由**：房间是低活跃、可信成员场景，触发者短期内基本不会切走；复用已配置好的 LLM 与现有 `LlmService`，省掉服务端密钥管理和一套独立的 TS 实现。

**何时需要转回服务端**：要支持定时/webhook 触发、离线也要响应、bot 需访问只有服务端有的数据时。见 §13 P2。

## 3. 现状结论（符号为准）

| 能力 | 位置 | 复用方式 |
|---|---|---|
| LLM 配置（OpenAI 兼容，含 baseUrl/key/model） | `lib/models/llm_config.dart`、`lib/data/app_config.dart` 的 `readLlmConfig()` | 直接复用，**无需新增配置** |
| `LlmService.complete(messages, config, ...)` | `lib/services/llm/llm_service.dart` | 只发 `List<Map<String,String>>`、无 `tools`，且空 `content` 会抛 `LlmException`；**新增带工具的方法**，不复用旧消息结构 |
| 工具取数：历史 | `chat_service.dart` 的 `_messages` / `messages` getter | 只含已加载窗口（首屏 ≤50 条），见 §8.3 |
| 工具取数：成员 | `chat_service.dart` 的 `memberNameById` / `members` getter | 只含当前在线真人，不含 bot（bot 名册单独下发） |
| 服务端身份注入范式 | `room.ts` 的 `SYSTEM_MEMBER`、`announceSystem()`、`insertMessage()` | bot 回复复用 message 帧 + 新 kind |
| 帧处理范式 | `room.ts` 的 `webSocketMessage` 中 `recall` 分支、`handleRecall()` | 新帧类型的模板：校验 → 处理 → 广播 / 回 error |
| 客户端帧派发 | `chat_service.dart` 的 `_handleRaw` switch | P0 在 `ready` 里读 bot 名册即可；P1 热刷新再加 `case 'bots'` 分支 |
| 客户端发帧 | `chat_service.dart` 的 `_sendRaw` | 加 `sendBotResponse()` |
| LLM→JSON→执行 循环参考 | `lib/services/chat/chat_bot_runner.dart` 与 `lib/services/chat/remote_bot_agent.dart` | tool-call 多轮循环的写法参考 |
| 自动化能力/权限模型 | `doc/automation-task-api.md` | bot 工具的权限模型对齐 |

## 4. 架构总览

```
┌─ 客户端 A (Flutter) ────────────────────────────────────────────┐
│ 1. 用户输入 "@助手 总结今天聊了什么"                              │
│    sendText() 返回本地消息 id，并发出 { type:"message", id }      │
│ 2. 发送后本地检测：文本命中已注册 bot 的 @mention                 │
│    → 进入 bot 处理流程（不 await、不阻塞输入）                    │
└───────────────────────────────┬─────────────────────────────────┘
                                 │ WS (普通 message 帧)
┌────────────────────────────────▼────────────────────────────────┐
│ 服务端 Room DO (room.ts)                                         │
│ ① persist message + broadcast 给全房（现有逻辑不变）             │
└────────────────────────────────┬────────────────────────────────┘
                                 │
┌────────────────────────────────▼────────────────────────────────┐
│ 客户端 A：BotRunner（新增，Dart）                                │
│ a. 取 bot 定义（name/systemPrompt/tools，来自服务端名册）         │
│ b. 组装 messages = system prompt + 最近 N 条上下文 + 指令         │
│ c. 调 LlmService.completeWithTools(...)                          │
│ d. 返回 tool_calls → 本地执行工具（读已加载消息/成员）→ 结果回填  │
│ e. 循环直到拿到纯文本（上限 3 轮 + 整体超时）                     │
│ f. 发 { type:"bot_response", botId, replyToId, text }           │
└────────────────────────────────┬────────────────────────────────┘
                                 │ WS
┌────────────────────────────────▼────────────────────────────────┐
│ 服务端 Room DO                                                   │
│ ② 校验：botId 已注册 + replyToId 指向「本人发的、确实 @ 了该 bot」│
│ ③ 幂等：消息 id = bm_<botId>_<replyToId>，已存在则直接返回       │
│ ④ insertMessage(kind:"bot", from=botMember) + broadcast          │
│    → 全房看到 bot 回复（专用头像 + 特殊气泡）                     │
└─────────────────────────────────────────────────────────────────┘
```

服务端职责收窄为**两件事**：转发普通消息（已有）+ 校验并注入 bot 回复（新增约 50 行）。

## 5. 机器人身份模型

### 5.1 定义

bot 是一种**虚拟成员**，不持有 terminal token、不走 WS auth、不出现在真人在线 roster 里。身份由**服务端权威登记**，避免任意客户端冒充 bot。

```ts
interface BotDef {
  id: string;           // "bot_assistant"
  name: string;         // @mention 用名，如 "助手"
  systemPrompt: string; // 人设/约束（单一真源，保证不同客户端行为一致）
  tools: string[];      // 该 bot 允许的工具 id 列表
}
```

> **不设 avatar 字段**。服务端 `sanitizeAvatar` 只认 `CHAT_AVATAR_IDS` 白名单、客户端 `kChatAvatarAssets` 也只认同一批 id，塞 `avatar:"bot"` 会被打回空串落到「名字首字」头像。bot 头像改为**按 `isBot` 专用渲染**（§10.2），不扩白名单、不多一次发布。

### 5.2 名册下发与注册

- **单一真源在服务端**：bot 的 name/systemPrompt/tools 存服务端，客户端拉取后本地执行。这样无论谁的客户端触发，bot 表现一致。
- **下发**：`ready` 帧附带 `bots: BotDef[]`；P1 再补独立 `bots` 帧供热刷新。客户端缓存用于：① 检测 @mention；② 输入框 `@` 自动补全；③ 执行时取 tools/prompt。需要给 `ChatService` 加一个只读 `bots` getter。
- **P0（单 bot）**：`wrangler.toml` 的 `[vars]` 加一条 `BOT_DEFS`（JSON 字符串），同时给 `server/src/shared.ts` 的 `Env` 接口补 `BOT_DEFS?: string` 字段。
- **P1（多 bot）**：新增 D1 表：

```sql
CREATE TABLE IF NOT EXISTS bots (
  id TEXT PRIMARY KEY,          -- "bot_<slug>"
  name TEXT NOT NULL,           -- @mention 名
  system_prompt TEXT NOT NULL DEFAULT '',
  tools TEXT NOT NULL,          -- JSON array of tool ids
  enabled INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL
);
```

- 管理端点（P1）：`POST/PUT/DELETE /admin/api/bots[/:id]`，复用 `server/src/index.ts` 里已有的 `requireAdmin` 门禁。

## 6. @Mention 检测与指令提取（客户端）

### 6.1 检测

`ChatService.sendText` 现在返回 `void`，拿不到服务端 seq（seq 只在广播回来后才有）。改法是**让它返回本地消息 id**（新增返回值，现有调用方不受影响）：

```dart
String? sendText(String text) {
  // ...原有逻辑
  _sendRaw({'type': 'message', 'text': value, 'id': id});
  _maybeTriggerBots(value, id);   // 不 await，不阻塞输入
  return id;
}
```

```dart
void _maybeTriggerBots(String text, String sentId) {
  for (final bot in _bots) {                       // 服务端下发的名册
    final m = RegExp('@${RegExp.escape(bot.name)}\\s*(.*)').firstMatch(text);
    if (m == null) continue;
    final instruction = m.group(1)?.trim() ?? '';
    if (instruction.isEmpty) continue;
    unawaited(BotRunner(...).run(bot, instruction, replyToId: sentId));
  }
}
```

- 只处理自己发出的消息（谁的客户端谁负责），避免多客户端重复处理同一条。
- 协议上用 `replyToId` 而不是 seq：本地 id 由服务端原样用作消息 id（`room.ts` 的 `message` 分支已如此），服务端按 id 一定查得到，不存在「等 seq 回来」的竞态。
- 命中后本地先插一条「思考中」占位（见 §10.1），不阻塞输入。

### 6.2 触发前置条件

BotRunner 启动前必须 `AppConfig.instance.readLlmConfig()` 有值且 `isConfigured`。未配置时**不发请求**，直接提示「未配置大模型，无法使用机器人」——不要让它静默失败。

### 6.3 输入辅助

- 输入框 `@` 触发补全：候选 = 在线真人 + bot 名册。
- 渲染时把 `@botname` 高亮为特殊样式。

## 7. LLM Tool-Calling 循环

### 7.1 function calling 是什么（同一接口的一个字段）

不是新服务、不是新模型。就是往现在这个 `/chat/completions` 请求里多塞一个 `tools` 字段；模型若要用工具，会返回结构化的 `tool_calls` 而不是纯文本。

```jsonc
// 请求：比现有 complete() 多一个 tools 数组
{
  "model": "deepseek-chat",
  "messages": [
    { "role": "system", "content": "<bot systemPrompt + 工具说明>" },
    { "role": "user",   "content": "总结今天聊了什么" }
  ],
  "tools": [
    { "type": "function", "function": {
        "name": "list_messages",
        "description": "获取最近已加载的聊天记录",
        "parameters": { "type":"object","properties":{
          "limit":{"type":"integer","description":"条数，最大50"} } } } }
  ],
  "tool_choice": "auto"
}
```

```jsonc
// 响应：模型“点菜”要调工具（finish_reason: "tool_calls"）
{ "choices": [{ "message": {
    "role": "assistant", "content": null,
    "tool_calls": [ { "id":"call_abc", "type":"function",
        "function": { "name":"list_messages", "arguments":"{\"limit\":50}" } } ]
}, "finish_reason":"tool_calls" }] }
```

```jsonc
// 把工具结果喂回去再请求一次，直到拿到纯文本
{ "messages": [ ...,
  { "role":"assistant", "content":null, "tool_calls":[...] },
  { "role":"tool", "tool_call_id":"call_abc", "content":"<42条消息的JSON>" } ] }
```

### 7.2 扩展 LlmService（Dart）

新增方法与消息模型，与现有 `complete()` 并存（旧调用方不受影响）：

```dart
class LlmToolCall {
  final String id;
  final String name;
  final Map<String, dynamic> args;   // arguments 是 JSON 字符串，这里已解析
}

class LlmTurnResult {
  final String? content;             // 纯文本回答，可能为 null
  final List<LlmToolCall> toolCalls; // 要调用的工具，可能为空
}

Future<LlmTurnResult> completeWithTools({
  required LlmConfig config,
  required List<Map<String, dynamic>> messages, // 支持 role=tool / tool_call_id / tool_calls
  required List<Map<String, dynamic>> tools,
  int maxTokens = 700,
  double temperature = 0.2,
  Duration timeout = const Duration(seconds: 25),
});
```

实现要点：

- **不能复用** `complete()`：它的入参是 `List<Map<String,String>>`，表达不了 `tool_calls` 与 `role:"tool"`。
- **不能沿用「空 content 就抛异常」**：`complete()` 里那段判断对 tool_calls 响应会误报。新方法里 `content` 为空但 `tool_calls` 非空是**正常分支**。
- 解析 `finish_reason`：`stop` 取 `content`；`tool_calls` 取 `tool_calls`；两者都没有才算失败。
- `arguments` 可能不是合法 JSON（小模型常见），解析失败时按 `{}` 处理并把原文作为 tool 结果回喂，让模型自我纠正。

### 7.3 循环控制（客户端 BotRunner）

```dart
Future<String> _loop(BotDef bot, List<Map<String, dynamic>> msgs) async {
  for (var i = 0; i < 3; i++) {
    final r = await _llm.completeWithTools(
      config: _cfg, messages: msgs, tools: _toolsFor(bot.tools));
    if (r.toolCalls.isEmpty) return (r.content ?? '').trim();
    msgs.add(_assistantToolCalls(r.toolCalls));
    for (final tc in r.toolCalls) {
      msgs.add(_toolResult(tc.id, await _executeTool(tc.name, tc.args, bot)));
    }
  }
  return '（工具调用次数过多，请换种问法）';
}
```

### 7.4 时间预算

现有 `LlmService` 默认单请求超时 40s，若照搬「最多 5 轮」最坏要 3 分钟，占位会一直转。P0 固定预算：

| 项 | 值 | 说明 |
|---|---|---|
| 单请求超时 | 25s | 传进 `completeWithTools` 的 `timeout` |
| 最大工具轮数 | 3 | 超过直接返回兜底文案 |
| 整体超时 | 75s | 从触发到 `bot_response` 发出，`Future.timeout` 兜底 |
| 并发 | 每客户端同时最多 1 个 bot 任务 | 第二次触发排队或提示「上一条还在处理」 |

超时后：移除占位，用 `showAppError` 轻提示，不往群里发错误消息。

## 8. 工具注册与实现（客户端执行）

### 8.1 工具接口

```dart
abstract class BotTool {
  String get name;                     // LLM 看到的函数名
  String get description;
  Map<String, dynamic> get parameters; // JSON Schema
  Future<String> execute(Map<String, dynamic> args, ChatService svc);
}
```

### 8.2 P0 内置工具

| id | 说明 | 数据来源（客户端） |
|---|---|---|
| `list_messages` | 返回最近 N 条已加载聊天（作者/时间/文本） | `ChatService.messages` |
| `list_members` | 返回当前在线真人名单 | `ChatService.members` |

P0 只做**只读**工具，不执行副作用。写操作（代发、改设置）与外部 `http_fetch` 放 P1，并沿用 `doc/automation-task-api.md` 的权限/SSRF 约束。

### 8.3 工具视野限制（必须在 prompt 里声明）

服务端 `ready` 只回最近 `PAGE_LIMIT`（50）条，`list_messages` 读的就是这个已加载窗口。因此：

- 工具返回体里带 `loadedCount` 与 `hasMore`，让模型知道「更早的记录没加载」；
- system prompt 固定加一句：*「你只能看到客户端已加载的最近消息，如果用户问的时间范围超出窗口，请直接说明看不全，不要编造。」*
- 不做客户端自动翻页补全（会把时间和 token 都拉长），P1 再考虑。

### 8.4 约束

- bot 只能调用名册里声明的 `tools[]`，不在列表里的工具名直接返回错误字符串，不执行。
- 工具执行失败：把错误字符串作为 tool result 喂回 LLM，由它决定怎么对用户表述。

## 9. 帧协议变更

### 9.1 客户端 → 服务端（新增 `bot_response`）

```jsonc
{ "type": "bot_response", "botId": "bot_assistant", "replyToId": "<触发消息的本地/服务端 id>", "text": "今天共42条……" }
```

### 9.2 服务端校验后广播（复用 message 帧 + 新 kind）

```jsonc
{ "type": "message", "message": {
    "id": "bm_bot_assistant_<replyToId>", "seq": 1235, "kind": "bot",
    "from": { "id": "bot_assistant", "name": "助手", "avatar": "", "isBot": true },
    "text": "今天共有 42 条消息，主要讨论了……", "createdAt": 1701700000000 } }
```

> 复用 message 帧 + 新 `kind`，客户端的消息流、历史翻页、已读游标全部自动兼容。

### 9.3 服务端改动（`room.ts` 约 +50L）

**(a) 类型与白名单补 `bot`（关键，漏了会静默降级）**

```ts
interface ChatMember { id: string; name: string; avatar: string; isBot?: boolean; }
interface ChatMessage { /* ... */ kind: 'text' | 'file' | 'system' | 'bot'; }
```

```ts
// rowToMessage：初版只认 file/system，其余一律归 text
const kind =
  row.kind === 'file' || row.kind === 'system' || row.kind === 'bot'
    ? row.kind
    : 'text';
// 存储层不存 isBot，按 kind 反推
from: { id: row.sender_id, name: row.sender_name, avatar: row.sender_avatar, isBot: kind === 'bot' },
```

> 只改 Dart 不改这里的话：bot 消息**实时广播时正常，重连 / 翻历史时退化成普通成员文本**。

**(b) `bot_response` 处理**

```ts
if (type === 'bot_response') {
  const bot = this.botDefs().find((b) => b.id === payload['botId']);
  if (!bot) return this.send(ws, { type: 'error', code: 'bot', message: '未知 bot' });

  const replyToId = typeof payload['replyToId'] === 'string' ? payload['replyToId'] : '';
  const trigger = this.findMessage(replyToId);
  // 三重校验：消息存在、是本人发的、正文确实 @ 了这个 bot
  if (!trigger || trigger.from.id !== member.id || !trigger.text.includes('@' + bot.name)) {
    return this.send(ws, { type: 'error', code: 'bot', message: '无效的触发消息' });
  }

  const text = String(payload['text'] ?? '').trim().slice(0, MAX_TEXT_LENGTH);
  if (!text) return;

  // 幂等：同一 (bot, 触发消息) 只会落一条；多端重复提交自然收敛
  const id = `bm_${bot.id}_${replyToId}`;
  const existed = this.findMessage(id);
  if (existed) return;

  const room = await this.roomName();
  const saved = this.insertMessage({
    id, kind: 'bot', text, createdAt: Date.now(),
    from: { id: bot.id, name: bot.name, avatar: '', isBot: true },
  } as ChatMessage, room);
  this.broadcast({ type: 'message', message: saved });
  return;
}
```

> 关键：**任意已认证客户端都能提交 `bot_response`，但服务端只认「已注册 bot + 本人发的 + 确实 @ 了它」**。这防冒充、防刷屏；`replyToId` 决定的消息 id 再给出天然幂等。

**(c) 其他小改动**

- 新增私有 `botDefs()`：解析 `env.BOT_DEFS`（P0）或查 D1（P1），解析失败返回空数组并 `console.warn`，不影响聊天主流程。
- `ready` 帧加 `bots: this.botDefs()`。
- `handleRecall` 加一条：`kind === 'bot'` 直接回 `code:'recall'`「机器人消息不能撤回」，避免走到后面的 2 分钟判定（`from.id !== member.id` 本来也会拦，显式拦更清楚）。
- bot 不写入 `members_seen`、不参与 `readStatus` 名单（它不是真人在线成员）。

### 9.4 模型扩展（Dart）

```dart
enum ChatMessageKind { text, file, system, bot }

class ChatMember {
  final bool isBot;   // 默认 false；tryParse 读 map['isBot'] == true
}
```

- `ChatMessage.tryParse` 的 kind 分支补 `'bot' => ChatMessageKind.bot`。
- `startsNewChatGroup` 无需改：bot 的 `from.id` 恒定，连续回复会自动并块（若希望每条独立成块，在函数里加 `previous.kind == ChatMessageKind.bot` 判断）。
- `ChatService._handleServerError` 增加 `code == 'bot'` 分支，走一次性 toast（同 `recall` 的处理方式），不要污染连接状态。

## 10. 客户端渲染与异步体验

### 10.1 占位

- 触发后本地插一条临时 bot 消息「正在思考…」（`from.id = botId`，带 `localTriggerId`）。
- 收到 `kind == 'bot'` 且 id 前缀为 `bm_<botId>_<本地触发 id>` 的广播时移除占位，真实消息走正常渲染。
- 兜底：整体超时 / 失败一律移除占位，不留在列表里。

### 10.2 气泡差异

| 维度 | 普通消息 | Bot 消息 |
|---|---|---|
| 对齐 | self=右, other=左 | 始终左 |
| 头像 | `NameAvatar`（预设/首字） | `isBot` 走专用图标（机器人类图标），不吃 `kChatAvatarAssets` |
| 名字 | 成员名 | 名字旁加 `bot` badge |
| 气泡色 | `surfaceContainerHigh` | 浅蓝/浅紫（走 design token） |
| 长按 | 撤回/复制 | 复制/引用提问（**不可撤回**，非本人） |

### 10.3 失败

- LLM 报错、超时、未配置：移除占位 + `showAppError`，仅本地可见。
- 服务端返回 `error.code == 'bot'`（校验没过）：同上，并把原因写进 `AppLogger.warn`，不要静默。

### 10.4 旧客户端兼容

旧版本 `ChatMessage.tryParse` 不认 `kind:'bot'` 会落到 `text`，`isBot` 缺省 false → 显示成普通成员消息，不崩溃、不报错。可接受，无需做版本协商。

## 11. 隐私与数据边界（初版遗漏）

bot 的 LLM 调用**跑在触发者本机、用触发者自己的 API Key**，因此：

- 每次触发，会把「指令 + 最近 N 条聊天原文（默认 20 条）」发给触发者配置的第三方模型服务。**聊天内容会离开本机的聊天服务器**。
- bot 的回复会广播给全房，等于把模型输出公开。模型返回的内容里若回显了上下文片段，所有人可见。
- 处理方式：
  1. 首次使用 bot 前弹一次确认（`showAppConfirm`），文案写清上述两点；
  2. 聊天页设置里给一个「允许机器人读取群聊上下文」开关，关掉后 bot 只能看到用户这一条指令；
  3. `AppLogger` 只记「触发/失败/耗时」，**不记 prompt 与聊天原文**。

## 12. 部署与配置

### 12.1 服务端

- 改 `server/src/room.ts`、`server/src/shared.ts`、`wrangler.toml`（`[vars] BOT_DEFS`）。
- 校验：`npm run typecheck`；部署：`npm run deploy`。
- P0 **不涉及 D1 迁移**（bot 名册在 vars 里）。P1 才加 `migrations/0004_bots.sql`，届时注意先 `npm run db:migrate:remote` 再 `deploy`。

### 12.2 客户端

- 仓库只有 `windows/` 目标，`chat_service.dart` 用的是 `dart:io` 的 `WebSocket` / `File`，**没有 web 目标、也不能靠 `flutter build web` 发版**。
- 按现有流程产出 `dist/DoBuilder-release.zip`（见 `构建与发布流程统一方案.md`），随包发布。
- 改完跑 `./tool/check.ps1`（format + analyze + test）。

### 12.3 上线顺序

1. **先服务端**：服务端必须先能持久化并还原 `kind:'bot'`（§9.3a），否则客户端一重连就丢 kind。旧客户端此时看到 bot 消息按普通文本显示，无害。
2. **再客户端**：出 Windows 包分发。

## 13. 分阶段交付

| 阶段 | 内容 | 改动面 |
|---|---|---|
| **P0 MVP** | 客户端 BotRunner + `LlmService.completeWithTools()` + @mention 检测 + `bot_response`(replyToId) 帧 + 服务端校验/幂等注入 + bot 气泡渲染 + 2 个只读工具 + 隐私确认 | 客户端：`llm_service.dart` 约 +110L、新 `chat_bot_runner.dart` 约 +150L、`chat_models.dart` +10L、`chat_service.dart` +40L、`chat_page.dart` +60L；服务端：`room.ts` 约 +50L、`shared.ts` +3L、`wrangler.toml` +2L |
| **P1** | 多 bot + D1 `bots` 表 + admin CRUD + 写操作工具（代发/http_fetch，带权限/SSRF）+ 流式打字机（分片帧）+ bot 名册热刷新 | +migrations、+admin endpoints、+chunk 帧 |
| **P2** | 服务端/独立 Worker 常驻 bot（离线可响应、定时/webhook 触发）+ 上下文窗口优化 | 新 Bot Worker，走已有 `POST /broadcast` 注入 |

### 测试影响（新增，初版未评估）

- `test/chat_models_test.dart`：补 `kind:'bot'` 与 `isBot` 的解析用例、`startsNewChatGroup` 对 bot 消息的行为。
- 新增 `test/chat_bot_runner_test.dart`（若可脱离 Widget 测试）：@mention 正则、工具名白名单过滤、循环上限与超时兜底；可注入假 `LlmService`。
- 服务端目前**没有测试框架**（`server/package.json` 只有 `typecheck`），P0 靠 `typecheck` + 手测，不新增框架。

## 14. 风险与约束

- **身份冒充**：服务端是 bot 身份的唯一权威；客户端提交必须过「bot 已注册 + 本人发的触发消息 + 正文含 @」三重校验。
- **触发者须保持聊天页打开**：`ChatService` 由 `chat_page` 持有并在 `dispose` 时销毁，离开页面即断线，BotRunner 跟着失效。切走后台不做保活，接受这个限制。
- **重复触发**：只让发出该 @ 消息的客户端处理（§6.1），服务端再加确定性消息 id 兜底（§9.3b）。
- **maxIterations / 超时**：见 §7.4，防止模型陷入无效工具循环时一直转。
- **Token 成本**：每次触发 2-3 次 LLM 请求；同一客户端对同一 bot 建议 30s 内只处理一次。
- **工具视野不全**：只能看已加载的 50 条，已在 prompt 里显式声明（§8.3）。
- **数据外发**：见 §11，必须在 UI 层显式告知。
- **`LlmService` 现状限制**：现有 `complete()` 无法表达 `tool_calls` / `role:"tool"`，且空 content 会抛异常，必须新增方法，不要试图改造旧方法。

## 15. 待拍板问题

初版 5 个问题里，1 / 3 / 4 / 5 已按代码约束定稿：

| 问题 | 结论 |
|---|---|
| bot 名册放哪 | P0 用 `wrangler.toml` `[vars] BOT_DEFS`（无 D1 迁移）；P1 再上 `bots` 表 |
| 谁能提交 bot_response | P0：**仅触发消息的作者本人**（服务端校验 `from.id`），比「任何已认证成员」更省事也更安全 |
| 上下文窗口 | 最近 20-30 条 + 当前指令，并声明「只能看到已加载窗口」 |
| 工具集范围 | P0 只读，确认 |

仍需你拍板的两项：

1. **隐私确认的强制度**：首次使用弹一次确认即可（推荐），还是每次触发都提示 / 直接由「允许读取上下文」开关控制？
2. **触发节流阈值**：每客户端每 bot 30s 一次是否合适？房间低活跃，也可先不节流、观察日志再定。

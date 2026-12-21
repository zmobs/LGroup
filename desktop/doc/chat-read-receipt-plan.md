# 终端聊天室「消息已读回执」实施方案

状态：方案（未开工）。落地前先读 `server/src/room.ts`、`lib/services/chat/chat_service.dart`、`lib/models/chat_models.dart`、`lib/screens/chat_page.dart`，行号以本文为准，若代码已变以最新为准。

> 术语：「终端聊天室」指同一个人名下多台终端之间的通讯通道（界面叫「云端聊天室」），单人自用，不是面向多用户的社交群聊。

## 1. 目标与口径

发送消息后，发送者能看到「谁读了这条消息 / 几个人已读」，并可点开查看已读名单。分两级口径：

- **已读名单**：谁把读游标推到了这条消息之后 → 服务端持久化，天然支持「读过又离开」的人。P0 即可做到。
- **未读名单**：需要一个「应该收到的人」全集作分母。当前房间是开放加入模型、客户端固定单房间（`chat_models.dart:14` `kChatDefaultRoom='lobby'`），服务端 `members()` 只含**当前在线连接**（`room.ts:596-605`），没有固定名册。因此：
  - P0：未读只在「当前在线成员」里估算（够用、零额外基础）。
  - P1：新增持久「进过房间的人」名册，做钉钉式「已读 X / 未读 Y」全集。

## 2. 现状结论（地基已具备）

- 消息有稳定 `id` + 单调自增 `seq`：`room.ts:20-35`、`room.ts:364`（`AUTOINCREMENT`）、`insertMessage` 返回带 seq 版本 `room.ts:431-455`。→ 判断「成员 U 是否读过消息 M」退化为 `U.last_seq >= M.seq`，无需按条存读者集合。
- 在线成员集合与进出广播已存在：`members()` `room.ts:596-605`，`members` 帧在 `handleAuth`/`announceSystem` 广播 `room.ts:193/565`。
- 「加一种帧 → 写 SQL → 广播」有成熟范式：`recall`（`room.ts:220` 派发、`room.ts:248-314` 处理）。`read` 照抄即可。
- 客户端已具备渲染/游标基础：`ChatMessage.seq` `chat_models.dart:252/276/292`；seq 游标翻页 `chat_service.dart:218-240`；贴底/上翻的「本地未读数」判定 `chat_page.dart:380-413/432-458`——这正是「已读=真正看到」该取的时刻。

## 3. 帧协议

### 3.1 客户端 → 服务端（新增 `read`）

```jsonc
{ "type": "read", "lastSeq": 1234 }   // 声明已读到 seq=1234（高水位、单调）
```

- 只在 `lastSeq` **前进**时发；进房间贴底、手动回到底部、滚到某处可见时触发（见 §5.2）。
- 复用现有认证前提：非 `auth` 帧都先过 `member = this.memberOf(ws)` 校验（`room.ts:138-142`），`read` 归到该分支之后。

### 3.2 服务端 → 客户端（广播 `read`）

```jsonc
{ "type": "read", "readerId": "<terminalId>", "lastSeq": 1234 }
```

- 仅当服务端确认游标**确实前进**后才广播（去抖，避免刷屏）。
- P0 广播给全房即可（`broadcast(payload, except=发起ws)`，`room.ts:615-627`），各端更新 `readerId→lastSeq` 缓存，发送者据此算自己的消息「已读 n」。

### 3.3 P1 扩展帧（可选，详情/离线准确性）

```jsonc
// 详情浮层「查看谁已读」按需拉全量（含已离开的人）
{ "type": "readStatus", "seq": 1234 }
{ "type": "readStatus", "seq": 1234, "readers": ["term_a","term_c"] }

// 重连回填：ready 载荷追加各成员游标，离线期间的已读也能补上
{ "type": "ready", ..., "readCursors": [ { "memberId": "term_a", "lastSeq": 1200 } ] }
```

- 说明：详情名单既可用「客户端缓存的游标表」纯前端算（P0 已够），也可用 `readStatus` 拉服务端全量（覆盖「本端当时离线、错过了广播」的情形）。二者择一或组合，P1 再定。

## 4. 存储与 SQL

全部落在**房间 DO 自己的 `state.storage.sql`**（非 D1 `env.DB`），与 `messages` 同库。DO 按房间隔离，一人一行，量极小。

`ensureSchema()`（`room.ts:360-385`）内新增：

```sql
CREATE TABLE IF NOT EXISTS reads (
  member_id  TEXT PRIMARY KEY,   -- = terminalId
  last_seq   INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
```

`read` 帧处理（只前进、前进才广播）：

```sql
-- 读当前
SELECT last_seq FROM reads WHERE member_id = ?;
-- 若 new > old 或无行：
INSERT INTO reads(member_id, last_seq, updated_at) VALUES (?, ?, ?)
  ON CONFLICT(member_id) DO UPDATE
    SET last_seq = excluded.last_seq, updated_at = excluded.updated_at;
```

`readStatus` 拉取（P1）：

```sql
SELECT member_id FROM reads WHERE last_seq >= ?;
```

P1「未读分母」名册（同处 `ensureSchema()`）：

```sql
CREATE TABLE IF NOT EXISTS members_seen (
  member_id  TEXT PRIMARY KEY,
  name       TEXT NOT NULL,
  avatar     TEXT NOT NULL DEFAULT '',
  first_seen INTEGER NOT NULL,
  last_seen  INTEGER NOT NULL
);
```

## 5. 改动点（file:line）

### 5.1 服务端 `server/src/room.ts`

- **新增表**：`ensureSchema()` `room.ts:360-385` 末尾追加 `reads`（§4）。
- **派发新帧**：`webSocketMessage` 内，在 `recall` 分支 `room.ts:220-222` 同级加 `if (type === 'read') { await this.handleRead(ws, member, payload['lastSeq']); return; }`（此处 `member` 已由 `room.ts:138-142` 保证非空）。
- **新增 `handleRead(ws, member, rawLastSeq)`**：仿 `handleRecall` `room.ts:248-314` 形状——解析 `lastSeq`（数值、`Number.isFinite`、向下取整、非负）；查当前 `reads.last_seq`；**仅当前进**时 upsert，然后 `this.broadcast({ type:'read', readerId: member.id, lastSeq }, ws)`。无前进直接 return，不广播。
- **（P1）`readStatus` 分支 + handler**：`SELECT member_id FROM reads WHERE last_seq >= ?` → `this.send(ws, {type:'readStatus', seq, readers})`。
- **（P1）名册写入**：`handleAuth` 成功后（`room.ts:526-536` 附近）与 `rename`/`avatar` 处 upsert `members_seen`（name/avatar/last_seen）；未读 = `members_seen` − `reads(>=seq)` − 自己。
- **（P1）ready 回填**：`ready` 载荷 `room.ts:540-548` 追加 `readCursors`（`SELECT member_id, last_seq FROM reads`，可按在线过滤）。

### 5.2 客户端 `lib/services/chat/chat_service.dart`

- **游标缓存**：字段区 `chat_service.dart:42-56` 附近加 `final Map<String, int> _readCursors = {};` 与 `_lastSentReadSeq`；提供 `List<String> readersFor(int seq)`（`_readCursors` 中 `>= seq` 且 `!= self.id`）与 `int readCountFor(int seq)`。
- **发送已读**：新增 `void markRead(int lastSeq)`，仿 `loadOlder` `chat_service.dart:218-229` + `_sendRaw` `chat_service.dart:626-641`——`isConnected` 且 `lastSeq > _lastSentReadSeq` 才 `_sendRaw({'type':'read','lastSeq':lastSeq})` 并更新 `_lastSentReadSeq`（去抖：仅前进时发）。
- **收帧**：`_handleRaw` switch `chat_service.dart:405-420` 加 `case 'read': _handleRead(map);`；`_handleRead` 写 `_readCursors[readerId] = max(旧, lastSeq)`，节流 `notifyListeners()`。
- **（P1）ready 回填**：`_handleReady` `chat_service.dart:423-457` 读 `readCursors` 播种 `_readCursors`。

### 5.3 客户端触发点 `lib/screens/chat_page.dart`

- **贴底即已读**：`_handleServiceChanged` `chat_page.dart:398-405`，当 `_isAtBottom`（`chat_page.dart:432-439`）且 `delta > 0` 时，取已加载消息里的最大 `seq` 调 `service.markRead(maxSeq)`。
- **回到底部补记**：`_handleScroll` `chat_page.dart:442-458` 与 `_jumpToLatest` `chat_page.dart:503-506` 清未读数处，同样 `markRead(maxSeq)`。
- 计算 `maxSeq`：`messages` 中 `seq != null` 的最大值（pending 无 seq，天然排除）。

### 5.4 客户端渲染 `lib/screens/chat_page.dart`

- **已读角标**：`_buildMessageList` `chat_page.dart:1164-1176` 构造 `_MessageBubble` 时，对 `isSelf && message.seq != null && !message.recalled` 传入 `readers = service.readersFor(message.seq!)`（或 `readCount`）。
- **气泡内显示**：`_MessageBubbleState.build` `chat_page.dart:1499-1607`，在 `Column`（`chat_page.dart:1501`）里、`MouseRegion` 之后追加一行小字：`已读 n`（n>0 才显示）。样式对齐现有 caption 灰字 `chat_page.dart:1522-1525`。
- **（P1）查看谁已读浮层**：`已读 n` 可点击 → `showModalBottomSheet` 列已读/未读名单；名字从 `service.members` + `_readCursors` 解析（离开的用 `readStatus` 拉或 `members_seen`）。
- 边界：`recalled` 走 `_RecalledLine` `chat_page.dart:1612+`，不渲染已读；系统消息不在 own-bubble 分支；自己的游标不计入自己的已读。

### 5.5 测试 `test/support/fake_chat_server.dart` 等

- `_handle` `fake_chat_server.dart:158-235` 加 `read` 分支：记录到新增 `readFrames`（仿 `recallFrames` `fake_chat_server.dart:37`），可选用 `_send` `fake_chat_server.dart:246-252` 回播一条 `{type:'read', readerId, lastSeq}`。
- 新增 `pushRead({readerId, lastSeq})`，仿 `pushRecalled` `fake_chat_server.dart:127-129`。
- `test/chat_service_test.dart`：断言 `markRead` 仅前进时发帧、`readersFor`/`readCountFor` 计数正确。
- `test/chat_page_test.dart`：贴底收新消息后发 `read` 帧；own 气泡显示「已读 n」；上翻不误记已读。

## 6. 分期

### P0（最小可用：在线口径已读可见）
1. 服务端 `reads` 表 + `read` 帧 upsert（只前进）+ 广播（`room.ts`）。
2. 客户端 `markRead` 触发（贴底 / 回底）、`_readCursors` 缓存、`readersFor`。
3. 自己的已确认气泡显示「已读 n」。
4. fake server + 上述测试。
产出：发消息后能看到「当前有几个成员读到」，且因服务端持久，读过又离开的人仍计入「已读」。

### P1（完善）
1. 「查看谁已读」详情浮层（已读名单 + 未读名单）。
2. `members_seen` 名册 → 未读有稳定分母（钉钉式已读/未读全集）。
3. `readStatus` 拉取 / `ready` 回填 `readCursors` → 覆盖「本端离线期间错过广播」的历史已读。
4. 去抖窗口精修、已读隐私开关（可关本端上报）、`reads`/`members_seen` 随保留 alarm（`room.ts:347-358`）prune。

## 7. 上线与回滚

- **无需 D1 迁移**：`reads`（及 `members_seen`）建在 DO 的 `state.storage.sql`（`room.ts:360-385`），不经 `env.DB`。纯新增表，不需要 `npm run db:migrate:remote`，直接部署 Worker 即可；这与「改 D1 表结构要先迁移再部署」的旧坑不同。
- 上线后回读验证：`/health` 200 + 收发一条消息观察 `read` 帧；旧客户端不识别 `read` 帧会走 `_handleRaw` 默认分支被忽略（`chat_service.dart:405-420` 无匹配即 no-op），向后兼容。
- 回滚：回退 `room.ts` 旧版本即可；`reads` 表留着不影响旧逻辑（无人查询）。

## 8. 风险与边界

- **pending / 无 seq 消息**不计已读（`seq` 仅服务端确认后才有，`chat_service.dart:176-186` 乐观插入无 seq）。
- **recalled 墓碑、系统消息**不渲染已读。
- **自读排除**：`readersFor` 去掉 `self.id`。
- **刷屏防护**：两端都「仅前进才发/广播」；服务端广播 `except(发起 ws)`。
- **未读分母**：P1 前只对「当前在线成员」估算，不是完整收件集合——需在文档/交互上避免误导。
- **传输模型**：链路为明文 WSS（无端到端），已读对服务端可见，与现有消息可见性一致；本方案不新增加密假设。
- **DO 休眠**：`read` 处理写 SQL 与 hibernation 兼容（现状 `messages`/`terminals` 同法）。

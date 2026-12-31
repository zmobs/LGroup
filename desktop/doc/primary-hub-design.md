# 主终端中心化（Primary Hub）设计

> 状态：设计稿（2026-12-28 定稿；P0–P4 主体按 `primary-hub-handoff.md` 落地，2026-12-31 起默认 Hub 模式的启动链路与旧云端 Room 路径已收敛：不启动 RemoteBotAgent / 账号聊天连接驱动 / 云端监督器 / 旧 LAN 直连协调器，云端账号/应用市场/插件同步降为可选基础设施且失败不阻塞 Hub）
> 关系：本文修订 [lan-direct-connect.md](./lan-direct-connect.md) 的「LAN 只加速结果回程」边界，并再次修订
> [satellite-runtime-architecture.md](./satellite-runtime-architecture.md) 不变量 5（跨进程通道种类）。
> 术语一律用「主终端 / 分身 / 云端服务器」；「worker」不再单指云端服务，文档中避免使用。

## 0. 一句话

> **主终端就是这套系统的服务器：分身连得上主终端才算在线；智能对话、任务编排、审批、名册与记录全部由主终端本地承接。云端服务器只是跨网中继、加密投递缓存、可选备份、账号/安装/产物/市场等基础设施——它挂不挂，不影响已连接主终端的分身和对话。**

## 1. 背景与问题定义

### 1.1 现状为什么不行

当前「智能对话 / 分身任务」的**智能与执行**已经在主终端，但**协调面**在云端 Room DO：

| 能力 | 现在在哪 | 证据 |
| --- | --- | --- |
| LLM 调用、system prompt、记忆、工具循环、审批复核 | 主终端直接调模型 API | `app_kit/lib/services/llm/llm_service.dart`（HTTP 直连 `/chat/completions`）、`chat_bot_runner.dart`、`remote_bot_agent.dart` |
| 消息收发与落库、topic、已读 | 云端 Room DO（`messages` / `topics`） | `lg-server/src/room_schema.ts`、`room.ts` |
| 分身名册、能力清单、审批模式 | 云端 `device_bots` | `room_schema.ts` |
| 任务与多步 run 簿记、审批 | 云端 `bot_tasks` / `agent_runs` / `agent_steps`、`handleBotAgentStep` | `room.ts` |
| 控制权租约 | 云端 `control_lease` | `room_schema.ts` |
| 附件 | 云端 R2 `FILES` 桶（`/files` 上传、`/files/<user>/<room>/<id>` 读取） | `lg-server/src/index.ts` |
| 局域网直连 | 只做「步骤结果回主终端」加速；派发、审批、票据仍依赖云端 | `lan_direct_coordinator.dart` 白名单只收 `bot_agent_step_result`；worker `cli.dart` 的 `onPeerFrame` 为空；`lan_direct_host.dart` 票据只来自云端 |

因此云端不可达时：`ChatService` 连不上 → `dispatchAgentStep` 直接返回空、`ChatBotRunner.run()` 直接 return、名册与在线状态为空、daemon 没有有效票据 → 即使同网段也什么都做不了。**这不是 LAN 链路问题，是权威位置问题。**

### 1.2 决策

1. **取消「在线 / 离线」以云端为准的口径**：不存在「离线模式」。只存在「设备与主终端之间有没有已鉴权的可用链路」。
2. **主终端唯一权威 / 单写者**：名册、信任、对话、主题、任务、run、审批、确认、附件索引、审计，全部由主终端 Hub 落库并推进状态。
3. **桌面主终端是唯一工作站，其余都是围绕它的客户端 / 执行节点**：手机、分身、其他设备均不是权威，只能连主终端。
4. **Hub 是主终端上的独立本地服务（daemon）**：与本地分身 daemon 同一生命周期模型——脚本安装、登录自启、独立更新与重启；桌面 UI 只是它的客户端，关窗不影响 Hub 在线。
5. **云端服务器降级为可选基础设施**：
   - 跨网中继（主终端与客户端不在同一局域网时的纯转发管道，不落库、不解析业务帧）；
   - 大文件跨网投递缓存（R2 临时加密暂存，非存储权威，TTL 清理）与可选加密备份（默认关闭，仅 `hub.db`，不含附件；见 §5.2 / §7.6）；
   - 账号、终端名额、安装配对入口、产物/应用/插件分发、市场、管理台等既有服务；
   - **不保留**旧 Room 协议 / 旧客户端的兼容层（2026-12-28 拍板，见 §8.2）。

## 2. 术语与状态口径

| 术语 | 定义 |
| --- | --- |
| 主终端（Primary） | 运行本地 Hub daemon 的桌面工作站；同一账号下唯一 Host。 |
| Hub | 主终端上的独立本地服务（daemon）：对话存储、名册、任务引擎、审批、LLM 编排、附件仓、传输接入、备份。 |
| 分身（Satellite） | `dobuilder-agent` daemon（可带 Flutter UI）；只做执行与状态上报，不持有权威数据。 |
| 客户端（Client） | 连接 Hub 的 UI 实例：桌面 UI、手机端、本机 CLI；只读缓存，不落权威数据。 |
| 链路（Link） | Hub 与某个分身 / 客户端之间的一条已认证全双工会话，传输为 `lan` 或 `relay`。 |
| 在线（Online） | 该设备至少有一条 `ready` 状态的 Link 指向主终端 Hub。**与云端服务器连通性无关。** |
| 云端服务器 | `lg-server`（Cloudflare Worker + Room DO + D1/R2）；仅作为中继、投递缓存、可选备份与既有账号/分发服务。 |

状态判定真值表：

| 云端服务器 | 主终端 ↔ 设备链路 | 结果 |
| --- | --- | --- |
| 不可用 | LAN 直连可用 | **在线，对话与任务全部可用** |
| 不可用 | 无任何链路（含跨网设备） | 未连接（原因：连不上主终端；界面不称「离线」，不进入特殊模式） |
| 可用 | LAN 可用 | 在线；LAN 优先，云端仅做可选备份 |
| 可用 | 仅云端中继可用 | 在线；该链路标记为 `relay` |

硬规则：

- 云端通道的状态只出现在「网络诊断 / 同步状态」里，**不得**参与在线判定、任务派发门禁、审批前置、名册可用性、对话输入框禁用等任何业务判断。
- 现有代码里所有以 `service.isConnected`（云端会话）做业务前置的位置都要改成语义正确的判据：Hub 可用、或目标 peer 的 Link 为 ready。

## 3. 目标架构

### 3.1 进程与拓扑

```
                         主终端工作站（唯一权威）
 ┌──────────────────────────────────────────────────────────────────┐
 │  桌面 UI（Flutter 客户端，可关）      lgctl / CLI 客户端           │
 │         │ 回环控制端点（127.0.0.1 / hub.sock + token 0600）        │
 │         ▼                                                        │
 │  LGroup Hub daemon（独立本地服务，随登录自启，与本地分身同生命周期）│
 │   ├ Hub Room / Storage   ├ Hub Roster        ├ Hub Task Engine   │
 │   ├ Policy / Approval    ├ LLM Orchestrator  ├ Attachment Store  │
 │   ├ HubLink Manager      ├ Relay Connector   ├ Backup (可选)     │
 │   ├ LocalCapabilityBridge ──回环──▶ 桌面 UI 的 PrimaryCtlService  │
 │   └ <数据目录>/hub/{hub.db, attachments/, hub.sock|hub.port}      │
 └───────┬──────────────────────────────────────────┬───────────────┘
         │ LAN WebSocket（双向，端到端加密）          │ 出站 WSS（跨网）
         ▼                                          ▼
  同网段分身 daemon / 手机客户端                云端服务器
  （daemon 监听 48986）                     ├ Relay：转发不透明信封，不落库
         ▲                                  ├ Blob staging：R2 临时加密投递缓存
         └────────── 跨网时经 relay ─────────├ 可选：加密备份（默认关闭，仅 hub.db）
                                            └ 账号 / 安装配对 / 名额 / 产物 / 市场
```

### 3.2 模块边界

逻辑模块落在 `core/hub_core`（纯 Dart，不 import Flutter）+ 独立 daemon 入口；桌面 `app_kit` 只保留客户端适配与 UI 层。

| 模块 | 职责 | 不做什么 |
| --- | --- | --- |
| Hub daemon | 独立进程；承载下述全部核心模块；单实例文件锁；服务安装/自启/更新 | 不依赖桌面 UI 进程存活；不 import Flutter |
| Hub Room / Storage | 消息、主题、已读、附件索引、消息事件广播、历史增量分页 | 不判断云端连接 |
| Hub Roster | 设备/分身定义、能力清单、审批策略、工程映射 | 不把 `online` 作为持久权威字段（在线是运行态，由 Link 派生） |
| Hub Task Engine | run / step / task 生命周期、审批（`task_policy`）、确认、取消、超时、进度卡 | 不依赖云端 `bot_tasks` 表 |
| LLM Orchestrator | `ChatBotRunner` / 记忆 / 工具循环 / `CommandReviewer` / `RemoteBotAgent` 的纯 Dart 实现；直连模型端点 | 不代理到云端服务器；不依赖 Flutter |
| LocalCapabilityBridge | 调桌面 UI 回环控制端点（`PrimaryCtlService`）执行依赖用户解锁态/桌面数据的能力（日记、资料库、提醒、插件等） | 桌面 UI 未运行/未解锁时明确报错，不阻塞其他对话与任务 |
| Attachment Store | 内容寻址本地附件仓 + 分块收发 + R2 临时投递协调 | R2 不可用时不影响同网 LAN 收发 |
| HubLink Manager | 发现、配对信任、握手、链路选择（LAN 优先 / relay 兜底）、重连、对端状态 | 不把连接方向等同权威（主终端仍可主动拨号连 daemon） |
| Relay Connector | 出站连云端中继，收发不透明信封；协调 R2 临时投递凭证 | 不解析/不落库业务帧 |
| Backup（可选） | 加密快照/增量备份推送，恢复由用户发起 | 不参与在线读路径，不阻塞业务写入 |

### 3.3 Hub daemon 的服务形态（2026-12-28 拍板）

- **独立服务，与本地分身 daemon 同一生命周期**：脚本安装、登录自启、守护重启、日志轮转、卸载/升级脚本全部沿用 `lg-agent-worker/agent/deploy/` 的模式；不随桌面窗口启停。
- 平台自启方式与分身一致：Windows 当前用户登录计划任务（**不用 Session 0 服务**：需要访问用户数据目录与 DPAPI；受限机器注册任务被拒时回退到当前用户启动文件夹快捷方式，仍为登录交互会话）、macOS LaunchAgent、Linux `systemd --user`。
- 数据目录 `<数据目录>/hub/`（`hub.db`、`attachments/`、`logs/hub.log`、备份临时文件）；控制端点首期统一为本机回环 TCP `127.0.0.1:0` + `hub.endpoint.json`（原子写，非 Windows 权限 0600，含每次启动随机 token）+ `hub.port`，只接受回环 Host 与 Bearer token。
- **桌面 UI 是客户端**：启动时发现 Hub 未运行则提示并拉起（或引导运行安装脚本）；UI 关闭/崩溃不影响 Hub 与在线状态。
- **客户端持久只读缓存（P5）**：连接正常时把最近主题列表、消息历史（含附件元数据/卡片摘要）、设备/助手名册增量写入 `<数据目录>/hub_client_cache/`；按 `hubId` 哈希命名空间隔离（切换 Hub 不串数据），带 `schema` 版本与 `updatedAt`，写入走跨进程文件锁 + 原子替换，并限制数量/字节上限与 TTL（默认 7 天）。不存令牌、凭据、私钥或模型密钥。Hub 未运行/不可达时聊天页只展示本地缓存并明确标识「只读缓存 / 主终端服务未运行」，禁用发送/派发/确认/撤回/写主题等操作并给出引导；Hub 恢复后自动以权威数据刷新、删除过期缓存。提供 `clearLocalCache()`/`clearAll()` 隐私清理接口（退出/注销可选调用）。
- **不用云端回退**：Hub 不可用时界面提示「主终端服务未运行」，不直连旧 Room。
- Hub 与桌面端 / worker 的协议主版本必须匹配；升级脚本负责重启服务并做 schema 迁移（启动迁移失败则不接收连接，保留旧库备份）。

## 4. 信任与身份

### 4.1 根信任在配对时建立，运行时不需要云端

- 每个终端（主终端 Hub、分身、手机/其他客户端）生成长期**设备密钥对**：签名密钥（Ed25519）与密钥协商密钥（X25519）；私钥存 OS 安全存储/现有凭据仓（AES-GCM，权限 0600）。
- **安装 / 首次配对仍走脚本安装 + 互联网**（2026-12-28 拍板）：沿用当前安装脚本、云端账号/名额与配对码流程，云端只做配对会合（rendezvous）与身份校验。
  1. 安装脚本拉取/安装 Hub 与客户端，生成设备密钥对并登记公钥指纹。
  2. 配对会话交换双方公钥，各自以配对 secret 证明持有并互相确认设备类型/名称/平台。
  3. Hub 写 `trusted_peers`（terminalId ↔ 公钥/指纹 ↔ 设备类型）；客户端持久化 `hubId` + Hub 公钥指纹。
  4. 配对完成后所有链路鉴权只验证本地 pin 住的公钥，**不再需要云端签发 `direct_ticket`**；云端账号/配对服务之后不可用也不影响已配对设备建链。
- 同网段二维码/离线配对作为后续可选项，不阻塞首期。
- **撤销 / 轮换**：Hub 删除 peer pin 即立刻断开并拒连；密钥轮换经旧密钥签名的迁移帧完成；被撤销设备下次连 Hub 时直接拒绝（不依赖云端通知）。

### 4.2 链路握手（LAN 与 relay 同一套）

连接方向保持现状：**daemon 监听 48986，Hub 发现后主动拨入**；跨网场景双方各自出站连云端中继，由云端按 `hubId ↔ peerId` 配对转发。无论谁连谁，鉴权都是双向的：

```
Hub  → Peer : hub_hello  { v, proto, hubId, hubKey, nonceH, ts }
Peer → Hub  : hub_hello  { v, proto, deviceId, keyId, deviceKey, nonceD, ts, profile: {name, platform, kind, version, capabilities, ...} }
Hub  → Peer : hub_auth   { sig = Sign_hub(transcript) }
Peer → Hub  : hub_auth   { sig = Sign_device(transcript) }
Hub  → Peer : hub_ready  { sessionId, hubId, resume: bool, seq, heartbeatSec, negotiated: {...} }
```

- `transcript` 覆盖：协议版本、hubId、deviceId、双方 nonce、时间、连接角色/用途（lan/relay/ui），防重放与串会话。
- 双方各自校验对方公钥等于本地 pin；不匹配直接断开并记录安全日志。
- **载荷加密在 LAN 与 relay 上都强制开启**（2026-12-28 拍板）：每次会话临时 X25519 ECDH + HKDF 派生双向密钥，AEAD（AES-256-GCM 或 ChaCha20-Poly1305）加密所有业务帧；nonce 复用即断开；重连重新协商密钥。云端只看到路由字段（hubId/peerId/sid/加密长度），看不到业务内容。具体密码库选型落地前确认 Dart 可用实现，但**不提供明文开关**。
- 协议协商：`proto` 主版本不一致直接返回 `hub_error{code:'protocol_version'}`；不做跨主版本兼容。

### 4.3 授权边界

| 主体 | 允许做什么 | 禁止做什么 |
| --- | --- | --- |
| 桌面 UI（回环 token）/ 已配对 owner 客户端（手机等） | 读写对话、创建主题、下发任务、审批/确认、管理名册与策略 | 伪造其他终端身份 |
| 分身 daemon | 上报自身状态/能力/工程、接收 `bot_task`、回传 accepted/status/progress/result、发起写确认请求 | 创建/审批任务、改策略、读他人对话、改名册 |
| 桌面 UI 进程（经 LocalCapabilityBridge 被调用） | 在已解锁状态下执行本机数据能力 | 被未配对设备直接调用；未解锁时执行敏感能力 |
| 云端中继 | 按 `hubId`/`peerId` 转发不透明信封 | 解析/修改业务帧、落库消息、裁决状态 |
| 云端投递缓存 / 备份 | 存放端到端加密后的密文块，按 TTL 清理 | 解密、索引内容、作为在线读路径 |

所有校验在主终端重新执行一次（不信任客户端自行声明）：目标能力在分身能力白名单内、平台支持、remote exposure 允许、审批模式匹配。分身侧保留现有二次校验（能力白名单 + remote 暴露面 + 平台）——**双重校验，不因为主终端可信就取消执行端门禁**。

## 5. 本地数据模型（主终端 SQLite）

位置：`<数据目录>/hub/hub.db`（`sqlite3` 包 FFI 直连，单写者同步事务，WAL，定期备份；见 §5.2）。schema 版本同时写 `PRAGMA user_version` 与 `hub_meta.schema_version`，迁移由 `core/hub_core/lib/src/storage/schema.dart` 顺序执行（单事务、失败回滚、拒绝打开更高版本库）。表结构对齐现有 `room_schema.ts` 字段名以减少映射成本，新增 Hub 专有表。

| 表 | 关键字段 | 说明 |
| --- | --- | --- |
| `hub_meta` | `key, value`（schema_version, hub_id, primary_terminal_id, epoch, created_at） | Hub 身份与版本 |
| `trusted_peers` | `peer_id PK, kind(satellite/ui/mobile/cli), name, platform, public_key, key_id, profile_json, paired_at, last_seen_at, revoked_at` | 配对信任根；`profile` 存最近一次握手上报 |
| `devices` | 对应 `device_bots`：`bot_id PK, slot_id, terminal_id UNIQUE, name UNIQUE, platform, kind, version, capabilities_json, write_capabilities_json, capability_specs_json, apps_json, approval_mode, allow_write_auto, allow_medium_auto, runtime_policy_json, dialog_default_engine, last_seen_at, created_at` | 名册与策略；**不存权威 `online` 列**，在线由 Link 运行态派生 |
| `topics` | 与 `room_schema.ts` 的 `topics` 同构（id, name, kind, dialog_mode, instance_id, app_id, action_id, project_id, scope_type, scope_id, app_session_id, invoke_args, status, created_at, last_active_at, archived_at…） | 主题/任务群/分身对话 |
| `topic_terminals` / `topic_app_sessions` / `topic_handoffs` / `topic_name_history` | 同构 | 任务群参与方、应用会话续接、交接 |
| `messages` | `local_seq INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL UNIQUE, room, topic_id, sender_id, sender_name, sender_avatar, kind, text, file_json, meta_json, card_json, progress_json, created_at, updated_at, recalled, recalled_at, rev` | 稳定 `id` 由发送方生成（沿用客户端乐观 ID），Hub 分配 `local_seq`（SQLite 仅允许自增列作主键，故 `local_seq` 为 PK、`id` 为唯一键）；进度卡等更新走同一行 upsert，`rev` 单调自增 |
| `runs` | 对应 `agent_runs`：`run_id PK, bot_id, owner_terminal_id, requester_id, topic_id, trigger_message_id, instruction, project_id, card_message_id, status, created_at, updated_at, expires_at` | 多步执行；终态保留而非删除 |
| `run_steps` | `run_id, step_id, seq, action_id, task_id, status, summary, started_at, updated_at` | 步骤 |
| `tasks` | 对应 `bot_tasks`：`id PK, bot_id, trigger_message_id, requester_id, owner_terminal_id, instruction, action_id, args_json, script, context_json, status, approval, progress, result_message_id, error, created_at, updated_at, expires_at, transport(lan/relay/none), UNIQUE(bot_id, trigger_message_id)` | 结构化任务；`id` 在 Hub 生成后固定，重发不变 |
| `task_events` | `id PK, task_id, seq, kind(dispatched/accepted/status/progress/confirm/cancel/result/timeout), payload_json, created_at` | 追加日志，用于重放、审计、恢复 |
| `confirmations` | `id PK, bot_id, task_id, confirm_id, action_label, target, requester, status(pending/approved/denied/expired), created_at, resolved_at, resolved_by` | 写确认；卡片消息与状态关联 |
| `attachments` | `id PK, sha256, size, mime, name, local_path, state(local/uploading/failed), source, created_at, last_used_at` | 索引；字节在 `<数据目录>/hub/attachments/<sha256[0:2]>/<sha256>`，内容寻址去重 |
| `command_dedupe` | `principal_id, req_id, result_json, created_at` | 幂等命令缓存（重试不重复产生副作用），按 TTL 清理 |
| `backup_outbox`（可选） | `id AUTOINCREMENT, entity, entity_id, op, rev, payload_json, created_at, attempts, next_attempt_at` | 仅备份/副本同步开启时使用；与业务写入同事务追加 |
| `backup_state`（可选） | `key, value`（cloud_cursor, last_push_at…） | 备份同步进度 |

约束与不变量：

- **单写者**：只有 Hub daemon 写 `hub.db`；UI/分身/客户端只能发命令帧，Hub 在事务里落库后再广播/回帧。
- **IDs 稳定**：`msg_/topic_/run_/step_/task_/cf_/att_` 等继续沿用现有格式；消息、任务、步骤 ID 生成后终身不变。
- **顺序**：`messages.local_seq` 是 Hub 内全序，兼作历史分页、重连补拉与已读水位；`task_events.seq` 为每任务局部序。
- **恢复语义**：Hub 启动时把 `runs` 中非终态 run、`tasks` 中已派发未终态 task 标记为待核对：peer 重连后按 `taskId` 重发；peer 未连且超时则按超时收敛，不假定云端会补发。
- 敏感字段（token、设备私钥）不入 `hub.db` 明文，沿用现有凭据仓。

### 5.2 消息与附件的存放（跨网场景）——已拍板方案 A

> 2026-12-28 拍板：采用方案 A（Hub 权威 + 云端不存消息 + R2 仅作临时加密投递箱 + 可选加密备份）。备选 B/C 不再采用。

硬前提：

1. 在线 = 连得上 Hub，因此**一切在线可读的数据必须由 Hub 在本地给出**，不能以云端为读路径。
2. 云端服务器可能不可用，同网 LAN 必须闭环。
3. 手机 / 分身外网（不同局域网）也要收发消息与附件，它们只能经云端中继或中转缓存到达 Hub。

**方案 A：Hub 权威 + 云端不存消息 + R2 仅作临时加密投递箱**

1. **文本与元数据只存 Hub（`hub.db`）**。任何端（桌面 UI、手机、分身、CLI）发的消息都必须先到 Hub 落库；Hub 再广播给其他在线端。中继只转发、不落库、不设云端「离线消息箱」：不在线的端重连后按 `local_seq` 游标向 Hub 补拉；接收方暂时离线时由 Hub 的消息历史/任务状态承担。
2. **附件主副本只存 Hub 内容寻址仓** `<数据目录>/hub/attachments/<sha256[0:2]>/<sha256>`，`attachments` 表是索引。消息只引用 `attachmentId`（`ChatFile` 的 `url` 不再指向云端 `/files/...`）。清空任何云端数据都不会让历史消息的附件失效。
3. **上传（发送端 → Hub）**：同网走 LAN 分块；跨网小文件走 relay 分块；跨网大文件走 R2 临时暂存——发送端在客户端侧加密后上传（Hub 生成短时一次性授权，R2 只见密文），Hub 取回解密校验后写入本地仓并删除暂存对象。
4. **下载（Hub → 接收端）**：同网走 LAN 分块；跨网小文件走 relay 分块；跨网大文件由 Hub 将密文临时上传 R2 并给接收端短时一次性授权，接收端下载解密，对象按 TTL 与确认回执清理。R2 只是投递缓存，**Hub 上没有的附件不会因 R2 有而“存在”**。
5. **客户端本地（桌面/手机/分身 UI）只做展示缓存与发送失败重试**，不是权威存储，不参与冲突裁决；桌面 Hub 客户端已按 P5 落地持久只读缓存（`<数据目录>/hub_client_cache/`，按 hubId 隔离，未连接时只读浏览旧消息/主题并禁写，见 §3.3），仍不参与权威写入，手机/分身 UI 后续可复用同一口径。
6. **端之间不直连**：同一账号多台客户端都只跟 Hub 同步，不存在客户端↔客户端直传或云端的第二写者。
7. **跨网通道的硬依赖**：跨网必须经云端中继（或未来其他可达通道）；Hub 所在工作站完全断公网时，只有同网设备可用——这符合「连得上主终端才在线」。移动终端（手机等）连上中继后即可经 Hub 查看消息、发消息、补拉历史，存储与权威仍在 Hub（详见 §7.5）。
8. **云端备份（可选，默认关闭）**：手动开启后 Hub 把 `hub.db` 的加密增量备份（逻辑行密文）上传 R2，用于换机/容灾恢复，不参与实时读写；首期只备份 `hub.db`，不备份附件；保留期限可配置，后续按需调整。

各类数据放在哪：

| 数据 | 权威位置 | 其他位置 | 云端角色 |
| --- | --- | --- | --- |
| 消息、主题、已读、名册、任务、run、审批、确认、附件索引 | 主终端 `hub.db` | 客户端只读缓存（可选） | 无（或可选加密备份，不参与读路径） |
| 附件字节 | 主终端 `hub/attachments/` | 收发双方本地缓存；跨网大文件在 R2 临时加密暂存（TTL） | 临时投递缓存，非存储权威 |
| 设备私钥 / 凭据 | 各端 OS 安全存储 | — | 无 |
| 账号、名额、安装配对入口、应用产物、市场 | 云端（既有） | — | 既有服务（仅这些功能需要） |
| 中继中的业务帧 | 不持久（内存转发） | — | Relay 不落库 |
| Hub 加密备份 | 用户可选：R2 或本地备份目录 | — | 备份介质（可选） |

方案取舍（记录）：

- **A（采用）**：Hub 权威 + relay 不落库 + R2 仅临时加密投递 + 可选加密备份。隐私与单写者最干净，跨网大文件体验好。
- **B（不采用）**：完全不用 R2 存聊天/附件，跨网大文件也只走 relay 分块。最私密，但大文件慢、受 Worker 转发配额与连接时长限制。
- **C（不采用）**：R2/DO 保留消息与附件副本以换跨网低延迟与换机便利。要维护双份与一致性，且“云端只是辅助”会被削弱，复杂度最高。

移动终端可见性（方案 A）：主终端 Hub 已连接云端中继且手机已配对并连上中继时，手机作为 Hub 客户端经 relay 收消息、按 `local_seq` 游标补拉历史、发送消息（先落 Hub 再广播）；手机未连上 Hub 时显示「未连接主终端」，不能查看新消息。手机本地不存权威数据，云端中继不存消息。

## 6. 协议设计

### 6.1 复用现有帧

`chat_core` 的 JSON 文本帧语义整体沿用（`chat_protocol.dart` 现有 `message`、`message_ack`、`history`、`recall`、`read`、`topic_*`、`bot_task*`、`bot_response`、`bot_agent_*`、`bot_confirm_*`、`bot_preflight*`、`bot_parse*`、`device_status`、`bots_updated` 等），只是对端从 Room DO 换成 Hub，方向与权威点调整：

| 帧族 | 主终端 Hub ↔ 分身 | 主终端 Hub ↔ UI / 客户端 |
| --- | --- | --- |
| 对话/主题/已读 | 不下发 | 沿用原语义，落 `hub.db` 后广播 |
| `bot_task` / `bot_task_cancel` | Hub → 分身 | — |
| `bot_task_accepted` / `bot_task_status` / `bot_task_progress` / `bot_task_result` / `bot_response` | 分身 → Hub | Hub 投影为消息/进度卡后广播 |
| `bot_agent_step` / `step_result` / `run_start` / `finish` / `cancel` | Hub 内部逻辑（不再发给分身；对外投影为 `bot_task`） | 由 Hub 本地生成进度卡 |
| `bot_confirm_request/response/result` | 按现有语义本地路由（daemon 需确认时发请求，Hub 生成确认卡，结果回执行端） | 卡片展示与响应 |
| `bot_preflight` | Hub 可向分身发预检，分身回结果 | 不变 |
| `device_status` / `bots_updated` | — | **`online` 字段改由 Hub Link 状态派生**，不再读云端 |

新增字段/新帧只用于 Hub 握手、附件传输、中继与备份（见下）。因为不保留旧协议兼容（§8.2），协议主版本不一致直接拒绝。

### 6.2 发送约定与幂等

- 所有客户端命令帧可带 `reqId`；Hub 用 `command_dedupe` 按 `(principal, reqId)` 去重；响应带同一 `reqId`（消息沿用 `message_ack` 语义并带 `reqId`/`seq`）。
- 重试安全依赖稳定业务 ID：
  - 消息：发送端生成 `id`，同 `id` 重发视为同一消息（已存在则回当前 `seq`）；
  - 任务：`taskId` 由 Hub 生成，重发同 `taskId`；分身按 `taskId` 去重；
  - 步骤/run：`runId/stepId` 稳定；
  - 确认：`confirmId` 稳定，重复响应只生效一次；
  - 附件：按 `sha256` 内容寻址，重复上传幂等。
- 同一 session 的帧按序处理；跨重连不保证帧序，由业务 ID + 状态机吸收。
- 重连补拉：客户端带 `afterSeq` 发 `history` 增量；Hub 返回缺失消息与新 `local_seq` 水位；附件引用随消息一起补发。

### 6.3 新增帧与接口

| 方向 | 帧 / 接口 | 要点 |
| --- | --- | --- |
| Hub ↔ 云端 | `relay_attach` | Hub/客户端出站连接后声明 `hubId`/`peerId`，云端登记路由；返回 `relay_peer_state` |
| Hub ↔ 云端 / Peer ↔ 云端 | `relay_envelope` | `{type, hubId, peerId, sid, seq, payload}`，`payload` 为端到端加密后的原始 Hub 帧；云端不解析不落库 |
| 云端 → Peer | `relay_peer_joined` / `relay_peer_left` | 仅路由提示，不代表在线判定（在线仍由 Hub 握手后确认） |
| Hub ↔ Peer | `blob_put_begin` / `blob_put_chunk` / `blob_put_end` / `blob_get_begin` / `blob_get_chunk` / `blob_get_ack` / `blob_abort` | 附件分块传输（LAN 与 relay 共用，均走会话加密）；`blobId` = sha256；发送方与接收方都按块校验 hash |
| 客户端 ↔ 云端 HTTPS | `POST /api/hub/blobs/stage`、`GET /api/hub/blobs/stage/<ticket>` | 大文件 R2 临时投递：Hub 签发短时一次性 ticket（绑定 hubId、attachmentId、方向、大小、sha256、过期时间），上传/下载均只见密文 |
| Hub ↔ 云端 | `backup_push` / `backup_ack`（可选，默认关闭） | 加密备份增量：`{batchId, hubId, prevCursor, items:[{entity, id, op, rev, ciphertext}]}`，云端单事务幂等 upsert 密文；未开启时不产生任何流量 |

`relay_envelope` 语义：云端只按路由表转发，帧在途不持久化；中继断开即丢，靠两端重连后按业务 ID/游标重放收敛。

R2 临时投递语义（若采用方案 A）：对象键 `hub-blobs/<hubId>/<ticketId>`；对象内容为客户端侧 AEAD 密文（密钥经 Hub 会话帧传递，不经过云端）；对象 TTL 默认 24h，上传完成并由 Hub 取回确认后立即删除；单对象大小上限与账号配额可配。

## 7. 核心流程

### 7.1 安装、配对与上线

1. 安装走脚本 + 互联网（§3.3、§4.1）：安装 Hub daemon 与客户端/分身，生成密钥对，经云端账号/名额 + 配对码完成配对与会合；Hub 写 `trusted_peers`，客户端 pin Hub 公钥。
2. 分身启动：监听 48986 + 广播 beacon（仅提示 host/port 与 deviceId，不携带敏感信息）；同时按配置出站连云端中继（跨网需要）。
3. Hub 启动（登录自启）：监听回环控制端点；读 `trusted_peers`；网内发现后主动拨入分身 / 接受客户端接入并完成 §4.2 握手 → Link 状态 `ready`；跨网设备经 relay 完成同样握手。
4. Hub 记录 peer Link 变化，更新运行态 online（内存/快照），向客户端推送 `device_status`/`bots_updated`；`lan` 与 `relay` 同时可用时优先 `lan`，另一条保留备用。
5. 无任何 Link 的 peer：界面显示「未连接主终端」，不进入任何离线特殊逻辑。

### 7.2 本机智能对话（大厅 + 本机助手）

1. 桌面 UI（或手机等已连接客户端）发 `message` → Hub 事务写入 `messages`（分配 `local_seq`）→ 回 `message_ack` 给发送者 → 向所有在线客户端广播。
2. Hub 触发词/`@` 规则命中 `@助手` 或默认助手 → `LLM Orchestrator`（在 daemon 内）：
   - `LlmService` 直连模型 API；
   - 纯计算/记忆类工具在 daemon 内执行；
   - 依赖本机数据或解锁态的工具（日记/资料库/提醒/插件等）经 `LocalCapabilityBridge` 调桌面 UI 控制端点；
   - 需要设备执行时进入 §7.3（分身任务）或控制器派发。
3. 结果 `bot_response` 落库为 bot 消息并广播；记忆与长期记忆提炼在 Hub 侧完成。
4. **模型 API 不可达是独立错误**（提示模型服务不可用），与云端服务器无关。
5. **桌面 UI 未运行或未解锁**：Hub 仍在线，基础对话、可脱离桌面数据的能力、分身任务照常；依赖桌面 UI 的工具返回明确错误（「主终端界面未运行 / 未解锁」），不静默失败、不阻塞其它任务。确认卡在任意已连接且有权限的客户端上可响应。

### 7.3 任务群 / 分身任务（多步 run）

1. 客户端在任务群发消息或 `@分身` → Hub 本地创建 `runs` / `run_steps` 进度卡消息并广播。
2. Hub `Task Engine`（± 本地 `CommandReviewer`）完成既有审批语义：run 校验、能力/平台/remote 校验、写操作判定、`confirm/auto` 策略、预检 `bot_preflight`。
3. 通过后写 `tasks`（`status=dispatched`、`taskId` 固定）+ `task_events(dispatched)`，选链路（ready 的 `lan` 优先，否则 `relay`；都无 → 直接收敛失败提示「分身未连接主终端」，不排队等云端），发 `bot_task`。
4. 分身 `HeadlessRuntime` 执行前按 `taskId` 查持久化账本：执行中/已完成则直接重放已有回执，不重复执行；执行后回 `bot_task_accepted/status/progress/result`（取消回 cancel 收敛）。
5. Hub 收帧 → 写 `task_events` + 更新 `tasks`/`messages` 进度卡 → 必要时创建终态消息 → 收敛 step/run 并继续下一步。
6. 写操作需确认：Hub 建 `confirmations` + 确认卡消息 → 用户在任意有权限客户端点击 → 更新确认并回 `bot_confirm_result` 给执行端；daemon 侧现有的执行端二次确认保留。
7. 超时/取消：Hub 定时扫描 `expires_at` 与失联 peer；取消发 `bot_task_cancel`；超时收敛为终态，迟到帧按 `rev/status` 拒收。

### 7.4 分身对话（`remote_agent` / `controller`）

- **`remote_agent`**：客户端在 topic 发消息 → Hub 写消息，按 `topic.instance_id/app_id/action_id/project_id/app_session_id/invoke_args` 组装 `app.invoke`（含 `dialog.dispatch` 子动作与 `instruction`）→ 生成 `bot_task` → 经该 peer 的 Link 发到分身 → 分身 `AppInvokeService` 运行智能应用会话并返回输出/新 `app_session_id` → Hub 更新 topic 与消息。下一轮续接同一 app session。外部 CLI 自身的模型/网络调用由它自己负责。
- **`controller`**：完全由主终端 LLM Orchestrator 编排（同 §7.3），不依赖云端。
- 两种模式轮次互斥（同一 topic 同时仅一个非终态 task）仍是 Hub 本地约束。

### 7.5 跨网接入（Relay + 大文件投递）

**中继实现（已拍板）：Cloudflare Durable Object 应用层 WebSocket 转发，不是网络隧道。** 两端各自主动出站连接云端中继，由 DO 把两端的不透明信封互相转发；主终端不需要公网 IP、端口映射或 DDNS，NAT 穿透也不存在。

```
手机（4G/5G，NAT 后）                       主终端工作站（家用 NAT 后）
   │ 出站 WSS (TLS)                              Hub daemon
   ▼                                                  │ 出站 WSS (TLS)
Cloudflare 边缘 Worker /api/hub/relay                 │
   │ 校验设备凭据 + 按 hubId 路由                      │
   ▼                                                  ▼
Durable Object「RelayHub(hubId)」 ◀──── 两端都主动拨入 ────┘
   ├─ hubSocket：该 hubId 唯一一条
   ├─ peerSockets[peerId]：手机 / 异网分身 / 其他客户端
   └─ 只读外层路由头（peerId/sid），转发 payload 原文，不解析、不落库、不缓存
```

1. **入口与鉴权**：`GET /api/hub/relay` 升级 WebSocket。Worker 先按既有终端/设备凭据认证，再按 `hubId` 路由到对应的 `RelayHub(hubId)` Durable Object（每个 Hub 一个 DO 实例，创建时用 location hint 靠近主终端）。
2. **Hub 接入**：Hub daemon 以 `role=hub&hubId=...` + 主终端凭据出站连接，DO 保存 `hubSocket`。主终端未连接中继时，任何客户端都无法经 relay 到达 Hub。
3. **客户端接入**：手机/异网分身以 `role=client&hubId=...&peerId=...` + 自身设备凭据连接；Worker/DO 校验该设备属于同一账号且允许中继后登记 `peerSockets[peerId]`。云端账号鉴权只决定「能否接入中继」，不代表 Hub 已信任它——设备是否被 Hub 接受仍由端到端握手决定。
4. **转发语义**：客户端发送外层 `relay_envelope`（仅 `peerId/sid` 路由头 + 已加密 payload）；DO 只读路由头，把 payload 原样转发到 `hubSocket`；Hub 下行按 `peerId` 找到对应 socket 转发。内层是 HubLink 帧：先完成 §4.2 握手（双方校验本地 pin 住的公钥并做签名挑战），之后所有业务帧走会话密钥 AEAD 加密。DO 无法解析或篡改业务内容，也无法冒充任何一端（pin 握手失败即断）。
5. **在线判定**：DO 的 `relay_peer_joined/left` 只是路由提示；设备必须完成 Hub 端到端握手才算在线（在线真值只在 Hub）。
6. **断线语义**：DO 不设离线队列、不持久化、不缓存；目标 socket 不存在时返回 `relay_peer_offline` 或丢弃。离线接收方的消息队列在 Hub，重连后按 `local_seq` 补拉；中继中途断开时两端重连后按业务 ID / 游标与握手恢复收敛。
7. **分块与限制**：DO 的 WebSocket 单帧有平台上限，HubLink 层统一按 64–256 KiB 分块；文本、任务、进度、确认、小附件走 relay 分块帧；**跨网大文件不走 relay**，走 §6.3 的 R2 临时加密投递（客户端侧加密，短时一次性 ticket，TTL 清理）。
8. **成本与失效**：DO 按消息/时长计费，小块控制帧成本低、大流量不经济，所以大文件走 R2；云端不可用或 Hub 未连中继时 relay Link 断开，若该 peer 的 LAN Link 存在则仍在线、业务不受影响，若仅依赖 relay 则该 peer 变为未连接。
9. **附件**：跨网小文件经 relay 分块帧；大文件走 R2 临时加密投递（方案 A，§5.2）。

**未采用：Cloudflare Tunnel（`cloudflared` 隧道）。** 主终端装 `cloudflared` 出站建隧道，把本机 Hub 端口映射到固定域名，手机直连域名、Cloudflare 边缘把连接送进隧道到 Hub，HubLink 握手直接跑在连接上——没有 DO 转发与 `relay_envelope`。不选的原因：主终端要多装/常驻一个二进制并维护升级；依赖 Cloudflare 托管域名与 tunnel 凭据；账号级设备接入管控需另配 Access；外部攻击面是一个公开域名。后续若 relay 成为吞吐瓶颈或希望流式大文件直通，可再评估（HubLink 协议不依赖传输，LAN 直连 / relay 转发 / 隧道承载同一套握手与加密帧，业务层无需改动）。

### 7.6 云端备份（可选，默认关闭）

1. 开启备份后，所有会改变备份实体的 Hub 写事务同事务向 `backup_outbox` 追加行（事务外不可见，不丢）。
2. 后台协程在云端可用时批量 `backup_push`（密文），收到 `backup_ack` 删除已确认行；失败指数退避，不影响任何前台操作。
3. 首期只备份 `hub.db` 的加密增量（逻辑行密文），**不备份附件**；保留期限可配置。
4. 恢复由用户发起，写入空 Hub 或新主机的 `hub.db`；云端数据不参与任何在线读路径。

## 8. 云端服务器改造与迁移

### 8.1 服务端职责变化

| 现有服务端模块 | 目标位置 | 处理 |
| --- | --- | --- |
| Room DO 的消息/主题/已读/名册/任务/run/审批/控制权 | 主终端 Hub | 权威迁走；切换后旧 Room 写入口关闭并下线，不做双写/兼容 |
| `direct_ticket_request` / `direct_ticket` | 删除 | 新链路用配对 pin 握手，不再需要云端票据 |
| `handleBotAgentStep` / `decideTaskApproval` / 机器人任务路径 | Hub Task Engine | 规则以纯 Dart `task_policy`（或并入 `hub_core`）为唯一实现；服务端旧实现随切换移除 |
| 设备/名额/安装配对/账号/产物/市场/管理台 | 保留在云端 | 不动，按需使用 |
| `/files` 附件上传下载 | 迁到 Hub 附件仓（新接口见 §6.3） | 旧接口下线；历史附件可由一次性导出工具按需拉回 Hub（非兼容层） |
| 新增：Relay 路由（DO 应用层转发） | 云端 | 新 `/api/hub/relay` WS 端点 + 每 Hub 一个 `RelayHub` DO；纯转发 `relay_envelope`，不解析不落库（§7.5） |
| 新增：R2 临时投递（方案 A） | 云端 | 短时 ticket 上传/下载密文对象，TTL 清理 |
| 新增：加密备份 ingest（可选，默认关闭） | 云端 | 仅存密文增量，不参与实时读路径 |

### 8.2 切换与不回滚约束（2026-12-28 拍板：不考虑兼容性）

- **不做旧协议 / 旧客户端兼容**：不保留双跑、不写协议翻译层、不维护 Room 兼容权威；`chat_core` / daemon / 客户端的协议主版本必须一致，版本不匹配直接拒绝并提示升级。
- **默认切换与兼容回退**：主终端配置 `hub.enabled`（`config.json` 的 `hub.enabled`，经 `AppConfig.readHubEnabled` / `writeHubEnabled` / `ensureHubEnabledMigrated` 读写）**缺省为 `true`**（未显式写入或配置读取失败均按开启 Hub 处理并记日志；首次启动把旧配置迁移为显式 `true`）；显式写入 `hub.enabled=false` 保留为兼容回退旧云端 Room 模式的开关（需重启生效）。开启 Hub 后即唯一权威，界面在主终端服务未运行/未安装时只显示启动或安装引导，**不静默回落云端 Room**。回滚只支持「恢复到本地 `hub.db` 备份 / 升级修复版本」，不支持把 Hub 数据切回云端权威。
- **历史数据**：不承诺自动迁移；可选一次性导出工具把旧 Room 的房间历史、名册导出为 JSON/附件目录并导入新建 Hub（在维护窗口执行，导入后记录 `hub_meta.imported_at`）；不需要则全新开始。
- **升级顺序**：① 主终端安装/升级 Hub daemon（脚本）；② 分身升级到支持 Hub 握手与 LAN 入站任务的版本；③ 桌面端/手机端升级到 Hub 客户端版本；④ 打开开关并关闭旧 Room 写入口。
- **共享包同步**：`chat_core` / `runtime_core` 改动必须同步 `lg-agent-worker` 副本（`tool/sync_packages.*` + `check_packages_sync`）。

## 9. 安全、可靠性与边界条件

### 9.1 安全

- 发现（beacon）不可信：只用于找地址；认证只认 pinned key 的握手。
- 重放/中间人：双方 nonce + 角色绑定签名；**LAN 与 relay 均强制端到端加密**；拒绝重复 nonce/过期时间戳（时钟容差内）。
- 最小权限：见 §4.3；分身不能发起任务/审批；UI 命令按角色校验；回环端点仅 127.0.0.1/Unix socket + token 文件 0600。
- 审批本地化但不削弱：`task_policy` 补齐单元测试覆盖原服务端规则；写操作 local confirm 为最后门禁；daemon 执行端二次校验保留。
- 私钥/凭据落 OS 安全存储；日志脱敏；审计事件（审批、确认、任务状态、名册变更）写本地。
- 云端只见密文：relay 帧与 R2 投递对象均为端到端加密；R2 ticket 短时、一次性、绑定 hubId/附件/方向/大小/哈希，过期即清。
- 本地静态数据：`hub.db` 位于用户数据目录，依赖 OS 账户 ACL 保护；是否对聊天内容做本地静态加密列为后续可选项（见 §13）。
- 限额：配对尝试锁定、未认证连接 5s 超时断开、帧/附件大小上限、任务并发上限（沿用 worker `maxConcurrent = 8`）、单 peer 队列上限、R2 缓存配额。

### 9.2 可靠性与幂等

- 传输语义 = at-least-once + 幂等应用；不承诺 exactly-once。
- 分身 `HeadlessRuntime` 的 `_inFlightTaskIds` / `_finishedTasks` 改为持久化任务账本（按 `taskId`，限制保留条数与 TTL），重连/重启后对重复 `bot_task` 只重放终态帧，不重复执行。
- Hub 重启：从 `hub.db` 恢复 run/task 状态；对已派发未终态任务，peer 重连后重发同 `taskId`；超期按超时收敛；进度卡消息保留且可继续更新。服务管理器（与分身 daemon 同套）负责异常退出后自启。
- 主终端可用性：**Hub daemon 独立于桌面 UI 常驻**（§3.3）。桌面端关闭窗口/崩溃不影响 Hub；主终端注销/关机/睡眠时 Hub 停止，所有 Link 断开，界面显示「未连接主终端」，唤醒/登录后按网络变化重建（复用 `NetworkChannelSupervisor` 的网卡变化检测）。
- 桌面 UI 未运行时依赖它的本机数据能力不可用（§7.2 第 5 条），属预期行为而非故障。
- 多主终端：桌面工作站为唯一 Hub Host；手机、分身、其他设备作为客户端。Host 迁移/交接（epoch+1、快照转移）列为后续阶段，不在首期。

### 9.3 明确不做 / 边界

- 不做旧 Room / 旧客户端协议兼容（§8.2）。
- 跨网访问必须存在可达的中继通道（云端 relay 或未来等价通道）；主终端完全无公网时仅同网设备可用。
- 手机系统级推送通知（App 未运行时的提醒）依赖厂商推送/云端触发，属可选便利能力，不参与在线判定与消息存储权威。
- 跨网中继首期是 Durable Object 应用层 WebSocket 转发，不使用 `cloudflared` 等网络隧道（§7.5）；不承诺 DO 承载大文件流。
- 不做多用户社交群聊的主终端化（当前产品形态是同一账号多设备自用）；若未来多人聊天，仍需中心服务端或另立联邦模型。
- 「智能对话」不等于「模型本地化」：主终端仍需能访问所配置的模型端点（或改配本地模型）；这是模型服务可达性，不是本改造的云端依赖。

## 10. 可观测性与界面口径

- 诊断文件：`<数据目录>/network/status.json` 增加 `hub` 区块：`hubId / alive / pid / dbPath / peers[{peerId,online,transports:[lan|relay],lastSeenAt,lastError,queuedFrames}] / blobs{localCount,localBytes,stagingPending} / backup{enabled,cloudReachable,outboxPending,lastAckAt}`；沿用现有 `NetworkChannelSupervisor` 写入机制。
- 日志 tag：`Hub`（生命周期/DB）、`HubLink`（发现/握手/切换）、`HubTask`（派发/收敛/去重）、`HubBlob`（分块/暂存）、`HubRelay`（中继）、`HubBackup`（可选备份）。
- CLI：`lgctl hub status`、`lgctl hub peers`、`lgctl hub sync [--flush]`、`lgctl hub backup ...`；Hub daemon 控制命令（启动/停止/状态，与分身 daemon 的控制面同构）；分身 `dobuilder-agent ctl hub.status` 返回当前 Link/transport/任务账本统计。
- 界面用词：
  - 分身：「在线」（可带 `LAN` / `中转` 徽标）或「未连接主终端」；不再出现「离线模式」「离线可用」「云端已断开，部分功能不可用」之类把服务器当在线的文案。
  - 服务器通道只在「网络 / 同步」诊断处展示为「云端中继/备份」辅助状态；其异常不弹阻断式提示。
  - Hub 未运行时桌面端显示「主终端服务未运行」+ 启动/安装引导，不显示「离线」。

## 11. 实施分期与验收

| 阶段 | 内容 | 主要落点 | 验收（自动化 + 手工） |
| --- | --- | --- | --- |
| **P0 契约与骨架**（骨架已落地 2026-12-28） | 本文落定；`hub_core` 纯 Dart 包/模块边界、协议版本与握手帧定稿；本地 schema + migration；Hub daemon 进程骨架 + 平台服务安装/自启脚本（与分身同套模式）、单实例锁、回环控制端点；Fake Hub/Fake Peer 测试夹具 | 新 `core/hub_core` + daemon 入口 + `deploy/` 脚本、`chat_core` 协议常量、`desktop` 开关 | 单测覆盖 schema 迁移、幂等命令、帧序列化；脚本可安装/卸载/自启 daemon，桌面 UI 重启不影响 daemon；现有 gate 全绿 |
| **P1 Hub daemon + 本机智能对话** | 桌面 UI 改为 Hub 回环客户端；消息/主题/助手对话/记忆/本地工具全程本地落库；`ChatBotRunner` 等编排从 `app_kit` 抽为纯 Dart（LLM Orchestrator）；`LocalCapabilityBridge` 接桌面 `PrimaryCtlService`；去掉云端 `isConnected` 前置 | `hub_core/*`、`app_kit/services/hub/*`、`chat_service.dart`、`network_channel_supervisor.dart` | 断云端且关闭桌面 UI：daemon 仍在线、基础对话多轮、重启后历史完整；打开 UI 解锁后本机数据工具可用；UI 未运行时工具报错清晰；现有 chat 页面测试回归 |
| **P2 配对信任 + LAN 双向任务** | 基于脚本 + 互联网配对建立设备密钥与 pin；链路握手与统一端到端加密；beacon/LAN 双工；Hub Task Engine + `task_policy` 本地审批；worker `onPeerFrame` 接执行层 + 任务持久账本；`remote_bot_agent` 改走 Hub | `runtime_core/lan_direct_host.dart`、worker `cli.dart`/`runtime.dart`、`hub_core/link`、`task_policy`、旧 `lan_direct_coordinator.dart` 退役 | 断云端：只读能力 + 一个写能力（带本地确认）经 LAN 完成；重复 `bot_task` 仅执行一次；撤销 peer 被拒；无 `direct_ticket` 可建链；未配对设备握手被拒 |
| **P3 智能对话全量 + 附件本地化** | 任务群多步 run、`remote_agent` 会话续接、`controller`、进度/确认卡本地投影；附件本地内容寻址仓 + LAN 分块收发 + 消息引用替换；设备/名册本地管理；手机客户端同网 LAN 接入 | Hub 各模块、`attachment store`、`chat_page.dart` / 手机端连接层 | 断云端：任务群多步 run、controller、remote_agent 各跑通一条；同网附件上传/下载/预览；历史分页与重连补拉；清空云端后历史与附件仍完整 |
| **P4 跨网闭环 + 云端降级** | `/api/hub/relay` + `RelayHub` DO 转发与端到端信封；手机/异网分身经 relay 在线；R2 临时加密投递（方案 A）；可选加密备份（默认关闭）；旧 Room 权威路径与 `/files`、票据路径下线，默认切 Hub | `lg-server/src/` relay / blob 模块、Hub RelayConnector / Blob staging / Backup、手机端连接层、旧 Room 下线 | 断云端全量回归通过；异网手机经 relay 收发文本与附件（大文件走 R2 暂存并清理）；DO 只见密文、不落库；LAN 与 relay 同时可用时优先 LAN；协议版本不匹配被拒；旧入口关闭 |
| **P5 后续** | Host 迁移/交接、系统推送通知、本地静态加密评估、其他桌面客户端化完善 | 视 P4 结果排期 | 另立文档 |

## 12. 代码触点清单（改造时按此核对）

- 新增 `LGroup/core/hub_core`（纯 Dart）：存储 schema/DAO、Task Engine、`task_policy`、LLM Orchestrator（从 `app_kit` 迁入 `ChatBotRunner`/记忆/`CommandReviewer`/`RemoteBotAgent` 逻辑）、Link 握手与加密、附件仓、中继/备份客户端。
- 新增 Hub daemon 入口与服务脚本：独立可执行、`hub.sock`/回环 TCP 控制端点、日志轮转、单实例锁；安装/自启/卸载/升级脚本参照 `lg-agent-worker/agent/deploy/{windows,macos,linux}`。
- 新 `core/chat_core` 协议：新增握手/附件分块/中继/备份帧常量与编解码；`ChatSession` 对端由 Room 改为 Hub（`ChatService` 重写为 Hub 客户端），保留 `injectFrame` 测试模式。
- `app_kit/services/chat/chat_bot_runner.dart`、`agent_memory.dart`、`agent_memory_distiller.dart`、`command_reviewer.dart`、`remote_bot_agent.dart`、`agent_memory_store.dart`：编排逻辑迁为纯 Dart，`app_kit` 只留薄封装/UI 适配。
- `app_kit/services/llm/llm_service.dart`：保持直连模型端点；确保可被纯 Dart daemon 引用（必要时下沉共享包）。
- `app_kit/services/chat/lan_direct_coordinator.dart`、`lan_direct_status.dart`：退役/并入 HubLink 客户端；状态口径改为 peer link。
- `app_kit/services/network/network_channel_supervisor.dart`：云端通道降级为辅助；新增 Hub/peer 状态快照与 relay 连接管理。
- `app_kit/services/chat/lan_direct` 相关测试与 `chat_connection_test.dart`：按新链路实现更新（`WebSocket.connect` 白名单等）。
- `runtime_core/lib/src/lan_direct_host.dart`：票据门禁替换为配对 pin 握手 + 统一加密；`onPeerFrame` 接执行层；状态暴露 transport/会话信息。
- `lg-agent-worker/agent/lib/src/cli.dart` / `runtime.dart`：`onPeerFrame` 执行 `bot_task` 等入站帧；`_finishedTasks`/`_inFlightTaskIds` 持久化账本；出站帧按活跃 Link（LAN/relay）发送。
- `lg-server/src/room.ts`、`room_schema.ts`、`index.ts`（`/files`）、相关模块：新增 `/api/hub/relay` 路由与 `RelayHub` Durable Object（不解析、不落库、不缓存，仅按 `peerId/sid` 转发 `relay_envelope`）、R2 临时投递与可选备份 ingest；下线旧消息/任务/审批/票据/`/files` 路径；任务规则以 Dart `task_policy` 为唯一实现。
- `LGroup/desktop/lib/screens/chat_page.dart`、`terminal_platforms_page.dart`、`chat_controller.dart`：在线口径、输入框/按钮门禁用 Hub 与 peer Link；文案去「离线模式」；Hub 未运行时的引导。
- 手机端（鸿蒙 `mobile/`）连接层：由云端 `role=chat/agent` 改为 Hub 客户端（LAN/relay 同一握手）；LLM 解析若保留则由 Hub 提供或仅作客户端。
- 门禁：`hub_core` / `chat_core` / `runtime_core` / `app_kit` / worker 各自 format+analyze+test；worker 包同步检查。

## 13. 决策记录与后续可选

### 13.1 已拍板（2026-12-28）

1. **Host 归属**：桌面端是主力，桌面主终端是唯一工作站；手机、分身及其他设备都围绕桌面主终端工作、作为客户端/执行节点。Host 迁移留到 P5。
2. **安装与配对**：仍采用脚本安装 + 互联网流程（云端账号/名额/配对码作为安装配对入口）；配对后信任 pin 在本地。
3. **LAN 加密**：强制端到端加密，LAN 与 relay 共用同一套会话加密信封，不提供明文开关。
4. **旧 Room 兼容性**：不需要；不做双跑/协议翻译/旧客户端兼容，切换为单向（§8.2）。
5. **Hub 服务形态**：独立本地服务（daemon），与本地分身 daemon 同一生命周期（脚本安装、登录自启、独立更新/重启）；桌面 UI 只是客户端，关窗/崩溃不影响 Hub 在线（§3.3）。
6. **消息与附件存放（方案 A，§5.2）**：消息/主题/名册/任务/附件索引只存主终端 Hub；relay 只转发、不落库、不设云端离线消息箱；附件主副本只存 Hub 内容寻址仓；跨网小文件走 relay 分块，跨网大文件走 R2 临时加密投递（一次性 ticket、TTL 清理、云端只见密文）；云端加密备份可选且默认关闭，首期只备份 `hub.db`、不含附件；客户端不做持久化离线只读浏览（后续可选）。
7. **中继实现（§7.5）**：首期用 Cloudflare Durable Object 应用层 WebSocket 转发（`/api/hub/relay` + 每 Hub 一个 `RelayHub` DO）；不采用 `cloudflared` 隧道；HubLink 协议传输无关，隧道或自建 relay 留作后续替换项。

### 13.2 后续可选（不阻塞实施）

1. 本地静态加密：`hub.db` 是否需要应用层静态加密（会影响全文检索与实现成本），留到 P5 评估。
2. 手机推送：离线/后台时的系统推送是否接入（依赖厂商推送/云端触发），留到 P5。
3. 客户端持久化只读缓存：未连接 Hub 时浏览旧消息（不参与在线口径，不影响权威）。
4. 附件加密备份：是否将附件也纳入 R2 备份（默认不备份）。

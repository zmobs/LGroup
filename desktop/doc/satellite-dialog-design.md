# 分身对话：术语、数据模型与实施设计（定稿）

> 状态：v1 **已按设计实施**（P0–P3，2026-12-20 起；实施记录见 §9）。**2026-12-23 起按 §2
> 重新拆分模块**：大厅 / 任务群留在「智能对话」，「分身对话」成为独立一级模块，三级视图
> 见 §2.1；旧分身会话按 §7.3 全量清零（测试数据）。
> **2026-12-27 调整**：入口更名为「分身任务」，界面改为上下结构（顶部执行目标条
> 「设备 → 智能应用 → 任务」，下方任务指挥台与任务时间线），与「智能对话」明显区分；
> 内部 id `NavSectionId.satelliteDialog` 不变，设计稿见 `satellite-task-ui-draft.html`。来源与历次拍板见
> [satellite-dialog-naming-review.md](./satellite-dialog-naming-review.md)（v5，无未决问题）。
> 相关：[remote-app-session-design.md](./remote-app-session-design.md)、[terminal-management.md](./terminal-management.md)、
> [app-center-plan.md](./app-center-plan.md)、[cross-device-bot-design.md](./cross-device-bot-design.md)、
> [ui-conventions.md](./ui-conventions.md)、[headless-agent-architecture.md](./headless-agent-architecture.md)。

## 0. 范围（v1 历史，模块拆分以 §2 为准）

### 本期做

1. **「终端聊天室」更名并重构为「分身对话」**（一级分区内部 id 仍为 `NavSectionId.cloud`）：
   - **大厅**保留为纯文本 / 文件传输区：只允许 `text` / `file`，**服务端禁止任何指令派发**；旧大厅记录直接清除。
    - **分身对话**：与任一 worker 实例（2 个主终端实例 + 4 个分身实例）的对话，三级分组：实例 → 分身agent / 分身控制器 → 会话。
   - **任务群**（`kind='group'`）本期不动；用户聊天室、组团信息不动。
2. **账号级配置**：Agent 源（`agent_sources`，加密备份）与分身控制器（`worker_proxies`，一实例一个，多个控制器可共用一个源）。
3. **应用类型**：应用只由管理员上传；类型（智能应用 / 普通应用）写在已签名定义里，只由管理员设置；只有智能应用能搭配远程分身对话。**标签功能已下线**（原 `remote-agent` 标签由类型取代）。
4. **会话模型**：`ChatTopic` 增 `dialogMode`（`remoteAgent` / `controller`）与 `instanceId`（稳定席位 id）。
5. **远程 agent 执行状态 / 进度 / 取消**：归一化 phase 帧、会话列表状态徽标、取消（终止进程）。
6. **大厅清零迁移**。

### 本期不做

- 任务群改造、多用户社交、用户聊天室改动。
- 服务端按 Agent 源计量 / 限额（只共用供应商额度）。
- key 取用审计、一键吊销等额外治理（服务端只是配置备份）。
- 自动审批类 CLI 参数（维持 owner-only，见 remote-app-session-design §5.5）。
- 主终端多做一步规划编排（controller 仍为「LLM 解析 → 确认 → 派发 → 回结果」）。

---

## 1. 术语表

| 界面叫法 | 内部名 | 定义 | 形态 |
| --- | --- | --- | --- |
| **分身**（agent-worker） | `worker` | 具备执行能力的后台运行程序，支持 Windows / Linux / macOS。**是程序，不是机器**。 | 概念；代码里不新增 `Worker` 实体，按实例席位表达 |
| **实例** | `instance` = `terminal_slots` 席位（`slot_<hex>`，纪律见 §3） | 分身的真实运行对象。一个账号共 6 个：2 个主终端实例（桌面 1 + 移动 1）+ 4 个分身实例（可全同平台）。 | 持久实体：`terminal_slots`（已存在，稳定 id） |
| 主终端实例 | `role = primary`（`is_primary=1`） | 主终端内核也是一个 worker，不特殊处理。 | 同上 |
| 分身实例 | `role = satellite`（`is_primary=0`） | 配额 3 个，跨平台合计，不限平台组合。 | 同上 |
| **分身控制器** | `worker_proxy` | 主终端侧给每个实例配置的 LLM 编排对象（**不是通讯通道**）：绑定一个 Agent 源（或回落全局智能代理 LLM），负责解释用户指令并组织上下文。**每实例 1 个**；多个控制器可引用同一个 Agent 源。**v2 起不暴露给用户**，界面不出现其会话。 | 配置行：`worker_proxies`（按 `slot_id` 1:1）；运行态仍读 `device_bots` 的 `bot_<slotId>` |
| **Agent 源** | `agent_source` | 账号级 LLM 配置：provider / base_url / model / api_key。服务端加密备份；多个控制器共享同一源 = 共用该供应商 key 额度。 | 持久实体：`agent_sources` |
| **分身agent** | `remote_agent` | 分身实例 + 该实例上安装的**智能应用**。 | **派生视图**：`(instanceId, appId)`，不落库（v2 第二级按应用聚合） |
| **应用类型** | `kind` = `smart` / `ordinary` | 智能应用（自带 LLM / Agent 能力，如 opencode、workbuddy、qodercn）可搭配远程分身对话；普通应用不可以。类型进签名定义（`app_versions.definition.kind`），只有管理员能设置，客户端不提供修改入口。 | 签名定义字段；`app_versions.kind` 是目录列表的冗余索引 |
| **会话**（远程应用对话） | `session` = `ChatTopic`（`dialogMode` 非空） | 主终端与一个分身agent 围绕一个任务主题的一次对话。真正新开上下文。 | 持久实体：Room DO `topics` |
| 对话模式 | `dialogMode` | `remote_agent`：消息直达 CLI 应用，主终端 LLM 不参与（v2 界面只用这一种）；`controller`：主终端经分身控制器解释、确认后派发结构化任务（v2 不暴露入口，历史会话清除）。 | `topics.dialog_mode` |
| 轮次执行态 | `phase` | 当前一轮的能力进度：`queued / thinking / tool_call / working / waiting_approval / done / failed / canceled`。 | 派生自 `bot_tasks`；不新增会话级状态字段 |

> **命名纪律**：`holder` / `controllerTerminalId` 已被「激活主终端（`control_lease`）」占用，
> 不再拿来表示 LLM 配置；`proxy` 历史上指已下线的替身边身（`proxy_sessions`），裸 `proxy` 不用。
> 新代码一律用 `workerProxy` / `WorkerProxy` / `agentSource` / `AgentSource`。

---

## 2. 信息架构（v2，2026-12-23）

> v1 把「大厅 / 任务群 / 分身会话」塞在同一个 `NavSectionId.cloud` 里，实例层级还混入主终端
> 与控制器。v2 拆成两个一级模块：**智能对话**只保留大厅与任务群；**分身对话**独立成模块，
> 按「分身 → 智能应用 → 会话」展示。
>
> 2026-12-23 增补：主终端自己的实例（**本机**）重新作为独立一组出现在分身对话里，
> 因为它本身就是 executor，可以承接 `remote_agent` 会话；其它 primary 实例仍不进入。

```
一级导航
├─ 智能对话（NavSectionId.cloud）
│   ├─ 大厅（lobby，topic_id=''）    纯文本 / 文件；服务端不解析任何指令
│   └─ 任务群（kind='group'）        多终端协作主题
└─ 分身对话（NavSectionId.satelliteDialog，新增）
    ├─ 本机（主终端自己的实例，带「本机」徽标）
    │   └─ 智能应用 → 会话
    ├─ 在线分身（置顶，默认展开）
    │   ├─ 智能应用（已安装：彩色、可点击）
    │   │   └─ 会话（该分身 × 该应用，可多条）
    │   └─ 智能应用（未安装：灰色、不可点击）
    └─ 离线分身（折叠、置灰，保留历史入口）
        └─ 智能应用（按最后一次上报的清单）
            └─ 会话（只读：可进入查看历史，不能新开）
```

### 2.1 三级视图规则

1. **第一级（本机 / 分身）**：分身取 `ChatDeviceStatus.kind == satellite`，按 `online` 分两组；
   在线置顶并默认展开，离线折叠置灰。**本机**取 `kind == primary` 且身份等于
   `selfSlot.id` / `self.id` 的那一项（`localPrimaryDevice` 扩展），单独一组、带「本机」徽标：
   主终端本身也是 executor，可以承接 `remote_agent` 会话；其它 primary 实例（移动主终端）
   仍不进分身对话，避免把「主终端对话」误读成「本机」。
   在线排序按 `lastSeenAt` 倒序，其次 `name`。
2. **第二级（智能应用）**：全集 = 应用目录里 `AppKind.smart` 的智能应用 ∪ 该分身开放了可对话动作（`remoteAppSessionActionsOf`）的应用。普通应用（`AppKind.ordinary`：Git、FFmpeg、微信、Deskflow 等）即使随设备名册上报了安装态，也不进这一级。
   - **已安装** = 该分身 `ChatDeviceStatus.apps` 里有该 `appId`；彩色、可点击。
   - **未安装** = 目录里是 smart、但该分身没上报；灰色、不可点击，提示「该分身未安装」。
   - 目录项按实例 `platform` 过滤（不展示该平台装不了的应用）；离线分身用最后一次 `apps` 快照，
     没有快照时只展示历史会话出现过的应用，其余不列出。
   - 第二级直接按 `appId` 聚合，不再按动作拆分：当前每个智能应用只有一个可对话动作
     （`opencode.run` / `workbuddy.run` / `qodercn.run` / `traecli.run`）。将来一个应用出现多个
     可对话动作时，在会话列表内标注动作，不新增层级。
3. **第三级（会话）**：`ChatTopic` 过滤 `dialogMode == remote_agent && instanceId == slotId &&
   appId == 当前应用`，按 `lastActiveAt` 倒序；允许同一分身同一应用下多条会话。新建会话携带
   `appId / actionId / projectId`。
4. 分组一律按稳定 id（`instanceId`、`appId`），**不读 `participants[0]`（那是 terminalId，
   重新配对后会漂移）**。
5. **分身控制器不出现在界面**：`worker_proxy` 是主终端侧的 LLM 编排配置，不是通讯通道
   （通讯走聊天室 WS + `bot_tasks`）。分身对话不再提供「不选应用」的新建入口，
   `dialogMode=controller` 的历史会话随 §7.3 清除。
6. **取消** v1 的「最近对话」与「未归属实例」两段。

### 2.2 数据来源

| 视图 | 来源 |
| --- | --- |
| 在线 / 离线分身 | `ChatController.devices` 的 `ChatDeviceStatus`（`slotId` / `kind` / `online` / `name`） |
| 已安装应用 | `ChatDeviceStatus.apps`（`ChatAppStatus.appId`，实例启动时快照） |
| 全部智能应用 | `AppCatalogStore` 中 `definition.kind == AppKind.smart`，按平台过滤 |
| 会话 | `ChatController.topics` 的 `instanceId` + `appId` |

### 2.3 交互边界

- 在线分身 + 已安装应用：可新建、可继续对话。
- 离线分身：可展开应用、可点进历史会话**只读**；输入框禁用并提示「分身离线，仅可查看历史」；
  不提供新建。
- 未安装应用：不可点，不可新建；提示去「应用」页在该分身安装。
- 空态：无在线分身时提示「没有在线分身，请先在终端页配对或启动分身」。分身端（`kSatelliteNavSections`）
  只有「智能对话」，不出现「分身对话」模块。

---

## 3. 实例即稳定身份

- `terminal_slots.id`（`slot_<hex>`）已稳定；`device_bots.bot_id = bot_<slotId>` 自 0008 起按席位固定。
- 会话、控制器、分组、路由一律以 `instance_id = slot_id` 关联；`terminal_id` 只作运行时路由（`terminal_slots.terminal_id` 当前值）。
- 配额沿用 `server/src/seats.ts`：`MAX_PRIMARY_SEATS = 2`（桌面 1 + 移动 1）、`MAX_SATELLITE_SEATS = 4`（不限平台）。不改配额。

---

## 4. 数据模型

### 4.1 账号态 D1（`server/migrations/0033_satellite_dialog.sql`）

```sql
CREATE TABLE IF NOT EXISTS agent_sources (
  id           TEXT PRIMARY KEY,              -- src_<hex>
  user_id      TEXT NOT NULL,
  name         TEXT NOT NULL,
  provider     TEXT NOT NULL DEFAULT '',      -- openai / anthropic / deepseek / kimi / custom …
  base_url     TEXT NOT NULL DEFAULT '',
  model        TEXT NOT NULL DEFAULT '',
  api_key_enc  TEXT NOT NULL DEFAULT '',      -- AES-GCM 密文，密钥来自 AUTH_SECRET
  created_at   INTEGER NOT NULL,
  updated_at   INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_agent_sources_user ON agent_sources(user_id, updated_at);

CREATE TABLE IF NOT EXISTS worker_proxies (
  id              TEXT PRIMARY KEY,           -- wp_<hex>
  user_id         TEXT NOT NULL,
  room            TEXT NOT NULL,
  slot_id         TEXT NOT NULL,              -- terminal_slots.id（实例稳定 id）
  agent_source_id TEXT NOT NULL DEFAULT '',   -- 空 = 回落全局「智能代理」LlmConfig
  model           TEXT NOT NULL DEFAULT '',   -- 可选覆盖，空用源默认
  created_at      INTEGER NOT NULL,
  updated_at      INTEGER NOT NULL,
  UNIQUE(slot_id)
);
CREATE INDEX IF NOT EXISTS idx_worker_proxies_user ON worker_proxies(user_id);
```

- **不多建第二个实体**：`worker_proxies` 只是挂在席位上的配置行；在线、平台、能力、应用清单仍来自 `device_bots` / `terminal_slots`。首次保存配置时懒创建；未配置等价于 `agent_source_id=''`（走全局 LLM）。
- `worker_proxies` 不做 `agent_source_id` 唯一约束 → 一个源可被多个控制器引用（共享供应商额度，程序逻辑分开）。
- 密钥复用 `server/src/accounts.ts` 的 `encryptSecret/decryptSecret`（AES-GCM，`AUTH_SECRET`，与 TOTP secret 同机制），实现时抽成共享模块（如 `server/src/secrets.ts`），accounts.ts 改为引用。

### 4.2 应用类型（取代已下线的标签）

| 载体 | 存储 | 谁维护 |
| --- | --- | --- |
| 已签名定义 | `app_versions.definition.kind`（`smart` / `ordinary`，缺省 `ordinary`） | 管理员发布定义时设置（`normalizeDefinition` 校验） |
| 内置应用 | `config/apps/<id>.json` 的 `"kind": "smart"`（随程序发布并生成 `assets/apps/snapshot.json`） | 仓库管理员 |
| 目录列表冗余索引 | `app_versions.kind` 列（迁移 `0034_app_kind.sql`，只为不反序列化整份定义） | 发布时与签名定义同写；仅作列表展示 |

- 类型进签名：客户端验签覆盖 `kind`，旧客户端忽略未知字段、缺省按普通应用处理；**修改类型必须发布新版本**，不能像旧标签那样原地改。
- 只有智能应用（`kind = smart`）能搭配远程分身对话；这是执行端的硬性准入，不只看动作标志。
- 标签功能（`app_tags` 表、`PUT /api/admin/apps/:id/tags`、`tags` 字段）已全部删除，未迁移到新表；分类维度只剩应用类型一个。

### 4.3 房间态 Room DO SQLite（`server/src/room.ts` `ensureSchema`）

`topics` 增列（`CREATE TABLE` 与 `ensureColumn` 两处都加）：

| 列 | 类型 | 说明 |
| --- | --- | --- |
| `dialog_mode` | `TEXT NOT NULL DEFAULT ''` | `remote_agent` / `controller` / `''`（非分身对话，如任务群） |
| `instance_id` | `TEXT NOT NULL DEFAULT ''` | `terminal_slots.id`；controller 与 remote_agent 都填 |

- 不新增表、不新增 `session_status` 字段。
- 存量回填（DO 内一次性，用 meta 标记保证只跑一次）：
  - `kind='complex'` 的旧主题 → `dialog_mode='remote_agent'`；`instance_id` 取 `participants[0]`（terminalId）经 `terminal_slots.terminal_id` 反查，查不到留 `''`（界面归入「未归属实例」，不丢数据）；`participants` 同步替换为对应 slot 的当前 terminal。
  - `kind='group'` 保持 `dialog_mode=''`。
- `bot_tasks` 已含 `topic_id` / `progress`，复用；若缺 `phase` 字段则 `ensureColumn` 加 `phase TEXT NOT NULL DEFAULT ''`、`phase_seq INTEGER NOT NULL DEFAULT 0`（仅远程会话进度用）。

### 4.4 对话状态：两维，不新增独立状态

| 维度 | 来源 | 取值 |
| --- | --- | --- |
| 生命周期 | `topics.status` | `open`（进行中）/ `archived`（已结束） |
| 当前轮执行态 | 由该 topic 下未终态 / 最近一条 `bot_tasks` 派生 | `idle`（无轮次）/ `queued` / `thinking` / `tool_call` / `working` / `waiting_approval` / `done` / `failed` / `canceled` |

- 派生字段随 topic 列表/更新下发：`run: {taskId, state, phase, label, updatedAt}`；重进会话即可看到当前状态。
- `phase` 映射：`pending`→`queued`；`pending_approval`→`waiting_approval`；`dispatched`→`queued`；`running`→ 取 `bot_tasks.phase`；终态 `success/failed/canceled/timeout`→ `done/failed/canceled/failed`。

---

## 5. 协议与校验

### 5.1 账号 API（`server/src/index.ts` 路由，账号登录态 + owner 校验）

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/api/agent-sources` | 列表：`id/name/provider/base_url/model/api_key_hint(尾4位)/updated_at`，**永不回明文** |
| POST | `/api/agent-sources` | 新建；`api_key` 写入前加密 |
| PATCH | `/api/agent-sources/:id` | 编辑；`api_key` 留空 = 不改 |
| DELETE | `/api/agent-sources/:id` | 删除；仍有 controller 引用时拒绝（409）或要求 `force` |
| POST | `/api/agent-sources/:id/restore` | 仅此在 HTTPS 下返回一次明文配置（换机/重装恢复备份用）；不记录 key |
| GET/PUT | `/api/worker-proxies` | 按 `slot_id` 读写 `{agent_source_id, model}`；校验 slot 属于当前账号且未停用 |

- `agent_sources` 仅对同一 `user_id` 可见；管理台不跨账号。
- 主终端运行时从本地配置或用 `restore` 拉取，key 只驻留内存/本地安全存储，**不随任何房间帧、topic、日志下发**。

### 5.2 房间帧（`room.ts`）

**topic_create / topic_update** 新增可选字段：
- `dialogMode`: `'remote_agent' | 'controller'`（`controller` 时 `appId/actionId/projectId` 必须为空，`invokeArgs={}`；`remote_agent` 沿用现有 `complexBindingError` + `invokeArgs` 校验）
- `instanceId`: 必须指向本房间未停用且 `is_primary` 与角色相符的 slot。`remote_agent`：实例须为已上报该动作的分身/主终端实例；`controller`：任意未停用实例。
- 旧客户端不传 `dialogMode` 但 `kind='complex'` → 服务端按 `remote_agent` 补全（向后兼容）；都不传 → `''`（旧行为）。

**会话列表下发**：每条 topic 带 `dialogMode`、`instanceId`、`run`（见 §4.4）。
**下发目标**：`remote_agent` 仍按 `instance_id` 解析当前 `terminal_id` 投递 `bot_tasks`（`action=app.invoke`）；`controller` 解析到实例的 `bot_<slotId>`，由激活主终端的 worker-proxy 处理。

### 5.3 大厅锁（服务端强制）

- 消息落库前：`topic_id=''` 的消息仅允许 `kind ∈ {text, file}`；其他 kind 直接拒绝（`error.code='lobby'`）。
- `dispatchRemoteBots` / 推荐卡 / 确认卡 等一切指令入口：`topic_id=''` 一律不触发；文本里的 `@设备助手` 仅当普通文本保存（不解析、不回卡）。
- 旧客户端仍能连、能看/发文本文件；在大厅 `@` 不再有反应（预期行为）。
- 大厅指令的展示入口（@ 补全里的 bot、快捷指令菜单）在分身对话页的大厅视图隐藏；主终端本机助手能力收进 `controller` 会话（主终端实例自己的 controller）。

### 5.4 会话内规则（两模式统一）

- **一会话同一时刻一个在途轮次**：该 topic 有未终态 `bot_tasks` 时，新消息在落库前拒绝（`error.code='topic'`，提示「当前轮次进行中，等待完成或取消」）。沿用 remote-app-session §4.3 的既有规则并扩充到 controller。
- **离线统一排队**：目标实例离线时 `remote_agent` 不再直接报错，而是以 `pending` 入队，实例上线后投递；TTL 沿用 `taskTtlFor`，过期标 `expired` 并在会话里回终态卡。`controller` 模式本就如此。
- **新开对话 = 真新开**：controller 会话的上下文（聊天工具 `list_messages` 等）与设备助手长期记忆按 `topic_id` 隔离；`remote_agent` 靠 `app_session_id` 续接并清空新建。改名、归档不改上下文。

---

## 6. 远程 agent 进度与取消

### 6.1 执行端（`packages/app_core` + 无头 agent）

- `AppInvoker` 由 `Process.run` 改为 `Process.start`：逐行读 stdout/stderr，结束后与现状一致地产出 `AppInvokeReply`（`reply` / `sessionId`）。保持 argv 数组、不经 shell、cwd 由 `projectId` 解析等安全约束不变。
- `AppInvokeSpec` 新增能力标志 `streaming: bool`（默认 false）：声明该动作是否有行式事件流可归一化。仅对实测确认的动作开启（见 §10）。
- 事件适配器：每个 `streaming` 动作实现 `phase 解析`，把行事件映射到 §4.4 的 phase（如 OpenCode `--format json` 的 `text` / `tool` / `step-finish` 事件）；`sessionId` / 最终回复提取仍走现有 `_extractReply`。
- 未声明 `streaming` 的动作：只发粗粒度 `running → done/failed`，phase 记为 `working`；不伪造「思考中」。
- 节流：phase 变化或 ≥500ms 才上报；序号 `seq` 单调递增；`note`/`label` 长度 ≤80，不带原始输出/文件内容。
- **取消**：执行端收到 `bot_task_cancel` 时终止子进程树（`Process.start` 进程 + 子进程），回 `canceled`。所有 `remoteSession` 动作通用（归进程级能力），不依赖应用自身支持中断语义。

### 6.2 服务端与帧

- 执行端上行沿用 `bot task status` 帧：`status:'progress'` 时允许附 `phase`、`seq`（旧字段 `note` 继续带 label）。服务端更新 `bot_tasks.phase/phase_seq/progress`，**丢弃乱序/旧 seq**；`bot_task_progress` 下行增加 `phase`、`seq`（旧客户端忽略未知字段照常显示 `note`）。
- 进度帧只发给该会话可见的在线成员（按 topic 广播，不再只发触发者 requester）；重进会话由 topic 列表的 `run` 恢复当前状态。
- 终态：`postTaskProgressResult` 沿用（终态卡写 `message_update`，id `prog_<taskId>`），额外写终态 phase。
- 取消接口：沿用现有 `bot_task_cancel` 路径（主终端可取消本会话在途轮次）；UI 在进度卡提供「取消」。

### 6.3 UI

- 会话列表：状态徽标（`queued/thinking/tool_call/working/waiting_approval/done/failed/canceled` 对应短文案）。
- 会话内：进度卡（扩展 `ChatProgressBody`（`packages/chat_core`）渲染 phase 标签 + label + 取消按钮）；「等待审批」用现有确认卡体系。
- 顶部「最近对话」带状态点。

---

## 7. 迁移与清理

### 7.1 大厅清零（Room DO 内一次性，meta 标记 `lobby_reset_v1`）

对每个已存在的账号房间（`u_<uid>/lobby`、owner 的 `lobby`）：
1. 删除 `messages` 中 `topic_id=''`（或 NULL）的行；
2. 删除其关联的 `bot_tasks`（`topic_id=''` 或 `trigger_message_id` 命中被删消息）、对应 `agent_runs`（`topic_id=''` 或 `card_message_id` 命中）、`bot_confirm_origins`；
3. 重置 `reads.last_seq` 为清理后 `MAX(seq)`（无消息则 0）；
4. 写 meta `lobby_reset_at = now`；`room_sync`/握手响应带该字段；客户端发现 `lobbyResetAt` 变化即清空本地大厅消息缓存与已读态。
- 旧 `kind='complex'` 会话（非大厅）不受影响；任务群 `kind='group'` 的消息保留（`topic_id` 非空）。

### 7.2 存量主题回填（v1，已被 §7.3 取代）

见 §4.3（`complex → remote_agent`，`instance_id` 反查）。回填失败（无对应席位）不阻断，归「未归属实例」。
**v2 不再回填**：测试期分身会话直接按 §7.3 清除。

### 7.3 v2 分身对话全量清零（Room DO 内一次性，meta 标记 `satellite_dialog_reset_v2`）

当前分身会话均为测试数据，v2 上线时一次性清除，不做回填：

1. 删除 `topics` 中所有分身会话：`dialog_mode != ''`，以及 `kind='complex'`（含 `instance_id` 为空的旧会话）；
2. 连带删除这些 `topic_id` 的 `messages`、`bot_tasks`、`agent_runs`、`bot_confirm_origins`，并清理 `reads` 中对应已读态；
3. **保留** 大厅（`topic_id=''` 的 `text` / `file`）与任务群（`kind='group'`）；
4. 写 meta `satellite_dialog_reset_at = now`，`room_sync` / 握手响应带该字段；客户端发现变化后清空本地分身会话缓存；
5. 只跑一次：meta 标记存在即跳过；失败回滚该标记，下次重试。

---

## 8. 安全与兼容

- **Agent 源密钥**：AES-GCM（`AUTH_SECRET`）加密存库；列表/详情只给尾号；`restore` 需账号 owner 登录态、HTTPS；不进日志、不进房间帧、不进 topic。
- **类型不可提权**：`kind` 只由管理员发布时写入，且进签名定义；客户端验签后才能读取，不能自行把普通应用改成智能应用。准入同时要求 `kind = smart` 与动作级标志。
- **大厅**：服务端为唯一闸门，旧客户端也无法在 `topic_id=''` 发指令。
- **兼容**：
  - 旧客户端：可连、可看历史；无 `dialogMode` 字段按 `''`；`kind='complex'` 自动按 `remote_agent` 处理；进度帧多出的 `phase/seq` 被忽略。
  - 旧执行端：不上报 `streaming` → 只有粗粒度运行态；取消仍有效（进程级）。
  - 服务端/客户端版本需配套发布：先服务端（含大厅锁与迁移），再客户端（新页面与命名）。
- `AppInvokeSpec` 字段变化后需重新生成 `doc/capabilities.generated.md` / `capabilities.prompt.md` / `capabilities.html`（CI 校验）；`config/apps/*.json` 改动过 `tool/apps/build_snapshot.dart --check`。

---

## 9. 实施顺序与验收（v1，已完成；v2 见 §11）

| 阶段 | 内容 | 验收 |
| --- | --- | --- |
| **P0 命名与配置底座** | 导航 `cloud` 标题改「分身对话」；`agent_sources` / `worker_proxies` 迁移与接口；应用类型 `kind`（`0034` 取代原 `app_tags`）；内置 JSON 写 `"kind": "smart"`；两端分组与类型筛选；相关 dart/npm typecheck | 接口往返、加密落库、明文不回显；`kind` 校验与缺省 compatible；分身对话只出现智能应用 |
| **P1 会话模型与大厅锁** | `topics` 增列与回填；topic 帧与校验；三级分组数据（按 `instanceId`）；controller 会话创建与 topic 级上下文；大厅锁；大厅清零迁移与客户端缓存清理；页面重构（最近对话 / 实例树 / 会话） | 服务端校验用例；大厅发 `@` 无派发；旧 complex 会话出现在对应实例下；controller 新会话不继承旧上下文 |
| **P2 状态、进度与取消** | `AppInvoker` 流式化 + `streaming` 标志；OpenCode 适配；phase 帧/节流/seq；`run` 派生字段；进度卡徽标与取消；会话列表状态 | 真机 OpenCode：一轮内看到 thinking/tool_call；取消中止进程并落 canceled；重进会话显示当前状态 |
| **P3 文档与收尾** | `ui-conventions.md` 术语表（分身 / 实例 / 分身agent / 分身控制器 / Agent 源 / 分身对话 / 会话）；`remote-app-session-design.md` 标注被本文补充；能力文档再生；`tool/check.ps1` 全绿 | 门禁通过；文档一致 |

### 需先实测（不猜）

- **OpenCode**（本机 1.19.5）：`--format json` 行事件的字段清单与 phase 映射；确认能稳定拿到 `sessionId` 与最终回复（现有提取已实现，补事件映射）。
- **WorkBuddy / codebuddy**：`--help` 确认是否存在流式输出格式（当前已知 `--output-format json` 为整段对象）；**有则 `streaming: true`，无则只给粗粒度状态**，不得凭文档硬写。

---

## 10. 影响面清单（实施时对照）

- 服务端：`server/migrations/0033_*.sql`、`server/src/{index,accounts,secrets?,apps,room,slots,seats}.ts`
- 共享层：`packages/chat_core/lib/src/chat_models.dart`（`ChatTopic.dialogMode/instanceId/run`、phase 常量）、`chat_session.dart`（进度卡/取消/topic 级上下文）
- 应用层：`packages/app_core/lib/src/{app_definition,app_catalog_client,app_catalog_view,managed_app,app_invoke_spec,app_invoker,app_invoke_reply}.dart`（`kind`、`streaming`、`Process.start`）
- 主终端 UI：`lib/screens/chat_page.dart`（改名、大厅视图、实例树、会话视图）、`lib/screens/user_rooms_page.dart`（仅若共用文案）、`packages/app_kit/lib/core/nav_sections.dart`
- 配置/生成物：`config/apps/opencode.json`、`config/apps/workbuddy.json`、`config/apps/traecli.json`、`config/apps/traecli_intl.json`、`config/apps/qodercn.json`（`kind: "smart"`）、`assets/apps/snapshot.json`、`doc/capabilities.*`、`doc/ui-conventions.md`。`familyId` 只做产品族归属，不互斥；同一产品的区域版本用 `region`（`cn` / `intl`）+ 独立 id / 能力包 / 检测路径并存（如 `traecli` 与 `traecli_intl`、`trae_ide` 与 `trae_ide_intl`）。
- 文档：本文、`doc/satellite-dialog-naming-review.md`（已定稿）、`doc/remote-app-session-design.md`（标注补充关系）

---

## 11. v2 实施计划（2026-12-23）

| 阶段 | 内容 | 验收 |
| --- | --- | --- |
| **V2-P0 口径** | 更新本文 §2 / §7.3；`doc/ui-conventions.md` 术语表补「智能对话 / 分身对话 / 已安装 / 未安装」；确认分身控制器不出现 | 文档评审通过，无未决项 |
| **V2-P1 导航拆分** | `nav_sections.dart` 新增 `NavSectionId.satelliteDialog`（标题「分身对话」、`requiresAccount`、`group: terminal`）；`home_shell._buildSectionPage` 补分支；`kSatelliteNavSections` 保持只有 `cloud`；两个页面共用同一条 `sharedChatService` | 两个入口互不串页；漏 switch 分支编译失败；分身端侧栏不变 |
| **V2-P2 三级视图** | 从 `topics_page.dart` 抽离实例树；新建 `分身对话` 页面：在线/离线分身 → 智能应用（已装彩色 / 未装灰色）→ 会话；新建会话必须选已装智能应用 | 覆盖在线 / 离线 / 已装 / 未装 / 同应用多会话五条路径 |
| **V2-P3 迁移清零** | 服务端按 §7.3 清空分身会话（保留大厅与任务群）；客户端按 `satelliteDialogResetAt` 清本地缓存 | 旧会话不再出现；大厅与任务群不受影响；重复执行不误删 |
| **V2-P4 收尾** | 智能对话页移除分身实例树，只留大厅 + 任务群；删除「最近对话」「未归属实例」；离线会话只读输入框禁用；空态文案；`tool/check.ps1` 全绿 | 门禁通过；无残留入口 |

**v2 影响面（相对 v1 新增/改动）**

- 导航与宿主：`core/app_kit/lib/core/nav_sections.dart`、`desktop/lib/screens/home_shell.dart`
- 页面：`desktop/lib/screens/topics_page.dart`（拆出实例树）、`desktop/lib/screens/chat_page.dart`（大厅/任务群视图）
- 共享层：`core/chat_core` 模型无需改动；复用 `ChatDeviceStatus.slotId/kind/online/platform/apps` 与 `ChatTopic.instanceId/appId`
- 应用目录：`core/app_kit/lib/services/apps/app_catalog_store.dart`（读 `AppKind.smart` 全集）
- 服务端：`lg-server/src/room.ts`（§7.3 一次性清理与 meta）
- 分身端：不改（`kSatelliteNavSections` 仍只有「智能对话」）

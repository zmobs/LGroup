# 主题化对话派发与应用技能设计

状态：**四个阶段均已落地**（2026-12-09 讨论定稿并实施；§14 遗留项另排）。

> 更新（2026-12-10）：「对话即派发」的触发、名额与审批模型以 [cloud-chat-dispatch-design.md](./cloud-chat-dispatch-design.md) 为准；本文的主题、异步回填、任务中心与应用技能部分继续有效。

取代/修正：
- [cross-device-bot-design.md](./cross-device-bot-design.md) §13 决策 5 的「ACL 默认仅本机」——改为「主终端默认放行」。
- [chat-bot-design.md](./chat-bot-design.md) 中「分身端只接受结构化任务、@ 它等于报错」的交互——改为「对话即派发，异步回填」。

目标：让主终端用**对话**指挥多台分身执行任务，过程可追踪、上下文不串台、分身不装大模型。

---

## 0. 一句话架构

**一个大脑 + 一条任务线 + 一组应用技能。**

主终端的大模型负责理解与规划；主题（topic）是上下文容器与追踪单位；应用（app）是执行通道，决定可用动作与使用指南；分身只是校验参数、执行、回结构化结果，**永不装配 LLM**。

---

## 1. 决策记录

| 编号 | 决策 | 理由 |
|---|---|---|
| D1 | 主终端（`server_owner`）默认可调用所有已配对分身，不需要权限配置 | 配对本身就是主终端发起的授权；白名单把核心场景判成了越权 |
| D2 | 其他成员仍需设备显式授权 | 入口数量不受控时，ACL 不能默认放开 |
| D3 | 撤销手段保留三个：吊销分身凭据、设备能力开关、写操作确认卡 | 安全边界应是「配对关系 + 能力风险」，不是「发起人名单」 |
| D4 | 主题默认是**自动匿名主题**，由对话触发创建；手工主题可选保留 | 「聊着聊着转变方向」是常态，要求用户先建主题会打断心流 |
| D5 | 主题无描述字段；应用可空；跨设备 | 描述在匿名场景没人填，信息在时间线里 |
| D6 | 自动主题的名称可由 LLM 改；用户命名即固化 | 名称要跟着方向走，但不能让用户找不到东西 |
| D7 | `#` 只用于**选择**已存在主题，不创建、不改名 | 文本打错一个字就建主题，是灾难 |
| D8 | 全部异步：派发立即返回 taskId，结果事后回填 | 长任务（构建、CLI）不能阻塞对话 |
| D9 | 大输出走文件通道 + 按需分段读，**不做摘要** | 摘要需要模型（违背 D12），且丢证据 |
| D10 | 任务中心迁 SQLite；记录是**索引不是内容** | 主题/应用/发起人/结果这些维度用 JSON 全量重写会崩 |
| D11 | 主题归档后 30 天硬删除，级联任务/消息/文件；写操作与失败另留极简审计行 | 可追踪但轻量；审计只覆盖有副作用的动作 |
| D12 | **分身端永不装配 LLM**（不可协商） | 成本、密钥管理、行为可解释性、故障面 |

---

## 2. 术语

| 术语 | 含义 |
|---|---|
| 主题 / topic | 一次「要做什么事」的工作单元。跨设备；有生命周期；消息与任务都挂在它下面 |
| 自动主题 | 首次跨设备派发时静默创建，初始匿名，可被 LLM 命名 |
| 手工主题 | 用户显式创建，可绑定应用，名称冻结 |
| 应用 / app | 执行通道（opencode、workbuddy…），决定动作清单、参数 Schema、使用指南、风险等级 |
| 动作 / action | 应用下的一次具体调用，如 `workbuddy.run` |
| 任务 / task | 一次派发实例：`(topic, device, app, action, args)`，有 taskId 与生命周期 |
| 技能 / skill | 应用的结构化描述 + 使用指南，来自独立仓库，两段式注入模型 |

> **术语冲突提醒**：日记模块已经占用「主题（Topic）」（[diary-topic-entity.md](./diary-topic-entity.md)）。本方案指聊天侧的协作主题，数据层完全独立（日记主题在 `diary_annotations.db`，协作主题在房间 DO），互不影响。界面与全局搜索里建议显式区分（如「协作主题」或按模块上下文命名），避免两个「主题」混指。

---

## 3. 权限

### 3.1 判定规则

```
允许派发 ⇐ requester == server_owner（主终端）
        ∨ allowedRequesters 为空（设备显式放开所有人）
        ∨ allowedRequesters 包含 requester
```

- 服务端两个判断点都要加 owner 旁路：`dispatchRemoteBots`（自然语言 @）与 `handleBotTaskDispatch`（结构化派发），见 [room.ts:1384](../lg-server/src/room.ts#L1384-L1390)、[room.ts:1472](../lg-server/src/room.ts#L1472-L1478)。
- owner 来自 D1 的 `server_owner` 表，DO 已有 `readOwnerTerminalId()`（[room.ts:2595](../lg-server/src/room.ts#L2595)），无需新表。
- `device_bots.allowed_requesters_json` 的默认值不变（`[自身]`），只是语义变为「除主终端外的名单」。

### 3.2 仍然生效的闸门

- 能力开关：`app.invoke` 等写能力默认关闭，需设备本机开启。
- 写操作确认卡：在聊天室里由任意终端点确认，不可免确认。
- 吊销：主终端可吊销分身凭据，吊销后不再接受新任务。
- **群成员白名单**：手工协作主题（`origin == manual`）的「参与终端」即群成员白名单，
  `@` 派发时校验的是**目标机器人所在分身**是否在群里，不在则提示先勾选成员；
  主终端作为发起人始终有全部权限，不受此闸门限制。自动主题与大厅派发不受限
  （沿用「@ 谁就补谁」的动态行为）。大厅首次 `@` 会收到一次性拉群提示，不阻断派发。

---

## 4. 主题

> **2026-12-11 变更**：自动主题退役。大厅（未选群）`@` 分身时任务不挂主题、结果回大厅；
> 群只由用户手工创建（任务群），群决定上下文范围与可 @ 的成员。下表保留为历史设计，
> 「自动」列不再实现；`协作主题` 现在是任务群的内部名。

### 4.1 双轨（历史）

> **2026-12-13 补充**：在任务群之外新增 **复杂任务**（`kind=complex`）：唯一执行
> 分身 + 必选应用动作 + 必选项目，消息直达应用并续接同一段应用会话。任务群的
> 规则保持不变。见 [complex-task.md](./complex-task.md)。

| | 自动主题（默认） | 手工主题（可选） |
|---|---|---|
| 产生 | 首次跨设备派发时静默创建 | 「新建主题」对话框 |
| 初始名称 | 占位：`未命名 · HH:mm` 或首句截断 12 字 | 用户输入，1–24 字 |
| 描述 | 无 | 无 |
| 应用 | 可空，按任务定 | 可绑定；绑定后冻结 |
| 名称 | LLM 可改（受 §4.3 约束） | 创建后不可改 |
| 显示 | 列表带「自动」标记 | 正常显示 |

自动主题创建时记 `seed_seq`（触发创建的那条消息），其前若干条消息作为该主题的初始上下文，避免「主题凭空出现」。

### 4.2 状态机

```
open ──24h 无活动──▶ sleeping ──继续派发──▶ open
  │                      │
  └────── 手动/自动归档 ─┴──▶ archived ──30 天──▶ 硬删除
```

- `archived` 只读：可查看时间线，不可派发、不出现在 `#` 候选。
- 归档不删数据；硬删除走 §7.2 的级联。

### 4.3 命名与改名

自动主题的命名由主终端 LLM 通过工具完成，服务端校验：

```
topic_rename(name: string, reason?: string)
```

校验与限频：

- 调用者必须是主终端；主题 `origin == auto` 且 `name_source != user`；
- 状态为 `open` / `sleeping`；
- 每轮 ≤1 次，每主题生命周期 ≤5 次，间隔 ≥2 分钟；
- 重名（仅对已命名主题）拒绝，并把候选名回给模型；
- 每次改名写一行 `topic_name_history(topic_id, old, new, at, by)`。

用户在 UI 改名 → `name_source = user`，此后 LLM 改名一律拒绝。详情页提供「恢复上一个名字 / 固定当前名字」。

**触发时机写进提示词**：首轮理解完命名一次；之后只在方向明显变化时再改一次，不允许每轮都改。

### 4.4 `#` 候选

- 输入 `#` 弹出**未归档**主题候选（模糊匹配名称），显示「名称 · 状态 · 参与设备 · 最近活动」；
- 选中 = 本条消息绑定该主题，chip 出现；不新建、不改名；
- 已归档主题只出现在主题列表的搜索里。

### 4.5 上下文

- 每次触发只灌当前主题的历史 + 该主题内所有任务结果；主对话只给最近 N 条。
- 结果按 `topic_id` 路由，不串台。
- 自动跟进：任务完成后默认自动再跑一轮 LLM 汇报，可在设置里关闭。

---

## 5. 应用与技能

### 5.1 应用条目

应用仍以 `AppManagerService` 的 catalog 为唯一真源（[app_manager_service.dart:302](../lib/services/apps/app_manager_service.dart#L302)），每个应用声明：

- `id` / `name` / 平台与安装路径 / `pathCommand`；
- `invokes[]`：动作、参数 JSON Schema、argv 模板、超时、输出上限、是否写操作、是否支持会话续接；
- `defaultAction`：用户只说应用、不指定动作时使用。

### 5.2 技能仓库（独立仓库）

```
dobuilder-app-skills/
  catalog.json                 # 索引：appId / 最新版本 / 校验和 / 兼容的 DoBuilder 版本
  schema/skill.schema.json
  apps/
    opencode/
      skill.json               # 平台、动作、参数摘要、默认动作、风险、限制
      guide.md                 # 使用指南（≤4KB 进模型）
      examples/*.md
    workbuddy/
      skill.json
      guide.md
```

- **消费**：DoBuilder 内置构建时快照（离线可用，当前以本仓 `dobuilder-app-skills/` 子目录 + pubspec assets 形式提供）→ 运行时读本地 `skills/` → 可选检查更新（校验和/签名，原子替换，可回滚内置版）。`catalog.json` 的 `checksum` 已按 `skill.json` 的 sha256 填写；远端更新与签名校验尚未接。
- **编辑**：本地覆盖层 `skills.local/<appId>/guide.md` 优先于内置与远端，UI 可编辑、可恢复默认。
- **安全**：skill 文本是提示词内容，只接受官方仓库或用户显式导入；**绝不接受被控设备推送的 skill 文本**（分身只上报安装状态与版本）。

### 5.3 注入策略（两段式）

| 段 | 内容 | 时机 |
|---|---|---|
| 短卡（≤200 字） | 适用场景、动作列表、参数摘要、**目标设备安装状态** | 选工具时常驻 |
| 全文（≤4KB） | 参数细节、示例、版本差异、限制 | LLM 调 `app.guide(appId)` 时按需 |

### 5.4 设备状态

`app.status` 需要从「是否安装」扩展到「是否安装 + 版本」。技能按版本区间声明适用性；设备缺该应用时，派发前明确拒绝并提示，不让模型编参数。

---

## 6. 异步派发

### 6.1 工具形态

应用维度动态工具，有界暴露：

- 主题已绑定应用 → 只暴露该应用的动作；
- 主题未绑定 → 暴露**目标设备上已安装应用**的默认动作，LLM 选定后必须在回复里声明用哪个应用；
- 保留 `dispatch_task` 作为兜底（异常/动态场景）。

### 6.2 帧

| 方向 | 帧 | 说明 |
|---|---|---|
| C→S | `bot_task_dispatch` | 增 `topicId`、`appId`；带客户端幂等 `taskId` |
| S→owner | `bot_task` | 增 `topicId`、`appId` |
| owner→S | `bot_task_status` | 进度/运行/失败/超时/取消（已有） |
| owner→S | `bot_response` | 增 `file`（可选）与 `preview` |
| S→C | `bot_task_result` | 新增：`taskId`、`status`、`preview`、`file`、`durationMs`、`error` |
| S→C | `bot_task_progress` | 新增：进度文本 + 百分比（可选） |
| S→C | `topics_updated` / `topic_renamed` | 名册广播 |

### 6.3 结果与跟进

- 结果 ≤16KB：内联；>16KB：走 §6.4。
- 结果写入对应主题消息 + 更新 `bot_tasks` + 推送 `bot_task_result` 给发起者。
- 发起者若仍有该任务的待办（跟进窗口内），把结果作为上下文续跑一轮；否则只贴结果卡。

### 6.4 大输出三层

| 层 | 阈值 | 行为 |
|---|---|---|
| L1 内联 | ≤16 KB | 直接作为结果/消息正文 |
| L2 文件 | >16 KB | 上传 `/files`（R2，默认 90MB 上限），消息带文件卡；模型只看到预览前 2KB + 文件 id |
| L3 按需 | 任意 | LLM 调 `task_output(taskId, offset, limit)` 分段读取 |

- 超 90MB：拒收并提示「完整内容在本机日志」（任务中心 `logPath`）。
- **文件 URL 目前无鉴权**（[index.ts:569](../lg-server/src/index.ts#L569)），需加短期签名或独立前缀 + TTL 清理。

---

## 7. 任务中心

### 7.1 迁移到 SQLite（`tasks.db`）

沿用 `diary_annotations.db` 的 `sqflite_common_ffi` + `schemaVersion/onUpgrade` 模式（[diary_meta_database.dart:22](../lib/data/diary_meta_database.dart#L22)）。

```sql
CREATE TABLE task_records (
  id TEXT PRIMARY KEY,
  source INTEGER NOT NULL,          -- 枚举：quickTool/backup/automation/chatDispatch/chatExecution…
  status INTEGER NOT NULL,
  label TEXT NOT NULL,
  started_at INTEGER NOT NULL,
  finished_at INTEGER,
  run_id TEXT,
  initiator_id TEXT, initiator_name TEXT,
  target_terminal_id TEXT, target_name TEXT,
  topic_id TEXT, topic_name TEXT,   -- 名称快照，防主题被改名后历史失真
  app_id TEXT,
  remote_task_id TEXT,              -- 两侧关联键
  result_preview TEXT,              -- ≤200 字
  result_file_id TEXT,
  log_path TEXT, artifact_path TEXT,
  progress_completed INTEGER, progress_total INTEGER,
  error TEXT
);
CREATE INDEX idx_task_status  ON task_records(status, started_at);
CREATE INDEX idx_task_topic   ON task_records(topic_id, started_at);
CREATE INDEX idx_task_remote  ON task_records(remote_task_id);
```

原则：**任务记录存索引，聊天消息存过程，文件存大块内容。**
不存 `args` 全文（只存摘要），不存完整结果（200 字预览 + 文件 id），枚举存整数。

### 7.2 保留与级联

| 数据 | 保留 | 删除时机 |
|---|---|---|
| 任务记录 | 30 天（可配 30/90/永久） | 主题硬删除级联，或超期清扫 |
| 消息 | 跟随主题 | 主题硬删除 |
| R2 文件 | 跟随消息 + TTL 兜底 | 同上 |
| 审计行 | 1 年（可配永久） | 单独清扫 |

级联顺序：归档 → 30 天 → 删文件 → 删消息 → 删任务记录 → 删主题行 → `PRAGMA incremental_vacuum`。

### 7.3 审计（极简）

只记**有副作用的动作**（写操作、部署、构建、备份、`app.invoke`）与**所有失败任务**：

```sql
CREATE TABLE audit_events (
  ts INTEGER NOT NULL,
  role INTEGER NOT NULL,            -- 发起方 / 执行方
  actor_terminal_id TEXT, actor_name TEXT,
  target_terminal_id TEXT, target_name TEXT,
  app_id TEXT, action_id TEXT,
  topic_id TEXT, topic_name TEXT,
  outcome INTEGER NOT NULL,
  duration_ms INTEGER
);
```

单行约 120 字节，不存内容，不随主题级联删除（主题信息存快照）。

---

## 8. 服务端改动

- `topics` 表（DO）：`id/room/name/name_source/origin/app_id/status/created_by/created_at/seed_seq/last_active_at/archived_at`。
- `topic_name_history` 表。
- `messages` 增 `topic_id`（[room.ts:2173](../lg-server/src/room.ts#L2173)）。
- `bot_tasks` 增 `topic_id`、`app_id`、`result_file_id`、`result_preview`。
- 帧：`topic_create/topic_update/topic_rename/topic_list/topic_messages/topics_updated`、`bot_task_result`、`bot_task_progress`。
- `bot_response` 接受 `file`。
- ACL owner 旁路（§3.1）。
- 主题权限：房间内终端可建；创建者或主终端可归档；其他人只读。

## 9. 客户端改动

- `ChatService`：主题集合、待办任务表、`bot_task_result` 路由。
- `ChatBotRunner`：应用维度动态工具、`topic_rename` / `app.guide` / `task_output` 工具、结果续跑。
- `ChatPage`：主题 chip、`#` 候选、任务卡（设备/应用/动作/进度/结果/文件），并提供「协作主题」侧栏入口。
- 主题是云端聊天室的会话单位，界面叫「群组」：默认群「大厅」固定在最上面且不可删除，手工主题是「任务群」。列表由 `TopicsPage` 的导航形态嵌在 `ChatPage` **左侧**，选中即切换当前群的会话视图。
- `TaskCenterService`：内部换 SQLite 仓库，对外 API 不变；任务页加「主题/应用/设备/发起人」筛选与分页。

## 10. 分身端改动

- `RemoteBotAgent`：任务中心落账（执行方）、大输出上传、进度上报。
- `AppInvocationService`：会话句柄显式化（当前 session 存在设备 runtime，多会话会串台，[app_invocation_service.dart:144](../lib/services/apps/app_invocation_service.dart#L144)）。
- 设备档案上报应用版本（配合 §5.4）。

---

## 11. 分阶段

| 阶段 | 内容 | 验收 |
|---|---|---|
| P0 ✅ | ACL owner 旁路；任务中心迁 `tasks.db` + 导入旧 JSON；派发两侧落账 | 主终端 @ 分身不再报「无权使用」；任务页能看到发起人/耗时/结果 |
| P1 ✅ | 主题（双轨、状态机、chip、`#` 候选、列表/详情时间线） | 一条派发自动开主题；详情能看到完整进展；归档只读 |
| P2 ✅ | 异步结果回填 + 任务卡 + 文件三层 + LLM 改名 | 对话派发闭环；长任务不阻塞；大输出不撑爆上下文 |
| P3 ✅ | 应用技能仓库 + 动态工具（先接 opencode、workbuddy） | 指定应用即拿到正确动作与指南；设备未安装时提前拒绝 |

## 12. 测试清单

- ACL：owner 旁路放行、非 owner 仍拒、显式名单生效。
- 主题：状态机流转、24h 休眠、归档只读、`#` 候选只含未归档、同名规则。
- 改名：非 auto 拒绝、用户固化后拒绝、限频、重名拒绝、历史留痕。
- 任务中心：旧 JSON 导入、保留期清扫、级联删除、vacuum、筛选分页。
- 派发：幂等 taskId、结果回填路由到正确主题、跟进窗口、离线/超时/取消。
- 大输出：16KB 边界、文件上传与预览、分段读取、90MB 拒收。
- 技能：schema 校验、版本区间、安装状态、覆盖层优先级。

## 13. 风险

| 风险 | 处置 |
|---|---|
| 自动主题数量爆炸 | 列表按状态/应用折叠；30 天归档；默认只显示未归档 |
| LLM 频繁改名 | 限频 + 用户固化 + 留痕 + 可撤销 |
| 上下文被设备输出撑爆 | 三层传输 + 分段读 + 跟进窗口 |
| 文件 URL 泄露 | 短期签名或独立前缀 + TTL |
| 任务库增长 | 索引化 + 30 天 + incremental_vacuum |

## 14. 待定

1. ~~`opencode` 需要新增应用条目与技能包~~ 已补：`AppManagerService.catalog` 新增 `opencode` / `opencode.run`，技能包在 `dobuilder-app-skills/apps/opencode/`；两个应用都有 guide。
2. 文件鉴权方案（签名 vs 独立前缀 + TTL）未定。
3. 应用版本上报字段与 skill 版本区间的匹配规则未定。
4. ~~聊天侧「主题」与日记「主题」的界面命名需定一个说法~~ 已定：聊天侧界面统一叫「协作主题」，作为云端聊天室的附属面板；日记侧仍叫「主题」，嵌入日记页。
5. P2 遗留：自动汇报开关尚未进设置页（当前默认开启且只跟一轮）；主题硬删除尚未级联删除 R2 文件；文件 URL 鉴权仍未做（§6.4）。

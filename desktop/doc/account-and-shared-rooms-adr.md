# ADR：账号、用户级清单与共享聊天室（v1）

> 状态：已确认（2026-12-13）｜本文是实现依据，改动前先读
> 范围：Worker 账号体系（邮箱 + TOTP + 邀请）、用户级清单（工程 / 应用 / 插件）、共享聊天室 v0
> 关联：[cloud-platform-feasibility.md](./cloud-platform-feasibility.md)（放宽到多用户平台的完整分析，本文只落地其中「账号 + 清单 + 共享房间 v0」，不含插件市场、公开注册、全员群聊）

---

## 0. 决策摘要

| 编号 | 决策 | 状态 |
|---|---|---|
| D1 | 登录 = 邮箱 + TOTP，**不存密码**；一次登录 30 天免密 | 已定 |
| D2 | 第一个账号由 `ADMIN_TOKEN` bootstrap；此后**只能邀请注册** | 已定 |
| D3 | 邀请**绑定邮箱**、单次使用、7 天过期、128-bit 随机码、只存 hash | 已定 |
| D4 | 邀请配额：member 3 次**成功兑换**；owner 不限；同时最多 1 条在途 | 已定 |
| D5 | 账号级「工程存在」与设备级「已下载」分离；工程元数据上云，绝对路径永不上云 | 已定 |
| D6 | 复杂任务：账号目录有 = 可查；执行设备未下载 = 可拒绝，但文案必须是「未下载」 | 已定 |
| D7 | 删除「下属聊天室」页面，导航同位替换为「用户聊天室」 | 已定 |
| D8 | 主体聊天室 = 跨用户共享房间；v0 仅纯文本；owner 创建；member 只能加入 | 已定 |
| D9 | 共享房间走**用户级连接**（`role=user`），不动终端 `slot.room`，房间里没有设备机器人 | 已定 |
| D10 | v0 加入策略全部 `open`（登录即可加入）；审批流以后再加 | 已定 |

---

## 1. 背景与要解决的问题

现状（已核对代码）：

- 身份是**终端**：`terminals` + `terminal_slots`，token 永不过期，`server_owner` 单行（[0005_server_owner.sql](../lg-server/migrations/0005_server_owner.sql)、[auth.ts](../lg-server/src/auth.ts#L89-L152)）。
- 工程注册表是**房间级 + 每终端自报**：`projects` / `terminal_projects`，没人上报就删行（[room.ts](../lg-server/src/room.ts#L4867-L4942)）。
- 复杂任务要求「执行终端自己上报过该项目」（[room.ts](../lg-server/src/room.ts#L5108-L5116)），于是出现「执行终端还没有上报项目「X」」这种伪「工程不存在」错误。
- 分身侧的项目目录还有接缝缺陷：工程页写 `<分身>/projects/`，上报端读 `<分身>/`（[agent_runtime.dart](../lib/services/agent/agent_runtime.dart#L98-L105)、[#L374-L375](../lib/services/agent/agent_runtime.dart#L374-L375)、[remote_bot_agent.dart](../lib/services/chat/remote_bot_agent.dart#L85)）。
- 「下属聊天室」只是一个 topic 列表页，和终端聊天室左侧栏重复（[cloud_rooms_page.dart](../lib/screens/cloud_rooms_page.dart#L17-L42)）。

要建立的不变量：

> 同一个用户下，分身**永远能查到**账号里有哪些工程 / 应用 / 插件；
> 「这台设备没下载」是**设备状态**，不是「账号里没有」。
> 复杂任务可以因为「未下载」失败，不允许因为「查不到工程」失败。

---

## 2. 身份与认证（D1~D4）

### 2.1 邮箱 + TOTP，不存密码

- 账号标识：`email_norm = lower(trim(email))`，唯一。
- 第二因子：TOTP（RFC 6238，SHA-1 / 6 位 / 30 秒），secret 20 字节，`otpauth://totp/DoBuilder:<email>?issuer=DoBuilder&secret=...`。
- 服务端只做 `HMAC-SHA1`，Workers 上约 0.1ms，**免费版 10ms CPU 也够**（这正是取代 PBKDF2 的原因）。
- secret 加密存 D1：AES-GCM，密钥 `AUTH_SECRET`（64 位 hex = 32 字节）放 `wrangler secret`，不落库；
- 恢复码：~~注册时生成 10 个，只存 SHA-256，一次性使用；显示一次。~~
  **已停用（R2，2026-12）**：不再生成恢复码，`POST /api/auth/recover` 返回 410；
  丢认证器改走 `POST /api/auth/admin-reset`（`ADMIN_TOKEN` 鉴权，返回一次性新 secret）。
- 防重放：`totp_last_counter` 记录已用时间步，`counter <= last` 一律拒绝（覆盖 ±1 窗口内的重复提交）。
- 限流：账号 5 次失败锁 15 分钟；IP 10 次/10 分钟；不区分「邮箱不存在 / 码错误」的响应体。

**明确不做**：密码、密码哈希、邮件发送、公开注册、Passkey/WebAuthn、短信。

### 2.2 第一个账号（bootstrap）

```
POST /api/auth/bootstrap   Authorization: Bearer <ADMIN_TOKEN>
body: { email }
```

- `users` 表非空 → `409`，且接口此后永久不可用；
- 建 `role='owner'`，生成 TOTP secret，写入 `server_owner` 映射，返回 `otpauth://`（仅此一次）；
- 发 30 天会话；同时把现有 `terminals` / `terminal_slots` 回填 `user_id`。

### 2.3 邀请

表：

```sql
invites(
  id TEXT PRIMARY KEY,
  code_hash TEXT NOT NULL,          -- SHA-256(明文码)
  email_norm TEXT NOT NULL,         -- 绑定邮箱，兑换必须一致
  created_by TEXT NOT NULL,         -- 邀请人 user_id
  expires_at INTEGER NOT NULL,      -- 默认 now + 7d
  used_at INTEGER, used_by TEXT,    -- 单次使用
  revoked_at INTEGER,
  note TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL
)
CREATE INDEX idx_invites_creator ON invites(created_by, used_at);
```

规则：

| 规则 | 值 |
|---|---|
| 码长度 | 128-bit（16 字节 → 32 字符 hex），只存 SHA-256，明文只返回一次 |
| 有效期 | 7 天 |
| 使用 | 单次；兑换后 `used_at/used_by` 落库 |
| 邮箱 | 必填且绑定；兑换时 `email_norm` 必须完全一致 |
| member 配额 | `invites_used < 3`（按**成功兑换**计数） |
| 在途限制 | 每人同时最多 1 条未使用邀请；撤销后可再建 |
| owner | 不限配额 |
| 收回 | owner 可把 `users.can_invite` 置 0，并作废其未兑换邀请 |
| 审计 | `invite.created` / `invite.redeemed` / `invite.revoked` 写 `audit_log` |
| 邀请树 | `users.invited_by` 记录上级，便于追责与吊销 |

> 风险提示：3 次/人的邀请是裂变式的（每人最多再拉 3 人）。因此**账号吊销、邀请权开关、审计必须与邀请同时上线**，不能后补。

### 2.4 会话

- access：32 字节随机，1 小时，只在内存/内存加密文件；
- refresh：32 字节随机，30 天，D1 只存 SHA-256，**每次刷新轮换；旧 refresh 复用即撤销整条链**；
- refresh 落盘走 `SecretProtector`（DPAPI / 钥匙串）；
- 设备绑定：会话记 `device_id`（客户端生成 UUID）+ 名称/平台，用于「我的设备」与单设备撤销；
- 敏感操作（改邮箱、重置 TOTP、撤销其他设备、删除账号）要求**现场再输一次 TOTP**；
- `logout-all` 必须同时吊销该 user 的 sessions **与该 user 名下全部 terminal token**。

---

## 3. 用户级清单（D5~D6）

### 3.1 三态模型

| 状态 | 权威 | 用途 |
|---|---|---|
| 账号里有这个工程 | D1 `user_projects` | 决定「查得到」；永不因设备离线而消失 |
| 这台设备已下载 | D1 `user_project_devices.present` | 决定「能不能在该设备建复杂任务」 |
| 本机可用 | 设备本地目录 + `git remote` 规范化匹配 | 执行时的真实前提 |

### 3.2 表

```sql
user_projects(
  id TEXT PRIMARY KEY,               -- pj_<uuid>，稳定 id
  user_id TEXT NOT NULL,
  name TEXT NOT NULL,                -- ≤64
  remote_url TEXT NOT NULL,          -- 规范化 host/path；无 remote 为空串
  alias TEXT NOT NULL DEFAULT '',
  grp TEXT NOT NULL DEFAULT '',
  sort INTEGER NOT NULL DEFAULT 0,
  cloneable INTEGER NOT NULL DEFAULT 1,  -- 无 remote 的工程 = 0
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  deleted_at INTEGER,                -- 软删墓碑，查询仍能解释「已移除」
  UNIQUE(user_id, remote_url)        -- remote_url 非空时生效（空串另行处理）
);

user_project_devices(
  user_id TEXT NOT NULL,
  project_id TEXT NOT NULL,
  terminal_id TEXT NOT NULL,
  present INTEGER NOT NULL DEFAULT 0,
  last_seen_at INTEGER NOT NULL,
  PRIMARY KEY (terminal_id, project_id)
);

user_apps(
  user_id TEXT NOT NULL, app_id TEXT NOT NULL,
  enabled INTEGER NOT NULL DEFAULT 1,
  config_json TEXT NOT NULL DEFAULT '{}',   -- 不含密钥
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, app_id)
);

user_plugins(
  user_id TEXT NOT NULL, plugin_id TEXT NOT NULL,
  enabled INTEGER NOT NULL DEFAULT 1,
  installed_version TEXT NOT NULL DEFAULT '',
  source TEXT NOT NULL DEFAULT 'builtin',   -- builtin / market
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, plugin_id)
);
```

字段规则：

- `id` 用 `pj_<uuid>`，**不用 remote URL 当主键**（仓库改名不换 id）；跨设备匹配一律用规范化 `remote_url`；
- 绝对路径**永不上云**；本地路径只存在于设备端的 `recent_projects.json`；
- 无 remote 的工程允许入目录（`cloneable=0`），其他设备只知道「存在但不可下载」；
- 上报只做 **presence upsert**，不再删除目录行；删除只能显式（`deleted_at` 墓碑）；
- 应用 id 来自 `packages/app_core` 目录；插件 id 来自插件注册表 / `market_plugins`。

### 3.3 上报语义变更（服务端）

- `auth.projects` / `projects_report` 的语义：从「注册工程」改为「**这台设备已有这些工程**」；
- 处理：对每项按规范化 remote 找/建 `user_projects`（该 user 下），再 upsert `user_project_devices(present=1)`；
- 本次清单里缺席的设备工程 → `present=0`（保留行，只改状态）；
- **不再有**「没有任何终端引用就删行」的逻辑；
- 旧 `projects` / `terminal_projects` 保留一个版本只读，用于回滚；下个版本删除。

### 3.4 API

```
GET    /api/me/inventory?since=<rev>
   → { rev, projects:[{id,name,remoteUrl,alias,grp,cloneable,
                       presence:[{terminalId,present,lastSeenAt}]}],
       apps:[...], plugins:[...] }

POST   /api/me/projects           { name, remoteUrl?, alias?, grp? }   → 显式添加
PATCH  /api/me/projects/:id       { name?, alias?, grp?, sort? }
DELETE /api/me/projects/:id                                           → 软删墓碑
PUT    /api/me/apps/:appId        { enabled, config? }
PUT    /api/me/plugins/:pluginId  { enabled, installedVersion?, source? }
```

- 认证：人用会话 Bearer；设备用 `x-terminal-id` + `x-terminal-token`（服务端解析出 `user_id`）；
- 服务端拒绝任何形如绝对路径的字段（`^[A-Za-z]:\\`、`^/`、`file://`）；
- `rev` 为单调递增的用户级版本号，客户端按 `since` 增量拉。

### 3.5 复杂任务的新校验

```ts
// 顺序不能反：先账号存在性，再设备可用性
if (!userProject) return '这个工程不在你的账号里（可能已被移除）';
if (!presence(executorTerminal, userProject)) {
  return `执行分身还没有下载「${userProject.name}」：先在分身上克隆或添加这个工程`;
}
```

- 客户端项目下拉改为**列账号全量工程**，按选中执行终端的 presence 置灰并显示「未下载」；
- 派发时（`dispatchComplexMessage`）保留 presence 复核，错误文案同上；
- 旧的「执行终端还没有上报项目」文案删除，避免再次误导。

### 3.6 分身与 CLI

- 分身上报前，**先统一工程目录**：`RemoteBotAgent` 与工程页共用 `ProjectRepository(projectDataDirectory)`（P0 前置修复）；
- CLI 新增/扩展：

```bash
dobuilder-agent inventory [--json] [--refresh]
dobuilder-agent project list [--all|--remote|--local] [--json]
dobuilder-agent app list [--json]
dobuilder-agent plugin list [--json]
```

- 数据源：`GET /api/me/inventory`（终端 token 认证，**分身不需要登录**）；
- 启动时预热缓存 `<config>/inventory.json`；断网读缓存；
- **退出码区分「空清单（0）」与「查询失败（例如 3）」**；查询失败绝不能打印成「没有工程」。

---

## 4. 共享聊天室 v0（D7~D10）

### 4.1 模型

| | 私有房间 | 主体聊天室（共享） |
|---|---|---|
| 归属 | 一个 user | 跨 user，owner 创建 |
| 名字 | owner：`lobby`；member：`u_<uid>/lobby` | `g_<roomId>` |
| 连接 | `role=agent` / `role=chat`（终端 token + slot） | **`role=user`（用户会话 token + 成员关系）** |
| 内容 | 任务群、复杂任务、设备机器人、文件 | **仅纯文本** |
| 设备信息 | 有 | **没有**（不注册 bot，不上报主机名/IP/RustDesk） |

**默认房间**：bootstrap 时创建 `DoBuilder 用户交流`（`join_policy='open'`），登录用户可加入。

### 4.2 v0 能力边界

**做**：

- 房间目录（列表 / 加入 / 退出 / 进入）
- 纯文本消息（≤2000 字）+ 历史分页（keyset by seq）
- 成员列表 + 在线状态
- 未读/已读游标（`last_read_seq`）
- 作者删除自己的消息；owner 删除自己创建房间里的任意消息、踢人
- owner 创建房间（≤20 个）；member 只能加入
- 保留期 7 天，到期 alarm 清理

**不做**（写进代码分支守卫，返回 403 而不是静默失效）：

- 任务群 / 复杂任务 / `bot_task` 派发
- `@` 机器人、设备名册
- 文件上传下载
- 替换/引用消息、表情回应等富交互

### 4.3 表与接口

```sql
shared_rooms(
  id TEXT PRIMARY KEY, name TEXT NOT NULL, created_by TEXT NOT NULL,
  join_policy TEXT NOT NULL DEFAULT 'open',   -- open（v0 唯一实现）
  status TEXT NOT NULL DEFAULT 'active',
  created_at INTEGER NOT NULL, deleted_at INTEGER
);
shared_room_members(
  room_id TEXT NOT NULL, user_id TEXT NOT NULL,
  role TEXT NOT NULL DEFAULT 'member',
  joined_at INTEGER NOT NULL,
  last_read_seq INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (room_id, user_id)
);
```

```
GET    /api/me/rooms              → { defaultRoomId, rooms:[{id,name,members,online,joined}] }
POST   /api/rooms                 { name }            owner only
POST   /api/rooms/:id/join
POST   /api/rooms/:id/leave
DELETE /api/rooms/:id                                 owner（软删）
GET    /api/rooms/:id/members
GET    /api/rooms/:id/messages?before=<seq>&limit=50
WS     /ws?room=g_<roomId>&role=user                  用户会话认证 + 成员校验
```

- 房间 key 由服务端派生，**不接受客户端任意串**（`shared_rooms` 里查得到才放行）；
- **角色解析必须扩展**：现在 `room.ts` 对未知 role 一律回落成 `chat`（`return role === 'agent' || role === 'proxy' ? role : 'chat'`），不改这一处，`role=user` 会被当成聊天连接并走去验终端凭据；改动点：白名单加入 `'user'`，并在 auth 分支里走「会话 token + 成员校验」；
- 消息存**独立的 `SharedRoom` DO**（新 class，复用 Room 的消息行结构，不继承私有房间的能力面）；
- 目录里的 `members/online` 可由 D1 + DO 聚合，或 D1 缓存最近活跃（每条消息更新一次即可）。

### 4.4 安全与治理

| 项 | 规则 |
|---|---|
| 认证 | `role=user` 必须带有效会话 access token（不是终端 token） |
| 成员 | 每个 WS 连接校验 `shared_room_members` 有该 user |
| 限速 | 1 条/秒、30 条/分钟/用户，超限 `429` |
| 内容 | 纯文本；长度 2000；拒绝空消息 |
| 隐私 | 不展示主机名、IP、RustDesk ID、设备名；只有显示名 + 头像 |
| 踢人 | owner 删除成员关系；该成员的连接在下一帧被拒绝并断开 |
| 删除 | owner 可删任意消息；作者可删自己的 |
| 保留 | 7 天；DO alarm 清理；不参与 30 天私有房间策略 |
| 越权用例 | 非成员读历史 / 非成员发消息 / member 建房 / member 删他人消息，必须有测试 |

### 4.5 客户端 IA

- `lib/core/nav_sections.dart`：`cloudRooms` 的标题改为 **用户聊天室**，页面从 `CloudRoomsPage` 换成新的 `UserRoomsPage`；同步 `test/nav_sections_test.dart` 与 `test/app_sidebar_test.dart` 的文案断言；
- 大厅 / 任务群 / 复杂任务列表**不动**，继续由终端聊天室左侧栏承担（`topics_page.dart`）；
- 打开共享房间 = 第二条连接（`role=user`），私有连接不断；界面顶部显示「共享房间 · 只读边界」提示；
- 未读角标：共享房间按用户级连接统计，不与私有房间混算。

---

## 5. 迁移（0017~0019）

| 迁移 | 内容 |
|---|---|
| `0017_accounts.sql` | `users`（含 `invited_by` / `invite_quota` / `invites_used` / `can_invite` / `totp_secret_enc` / `totp_last_counter` / `recovery_hashes` / `role`）、`sessions`、`invites`、`audit_log`；`terminals` / `terminal_slots` / `pairing_codes` / `proxy_*` / `usage_daily` 加 `user_id` |
| `0018_inventory.sql` | `user_projects` / `user_project_devices` / `user_apps` / `user_plugins` / `users.inventory_rev` |
| `0019_shared_rooms.sql` | `shared_rooms` / `shared_room_members` |

部署顺序：

1. 先发**服务端**（新表建好，旧接口不变；新接口对旧客户端 404/405，客户端据此降级）；
2. 再发客户端（先探测 `/api/auth/state`，404 则按旧逻辑走）；
3. 你执行一次 bootstrap，把现有终端回填到 owner 名下；
4. 客户端连上后重新上报 presence（目录自然重建，不需要迁移脚本）；
5. `lobby` 保持原名归 owner；member 首次登录时用 `u_<uid>/lobby`；
6. 旧 `projects` / `terminal_projects` 只读一个版本，下版删除。

回滚：

- 服务端保留 `INVENTORY_MODE=do|d1` 开关一个版本（默认 `d1`，空则回退 DO 读）；
- 客户端云端功能全部可关（未登录/接口 404 → 退回本地功能），不影响日记/保险箱/工程/备份。

---

## 6. 非目标（明确不做）

- 公开注册、邮箱发信、密码登录、2FA 以外的认证方式；
- 共享房间里的任务群 / 复杂任务 / 文件 / 机器人；
- member 创建共享房间、审批制加入、房间改名/转让；
- 插件市场改造（`market.ts` 已有半成品，本次只关联 `user_plugins`）；
- 多租户计费、配额计费、内容审核后台；
- 私有房间的跨用户访问（member 的私有房间与 owner 完全隔离，靠 `u_<uid>/` 命名空间）。

---

## 7. 风险与对策

| # | 风险 | 对策 |
|---|---|---|
| 1 | 邀请裂变被滥用 | 邮箱绑定 + 3 次配额 + 在途 1 条 + owner 收回权 + 审计 + 账号吊销 |
| 2 | 丢手机/认证器 | 恢复码已停用（R2）；owner 用 `ADMIN_TOKEN` 调 `/api/auth/admin-reset` 重置，成员找 owner 重置 |
| 3 | 30 天会话被窃 | refresh 轮换 + 复用即撤销 + 设备列表 + `logout-all` 连带吊销终端 token |
| 4 | TOTP 在线爆破 | 双维度限流 + 锁定 + 常数时间比较 + 不泄露账号存在性 |
| 5 | 共享房间串数据 | 独立 DO + 成员校验 + 无设备信息 + 越权用例覆盖 |
| 6 | 共享房间刷屏 | 1/s、30/min、2000 字上限、7 天保留、owner 踢人/删消息 |
| 7 | 账号目录与本地清单漂移 | 云端是「存在」唯一权威；本地只报 presence；冲突以云端为准并显示「本机已移除」 |
| 8 | 旧客户端/旧服务端不兼容 | 服务端先发；客户端探测降级；旧接口保持 403 可读文案 |
| 9 | 单 Worker 被刷 | 登录/兑换/建房/发消息全局限流；房间数 ≤20、成员 ≤200 |
| 10 | 迁移打断现网 | `lobby` 不改名；终端 token 不动；只加列；可回滚 |

---

## 8. 分期与验收

| 阶段 | 内容 | 验收 | 人日 |
|---|---|---|---|
| P0 | 分身工程目录统一（工程页 / 上报端同一 repository）+ 回归测试 | 分身工程页加入工程后，上报 payload 含它 | 1 |
| P1 | 0017 + `/api/auth/*`（bootstrap/login/redeem/refresh/logout/logout-all/me）+ TOTP + 恢复码 + 限流 | 无密码登录；错码锁定；恢复码可用；旧终端不受影响 | 3~4 |
| P2 | 0018 + `/api/me/inventory` + 上报改 presence + 客户端合并缓存 | 两台设备同账号看到同一份工程目录；未下载项可见 | 4~6 |
| P3 | 复杂任务两级校验 + 表单按 presence 置灰 + 文案 | 未下载时提示「执行分身还没有下载」，不再出现「没有上报项目」 | 1~2 |
| P4 | 0019 + `SharedRoom` DO + 房间/成员/消息接口 + 限速/保留 | 两个账号能进同一房间聊天；越权用例全绿 | 3~4 |
| P5 | 客户端：登录页、用户聊天室页、第二条连接、设备管理 | 加入默认房间收发消息；私有连接不受影响 | 5~6 |
| P6 | 迁移、部署、文档、测试、回滚演练 | 现网终端不断线；旧客户端可用 | 2~3 |
| **合计** | | | **19~26** |

> 顺序：P0 → P1 → P2 → P3 → P4 → P5 → P6。P1/P2 完成即解决当前「工程没上报」问题；P4/P5 是新增的用户聊天室。

---

## 9. 待办与后续

- 共享房间的审批制加入（`join_policy='approval'`）与房间管理员；
- member 私有房间的配额（房间数 / 消息数 / 存储）；
- 共享房间文件与图片（需要先做成员校验与签名 URL）；
- 替身网页（`stand_in/`）用 `role=user` 加入共享房间；
- 账号注销的级联删除（D1 + DO + R2 前缀）与导出。

---

## 10. 证据索引

服务端：`server/src/{auth,index,room,shared,market}.ts`、`server/migrations/0005_server_owner.sql`、`0006_terminal_slots.sql`、`0016_plugin_market.sql`、`server/wrangler.toml`；关键点：`verifyTerminal` 的房间硬校验（`auth.ts:89-152`）、项目注册表与删除逻辑（`room.ts:4867-4942`）、复杂任务校验（`room.ts:5090-5116`）。
客户端：`lib/core/nav_sections.dart`（`cloudRooms`）、`lib/screens/cloud_rooms_page.dart`、`lib/screens/chat_page.dart:2046-2075`、`lib/screens/topics_page.dart:1617-1716`、`lib/services/chat/remote_bot_agent.dart:584-627`、`lib/services/agent/agent_runtime.dart:98-105,374-383`。
分身：`agent/lib/src/cli.dart:47-107`、`agent/lib/src/protocol.dart:209-252`、`agent/lib/src/runtime/project_registry.dart`。

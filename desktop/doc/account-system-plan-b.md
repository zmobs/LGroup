# B 方案实施计划：账号体系重构 + 登录即终端

> 状态：**P1~P4 已实施（2026-12-14）**，实施记录见 §10｜2026-12-14
> 前置阅读：`doc/account-and-shared-rooms-adr.md`（账号/清单/共享房间的已落地设计）
> 本文只描述「B 方案」的增量：**登录提升为应用级能力，登录即自动获得本机终端凭据**，并顺带梳理账号 / 终端 / 房间 / 保险箱四层身份。

---

## 0. 目标与不变量

**目标**

1. 账号登录是应用级入口，不再是「用户聊天室」页里的一个表单。
2. 登录后，本机自动获得（或轮换）一个归属该账号的**终端**，终端聊天室立即可用，不需要再走配对/申领。
3. 保险箱密码只用于数据模块（保险箱、备份，以及将来需要密钥的数据模块），与账号登录彻底解耦。
4. 分身（无头 agent / 分身 UI）仍走配对，但配对出的终端必须归属到主账号（补上当前缺失的 `user_id` 绑定）。

**不变量**

- **账号 = 人**：邮箱 + TOTP，云端会话；跨设备。
- **终端 = 设备**：`terminals` 一行，属于且只属于一个账号；一台设备同时只有一个有效终端。
- **房间 = 协作边界**：owner 的 `lobby` 与 member 的 `u_<uid>/lobby` 互不可见。
- **保险箱 = 本机密钥**：永不上云，登录绝不缓存/代理解锁。
- 任何跨账号读取（工程、消息、文件、房间成员）都必须被服务端拒绝，而不是靠客户端不显示。

---

## 1. 现状（已核对代码，2026-12-14）

| 层 | 现状 | 问题 |
|---|---|---|
| 账号 | `0017` 已建 `users` / `user_sessions` / `invites`；`/api/auth/*` 已上线；生产已有 owner `zmobs0@163.com` | 登录只存在于「用户聊天室」页 |
| 终端 | `terminals.user_id` 列存在，但只有 bootstrap 时回填过；`POST /api/terminals` 在 owner 认领后关闭；配对是唯一新增终端入口 | 登录不会产生终端；新配对终端 `user_id` 为空 |
| 配对 | `pairing_codes` 有 `user_id` 列，但 `pairOffer` 不写；`pairClaim` 建 terminal 时不写 `terminals.user_id` / `terminal_slots.user_id` | 分身终端不属于账号 → 清单/presence 鉴权拿不到 user |
| 房间 | `server_owner` 单行 + 默认 `lobby`；`verifyTerminal` 按 `slot.room` 硬校验 | 多账号没有房间命名空间；member 会与 owner 同房 |
| 客户端 | `AccountService` 在 `UserRoomsPage` 内部 new；`TerminalProvisionService.create` 打 `/api/terminals`（仅在无 owner 时可用）；`ChatPage` 被 `requiresUnlock` 挡在保险箱后 | 登录不是全局状态；登录后仍拿不到终端 |
| 导航 | `终端聊天室`、`用户聊天室` 都是 `requiresUnlock: true`（`lib/core/nav_sections.dart`） | 云端功能被保险箱挡着，方向反了 |

关键代码位置：

- `server/src/index.ts`：`/api/terminals`（仅引导期）、`pairOffer`、`pairClaim`、`handleWebSocket`
- `server/src/auth.ts`：`verifyTerminal`、`findActiveSlot`
- `server/src/accounts.ts`：会话、邀请、`userFromSessionToken`、`ensureDefaultSharedRoom`
- `server/migrations/0005_server_owner.sql`、`0006_terminal_slots.sql`、`0017_accounts.sql`
- `lib/services/chat/account_service.dart`、`terminal_provision_service.dart`、`chat_credentials_store.dart`
- `lib/screens/user_rooms_page.dart`、`chat_page.dart`、`home_shell.dart`
- `lib/core/nav_sections.dart`、`lib/screens/home_shell.dart` 的 `requiresUnlock` 门禁

---

## 2. 目标架构

### 2.1 四层身份

```
账号 Account（邮箱 + TOTP，云端）
  └─ 会话 Session（access 1h / refresh 30d，云端 D1）
       └─ 终端 Terminal（设备，设备 id 唯一，per-account）
            └─ 房间 Room（owner: lobby；member: u_<uid>/lobby）
保险箱 Vault（本机密码，仅数据模块；与上面三层无关）
```

认证矩阵：

| 入口 | 凭据 | 说明 |
|---|---|---|
| 账号 API（`/api/me/*`） | `Authorization: Bearer <access>` | 人的操作：设备、清单、邀请、用户聊天室 |
| 终端 WS / 聊天 API | `x-terminal-id` + `x-terminal-token` | 设备身份：终端聊天室、任务派发、presence |
| 共享房间 WS | 会话 access（`role=user`） | 人参与跨用户聊天，不占终端名额 |
| 保险箱 | 本机密码 | 只解锁数据模块，永不上网 |

### 2.2 登录流程（客户端）

```
启动
  → AccountController.load()（读 DPAPI 会话）
  → 有会话：静默校验（必要时 refresh）
  → 无会话：显示登录页（邮箱 + TOTP / 邀请码兑换）
  → 登录成功
      → 调 POST /api/me/terminals（带 deviceId）领取/轮换本机终端凭据
      → ChatCredentialsStore 写入（文件带 userId，换账号时清除）
      → 终端聊天室、用户聊天室、账号清单同时可用
  → 退出登录：撤销会话 + 终端 token；清账号级缓存（inventory/rooms/chat 凭据）
```

启动策略建议 **软门禁**：未登录可用日记/工程/备份等本地功能；点云端功能时引导登录。若产品决定强制登录，登录页改为启动首屏，但「离线使用」逃生口要保留（否则没网不能写日记）。

### 2.3 登录即终端（服务端新增）

```
POST /api/me/terminals
Authorization: Bearer <access>
{ "deviceId": "<本机持久 id>", "name": "Windows 主力端", "platform": "windows",
  "artifact": "primary|satellite", "label": "办公机" }
→ 200 { "terminalId": "term_...", "token": "<明文，只返回一次>",
        "room": "lobby", "slotId": "slot_...", "isOwner": true,
        "createdAt": ..., "rotated": true|false }
```

规则：

- `deviceId` 由客户端生成并持久化（`<数据目录>/device.json`），**不用硬件指纹**（换网卡/重装会漂移）。
- 唯一键：`UNIQUE(user_id, device_id)`；同一设备重复登录 → **轮换 token**（旧 token 立刻失效），返回同一 terminal id。
- 新设备 → 建 `terminals` 行 + `terminal_slots` 行（同事务/顺序写），room 按账号派生：
  - owner → `lobby`
  - member → `u_<uid>/lobby`（房间命名空间，见 §2.4）
- `artifact` 只做展示与能力裁剪参考，不作为授权依据（客户端可伪造）。
- 每账号设备上限（建议 10），超限返回 409 并提示先撤销旧设备。
- 并发：先 `INSERT ... ON CONFLICT DO NOTHING` 抢 device 行，再更新 token；失败方读已有行并轮换。
- 审计：`terminal.provisioned` / `terminal.rotated` / `terminal.revoked`。

配套：

```
GET    /api/me/terminals          → 设备列表（id/name/platform/lastSeen/createdAt/current）
DELETE /api/me/terminals/:id      → 吊销（连带 revoke slot、清 presence、断开 WS）
POST   /api/me/terminals/:id/rotate → 手动轮换（用于怀疑泄露）
```

### 2.4 房间与租户隔离（邀请已开放，必须一起做）

- owner 账号：房间仍是 `lobby`（零迁移）。
- member 账号：`u_<userId>/lobby`，由服务端从会话派生，**不接受客户端任意房间串**。
- `terminal_slots.room`、`pairing_codes.room`、`verifyTerminal` 的 room 校验全部走派生后的房间。
- R2 文件 key 加用户前缀：`files/<userId>/<room>/<fileId>`；旧 `lobby/<fileId>` 保留一个版本可读。
- `usage_daily` / `proxy_*` / `download_tickets` 补 `user_id`（0017 已加部分列，检查漏项）。
- `server_owner` 从「全局唯一」改为「每账号一个 owner 终端」：保留表做兼容，但 owner 判定改为 `terminals.user_id + users.role='owner'`，或新增 `user_owner(user_id PK, terminal_id)`。
- 共享房间（`g_<roomId>`）已有独立 DO，不受影响；继续用会话 token。

### 2.5 分身/配对（保持配对，但补齐归属）

- `pairOffer`：写入 `pairing_codes.user_id`（= 调用者终端的 user，owner 必填）。
- `pairClaim`：建 terminal 时写 `terminals.user_id`、`terminal_slots.user_id`，并校验 pairing code 的 user 与 slot 的 user 一致。
- `slots.ts` 新建名额时写 `user_id`（从调用者终端解析）。
- 存量数据回填（0020 迁移）：
  - `terminals.user_id` 为空的行：按 `server_owner` → 第一个 owner 账号；否则按 `terminal_slots.user_id`；再否则按 owner 账号兜底（单用户期安全）。
  - `terminal_slots.user_id` 空：同上。
  - `pairing_codes.user_id` 空：未使用且未过期的码直接作废（避免无主终端）。
- 分身 UI 是否支持账号登录：**v1 不做**。分身通过配对获得终端，归属主账号；后续若需要，可让分身 UI 登录后走「satellite 终端」的申领，但要先解决「同一设备两个身份」的问题。

### 2.6 保险箱与导航门禁

- `requiresUnlock: true` 只保留：保险箱、备份；其他数据模块按实际是否读密钥决定。
- `终端聊天室`、`用户聊天室`：`requiresUnlock: false`，只加 `requiresAccount`。
- 进入数据模块才弹保险箱解锁；解锁仍是进程内一次（可后续加自动锁定）。
- 文案：账号对话框明确「账号用于云端协作；保险箱只保护本机数据，两者独立」。

### 2.7 IA

```
云端组：
  八爪鱼          ← 保留（配对准入管理）
  终端聊天室      ← 去掉保险箱门禁；未配对时仍显示配对引导（卫星）
  用户聊天室      ← 只做房间列表；未登录显示「登录账号」
  智能大脑        ← 保留
侧栏底部：
  未登录            ← 账号入口（见 2026-12 调整）
  头像 + 昵称/邮箱   ← 已登录时展示账号 identity
```

> 2026-12 调整：账号不再是侧栏一级分区。入口固定在左下角账号按钮，点开模态
> 对话框（未登录 = 登录框，已登录 = 账号 / 设备 / 退出）；云端分区未登录时也
> 弹这个对话框，登录成功后继续切到原目标分区。已登录时该按钮展示像素头像、
> 昵称与邮箱，点击仍打开账号对话框。

账号对话框内容：

- 未登录：邮箱 + TOTP 登录；邀请码兑换；主账号从本机 bootstrap 记录出二维码。
- 已登录：邮箱/角色；我的设备（列表 + 撤销 + 当前设备标记）；生成邀请（绑定邮箱）；
  退出登录（本机 / 全部设备）。

> 2026-12 调整：账号对话框不再承载「重置认证器 / 重置成员认证器」。`ADMIN_TOKEN`
> 是服务器最高权限口令，放在主力端账号页意味着任何能打开这台电脑的人都能重置
> 任意账号。该能力已整体挪到独立管理台 `admin_console/`（仅 Windows 桌面，
> 口令只存内存、关闭即清除），服务端 `POST /api/auth/admin-reset` 契约不变。

---

## 3. 服务端改动清单

### 3.1 迁移 `0020_terminal_identity.sql`

```sql
ALTER TABLE terminals ADD COLUMN device_id TEXT NOT NULL DEFAULT '';
CREATE UNIQUE INDEX IF NOT EXISTS idx_terminals_user_device
  ON terminals (user_id, device_id) WHERE device_id <> '';

-- 房间命名空间（member）
-- 无新表；room 字符串由服务端派生

-- 回填：见 §2.5
```

（D1 支持 partial unique index；若 wrangler 校验失败，退回普通唯一索引 + 应用层判空。）

### 3.2 新模块 `server/src/terminals.ts`

- `handleMyTerminals(request, env, url)`：GET/POST/DELETE/rotate。
- `provisionTerminal(env, user, input)`：核心逻辑（设备唯一、token 轮换、slot 创建、房间派生）。
- 依赖 `accounts.ts` 的 `userFromRequest`、`userForTerminalId`、`bumpInventoryRev`。
- 复用 `randomHex`、`sha256Hex`、`ensureBootstrapSlot`（改造为可传 user/room）或新写 `createSlot`。

### 3.3 `index.ts`

- 新增 `/api/me/terminals` 路由（放在 `/api/me/` 清单之前匹配）。
- `pairOffer` / `pairClaim` 写 user 归属。
- `/api/terminals` 保留引导期行为，但增加注释：登录后客户端不再走它。
- `verifyTerminal` 的 room 校验不变，但 slot.room 现在由账号派生。

### 3.4 `slots.ts`

- 新建名额写 `user_id`；列出/撤销时按 user 过滤，owner 仍可跨设备管理自己账号内的名额。

### 3.5 审计与限流

- 新增动作：`terminal.provisioned` / `terminal.rotated` / `terminal.revoked` / `account.switch`（客户端）。
-  provisioning 限流：每账号 10 次/小时、每 IP 30 次/小时；失败返回 429。

---

## 4. 客户端改动清单

### 4.1 全局账号状态

- 新增 `lib/services/chat/account_controller.dart`：
  - 持有 `AccountService` + 当前 deviceId + 本机 terminal 凭据；
  - `load()` / `login()` / `redeem()` / `logout({all})` / `ensureTerminal()`；
  - `ValueListenable` 暴露 signedIn/user/terminalReady。
- `main.dart` 创建、`app.dart` 注入 `HomeShell`；`UserRoomsPage`、`AccountPage`、`ChatPage` 共用。
- 换账号：清除 `account/session.json`、`chat/credentials.json`、`cloud_inventory.json`、共享房间连接；重新 provision。

### 4.2 登录/账号页

- 新增 `lib/screens/account_page.dart`：从 `user_rooms_page.dart` 迁出登录、邀请兑换、邀请生成；增加设备列表/撤销。
- `user_rooms_page.dart`：删除登录表单，改为读全局 controller；未登录显示「去账号页登录」按钮（切分区，不 push 新窗口，保持单页导航约定）。
- 登录成功后自动 `ensureTerminal()`，失败则提示「已登录，但本机终端领取失败」并提供重试（不要回滚登录态）。

### 4.3 终端凭据

- 新增 `lib/services/chat/device_identity.dart`：读写 `<数据目录>/device.json`（`deviceId`、`name`、`createdAt`）。
- `TerminalProvisionService` 增加 `createWithSession({serverUrl, accessToken, device})`，打 `/api/me/terminals`；保留旧 `create` 给引导期/兼容。
- `ChatCredentials` 落盘增加 `userId` 字段（`ChatCredentialsStore` 读写兼容旧文件）；`ChatPage` 发现 `userId` 与当前账号不一致 → 提示重新登录/切换。
- 卫星（分身）端不调用新接口，继续配对。

### 4.4 导航与门禁

- `nav_sections.dart`：新增 `account`（云端组第一位，`requiresUnlock:false`）；`cloud`/`cloudRooms` 改为 false。
- `home_shell.dart`：补 `account` 分支；云端分支不再判 `passwordRepository`；解锁拦截只看 `requiresUnlock`。
- 顶部/侧栏增加账号状态入口（未登录点进账号页；已登录显示邮箱首字/头像，点击进账号页）。

### 4.5 测试

- `test/account_page_test.dart`：登录、邀请兑换、设备列表、退出。
- `test/account_controller_test.dart`：登录后自动 provision、换账号清缓存、provision 失败保留登录态。
- `test/user_rooms_page_test.dart`：未登录 CTA、登录态房间列表。
- `test/nav_sections_test.dart` / `home_shell` 相关：账号入口不需要解锁；云端入口不再弹保险箱。
- `test/chat_page_test.dart`：已有终端凭据直接进聊天室；未配对卫星仍显示配对引导。
- 服务端：`server/scripts/terminal_provision_smoke.mjs`（登录→provision→WS 认证→吊销后 401）。

---

## 5. 迁移与兼容

1. 先发服务端（0020 + 新接口 + 配对归属），旧客户端行为不变。
2. 客户端新版登录后自动 provision；已存在旧终端凭据的机器：
   - 若本机 `device.json` 不存在，首次登录时把**现有终端 id** 作为 `adoptTerminalId` 传给 provision（服务端校验该 terminal 的 user_id 匹配后绑定 device_id），避免同一台机器出现两条终端。
   - 用户取消/匹配失败 → 新建终端，旧终端保留在设备列表里由用户手动撤销。
3. owner 的 `lobby` 不变；member 首次登录派生 `u_<uid>/lobby`，旧数据不迁移（member 是新增用户，没有历史）。
4. 回滚开关：`AUTO_PROVISION=off` 时 `/api/me/terminals` 返回 503，客户端退回旧申领/配对路径；数据库只加列，可安全回滚 Worker。
5. 旧客户端：`/api/terminals` 在无 owner 时仍可用；已认领后仍 403（与现在一致）。

---

## 6. 安全与边界

| 风险 | 对策 |
|---|---|
| 会话被盗后攻击者另建设备 | 设备列表可见 + 撤销；新设备首次登录可要求 TOTP step-up（v2）；限流 |
| 登录 token 被当成保险箱密码 | 代码层禁止 `AccountController` 触达 `VaultSession`；门禁只按 `requiresUnlock` |
| 换账号串数据 | 清 `chat/credentials.json`、`cloud_inventory.json`、房间连接；`userId` 校验 |
| 分身终端无主 | 配对码写 user、claim 写 terminal/slot user；存量回填 |
| 跨账号读工程/房间/文件 | 服务端按 `user_id` 过滤；房间 key 由会话派生；共享房间成员校验 |
| 设备 id 伪造 | 只用于「同一台设备复用终端」，不作为授权；授权仍看 session |
| 多设备 token 互相踢 | 一设备一 terminal；轮换只影响本设备；设备列表说明 |

---

## 7. 分期与验收

| 阶段 | 内容 | 验收 | 估时 |
|---|---|---|---|
| P1 服务端 | 0020、`/api/me/terminals`、配对归属、房间派生、审计/限流 | 登录后能拿到终端；同设备重复登录只轮换；吊销后 WS 401；分身配对终端 `user_id` 正确 | 3~4 天 |
| P2 客户端 | 全局 AccountController、账号页、启动登录、自动 provision、门禁调整 | 新机器登录即进终端聊天室；未登录可用本地功能；换账号不串数据 | 3~4 天 |
| P3 隔离 | member 房间命名、R2 前缀、配额、越权用例 | 两个账号互不可见；owner 大厅不受影响 | 2~3 天 |
| P4 迁移/发布 | 回填、adopt 旧终端、灰度、回滚演练、文档 | 现网设备不掉线；可回滚 | 1~2 天 |
| P5 可选 | 卫星 UI 登录、step-up、自动锁定保险箱 | 按需 | 2~3 天 |

顺序：P1 → P2 → P3 → P4。P3 与 P2 可并行，但 P3 的越权用例必须在灰度前跑完。

---

## 8. 交接清单（新会话开工提示）

**先读**

- `doc/account-and-shared-rooms-adr.md`
- 本文
- `server/src/{index,auth,accounts,slots}.ts`、`server/migrations/0017_accounts.sql`
- `lib/services/chat/{account_service,terminal_provision_service,chat_credentials_store}.dart`
- `lib/screens/{user_rooms_page,chat_page,home_shell}.dart`、`lib/core/nav_sections.dart`

**当前线上状态（2026-12-14）**

- Worker 已部署 `ec79cd8`；D1 迁移到 `0019`；`AUTH_SECRET` 已配置；
- owner 账号 `zmobs0@163.com` 已 bootstrap；默认共享房间 `DoBuilder 用户交流` 已建；
- 本机密钥文件：`~/.config/dobuilder/{auth_secret, admin_token, owner-bootstrap.json}`。

**门禁命令**

```powershell
# 服务端
cd server
npx tsc --noEmit
npx wrangler deploy --dry-run --outdir .wrangler-dry
# 客户端
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
```

**注意事项**

- 工作区可能有其他并行改动；只提交本次范围文件，不要 `git add .`。
- 不要动 `AUTH_SECRET`；不要删除 `terminals.user_id` 列。
- 所有新接口先服务端、后客户端；客户端用 `/api/auth/state` 探测版本。
- 任何「账号登录成功但终端未就绪」的情况都必须可见（账号页状态），不能静默失败。

---

## 9. 待定问题（开工前确认）

1. **启动门禁**：软门禁（推荐）还是强制登录首屏？
2. **旧终端 adopt**：首次登录自动认领本机现有终端（推荐，需一次确认）还是直接新建？
3. **多账号隔离**：P3 是否随本次一起上线（邀请已开放，推荐一起）？
4. **卫星 UI**：是否需要账号登录（推荐 v1 不做，继续配对）？
5. **设备上限**：每账号 10 台是否合适？
6. **step-up**：新设备登录是否要求再输一次 TOTP（推荐 v2 再做）？

---

## 10. 实施记录（2026-12-14）

§9 的 6 个问题按下列结论落地（括号内为与本计划原文的差异）：

| # | 结论 |
|---|---|
| 1 | **软门禁**：本地模块不登录可用；**云端模块（终端聊天室 / 用户聊天室）必须登录**，未登录时切到「账号」页而不是弹保险箱。登录态由 `AccountController` 全局维护，侧栏底部常驻账号状态条 |
| 2 | **不做旧终端 adopt**：旧终端视为可作废。登录申领时由服务端吊销「无 `device_id` / 无账号归属」的旧终端，用户重新配对即可接入 |
| 3 | **P3 与 P2 一起上线**（member 房间命名、R2 前缀、越权校验） |
| 4 | **卫星不登录账号**，继续配对；配对出的终端写 `user_id`，归属主账号 |
| 5 | **每账号 2 台主终端 + 3 台分身**（不是 10 台通用设备）。两台可同时在线，控制权由房间 `control_lease` 决定；替身（proxy）已下线，见 `doc/multi-primary-terminal-plan.md` |
| 6 | step-up 留到 v2 |

### 10.1 服务端

- `server/migrations/0020_terminal_identity.sql`：`terminals.device_id` / `artifact`、
  `UNIQUE(user_id, device_id)` 部分索引、名额归属回填、无主配对码作废、
  `provision_throttle`、`usage_daily.user_id`。
  **迁移本身不吊销任何终端**，旧客户端在服务端先发期间照常可用。
- `server/src/terminals.ts`：`POST/GET /api/me/terminals`、`DELETE /:id`、`POST /:id/rotate`；
  provision 内做设备复用（轮换 token）、主终端唯一（顶替旧主终端）、分身 3 台上限、
  旧终端作废、房间派生、审计与限流。
- `server/src/index.ts`：`/api/me/terminals` 路由（在 `/api/me/` 清单之前）；
  `pairOffer` 改为「本账号主终端」签发并写 `pairing_codes.user_id`；
  `pairClaim` 写 `terminals.user_id` / `terminal_slots.user_id`，校验配对码与名额同账号，
  并执行分身 3 台上限；上传/下载改账号前缀 key（见 10.3）。
- `server/src/accounts.ts`：`roomForUser()`（owner `lobby` / member `u_<uid>/lobby`）、
  `writeAudit` 导出。
- `server/src/slots.ts`：门禁从「服务器主终端」改为「**本账号主终端**」；
  新建名额写 `user_id` 并执行分身 3 台上限；名额列表按房间 + 账号过滤；
  主终端名额不再允许从这里创建（只由登录申领产生）。
- `server/src/seats.ts`（2026-12-14）：席位统一账本，原子新建 / 恢复 / 绑定 /
  解绑 / 删除；`GET /api/terminals/slots` 与 `/api/me/terminals` 共用席位投影和
  `limits`；管理员终端写入口在账号体系启用后关闭。
- `server/src/auth.ts`：`verifyTerminal` 的「按首个连接房间改写名额」只对
  **没有账号归属的存量名额**生效，避免成员被塞进别人房间。
- `server/src/room.ts`：`readOwnerState` 改为**按房间**取主终端
  （`terminal_slots.room + is_primary`），取不到才回退 `server_owner`，
  这样 member 房间的配对/派发判定不会落到部署 owner 身上。
- `server/src/shared.ts`：`sanitizeRoom` 保留一层 `u_<uid>/lobby` 命名空间
  （只允许一层，`..` / 多级路径仍折叠成单段）；新增 `AUTO_PROVISION` 回滚开关。
- `server/scripts/terminal_provision_smoke.mjs`：登录即终端冒烟（35 项），
  覆盖 bootstrap/登录/领取/轮换/旧 token 失效/设备列表/吊销、
  member 房间派生、owner 不能管理成员房间、成员配对归属、分身 3 台上限。

### 10.2 客户端

- `lib/services/chat/device_identity.dart`：`<数据目录>/device.json`（`dev_<32hex>`），
  不碰硬件指纹；文件损坏时重新生成而不是让登录卡死。
- `lib/services/chat/account_controller.dart`：应用级账号状态
  （`load/login/redeem/logout/ensureTerminal/refreshDevices/revokeDevice`），
  登录后自动领取终端；复用条件 = 账号 + 服务器地址一致；
  换账号清 `chat/credentials.json` 与 `cloud_inventory.json`；
  领取失败不改登录态，账号对话框可重试。
- `lib/services/chat/terminal_provision_service.dart`：新增 `createWithSession`
  与 `ProvisionedAccountTerminal`；保留旧 `create` 给引导期 / 兼容。
- `packages/chat_core/lib/src/chat_models.dart`：`ChatCredentials.userId`
  （旧文件缺键按空串读）；配对 `claim` 也写入 `userId`。
- `lib/screens/account_page.dart`：账号**对话框**（侧栏左下角入口打开）——登录 / 邀请兑换 /
  邀请生成 / 我的设备（撤销）/ 退出登录（本机 / 全部）/ 终端状态与重试；文案明确
  「账号与保险箱互相独立」。邀请兑换成功后一次性展示认证器配置：`otpauth://` 二维码
  （手机直接扫）+ Base32 secret（「复制全部」+「只显示一次」提示）。对话框顶部有
  「第一次用？认证器要先绑定」引导：主账号一键读本机 `owner-bootstrap.json`
  （`LocalTotpRecord`）出二维码，成员走邀请码兑换；底部保留「已有 otpauth / secret？
  在本机生成二维码」，把 otpauth / secret 在本机渲染成二维码（不发网络请求）。
  **R2 起不再有恢复码**：丢认证器由「主账号重置认证器」（`POST /api/auth/admin-reset`，
  用 `ADMIN_TOKEN`）换发新 secret；入口在独立管理台 `admin_console/`，不在账号对话框。
- `lib/screens/user_rooms_page.dart`：删除登录表单，未登录显示「登录账号」
  （弹账号对话框，不 push）；房间目录 / 加入 / 建房 / 归档保留。
- `lib/core/nav_sections.dart` + `lib/screens/home_shell.dart`：
  **`account` 不再是一级分区**（2026-12 调整）；`requiresUnlock` 只留保险箱/备份，
  `requiresAccount` 保留给终端聊天室、用户聊天室；未登录选云端分区会弹账号对话框。
- `lib/widgets/app_sidebar.dart`：底部账号状态条（未登录 / 邮箱前缀 + 状态点），
  点击打开账号对话框。
- `lib/screens/chat_page.dart`：有全局账号时不再自己申领，跟随
  `AccountController.terminal`（就绪即重连、失败可重试、未登录显示「登录账号」）。
- `lib/app.dart` / `lib/composition/app_scope.dart`：组合根创建 `AccountController`，
  数据目录切换与备份恢复时重建。
- 测试：`account_controller_test`（领取/失败保留登录/换账号清缓存/退出清凭据/
  邀请兑换返回一次性 TOTP）、`account_page_test`（登录、设备列表、领取失败重试、
  兑换后展示认证器配置）、`account_service_test`、`admin_console/` 的
  `admin_api_test` / `widget_test`、
  `user_rooms_page_test`（未登录 CTA、房间列表）、`device_identity_test`、
  `terminal_provision_service_test`、`chat_credentials_store_test`（userId 往返 +
  旧文件兼容）、`nav_sections_test`（账号不再是一级分区、门禁从 unlock 改为 account）。

### 10.3 与原文的差异

1. **R2 key** 用 `files/<userId>/<encodeURIComponent(room)>/<fileId>`：
   member 房间串里本身有 `/`，必须编码成单段才能无歧义地区分「账号前缀 / 房间 / 文件」；
   旧 `files/<room>/<fileId>` 仍可读。
2. **主终端只有一个**（原文建议「每账号设备上限 10」），按 §9-5 的确认改为
   「1 主终端 + 3 分身」，并且是**顶替**而不是拒绝。
3. **旧终端回填**：原文 §2.5 建议迁移里把 `terminals.user_id` 回填到 owner；
   实际按 §9-2 的确认**不保留旧终端**（登录申领时才作废），避免迁移即打断现网。
4. **room.ts 主终端判定**：原文 §2.4 只提 `server_owner` 兼容，实际必须改成
   按房间取名额主终端，否则 member 房间的配对状态永远读不到主终端。
5. 客户端**没有**做「启动首屏登录」；按软门禁在云端分区与侧栏提示登录。


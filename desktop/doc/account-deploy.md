# 账号与用户清单：部署与验收

> 对应 ADR：[account-and-shared-rooms-adr.md](./account-and-shared-rooms-adr.md)
> 适用：`server/` 的 Worker（Cloudflare）。目前账号体系是**单用户起步、邀请制扩容**。

## 1. 上线顺序（必须先服务端、后客户端）

```powershell
cd server
npm install

# 1. 迁移：0017 账号、0018 用户清单、0019 共享聊天室、0020 终端身份（登录即终端）
npm run db:migrate:remote

# 2. 账号主密钥：64 位 hex（32 字节），用于 AES-GCM 加密 TOTP secret
#    PowerShell: -join (1..32 | % { '{0:x2}' -f (Get-Random -Max 256) })
npx wrangler secret put AUTH_SECRET

# 3. 发布
npm run deploy
```

旧客户端不受影响：`/api/auth/*`、`/api/me/*` 是新前缀，旧版本不会请求；
`projects_report` 仍是双写（DO 注册表 + D1 账号目录），旧逻辑照常工作。

`0020` 只加列 / 加表，**不在迁移里吊销任何终端**：服务端先发时旧客户端照常能连。
旧版（没有 `device_id`、没有账号归属）的终端会在「该账号第一次登录申领」时由
服务端作废，用户重新配对即可接入（见 §8）。

## 2. 创建第一个账号（只做一次）

```powershell
$env:ADMIN_TOKEN = "<服务器 ADMIN_TOKEN>"
Invoke-RestMethod -Method Post `
  -Uri "https://chat.laizutuan.com/api/auth/bootstrap" `
  -Headers @{ Authorization = "Bearer $env:ADMIN_TOKEN" } `
  -ContentType "application/json" `
  -Body (@{ email = "you@example.com" } | ConvertTo-Json)
```

响应里只有这一次会返回：

- `totp.secret` / `totp.otpauth`：把它加进认证器（1Password / Authy / Google Authenticator）；
- `access` / `refresh`：30 天会话。

**恢复码已停用（R2）**：服务端不再下发 10 个恢复码，`POST /api/auth/recover` 返回
`410`。丢认证器统一走「管理员重置」（§3.1），少一份长期有效的第二凭据。

此后 `users` 表非空，`bootstrap` 永久返回 `409`；其他账号只能凭邀请加入。

## 3. 邀请（member 最多 3 个成功加入，owner 不限）

```powershell
# 用 owner 的 access token
Invoke-RestMethod -Method Post `
  -Uri "https://chat.laizutuan.com/api/invites" `
  -Headers @{ Authorization = "Bearer $access"; } `
  -ContentType "application/json" `
  -Body (@{ email = "friend@example.com" } | ConvertTo-Json)
```

返回的 `invite.code` 只显示一次。对方打开客户端后用「邀请码 + 邮箱」兑换：

```http
POST /api/auth/redeem
{ "code": "<32 位 hex>", "email": "friend@example.com", "device": { "id": "...", "name": "Mac mini", "platform": "macos" } }
```

兑换成功会返回他自己的 TOTP secret（不再带恢复码）。邀请码绑定邮箱、单次使用、7 天过期；
`GET /api/invites` 可看状态，`POST /api/invites/<id>/revoke` 可撤销。

客户端（左下角账号入口 → 登录对话框）兑换成功后会**一次性弹出**「认证器配置」对话框：
`otpauth://` 二维码（手机直接扫，白底黑码，深色主题也能识别）、Base32 secret，并提供
「复制全部」；关闭后服务端不再提供查询（明文只返回这一次），所以必须当场扫进认证器。

对话框顶部有「第一次用？认证器要先绑定」引导，写明账号没有自助注册，并给出两条路：
成员点「我有邀请码」展开兑换表单；主账号点「主账号：从本机记录生成二维码」，直接读
`~/.config/dobuilder/owner-bootstrap.json` 里那次 bootstrap 的响应（secret / otpauth）
在本机出二维码，`sourceNote` 会标出记录来源。记录文件不在时不会死路：同一对话框会
说明路径并允许手动粘贴。

已经拿到 otpauth / secret 但当时没存二维码的（例如在别的机器上做的 bootstrap），可以在
对话框里点「已有 otpauth / secret？在本机生成二维码」粘贴后**本机生成**（不上传、不经过
第三方二维码网站）。

### 3.1 认证器丢失：管理员重置

```http
POST /api/auth/admin-reset
Authorization: Bearer <ADMIN_TOKEN>
{ "email": "friend@example.com" }
```

- 返回一次性 `totp.secret` / `totp.otpauth`，同时吊销该账号所有旧会话；
- 只认 `ADMIN_TOKEN`，不要求操作者已登录——主账号自己丢了认证器也能重置自己；
- 客户端入口：**独立管理台** `admin_console/`（仅 Windows 桌面）。口令只存在内存里，
  关闭窗口即清除，不写设置、不写磁盘；重置成功后就地显示新二维码；
  主力端账号对话框已不再提供该入口（避免最高权限操作停留在日常界面）；
- 成员丢认证器 = 找主账号用管理台重置，不再需要用户自己保管恢复码。

## 4. 日常登录

```http
POST /api/auth/login
{ "email": "you@example.com", "code": "123456", "device": { ... } }
```

- 6 位 TOTP，30 秒一步，±1 步容错；同一步重复提交会被拒（防重放）；
- 同一邮箱连续 5 次失败锁 15 分钟；IP 维度同样限流；
- access 1 小时，refresh 30 天且每次轮换；旧 refresh 复用会吊销整条会话。

## 5. 验收清单

```bash
# 服务端是否支持账号（公开）
curl https://chat.laizutuan.com/api/auth/state
# → {"accounts":true,"bootstrapAvailable":false}

# 设备读自己账号的清单（终端凭据，不需要登录）
curl -H "x-terminal-id: term_xxx" -H "x-terminal-token: tk_xxx" \
  https://chat.laizutuan.com/api/me/inventory
# → {"rev":N,"projects":[{...presence:[{terminalId,present}]}],"apps":[],"plugins":[]}
```

- `projects` 里应能看到主终端上报过的工程（例如 LGroup）；
- 分身设备那一项 `present` 为 `false` 时，表示「账号里有、这台设备没下载」；
- 复杂任务创建失败时，文案应区分：
  - `所选工程不在你的账号里（可能已被移除）` —— 真的不在；
  - `执行分身还没有下载「X」：先在分身上克隆或添加这个工程` —— 设备问题。

共享聊天室：

```bash
# 目录（owner 首次访问时会补建默认房间「LGroup 用户交流」）
curl -H "Authorization: Bearer <access>" https://chat.laizutuan.com/api/me/rooms

# 加入 / 退出 / 成员（在线状态来自 SharedRoom DO）
curl -X POST -H "Authorization: Bearer <access>" .../api/rooms/<roomId>/join
curl -H "Authorization: Bearer <access>" .../api/rooms/<roomId>/members

# 消息走 WebSocket：ws(s)://<host>/ws?room=g_<roomId>
#   第一帧 auth：{ "type":"auth", "role":"user", "token":"<access>", "displayName":"..." }
#   之后：ping / message / history / read
# 非成员会收到 { "type":"error", "code":"membership" } 并断开。
```

## 6. 回滚

- 服务端：直接回退到上一个 Worker 版本即可。`0017/0018/0020` 只新增表与列，旧代码不读它们；
  DO 注册表仍在双写，旧逻辑完整可用。
- 回滚开关：`npx wrangler secret put AUTO_PROVISION` 写 `off` 后，
  `POST /api/me/terminals` 返回 `503`，客户端按「已登录但终端领取失败」展示并提供重试；
  旧客户端继续走 `/api/terminals` 申领 / 配对。数据库只加列，随时可再打开。
- 数据：`users` / `user_sessions` / `invites` / `user_projects` / `terminals.device_id` 可保留，
  不影响旧版本。
- 客户端：未接账号的版本不受影响；新版本在 `/api/auth/state` 404 时按未登录处理。

## 7. 已知限制（当前进度）

- P0~P5 已完成：服务端账号/邀请/TOTP、清单与 presence、复杂任务两级校验、共享聊天室；
- **B 方案（登录即终端）已落地**：`0020` + `/api/me/terminals` + 左下角账号对话框 + 云端模块登录门禁；
  详见 §8；
- **应用/插件**目前只有 `user_apps` / `user_plugins` 两张表与写入接口，客户端尚未上报启用状态；
- **恢复码已停用（R2）**：`POST /api/auth/recover` 返回 `410`；丢认证器改走
  「管理员重置」（§3.1），客户端入口在独立管理台 `admin_console/`；
- 共享房间 v0 没有文件、任务群、复杂任务与机器人（按 ADR 的边界）；未读角标/桌面通知未做；
- `join_policy` 目前只实现 `open`，审批制留到后续版本；
- 邀请列表/撤销已有接口（`GET /api/invites`、`POST /api/invites/:id/revoke`），客户端只做了「生成邀请」；
- 分身 UI 不登录账号（继续配对），配对出的终端归属主账号；
- 新设备二次 TOTP（step-up）留到 v2。

## 8. 登录即终端（0020）

### 8.1 接口

```
POST   /api/me/terminals             Authorization: Bearer <access>
       { deviceId, name, platform, artifact: "primary"|"satellite", label?, displayName?, avatar? }
    →  { terminalId, token, room, slotId, isOwner, artifact, createdAt, rotated }

GET    /api/me/terminals             → { room, primaryLimit:2, activePrimaryId, satelliteLimit:3, devices:[...] }
DELETE /api/me/terminals/:id         → 吊销（连带名额、presence；WS 下一帧即被拒）
POST   /api/me/terminals/:id/rotate  → 手动轮换 token
```

规则：

- `deviceId` 由客户端生成并持久化在 `<数据目录>/device.json`（`dev_<32 hex>`），
  **不用硬件指纹**；同一账号下 `UNIQUE(user_id, device_id)`，重复登录只轮换 token；
- 每账号 **2 台主终端**：可同时在线，控制权由房间 control_lease 决定；
  超过 2 台返回 409 并列出已有主终端，需要先在设备列表撤销一台；
- 每账号 **3 台分身**：由配对码产出；名额与终端两条路径都校验上限，超限 409；
- 房间由账号派生，客户端传的房间串不参与授权：
  owner → `lobby`，member → `u_<uid>/lobby`；
- 旧版终端（`device_id=''` / 无账号归属）在账号首次申领时作废，需重新配对；
- 限流：每账号 10 次/小时、每 IP 30 次/小时（`provision_throttle`），超限 429；
- 审计动作：`terminal.provisioned` / `terminal.rotated` / `terminal.revoked`。

### 8.2 验收（本地或测试环境）

```powershell
cd server
# 空库上跑：bootstrap → 登录 → 领取 → 轮换 → 成员隔离 → 配对归属 → 分身上限
npx wrangler d1 migrations apply dobuilder-chat --local
npx wrangler dev --local --port 8789 --var "ADMIN_TOKEN:smoke-admin-token" --var "AUTH_SECRET:<64 hex>"
node scripts/terminal_provision_smoke.mjs --base http://127.0.0.1:8789 --admin-token smoke-admin-token
```

线上验收（人工）：

1. 用主力端登录 → `lgctl status` / 日志确认本机终端已就绪（账号页不再展示该调试状态）；
2. 同一台机器退出重登 → 设备列表里仍只有一台主终端（`rotated` 只换 token）；
3. 第二台主力端登录 → 第一台立即掉线，第一台的账号页提示旧主终端已失效；
4. member 账号登录 → 房间是 `u_<uid>/lobby`，看不到 owner 的房间；
5. 分身用配对码接入 → 设备列表里归属同一账号（`artifact=satellite`）。

### 8.3 文件与配额

- 上传 key 改为 `files/<userId>/<encodeURIComponent(room)>/<fileId>`；
  旧 `files/<room>/<fileId>` 仍可读（一个发布周期），下载时按段校验账号与房间；
- `usage_daily` 增加 `user_id`，新记录按账号归属，旧行保持空串。


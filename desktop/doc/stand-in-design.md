# 替身（Stand-in）：主终端的临时控制面

> **已废弃（2026-12）**：账号体系下改为「每账号 2 台主终端 + 控制权租约」，
> 替身码 / `role=proxy` / `stand_in` 网页全部移除，租约内核保留。
> 新方案见 [multi-primary-terminal-plan.md](./multi-primary-terminal-plan.md)。

> 状态：**P0（服务端控制权骨架）已实施（2026-12-12）**，P1 起待做。
> 已拍板：① 替身自带模型（不借主终端电脑上的 LLM）；② 主终端回到云端页自动提示收回，收回需二次确认；
> ③ v1 不支持替身查数据（保险箱 / 日记 / 工程一律不开放）；④ 先做 Web。
> 关联：[cloud-chat-dispatch-design.md](./cloud-chat-dispatch-design.md)（派发与审批）、
> [terminal-management.md](./terminal-management.md)（终端与名额）、
> [cloud-presence.md](./cloud-presence.md)（在线判定）、
> [vault-limited-query-design.md](./vault-limited-query-design.md)（后续数据查询的复用底子）。

---

## 0. 一句话模型

> 替身不是一台新设备，而是主终端的**一次限时控制权租约**：主终端生成一次性码，手机/网页凭码接管
> 「解析 → 派发 → 审批」；主终端回来即可收回。数据与密钥始终留在电脑上，替身 v1 不碰。

---

## 1. 术语

| 术语 | 含义 |
|---|---|
| 主终端（primary） | 房间的 `server_owner`，正常形态是 Windows 电脑上的主力端 |
| 替身（stand-in） | 主终端的临时控制面客户端，跑在手机浏览器 / 鸿蒙 WebView 里，不执行任务 |
| 控制权（control） | 「谁有权解析指令、派发任务、点审批、改名额」的唯一归属 |
| 租约（lease） | 控制权的服务端记录：持有者、`leaseId`、`epoch`、绝对到期时间 |
| epoch | 单调递增的 fencing token；收回 / 交接时 +1，旧 epoch 的控制帧一律拒 |
| 替身码 | 主终端生成的一次性 6 位码（QR 同内容），TTL 5 分钟，用一次即废 |
| 替身会话 | 服务端 `proxy_sessions` 的一行；`role=proxy` 连接的凭据与会话绑定 |
| 解析器 | 把「@机器人 + 自然语言」翻成 `{actionId, args}` 的组件；主终端与替身各带一份 |
| 控制帧 | 派发、审批、收回、名额变更等会改变房间状态的帧；聊天消息不算 |

---

## 2. 定位与边界

**是什么**：主终端这个人离开电脑后，用手机继续指挥分身的瘦客户端。它接过两层权限：

| 权限 | 内容 | 替身 |
|---|---|---|
| 身份与路由 | `server_owner`、能 `@` 派发、能收 `bot_parse`、任务归属 | 代理行使 |
| 决策 | 解析、审批、取消 | 代理行使（自带模型） |
| 数据 | 保险箱、日记、工程 | **v1 不开放** |

**不是什么**：

- 不是分身：不执行任务、不装 QuickJS、不注册 `AgentCapability`、不占名额（`terminal_slots`）、不产生新机器人。
- 不是第二台主终端：不建新的 `terminals` 行，`terminalId` 恒等于 owner；靠 `role=proxy` 区分。
- 不是「远程桌面」：不转发屏幕、不代操作主力端 UI。
- 不做离线凭空接管：没有替身码就不存在替身；主终端关机前必须先发码。

**明确不做（v1）**：保险箱 / 日记 / 资料库 / 工程 / 应用 / 插件 / 备份、名额增删与配对、文件上传、
自动化任务编辑、鸿蒙原生客户端。

---

## 3. 不变量

实现与测试都以此为准：

1. 一个房间同时最多一个控制权持有者（`primary` 或 `proxy`）。
2. 替身不产生新的 `terminals` / `terminal_slots` / `device_bots` 行。
3. 替身连接固定 `role=proxy`，`terminalId` = owner，Token 是替身 Token（不是主终端长期 Token）。
4. 除主终端的收回动作外，所有控制帧必须带 `leaseId`；服务端只接受当前租约，旧 epoch 一律拒并回 `control_stale`。
5. 替身会话**绝对过期**（签发时定死 12h 或 24h），不滑动续期；要续必须重新扫码。
6. 替身连接**不更新** `terminals.online`、`terminals.last_seen_at` 与设备档案（主机名 / IP / 版本）。
7. 替身存在时，主终端仍可在线，但控制动作由租约决定，不按「谁在线」猜。
8. 替身模式强制 `confirm` 审批；房间 / 名额配的 `auto` / `trust` 在租约期间降级为 `confirm`。
9. 替身不发 `read` 帧：已读回执仍以主终端为准（同一 member 的读游标不能被手机改写）。
10. v1 替身不接触任何主力端数据；`vault.*` / `diary.*` / `project.*` 帧由服务端直接拒绝。

---

## 4. 控制权状态机

```
        ┌──────────── primary（默认；主终端离线也算）────────────┐
        │  生成替身码 → 等待 claim                             │
        │        │ claim(code) 成功                            │
        │        ▼                                            │
        │   proxy（holder=proxy, epoch+1, expiresAt=T+12h/24h）│
        │        │                                            │
        │        ├─ 到期 / 主终端收回 / 断线超过宽限 ──────────┘
        │        └─ 替身主动结束
        └─────────────────────────────────────────────────────┘
```

| 事件 | 状态变化 | 广播 |
|---|---|---|
| 主终端生成替身码 | 不变 | 无（码只在主终端界面显示） |
| 替身 claim | 只签发会话凭据，**不碰租约** | 无 |
| 替身 `auth`（首次 / 会话新） | `holder=proxy`、`epoch+1`、`leaseId=prs_…`、`expiresAt` | 系统消息 + `control.available` 给主终端 |
| 替身 `auth`（同会话宽限内重连） | 沿用租约，不换 epoch | `control.state` 给替身 |
| 替身 ping | 只续租约 `updatedAt` 与会话 `last_seen_at`，**不续到期时间** | 无 |
| 替身断线 | 保留 120 秒宽限（重连即恢复）；超时释放 | `control.changed` |
| 主终端打开云端页 | 提示「替身接管中，剩余 X」 | `control.available` 给主终端 |
| 主终端确认收回 | `holder=primary`、`epoch+1`、吊销会话 | `control.revoked` 给替身 |
| 租约到期 | `holder=primary`、会话标记过期 | `control.expired` 给替身 |

边界规则：

- **宽限释放是惰性的**：下次任何控制动作或心跳时判定「`holder=proxy` 且无存活替身连接且
  `last_seen_at` 超过 120 秒」→ 直接回 `primary`，不依赖额外定时器（DO 驱逐也不会漏）。
- **自动回补**：若 `holder=primary` 但主终端连续 120 秒无存活连接，替身在会话有效期内可自动
  `control.reclaim` 一次（`epoch+1`），避免「主终端浏览器刷新把租约吞掉、替身锁死」。回补只做一次，
  第二次仍失败就要求重新扫码。
- **主终端收回是强制的**：不因主终端正在开会话而拒绝；替身立刻转只读并提示。

---

## 5. 授权与连接

### 5.1 发码与领取

```
主终端（已登录 owner）
  POST /api/standin/codes            { ttlHours: 12|24 }
    → { code, expiresAt,
        link:   "dobuilder://standin?u=<worker>&c=<code>&t=<owner>",
        webUrl: "https://dobuilder.laizutuan.com/?u=<worker>&c=<code>&t=<owner>" }

替身（无需登录）
  POST /api/standin/claim            { code, ownerTerminalId?, deviceLabel }
    → { sessionId, token, expiresAt, room, ownerTerminalId }
```

- 码只存 `sha256(code)`，TTL 5 分钟，`used_at` 置位后不可复用；同一码错 5 次即作废。
- `link` 是深链（粘贴到网页登录框），`webUrl` 是 https 网页链接（二维码内容）：扫码直接
  打开替身网页并预填服务器与码，用户点一下「接管控制权」即可。
- `ownerTerminalId` 可选：从深链进入时带上，手输 6 位码时不带（码本身已绑定 owner）；
  带了就必须匹配，否则拒绝。按 IP 与码双向限速。
- Token 只在 `claim` 响应里出现一次，服务端只存 `sha256`，与现有终端 Token 同构。
- 替身 Token **不能**用于 `/api/terminals/slots`、`/files`、`role=agent` 或 `role=chat` 握手。

### 5.2 连接握手

```jsonc
// 替身 → Worker
{
  "type": "auth",
  "terminalId": "<ownerTerminalId>",   // 与主终端相同
  "token": "<proxy token>",
  "role": "proxy",
  "leaseId": "prs_…",                  // 可省略：首次 claim / 断线回补时由服务端决定
  "displayName": "",
  "device": { "platform": "web", "label": "iPhone · Safari", "version": "<前端版本>" }
}
```

服务端校验顺序：替身 Token（`proxy_sessions`）→ 会话未过期未吊销 → `ownerTerminalId` 等于当前
`server_owner` → 租约判定（见下）→ 回 `ready`（含 `control` 块与 `bot_parse` 所需的能力清单）。

租约判定（**在认证时取得，不在 claim 时**：claim 只发凭据，避免「领了码但没连上」把控制权空锁住）：

- 带了 `leaseId` 且与当前租约一致、`holder=proxy` → 直接通过（断线宽限内重连走这条）。
- 同一会话重连、但租约已回到 `primary`：
  - 主终端无存活连接且空闲超过 120 秒 → 自动回补（`epoch+1`），通过；
  - 否则拒绝，回 `control_denied`，让前端提示「请让主终端重新发码」。
- 新会话（60 秒内签发）→ 视为主终端刚授权，允许直接接管。

### 5.3 帧白名单

| 允许 | 拒绝 |
|---|---|
| `ping`、`history`、`message`（仅文本）、`bot_parse_result`、`bot_confirm_response`、`control.revoke` | `rename`、`avatar`、`read`、`projects_report`、`device_config`、`vault.query`、`bot_task*`、`files` 上传 |

`message` 帧的消息本身仍归属 owner member，路由与审批逻辑不变；「（替身）」徽标需要的
`via: "proxy"` 字段随 Web 客户端（P1）一起加，P0 先不改消息结构。

---

## 6. 协议帧

```jsonc
// ready 里新增
"control": {
  "holder": "proxy",
  "leaseId": "prs_…",
  "epoch": 7,
  "expiresAt": 1766000000000,
  "sessionId": "prs_…"
}

// 主终端 ← Worker（有人接管时）
{ "type": "control.available", "holder": "proxy", "expiresAt": …, "deviceLabel": "iPhone · Safari" }

// 替身 ← Worker（租约被收回 / 到期）
{ "type": "control.revoked", "reason": "primary_reclaimed" }   // 或 "expired" / "disconnected"

// 替身 → Worker（主动结束）
{ "type": "control.revoke" }

// 主终端 → Worker（收回）
{ "type": "control.reclaim" }
```

错误码：`control_stale`（epoch 不对）、`control_denied`（不是持有者）、`proxy_expired`、
`proxy_revoked`、`code_invalid`、`code_expired`、`too_many_attempts`。

`bot_parse` 帧沿用现有结构（能力清单 + `capabilitySpecs` + 原始指令），只是接收方从
「owner 的 `role=agent` 连接」变成「当前控制权持有者的连接」。解析超时 `BOT_PARSE_TTL_MS`（25 秒）
对替身放宽到 60 秒：手机网络与自带模型的耗时都更长。

---

## 7. 服务端设计

### 7.1 D1：`0011_standin.sql`

```sql
CREATE TABLE IF NOT EXISTS proxy_codes (
  code_hash         TEXT PRIMARY KEY,
  room              TEXT NOT NULL,
  owner_terminal_id TEXT NOT NULL,
  created_at        INTEGER NOT NULL,
  expires_at        INTEGER NOT NULL,
  used_at           INTEGER,
  attempts          INTEGER NOT NULL DEFAULT 0,
  ttl_hours         INTEGER NOT NULL DEFAULT 12   -- 签发时定死，领取方不能延长
);

CREATE TABLE IF NOT EXISTS proxy_sessions (
  id                TEXT PRIMARY KEY,          -- prs_<hex>
  room              TEXT NOT NULL,
  owner_terminal_id TEXT NOT NULL,
  token_hash        TEXT NOT NULL,
  device_label      TEXT NOT NULL DEFAULT '',
  platform          TEXT NOT NULL DEFAULT 'web',
  created_at        INTEGER NOT NULL,
  expires_at        INTEGER NOT NULL,
  revoked_at        INTEGER,
  revoked_reason    TEXT NOT NULL DEFAULT '',
  last_seen_at      INTEGER
);

CREATE INDEX IF NOT EXISTS idx_proxy_sessions_owner
  ON proxy_sessions (owner_terminal_id, revoked_at);

-- 领取接口无鉴权，按 IP 限速（60 秒窗口）。
CREATE TABLE IF NOT EXISTS proxy_claim_throttle (
  ip           TEXT PRIMARY KEY,
  window_start INTEGER NOT NULL,
  count        INTEGER NOT NULL DEFAULT 0
);
```

不新增 `terminals` 列：替身不是终端，不进「终端平台」；只在云端页/聊天页显示「替身接管中」。

### 7.2 Room DO：租约

```sql
CREATE TABLE IF NOT EXISTS control_lease (
  id         INTEGER PRIMARY KEY CHECK (id = 1),
  holder     TEXT NOT NULL,        -- 'primary' | 'proxy'
  lease_id   TEXT NOT NULL DEFAULT '',
  epoch      INTEGER NOT NULL DEFAULT 1,
  session_id TEXT NOT NULL DEFAULT '',
  expires_at INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL,
  device_label TEXT NOT NULL DEFAULT ''
);
```

- 初始行 `holder='primary'`, `epoch=1`。
- 所有写控制权的操作都在 DO 内串行（单房间单 DO），`epoch` 自增即 fencing token。

### 7.3 `handleAuth` 改动点

| 位置 | 改动 |
|---|---|
| role 解析 | 允许 `proxy`；其余非 `agent` 仍按 `chat` |
| 凭据校验 | `role=proxy` 走 `verifyProxySession`，不走 `verifyTerminal` |
| presence | `role=proxy` 跳过 `recordTerminalIdentity`、`last_seen_at`、`setTerminalOnline` |
| 名册 | 跳过 `members_seen` 写入 |
| ready | 附 `control` 块；不附 `pendingTasks`（那是 agent 的） |
| 系统消息 | 接管时发一条「替身在 <设备> 上接管控制权（12 小时）」；收回时再发一条 |

`roleOf` 的返回类型扩为 `'chat' | 'agent' | 'proxy'`；所有现有 `role !== 'agent'` / `role !== 'chat'`
的守卫保持原语义，仅控制路径新增 `proxy` 分支。

### 7.4 控制路径收口

新增 `findControllerSocket(ownerId)`，替换**只属于控制面**的 `findOwnerSocket(ownerId)` 调用：

| 调用点 | 现状 | 改后 |
|---|---|---|
| `startBotParse` 里的「主终端在不在线」 | `findOwnerSocket(ownerId)` | `findControllerSocket(ownerId)` |
| `handleBotParseResult` 的发送方校验 | `role === 'agent'` 且是 owner | 允许 `proxy`，且必须是当前租约持有者 |
| `handleBotParseResult` 的审批模式 | `bot.approvalMode` | 替身持有租约时强制按 `confirm` 处理（不读名额的 `auto` / `trust`） |
| `handleBotConfirmResponse` 的审批分支 | `role === 'chat'` 且 `member.id === ownerId` | 允许 `proxy`，且校验 `leaseId` / `epoch` |
| 名额管理接口 | `requireOwnerTerminal`（凭 headers） | 不变；替身 Token 不在 headers 里，天然调不到 |

**不要动** `findOwnerSocket(bot.ownerTerminalId)` 这类「找目标设备的 agent 连接」的用法——那是执行端，不是控制端。

### 7.5 收回流程

1. 主终端 `role=chat` 认证成功且 `holder=proxy` → 回 `control.available`（不自动踢替身）。
2. 主终端界面弹二次确认：「替身正在接管（剩余 8h 12m），是否收回控制权？」默认按钮「收回」。
3. 确认后发 `control.reclaim` → DO 校验调用者是 owner 的 `role=chat` 连接 → `epoch+1`、
   `holder=primary`、`proxy_sessions.revoked_at` 落库 → 推 `control.revoked` 给替身。
4. 替身界面转只读并提示「控制权已被主终端收回，如需继续请重新扫码」。

主终端**不点收回**就保持替身控制（避免电脑合盖唤醒后误抢）；这条规则写进文案，不做隐式自动收回。

### 7.6 审计

- 房间系统消息：接管 / 收回 / 到期各一条（带设备标签、剩余时长）。
- `proxy_sessions` 保留 `created_at / revoked_at / revoked_reason`，供「终端平台」页查最近接管记录。
- 任务与审批记录沿用现有 `bot_tasks`，额外落 `via_proxy_session`（可空），审计能回答「这次是谁批的」。
- 不记录任何模型请求 / 响应内容。

---

## 8. 解析器：替身自带模型

### 8.1 为什么要自带

现状是 `startBotParse` 把指令投给主终端的 `role=agent` 连接（`RemoteBotAgent`），模型跑在电脑上。
替身存在的场景恰恰是电脑不在身边，所以模型必须跟着替身走。

### 8.2 工具契约不用重写

`bot_parse` 帧里已经带了目标机器人的 `capabilities` 与 `capabilitySpecs`（`AgentCapability.spec` 的投影），
替身直接把它转成 function calling 的工具定义即可。**不新增协议，也不手写工具说明。**

### 8.3 调用链

```
替身 Web ──(1) POST 模型 API──> 供应商
          └─(2) 若 CORS 不通，改走 Worker 的 /api/standin/llm 中转（key 只在请求头，不落库、不记日志）
替身 Web ──(3) bot_parse_result──> Worker ──> 建任务 / 生成审批卡
```

- 模型配置（baseUrl / model / key）保存在浏览器内存；可选「记住本机」时用 WebCrypto 加密后存
  IndexedDB，密钥由口令派生，**不上服务端**。
- 中转端点只做流式转发 + 超时，不缓存、不落库；部署可用开关关闭（关闭后只支持可直连的供应商）。

### 8.4 与主终端共用一份解析逻辑

把「prompt 模板 + spec → tools + 响应校验」抽成纯 Dart 包 `packages/bot_parser`，主终端
`RemoteBotAgent` 与替身 Web 共用；否则两套 prompt 一定会漂移。P2 落地前，替身解析先只读
`capabilitySpecs` 做严格校验，不接受模型返回的未知 `actionId`。

### 8.5 降级路径

没有配模型、模型失败或超时：替身界面提供**结构化派发**——选设备 → 选动作（来自 spec）→ 填参数 → 派发。
这条路径不依赖任何模型，`bot_parse_result` 直接构造，审批仍走确认卡。

---

## 9. Web 客户端

- **形态**：Flutter Web，独立目录 `stand_in/`（不污染主力端构建），依赖 `packages/chat_core`
  的 `protocol.dart` 纯 Dart 入口（不含 `dart:io`）。已部署到 Cloudflare Pages：
  `https://dobuilder.laizutuan.com/`（Pages 项目 `dobuilder-standin`，备用
  `https://dobuilder-standin.pages.dev/`），与 Worker 跨域；Worker 的 CORS 为 `*`，
  不需要同源，也不依赖 Cookie（Token 走 `localStorage` + 请求体）。
- **页面**：扫码/输码 → 接管确认（显示剩余时长）→ 房间与群 → 消息流 → 任务卡与进度 →
  审批卡 → 设备在线状态 → 顶部「控制权」横幅（剩余时间 + 结束接管）。
  带 `?u=&c=&t=` 打开时自动填好服务器与码，扫码后只需点一次「接管控制权」。
- **交互**：手机优先；审批按钮大而明确；写操作在确认卡上标红并显示目标设备与动作。
- **存储**：替身 Token 存 `localStorage`（跨标签页、跨重启保留，对齐 12h / 24h 的使用预期），
  靠**服务端绝对过期 + 可吊销 + 设备标签**兜底；模型 key 见 §8.3；不缓存消息明文到磁盘。
  XSS 能读到 Token 是这套方案接受的残余风险；要更硬的隔离可改为「httpOnly Cookie 持会话 +
  一次性 WS ticket」，见 §14。
- **不做**：工程 / 应用 / 插件 / 资料库 / 备份 / 名额管理 / 文件上传。
- **错误文案**：`proxy_expired` → 「替身已到期，请让主终端重新发码」；
  `control_denied` → 「控制权已回到主终端」；`control_stale` → 「状态已变化，正在同步」。

---

## 10. 主终端侧改动

| 位置 | 改动 |
|---|---|
| 云端页 / 聊天页顶部 | 替身接管中显示横幅：设备标签、剩余时长、「收回控制权」（二次确认） |
| 设置 / 终端平台 | 「生成替身码」入口（12h / 24h 二选一）+ 最近接管记录 + 「立即结束替身」 |
| 发码面板 | 复用 `pairing_code_panel` 的交互：6 位码三位一组、二维码、倒计时、复制链接 |
| 主终端内的控制动作 | 替身接管时不禁用，但点击后先弹「替身接管中，收回后才能操作」 |
| 状态提示 | 主终端 WebSocket 未连（没进云端页）不影响租约判定，避免「人在电脑前却没连上」被误判 |

---

## 11. 安全与边界

| 风险 | 处置 |
|---|---|
| 替身 Token 泄露 | 只存 hash、绝对过期、可单点吊销、不能用于配对/管理/agent 握手 |
| 替身码被爆破 | 6 位 + 5 分钟 + 单次 + 错误 5 次作废 + IP 限速 + 绑定 ownerTerminalId |
| 旧 epoch 重放 | 所有控制帧校验 `leaseId` / `epoch`，收回后旧帧一律 `control_stale` |
| XSS 偷 Token | 短 TTL + 可吊销 + 设备标签；`localStorage` 的残余风险已在 §9 说明；硬化路径见 §14（httpOnly Cookie + 一次性 WS ticket） |
| 模型 key 外泄 | 默认只在内存；可选本机加密；中转不落库、不记日志 |
| 手机丢失 | 主终端一键收回 + 吊销会话；替身下次请求即失败 |
| 审批权单点化 | 替身模式强制 `confirm`，`auto` / `trust` 不生效；敏感能力（`sensitive`）在租约期直接拒绝 |
| 写操作无执行端二次确认 | 沿用 B 决策的已知降级：只靠服务端审批 + 策略文件；替身期进一步收紧为「每次确认 + 敏感禁用」 |
| 主终端未点收回导致长期占用 | 12h / 24h 硬上限；到期前 30 分钟在两端提示 |
| 替身改已读 / 在线状态 | 替身不发 `read` 帧、不写 presence（见不变量 6 / 9） |

**残余风险（必须承认）**：替身把「解析器」搬到了手机上，模型上下文与 key 都在浏览器里；
浏览器一旦被攻破，攻击者可在租约期内以 owner 身份派发任务。缓解是短租约、可收回、强制确认、
敏感能力禁用，而不是零风险。

---

## 12. 分阶段与验收

### P0 控制权骨架（服务端）— 已实施

- [x] `0011` 迁移；`proxy_codes` / `proxy_sessions` / `proxy_claim_throttle`。
- [x] `/api/standin/codes`、`/claim`、`/status`、`/revoke`（`server/src/standin.ts`）。
- [x] `role=proxy` 握手、`control_lease`、`epoch`、收回 / 到期 / 宽限（`server/src/room.ts`）。
- [x] 控制路径收口到 `findControllerSocket`；解析与审批校验租约；替身期强制 `confirm`。
- [x] 本地端到端：发码 → 领取 → 替身接管 → 主动消息 → 主终端收回（epoch+1）→ 旧连接
      `control_stale` → 旧 Token 重连 `proxy_expired` → D1 会话已吊销。
      验证命令：`npm run typecheck`、`wrangler deploy --dry-run`、本地种子 + `.wrangler/standin_e2e.mjs`。

### P1 Web 替身（只读 + 聊天 + 结构化派发）

- [x] `packages/chat_core` 控制帧：`control.available` / `control.revoked` / `control.state`、
      出站 `control.reclaim` / `control.revoke`、`ChatControlLease` 模型与 `ready.control` 解析。
- [x] `stand_in/` Flutter Web 壳：输码 / 粘贴替身串、接管、消息、任务卡、设备状态、审批卡。
- [x] 结构化派发（不依赖模型）：选设备 → 选动作 → 按 Schema 填参数；写操作生成审批卡。
- [ ] 部署到 Worker 静态资源，与 API 同源（当前只产出 `stand_in/build/web`）。
- [ ] 验收：手机不开电脑也能 `@` 派发一个只读动作并看到结果；收回后界面转只读。

### P2 自带模型解析

- [x] `packages/bot_parser`：解析 / 审批 prompt、模型返回解析与动作校验；主终端与替身共用。
- [x] 替身模型配置（只在内存，不落盘）、直连 / Worker 中转、60 秒超时与错误文案；
      中转端 `/api/standin/llm` 只对替身会话开放，域名白名单 + 拒绝重定向。
- [x] 模型不可用时回可读错误并提示改用「派发」按钮走结构化路径（不做静默自动降级：
      `@` 流程必须有一个解析结果，凭空降级会让用户以为指令已被理解）。

### P3 安全硬化与运维

- [x] 主终端「替身」入口：12 / 24 小时发码、二维码、复制替身串（`lib/widgets/standin_code_dialog.dart`）。
- [x] 接管横幅 + 剩余时长 + 「收回」二次确认（`lib/screens/terminal_platforms_page.dart`）。
- [x] `via_proxy_session` 审计落库：`bot_tasks` 补列，@ 解析与结构化派发两条创建路径都记会话 id。
- [x] 最近接管记录：终端平台页「接管记录」，最近 5 条（含已收回 / 已过期）。
- [x] 到期提醒：两端剩余不足 30 分钟转警示色与「即将到期」文案。
- [x] 替身期敏感能力拒绝：`risk` 已打通四层（`AgentCapability.spec` → 服务端
      `capabilitySpecs` → `ChatCapabilitySpec` → 客户端表单）；`vault.*` / `diary.*`
      标 `sensitive`，替身解析清单里直接剔除，解析结果与结构化派发两处都拒。
- [x] 会话清理：房间 DO 的每日 alarm 顺带删除 7 天前的过期会话、1 天前的码与限速窗口。
- [x] `/api/standin/*` 错误码收敛：错误响应统一 `{ error, code }`，`code` 覆盖
      `unauthorized` / `owner_only` / `code_format` / `code_invalid` / `code_used` /
      `code_expired` / `code_attempts` / `too_many_attempts` / `code_owner_mismatch` /
      `owner_changed` / `owner_missing` / `not_found` / `unavailable`。

---

## 13. 测试要点

- **租约**：epoch 单调；收回后旧 leaseId 全部 `control_stale`；到期惰性释放；断线宽限内重连恢复。
- **身份**：替身 Token 不能做 `role=agent` / `role=chat` / 管理接口；`terminalId` 必须等于 owner。
- **presence**：替身连接不改 `terminals.online` / `last_seen_at` / 设备档案；主终端在线状态仍只由真实终端决定。
- **派发**：替身 `@` 机器人走同一解析与审批链路；`auto` / `trust` 在替身期降级为 `confirm`。
- **审批**：替身与非持有者都点确认时，只有持有者成功；旧 epoch 失败。
- **数据**：`vault.*` / `diary.*` / `project.*` 帧由替身发出时被服务端拒绝。
- **Web**：Token 存 `localStorage` 且服务端绝对过期；过期 / 收回 / 断网三种状态的文案与只读降级。

---

## 14. 后续（不在 v1）

1. **保险箱数值查询**：复用 [vault-limited-query-design.md](./vault-limited-query-design.md) 的
   grant + 中继帧，方向改为「替身 → Worker → 主终端」；电脑在线且解锁才可用，锁箱即失效。
   若确需离线可查，再单独立项做「字段级加密快照」（手机公钥加密、TTL 与租约对齐、到期即删），
   需单独评审数据面。
2. **鸿蒙原生客户端**：复用同一协议，Web 先行验证交互。
3. **多房间 / 多 owner**：当前沿用「一个房间一个 owner」，替身不改这个前提。
4. **离线接管**：不做；替身必须由主终端发码授权。
5. **会话凭据硬化**：会话改由 httpOnly Cookie 持有，WS 握手前先领一次性 ticket，
   Token 不再进 JS（见 §9 的取舍）。

---

## 15. 实施备注（P0）

代码落点：

| 文件 | 内容 |
|---|---|
| `server/migrations/0011_standin.sql` | `proxy_codes` / `proxy_sessions` / `proxy_claim_throttle` |
| `server/src/standin.ts` | 发码、领取、会话列表、吊销；`verifyProxySession` |
| `server/src/index.ts` | `/api/standin/*` 路由 |
| `server/src/auth.ts` | `readTerminalById`：替身按 owner 身份取终端行（不验终端 Token） |
| `server/src/room.ts` | `role=proxy` 握手、`control_lease` / `epoch`、`findControllerSocket`、`control.*` 帧、审批降级 |
| `server/scripts/standin_e2e.mjs` | 本地端到端脚本（不依赖框架） |
| `server/scripts/standin_seed.local.sql` | 本地种子（假终端 `term_test`，只对 local D1） |

验证命令：

```bash
cd server
npm run typecheck
npx wrangler deploy --dry-run

# 终端 A：本地 Worker
npx wrangler dev --port 8787 --local

# 终端 B：种子 + e2e
npx wrangler d1 execute dobuilder-chat --local --file=scripts/standin_seed.local.sql
npm run e2e:standin
```

覆盖到的行为：码一次性、错 5 次作废、IP 限速；替身接管后 `control.holder=proxy`；
消息归属 owner；主终端 `control.reclaim` 后 `epoch+1`；替身收到 `control.revoked`；
旧连接发解析结果得 `control_stale`；旧 Token 重连得 `proxy_expired`；D1 会话已吊销。

已实现但等 UI 才可见：`proxy_sessions.last_seen_at`（替身心跳，30 秒一次）。
按计划仍待做：消息 `via` 徽标（P1）、Web 客户端（P1）、自带模型解析（P2）、
文件上传（不在 v1）；主终端发码 / 收回入口见下。

### 主终端入口与控制帧（2026-12-12，提前落地）

| 文件 | 内容 |
|---|---|
| `packages/chat_core/lib/src/chat_protocol.dart` | `control.*` 帧常量与构造 |
| `packages/chat_core/lib/src/chat_models.dart` | `ChatControlLease`（holder / epoch / expiresAt / deviceLabel） |
| `packages/chat_core/lib/src/chat_session.dart` | `ready.control` 解析、控制帧分发、`reclaimControl` / `endStandin` / `requestControlState` |
| `lib/services/standin/standin_service.dart` | 发码 / 会话列表 / 吊销（主终端凭据） |
| `lib/widgets/standin_code_dialog.dart` | 12 / 24 小时、二维码、倒计时、复制替身串 |
| `lib/screens/terminal_platforms_page.dart` | 「替身」入口、接管横幅、收回二次确认 |

说明：

- 主终端「收回」当前走 REST `/api/standin/revoke`：服务端吊销会话后通知房间 DO 释放
  租约，与 WS `control.reclaim` 等价；`control.reclaim` 留给聊天页内横幅（后续）。
- 终端平台页只在 `isServerOwner` 时读替身状态；刚连上云端会立即补拉一次，不等 20 秒轮询。
- 测试：`packages/chat_core` 42 项通过（含控制帧金样本）；`test/standin_service_test.dart`
  5 项通过（发码、错误映射、会话解析、网络异常、吊销）。

### 替身网页（`stand_in/`，2026-12-12）

独立 Flutter Web 包，只依赖 `packages/chat_core/lib/protocol.dart`（纯 Dart 入口，不含
`dart:io`，所以能编到 Web）；WS 用 `dart:html`，不另抄一份协议。

| 文件 | 内容 |
|---|---|
| `stand_in/lib/main.dart` | 应用外壳：有凭据进房间，没有回登录页 |
| `stand_in/lib/src/login_page.dart` | 服务器地址 + 6 位码，或粘贴 `dobuilder://standin?…` 深链 |
| `stand_in/lib/src/standin_client.dart` | `role=proxy` 连接、帧分发、控制权、消息、任务进度、重连与退出 |
| `stand_in/lib/src/room_page.dart` | 消息流、审批卡、控制权横幅、设备抽屉、结束接管 |
| `stand_in/lib/src/dispatch_sheet.dart` | 结构化派发：设备 → 动作 → 按 Schema 填参数 |
| `stand_in/lib/src/standin_store.dart` | `localStorage` 会话（Token + 上次服务器地址） |
| `stand_in/lib/src/standin_utils.dart` | 深链 / 替身码归一化、剩余时长、Schema 表单（纯函数，可测） |

构建与门禁：

```bash
cd stand_in
flutter pub get
flutter analyze
flutter test
flutter build web --release --no-wasm-dry-run   # 产物在 build/web
```

说明：

- 扫码留到后续：v1 用「输 6 位码」与「粘贴替身串」两条入口，手机浏览器同样可用。
- 暂不部署：产物需要挂到 Worker 静态资源（同源）或独立 Pages，属于下一步。
- `dart:html` 让 Wasm 构建不兼容，JS 构建正常；根包 `analysis_options.yaml` 已排除
  `stand_in/**`，它的 analyze / test 在自身目录跑。

### P3 第一组（2026-12-12）

| 文件 | 内容 |
|---|---|
| `server/src/room.ts` | `bot_tasks.via_proxy_session`：`ensureColumn` + 两条创建路径 + 行映射；`currentProxySession()` |
| `lib/screens/terminal_platforms_page.dart` | 「接管记录」弹窗（最近 5 条）、剩余不足 30 分钟转警示 |
| `stand_in/lib/src/room_page.dart` | 替身端「即将到期」横幅 |

验证：`server` `tsc --noEmit`；根包 `flutter analyze`；`stand_in` analyze / test / build。

### P2 自带模型（2026-12-12）

| 层 | 改动 |
|---|---|
| `packages/bot_parser` | 新包：`BotParsePrompts`（解析 / 审批 prompt）、`BotParseParser`（JSON 提取、动作校验、审批判定）、`BotParseDecision` |
| 主终端 | `RemoteBotAgent` 改用共享包，prompt 与校验不再各写一份 |
| 替身网页 | 模型设置对话框（内存保存）、`bot_parse` 帧处理、直连 / 中转、失败回错误 |
| 服务端 | `/api/standin/llm`：替身会话鉴权 + https/域名白名单 + 60 秒超时 + 不跟随重定向 + Key 不落库 |

验证：`bot_parser` 10 项；主终端 `remote_bot_agent_test` 8 项；`stand_in` analyze / test / build；
`server` `tsc --noEmit` + `wrangler deploy --dry-run`。

### 已部署（2026-12-12）

- Worker：`https://chat.laizutuan.com`，部署提交 `bebfb0e`（`main`，含 P2 中转与二维码直链），
  远端 D1 已执行 `0010` / `0011` / `0012` 迁移（`proxy_*` 三张表已建）。
- 替身网页：`https://dobuilder.laizutuan.com/`（Cloudflare Pages 项目 `dobuilder-standin`，
  备用域名 `https://dobuilder-standin.pages.dev/`）。
- 验证：`/api/version` 的 commit 与部署提交一致；`/health` 正常；
  `/api/standin/status`、`/api/standin/codes`、`/api/standin/llm` 无凭据返回 `401`；网页根路径 `200`、
  `main.dart.js` 可取；网页源到 Worker 的 CORS 预检 `204` 且 `allow-origin: *`。
- 域名已统一到 `laizutuan.com`：Worker `chat.`、网页 `dobuilder.`；旧
  `dobuilder.inputstory.com` 已解绑。客户端（主力端、分身、替身网页）里存下的旧地址
  在 `normalizeChatServerUrl` 里按 `kLegacyChatServerHosts` 自动换成新域名，Token 仍有效；
  还停在旧版本的客户端需要重新构建。
- 端到端还需人工一步：主终端「终端平台 → 替身」发码，手机打开网页输码接管。

### P3 第二组：敏感能力拒绝（2026-12-12）

| 层 | 改动 |
|---|---|
| `agent/` | `AgentCapability.risk`（`standard` / `sensitive`）并随 `spec` 上报；`vault.*` / `diary.*` 标 `sensitive` |
| `server/` | `CapabilitySpec.risk` 解析与透传；替身期解析清单剔除敏感项，解析结果与结构化派发两处拒绝 |
| `packages/chat_core` | `ChatCapabilitySpec.risk` + `isSensitive` |
| 主力端 / 替身网页 | 主力端 `specs` 带 `risk`；替身派发表单直接不列敏感能力 |

这同时堵住一条真实的数据外泄路径：替身虽然不能直接发 `vault.query`，但以前可以派发
分身上的 `vault.read` / `diary.*`，由分身回中继到主终端取数；现在这些动作在替身期
不可派发。验证：agent 157 项、chat_core 44 项、根包 analyze、stand_in analyze/test/build、
server `tsc --noEmit`。

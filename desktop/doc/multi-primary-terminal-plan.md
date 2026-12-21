# 多主终端与控制权交接（替代替身）实施设计

> 状态：服务端 + Windows 主力端已实施（2026-12-16）：迁移 `023_multi_primary.sql`、替身代码已删除；`terminal_platforms_page.dart` 增加控制权条；控制权定向移交与确定性继任已对齐。鸿蒙主终端已按 §9 接入（`harmony_primary/`，云端模块）；交接自动化 e2e 待补。
> 关联：`doc/stand-in-design.md`（替身，本方案实施后废弃）、`doc/terminal-management.md`、
> `doc/account-system-plan-b.md`、`doc/cloud-chat-dispatch-design.md`。
> **插件远程规则**：多主终端控制权交接不改变插件宿主边界——插件只在桌面主终端装 / 跑 / 调用；移动主终端（鸿蒙）即使是主终端也不承载插件，远程直调属第二阶段受控例外。口径见 [plugin-host-boundary.md](./plugin-host-boundary.md)。

> **2026-12-16 v2 调整（当前实现，覆盖下文冲突规则）：**
>
> - 主终端分两类：**桌面主终端**（Windows / macOS / Linux，Flutter，具备本机执行能力，可进入分身模式）与**移动主终端**（HarmonyOS / Android / iOS，仅云端能力，不执行本机任务）。每账号每类最多 1 台、共 2 台 —— `terminal_slots.primary_kind`（平台归类：`windows/macos/linux → desktop`，`harmonyos/android/ios → mobile`），同类第二台登录返回 409。
> - **固定控制器**：移动主终端在线时固定为控制器（控制权租约自动给它），否则在线桌面主终端自动接管；不再支持手动接管/移交/让出（服务端对 `control.takeover/handoff/release` 返回 `control_denied`）。`control_lease.epoch` 继续做 fencing。
> - **桌面分身模式**：移动主终端上线后，房间 DO 向在线桌面主终端发送 `primary.state`（`prompt=true`）；桌面弹「是否进入分身模式」，回 `primary.follow{accepted}`。接受后桌面**保留主终端席位、不占 4 个分身名额**，但对外按 `satellite` 有效类别暴露（移动主终端可在设备/机器人名册里 @ 它并派发）；拒绝则保持待机主终端，主界面顶部出现待机提示条，可随时手动进入分身模式。确认状态存在房间 DO 的 `desktop_follow` 表。
> - **自动恢复**：移动主终端离线后清空 `desktop_follow`，桌面自动恢复主终端并收到 `primary.state(mode=primary)`；桌面端从独立分身控制台切回主界面。主终端聊天连接断开后有 8 秒宽限，网络抖动/重连不会立刻反复切换模式或重复弹确认框。
> - **在途任务**：控制器切换时旧控制器的多步 run 不再继续后续步骤；未开始/待确认步骤取消；已派发/执行中的单步任务继续跑完并回报（静默步骤的迟到结果被丢弃，不再发回旧控制器）。
> - 实现位置：`server/migrations/0025_primary_kind.sql`、`server/src/{shared,seats,terminals,room}.ts`、`packages/chat_core`（`primary.state` / `primary.follow` / `ChatPrimaryState`）、`lib/services/chat/remote_bot_agent.dart`、`lib/app.dart`、`lib/screens/satellite_mode_console.dart`。
> - **2026-12-17 优化**：进入分身模式时主界面改为挂起而不是销毁（`lib/widgets/primary_mode_host.dart` 用 Offstage 保留 `HomeShell`，切换前 flush 未保存编辑并收起临时弹窗）；控制台提供本地「退出分身模式」；登录 `ready` 快照也带 `primaryState`，服务端 `desktop_follow.revision` 单调递增，客户端丢弃旧 revision 的乱序帧；CI 新增 `server` job（typecheck + test）。
> - 鸿蒙端 UI 的 Material 风格重做仍为后续项；本轮只移除已失效的手动控制权按钮（移动主终端仍只做云端能力）。

## 0. 决策记录

| 问题 | 结论 |
|---|---|
| 每账号主终端数量 | 固定 **2 台**（Windows + 鸿蒙），并允许同时在线 |
| 控制权交接 | 激活端主动切换时指定在线继任（`control.handoff`）；激活端离线超过 120s 后按固定席位顺序自动交给在线待机；激活端在线时待机端不能强抢；原激活端回来默认待机、不自动抢回 |
| 鸿蒙端范围 | 云端模块完整主终端：聊天、@ 分身、**自然语言解析（云端 LLM）**、派发、审批；不执行本机能力 |
| 替身 | 删除「替身」概念：删 `role=proxy`、替身码、`stand_in` 网页与 `proxy_sessions`；只保留 `control_lease` 内核并改造成主终端之间的控制权租约 |
| 在途任务 | 不跨设备迁移：Windows 本机已派发/执行的任务随 Windows 下线，鸿蒙接管的是控制权与新任务 |

## 1. 背景

现状（`server/src/terminals.ts:27-35`）：

- 每账号 **1 台主终端**（`artifact=primary`），新设备登录 `revokeOtherPrimaries` 顶掉旧主终端；
- 每账号 **3 台分身**（`artifact=satellite`），由主终端签发配对码接入；
- 「替身」是主终端之外的临时控制面：不建 `terminals` 行，靠 `role=proxy` +
  `proxy_sessions` + 房间 DO 的 `control_lease` 借用主终端身份（`doc/stand-in-design.md`）。

账号体系上线后，「第二台常备设备」本身就是合法主终端，替身码/替身会话成了重复概念；
而且替身会话绑定签发时的主终端，换主终端后直接 `proxy_expired`（`server/src/room.ts:6039-6054`）。

目标场景：日常 Windows 激活工作；外出时 Windows 退出/下线，鸿蒙自动接管激活状态继续指挥 3 台分身；
Windows 回来作为备用主终端待机，需要时由当前激活端移交给在线继任。

## 2. 目标与非目标

**目标**

1. 一个账号最多登记 2 台主终端，可同时在线、各自独立连接；
2. 同一时刻只有 1 台主终端持有控制权（解析、派发、审批、改配置）；
3. 激活端可在在线待机主终端中指定继任定向移交；激活端离线 120s 后，服务端按固定席位顺序自动交给在线待机主终端；激活端在线时待机端不能强抢；
4. 删除替身全部入口与协议，`control_lease` 复用为主终端租约；
5. 鸿蒙端作为完整主终端，第一版只实现云端模块 + 云端 LLM 解析。

**非目标**

- 不迁移在途任务到另一台主终端；
- 不支持 3 台以上主终端（总量常量固定 2，后续可调）；
- 鸿蒙不实现本机文件/应用/工程/保险箱/本机 Agent 能力；
- 不做「两台主终端同时持权」或双主写入。

## 3. 术语

| 术语 | 含义 |
|---|---|
| 主终端（primary） | 账号名下的常备设备，最多 2 台；拥有 `terminal_slots.is_primary=1` 的席位 |
| 分身（satellite） | 账号名下最多 4 台执行设备，由配对码接入，不占主终端名额 |
| 控制权（control） | 「谁有权解析指令、派发任务、审批、改配置」的唯一归属 |
| 控制权租约 | 房间 DO 的 `control_lease` 单行：`holder_terminal_id` + `epoch` + `updated_at` |
| 持权主终端 | 当前 `holder_terminal_id` 指向的 primary |
| 待机主终端 | 已登记、在线但未持权的另一台 primary |
| epoch | 单调递增的 fencing token；交接/接管时 +1，旧 epoch 的控制帧一律拒绝 |

## 4. 目标模型

```
账号 user
 ├─ terminal_slots(is_primary=1) × 0..2   ←→ terminals(artifact=primary)
 ├─ terminal_slots(is_primary=0) × 0..3   ←→ terminals(artifact=satellite)
 └─ room = u_<uid>/lobby
      └─ room DO: control_lease(id=1, holder_terminal_id, epoch, updated_at)
```

不变变量：

1. 一个 `terminal_id` 最多绑定一个有效席位（`idx_terminal_slots_active_terminal` 保留）；
2. 同一 `deviceId` 重复登录只轮换 token，terminal id 与席位不变（`terminals.ts:214-222`）；
3. 分身配额仍按 `room + is_primary=0 + revoked_at IS NULL < 3` 统计（`seats.ts`）；
4. 主终端不占分身名额；分身不属于任何一台主终端，属于账号；
5. 控制动作必须带当前 `epoch`，服务端只接受当前租约持有者的帧；
6. 聊天消息不受控制权限制：两台主终端都可收发；受 `chat_enabled` 约束的只有分身。

## 5. 控制权租约

### 5.1 数据

`control_lease`（房间 DO SQLite，随房间隔离）：

| 列 | 变更 |
|---|---|
| `holder` | 删除；由 `holder_terminal_id` 取代 |
| `session_id` / `lease_id` | 删除（替身专用） |
| `holder_terminal_id` | 新增，`''` 表示无人持权 |
| `epoch` | 保留 |
| `expires_at` | 仅作展示；主终端租约不设绝对过期，靠连接存活判定 |
| `updated_at` | 持权者心跳续期；用于 120s 宽限判定 |

迁移在 DO 的 `ensureSchema()` 里用 `ALTER TABLE ... ADD COLUMN` + 旧值回填（`room.ts:5599`），
失败时按「无人持权」处理，下一次控制动作再选举。

### 5.2 状态机

```
        ┌────────────── 无人持权 ('' / epoch=n) ──────────────┐
        │  任一 primary 连接/心跳/控制动作 → 自动授予 (epoch+1)│
        └───────────────────────┬────────────────────────────┘
                                ▼
                    持权 primary A (epoch=k)
        · 控制帧必须带 epoch=k
        · 心跳每 30s 续 updated_at
        ┌────────────────────┬──────────────────────────┬────────────────────┐
        │ A 指定继任定向移交 │ A 离线 ≥120s 且 B 在线   │ A 离线时 B 手动接管 │
        ▼                    ▼                          ▼
   holder=目标 (epoch+1)  holder=B (epoch+1)         holder=B (epoch+1)
   A 收到 control.lost    A 收到 control.lost        A 收到 control.lost
```

规则：

- **定向移交**：激活主终端用 `control.handoff { targetTerminalId, epoch? }` 指定在线继任；
  服务端校验调用者是当前激活者、目标是同房间在线主终端，原子把租约交给目标（`epoch+1`），
  旧激活者收到 `control.lost(reason=handoff)`。目标离线/非主终端返回 `control_target_offline`，
  旧 `epoch` 返回 `control_stale`。
- **自动接管**：激活者无存活聊天连接且 `now - updated_at ≥ 120s` 时，任一在线待机主终端
  心跳触发服务端按固定候选顺序（主终端席位 `created_at ASC, id ASC`）选出继任并交接；
  不再是谁先心跳谁得。离线后原激活者重新上线时若已有在线待机者，不自动抢回。
- **手动接管**：`control.takeover` 只在无人持权或当前激活者已离线时接受；
  激活者在线时待机端抢权返回 `control_denied`。成功后 `epoch+1`，旧激活者收到
  `control.lost(reason=takeover)` 并立即停止控制动作。
- **让出（旧协议兼容）**：`control.release` 按固定候选顺序交给另一台在线主终端；
  没有在线继任时清空租约（`epoch+1`）。新客户端主动切换使用定向移交。
- **回线不抢回**：原激活者重连后只恢复聊天与待机身份，不自动重新激活。
- **失效帧**：旧 `epoch` 的控制帧返回 `control_stale`；断开激活者连接不等于释放租约，
  仍走 120s 宽限。

### 5.3 权限矩阵

| 动作 | 持权 primary | 待机 primary | 分身 |
|---|---|---|---|
| 聊天 / 读历史 | ✅ | ✅ | ✅（`chat_enabled` 开启时） |
| `bot_parse` 解析 | ✅ | ❌（`control_denied`） | ❌ |
| `@` 派发、审批、取消 | ✅ | ❌ | ❌ |
| 生成/收回配对码、改席位 | ✅ | ❌ | ❌ |
| 执行任务 | 仅自派发自机助手 | — | ✅ |

## 6. 协议与 API 变更

### 6.1 HTTP

- `POST /api/me/terminals`（登录领终端）
  - `artifact=primary` 时不再吊销其它 primary；改为配额检查：
    `active primary < 2` 才创建；满了返回 `409` + `{ error, primaryLimit, primaries:[...] }`。
  - 响应新增 `activePrimaryId`、`primaryCount`、`primaryLimit: 2`；`revokedPrimaryId` 保留字段但恒为空（客户端旧版本可忽略）。
- `GET /api/me/terminals`
  - `primaryLimit: 2`；`devices[]` 每项新增 `active: bool`（是否持权）。
- 删除 `/api/standin/*`（`server/src/standin.ts` 与 `index.ts` 路由）。

### 6.2 WebSocket

| 帧 | 变更 |
|---|---|
| `ready` | `ownerTerminalId` 改为「当前激活主终端」；新增 `control.epoch`、`control.holderTerminalId`、`control.holderOnline`；`primaryTerminals` 列表 |
| `control.state` | `holder` 由 `'primary'/'proxy'` 改为 `holderTerminalId` + `epoch` + `holderOnline` |
| `control.takeover` | 新增：待机 primary 在无人激活或激活端离线时请求接管 |
| `control.handoff` | 新增：激活 primary 指定在线继任主终端定向移交 |
| `control.lost` | 新增：租约被接管/自动移交时发给旧持权者（替代 `control.revoked` 中 takeover 语义） |
| `control.available` | 保留：通知待机主终端「对方离线，可接管」 |
| `control.reclaim` | 删除（替身自动回补专用） |
| `bot_parse` / `bot_parse_result` | 路由与接受方从「owner」改为「当前持权者」，并校验 `epoch` |

`packages/chat_core` 的 `ChatControlLease` 同步改字段（`holderTerminalId`、`holderOnline`）并新增 `control.handoff` 帧构造；主力端与鸿蒙端共用。

## 7. 服务端改造清单

| 文件 | 改动 |
|---|---|
| `server/migrations/0023_multi_primary.sql` | 删除唯一索引 `idx_terminal_slots_primary_user`，改为非唯一 `(user_id, is_primary)`；`DROP TABLE IF EXISTS proxy_sessions`；不新增列 |
| `server/src/seats.ts` | `MAX_PRIMARY_SEATS = 2`；`ensurePrimarySeat` 不再降级其它 primary；新增 `countPrimarySeats` / `seatLimits.primaries`；主终端席位允许删除（释放名额） |
| `server/src/terminals.ts` | 删除 `revokeOtherPrimaries` 调用；primary 配额检查与 409；`pointServerOwner` 仅用于无账号的旧部署；响应字段调整 |
| `server/src/room.ts` | `readOwnerState` → 租约优先（`holder_terminal_id`），旧房间回退 `is_primary=1` / `server_owner`；所有 `member.id !== ownerId` 改 `isControlHolder`；删除 `role=proxy`、`proxyMode`、`currentProxySession`、`control.reclaim`；新增 takeover/release/lost；解析与派发按持权者 + epoch 校验；`control_lease` 列迁移 |
| `server/src/index.ts` | 删除 standin 路由；`/api/terminals` 引导认领逻辑保留但不再影响账号房间 |
| `server/src/standin.ts` | 删除 |
| `server/scripts/standin_e2e.mjs` | 已删除；两台主终端交接的自动化 e2e 待补，本轮按 §11 手测 |
| `server/package.json` | `e2e:standin` → `e2e:handover` |

## 8. 主力端（Windows）改造清单

- `lib/screens/account_page.dart`
  - 「我的设备」按主终端 / 分身分组；主终端显示「激活中 / 待机 / 离线」；
  - 撤销主终端允许（释放名额）；撤销持权者时提示会触发交接；
  - 登录成功后不再提示「已在另一台设备登录」；配额满时提示先撤销一台。
- 终端页 `lib/screens/terminal_platforms_page.dart`
  - 顶部控制权条：当前激活设备、剩余宽限；激活端显示 `移交控制权`（指定在线继任）/ `让出控制权`（无在线继任），待机端仅在激活端离线或无人激活时显示 `接管控制权`；
  - 删除替身入口、替身横幅、替身历史（`_StandinBar` / `_StandinHistoryBar` / `_openStandinDialog`）。
- 删除 `lib/widgets/standin_code_dialog.dart`、`lib/services/standin/`；
  `stand_in/` 独立 Web 包删除（或冻结为不再构建）。
- `packages/chat_core`：`ChatControlLease` 字段调整；控制帧发送/解析同步。
- 待机主终端收到 `control_denied` 时展示「另一台主终端正在激活」，不弹错误红条。

## 9. 鸿蒙端（第一版）

只实现云端模块，但必须是**完整主终端**。实现位于 `harmony_primary/`（ArkTS，bundle `com.dobuilder.primary`）；第一版每条指令只解析并派发一个设备动作，多步循环尚未实现。

1. 登录：邮箱 + TOTP，登记为 `artifact=primary`（支持 `deviceId` 轮换）；
2. 连接：两条连接复用同一份终端凭据——`role=chat` 负责聊天、心跳续租与接管/让出，`role=agent` 负责接收 `bot_parse` 与回 `bot_parse_result`，`deviceKind=primary`；
3. 自然语言派发：持权的执行连接收到 `bot_parse` 后调用云端 LLM，回 `bot_parse_result`；
4. 审批：`bot_confirm` 等控件只对持权者开放，待机端只显示「等待持权主终端确认」；
5. 不注册本机 `AgentCapability`、不上报能力、不接收任务、不占分身席位；
6. 数据类能力（保险箱/日记/工程/应用）不可用，UI 上不展示或明确置灰；
7. 待机时只保留聊天；仅当激活主终端离线或无人激活时才出现「接管」，激活端在线时由激活端主动移交。

## 10. 迁移与发布顺序

1. **服务端**：0023 迁移 + `seats/terminals/room` 改造 + 删除 standin；`npm run typecheck`；
2. **Windows 主力端**：先在旧服务端上兼容（忽略新增字段），再随服务端发布多主终端 UI；
3. **鸿蒙端**：接入同一协议；
4. **清理**：确认无旧版替身客户端后删除 `stand_in/`、`proxy_sessions` 残留与文档旧章节。

回滚：0023 只删索引、不改 primary 数据；旧版本服务端仍可运行（单 primary 语义）；但旧替身网页在服务端删除后不可用，属预期。

## 11. 测试计划

- 服务端：`npm run typecheck`；新增 `handover_e2e.mjs`：
  - 两台 primary 登录都成功（第 3 台 409）；
  - A 持权时 B 控制帧被 `control_stale/denied` 拒绝；
  - A 断开 120s 后 B 心跳自动接管，epoch+1；
  - A 在线时 B `control.takeover` 被拒；A 指定在线 B 后 B 激活、A 待机；A 掉线 120s 后按固定顺序自动交接；A 回线不抢回；
  - `bot_parse` 只发给激活者，旧 epoch 结果被拒；
  - 分身仍可被任一台持权 primary 派发。
- 主力端：`flutter test` 覆盖设备分组/配额提示/待机横幅/接管二次确认。
- `chat_core`：协议字段解析与兼容测试。

## 12. 风险与未决

| 风险 | 处理 |
|---|---|
| 两台主终端互抢/抖动 | epoch fencing + 5s 冷却 + 自动接管每离线周期一次 |
| 鸿蒙 LLM 不可用 | 解析失败回 `bot_parse` 失败帧，提示「由激活主终端指定在线继任」。不做服务端兜底模型 |
| 持权者解析中途下线 | `BOT_PARSE_TTL_MS=50s` 到期失败；任务不落库，用户重试 |
| 在途任务丢失 | 明确不迁移；任务卡片标注「执行设备离线」 |
| 旧替身用户 | 直接失效；文档与告示要求改用第二台主终端登录 |
| 两台主终端都能撤销/改设备 | 只允许持权者改配置；待机者返回 `control_denied` |

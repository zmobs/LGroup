# 局域网直连（终端 ↔ 分身）

本文回答：同网段的主终端与分身如何绕开云端中转直接通讯，信任从哪来，
协议边界在哪，以及当前实施到哪一步。

## 为什么做

跨设备任务通讯全部经 Cloudflare Worker → Room DO 中转（见
`satellite-runtime-architecture.md`），国内访问 CF 边缘单跳常在 200ms+。
多步执行的每一步都要走「派发一跳 + 结果一跳」，10 步 run 白白多花数秒。
局域网直连把这两跳变成 <5ms 的本机交换。

## 一句话

> **云端是信任锚与簿记员，LAN 是数据高速路；直连只搬执行流量，不搬语义。**

## 架构决策：有意修订不变量 5

`satellite-runtime-architecture.md` 不变量 5 原文「跨进程边界只有两种，
不要新增第三种通道」。局域网直连是新增的第三种通道，本文即修订记录：

- 修订理由：云端中转的延迟是结构性成本（边缘 → DO 一跳），不可能靠优化消除；
  LAN 直连收益明确、场景收敛（主力机 + 分身通常同网段）。
- 边界不变：直连只承载**执行流量**（步骤派发与结果回传），任务簿记、
  名册、审批、持久化全部仍在云端；语义上没有第二真相源。
- 门禁：`chat_connection_test.dart` 的 WebSocket.connect 白名单补了
  `lan_direct.dart`，任何新的自建连接实现仍会被测试拦下。

## 信任模型（鉴权锚点是云端）

直连不自带信任。流程：

```
主终端                         Room DO                          daemon
  │ direct_ticket_request(botId) │                                │
  │ ───────────────────────────► │ 签发 ldt_<uuid>（10min TTL）    │
  │ ◄── direct_ticket ────────── │ ─── direct_ticket ───────────► │
  │                              │  （票据只存 DO 内存，不落库）      │
  │  LAN: ws://ip:port/lan + direct_auth{ticket, terminalId}       │
  │ ─────────────────────────────────────────────────────────────► │
  │ ◄────────────── direct_ready（票据有效则放行）                  │
```

- 票据由云端签发并同发给双方，daemon 只放行持有效票据的连接；
  票据泄露面收敛在同网段 + 10 分钟窗口。
- v1 票据在有效期内可复用（断线重连不用重新要票），不接受票据外带权限。
- 直连通道上的帧与云端同构（文本 JSON + ping/pong），但握手帧走
  `direct_auth` / `direct_ready` 专用名，云端 switch 永远收不到它们。

## 发现机制

daemon 周期（2s）向 UDP 多播组 `239.99.99.99:48987` 广播 beacon：

```json
{"v":1,"device":"<terminalId>","name":"<设备名>","port":48986}
```

主终端监听同一组，按 `device == bot.ownerTerminalId` 匹配目标。多播回环
关闭，同机分身模式不会发现自己（分身模式本来就是进程内执行）。
Windows 防火墙首次可能拦截入站 UDP/48986、48987，需要放行私网。

## 帧语义边界（v1）

**派发与审批一律走云端，LAN 只承载多步静默步骤的结果回程**：

| 方向 | 帧 | 说明 |
| --- | --- | --- |
| 云端 → daemon | `bot_task`（含 `stepId`） | 审批通过后下发；daemon 只执行服务端放行的任务 |
| daemon → 主终端（LAN） | `bot_agent_step_result` | 终态直回，16KB 截断 + truncated 标记，等待者即刻收敛 |
| daemon → 云端 | `bot_response` / `bot_task_status` | 照旧全量回传，簿记/进度卡/历史不变 |
| 兜底 | —— | 无 LAN 条件时结果仍走云端，语义完全等价 |

**为什么不直连派发**：服务端 `handleBotAgentStep` 是唯一审批门禁——`confirm`
模式下每一步都经 `decideTaskApproval` 强制人工确认，通过后才建 `bot_task`
下发。若 daemon 直接执行 LAN 来的步骤帧，会绕过人工确认卡，违反"云端是
信任锚、不搬语义"的原则。故 daemon 的 LAN 入站处理器为空，**从不经 LAN
下发执行指令**。

**不直连的流量**：任务派发、审批确认、数据查询、聊天消息、任务结果落库广播
——要么依赖服务端簿记，要么低频，收益不值得风险。

## 实施状态

**第一阶段（已完成，commit `f8f298bd`）——传输与鉴权底座，行为零变化：**

- `packages/chat_core/lib/src/lan_direct.dart`：beacon 广播/监听、
  `LanDirectServer`（票据门禁 + 单活跃对端）、`LanDirectChannel`（单建连
  客户端通道，ping/pong 保活）。回环测试覆盖握手、拒绝、帧往返、顶替。
- `server/src/room.ts`：`direct_ticket_request` 签发、`bot_agent_step_report`
  回填进度卡（typecheck 通过）。
- `packages/runtime_core/lib/src/lan_direct_host.dart`：daemon 侧宿主
  （beacon + 票据状态机）；`AgentWsClient` 转交 `direct_ticket` 帧。
- `ChatSession`：`injectFrame`（LAN 帧喂进会话管线）、`requestDirectTicket`、
  `onDirectTicket` 回调。

**第二阶段（已完成）——接入结果回程加速，派发/审批不变：**

1. **包来源统一**：`lg-agent-worker/agent/pubspec.yaml` 的 10 个共享包
   `path` 由 worker 自带副本改指仓库根目录 `../../packages/*`，两端编译同一份
   底座（副本缺第一阶段的直连改动，且落后 Linux/server-manager 等更新）。
2. daemon（`lg-agent-worker/agent/lib/src/cli.dart`）：实例化
   `LanDirectHost`，挂 `onDirectTicket`；`onTask` 的 `send` 包一层——全量帧
   照旧发云端，终态帧（`bot_response` / `bot_task_status` 终态）另转成
   `bot_agent_step_result` 经 LAN 直回。服务端 `botTaskPayload` 回填 `stepId`
   （`AgentTask.stepId`）让结果能收敛主终端等待者；`onPeerFrame` 为空，不经
   LAN 执行任何指令。
3. 主终端（`app_kit/lib/services/chat/lan_direct_coordinator.dart`）：
   `LanDirectCoordinator` 监听 beacon→匹配 `bot.ownerTerminalId`→收票据→建通道
   →只收 `bot_agent_step_result`（白名单）→按 stepId 去重后 `injectFrame`；
   随 `RemoteBotAgent.start/stop` 挂载/释放。云端结果先到或 LAN 先到都只收敛一次。

**验证**：chat_core 102、runtime_core 39、worker（新增直连帧单测）全过；
根目录 / app_kit / worker `dart analyze` 无问题；server typecheck 通过；
架构门禁通过。worker 的 `reminder_service_test` 有时间敏感 flake，原始 HEAD
同样偶发失败，与本项目改动无关。

**已知取舍**：票据 10 分钟内可复用；多播在 AP 隔离的企业 Wi-Fi 下不可用
（自动回落云端，无感）；Windows 防火墙需放行两个端口；LAN 直连仅省结果回程
一跳（派发仍需经云端审批，这是安全底线）。

**部署顺序**：先 `cd server && wrangler deploy`（`stepId` 字段与票据帧先在），
再发 worker 新包与主终端客户端；旧客户端连新服务端无感（忽略未知字段）。

## 现场排查（CLI 优先）

两端都提供实时状态查询，不需要猜：

- **分身侧（Mac / Linux / Windows worker）**：
  ```bash
  dobuilder-agent ctl lan.status
  dobuilder-agent ctl status        # 其中 lan 字段与上面同构
  dobuilder-agent ctl network.refresh   # 或 ctl reconnect：强制重连云端 + 重建直连宿主
  ```
  主动刷新触发时机：macOS 的 SystemConfiguration 网络变更/唤醒监听、非 macOS 每 30s
  的本机 IPv4 地址签名轮询（地址变化才触发）、以及控制面 `network.refresh` / `reconnect`。
  返回 `serving`（48986 是否监听）、`wsPort`、`startError`（绑定失败原因）、
  `beacon.active / sentCount / lastSentAt / lastError`、`ticket.present / expiresAt / expired`、
  `hasPeer`、`localAddresses`。日志 `Lan` 标签会打首帧发送、发送失败、监听绑定失败。
- **主终端侧**：
  ```bash
  dobuilder-version lan            # 人类可读
  dobuilder-version lan --json     # 脚本用
  ```
  读取 `<数据目录>/lan_direct/status.json`（协调器每 2s 清理过期 beacon，
  状态变化或每 5s 落盘一次，30s 内视为实时）。字段包含 `listener.active / error /
  localAddresses / packetsReceived / lastPacketFrom / lastPacketTerminalId`、
  `beacons[]`（含 `matched=false` 的未匹配 beacon）、`botOwners`、`connectedTerminalId`、
  `ticket`。协调器日志会打：发现新分身、收到但名册无归属 bot 的 beacon（限频 30s）、
  beacon 超时移除、直连失败回落云端。
- **主终端侧主动刷新**：分身页页头「重新探测」按钮、应用恢复前台（resumed）、
  云端连接从断开恢复为已连接时，会调用 `LanDirectCoordinator.refresh()` 重建多播监听
  并立即补拉名额在线状态；对应 `dobuilder-version lan` 状态文件会重新从空发现开始刷新。
- 排查口径：分身侧 `beacon.sentCount` 递增但主终端 `packetsReceived=0` → 多播链路
  （跨网段 / AP 隔离 / 防火墙 / 多网卡）；主终端 `packetsReceived>0` 但 beacon
  `matched=false` → 两边 terminalId 不一致（重配对 / 多实例 / bot 归属）；任一端
  `startError` / `listener.active=false` → 端口占用或防火墙拒绑。

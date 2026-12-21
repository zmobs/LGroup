# 云端在线状态：单一机制

终端「在不在线」只由一个定义决定，所有界面都读同一个结论：

> **服务端在 90 秒内收到过这台终端的心跳。**

配对码只回答另一件事：这台设备能不能进来。两者不是同一层，不能互相替代。

## 证据链

```
部署者 ADMIN_TOKEN
  └─ 认领 owner → 主终端（占一个名额，不发码）
        └─ 为未绑定的名额签发一次性码（5 分钟、用一次即废）
              └─ 分身凭码换 token，绑定同一名额
                    └─ 带 token 建连接 → 每 25 秒心跳
                          └─ 服务端算状态 → 主力端卡片 / 配对状态接口 / 分身界面只读
```

## 三个常量

| 常量 | 值 | 位置 | 作用 |
| --- | --- | --- | --- |
| `PRESENCE_WINDOW_MS` | 90s | `server/src/shared.ts` | 「此刻在线」的唯一判定窗口，容忍三次丢包 |
| `TERMINAL_HEARTBEAT_MS` | 30s | `server/src/shared.ts` | 心跳入库节流，必须小于窗口才能持续续期 |
| 客户端 ping 间隔 | 25s | `lib/services/chat/chat_service.dart`、`agent/lib/src/ws_client.dart` | 连接存活证明 |

**只允许存在这一个窗口常量。** 历史上名额接口用 120 秒、配对状态接口用 90 秒，同一台设备会得到两个答案。

## 状态机

`GET /api/terminals/slots` 每个名额返回一个 `status`（服务端算好，客户端只展示）：

| status | 条件 | 含义 |
| --- | --- | --- |
| `revoked` | `revoked_at` 非空 | 已停用 |
| `unclaimed` | 无 `terminal_id` 且没有有效码 | 空名额 |
| `pairing` | 有未使用且未过期的码 | 已签发，等设备来认领（附 `codeExpiresAt`；码本身在有效期内回读给主终端，见下） |
| `online` | 有终端、`online = 1`、`last_seen_at` 在窗口内 | 在线 |
| `offline` | 有终端但心跳过期或已标记离线 | 离线 |

同一接口仍返回 `online` 布尔值，仅供旧版客户端使用；新版客户端只认 `status`。

**配对码回读（2026-12-12 起）**：`pairing` 状态的名额额外返回 `pairingCode`。

- 只在 `used_at IS NULL` 且 `expires_at > now` 时返回，已使用 / 已过期一律不返回；
- 只有主终端凭据能调这个接口（`requireOwnerTerminal`），而 owner 本来就能无限生成新码，
  所以回读**不增加任何权限**，只是把「只能看一次」变成「有效期内随时看」——切页、
  重启、给同事念一遍都不必白白作废重发；
- 旧服务端不返回该字段：客户端回落到「刚生成的那条码留在页面里」，功能不缺失，只是重启后要重发。


## 掉线判定（两条信号，先到先算）

1. **干净断开**：同一终端的最后一条连接关闭 → 立刻把 `terminals.online` 置 0。
   chat 与 agent 是两条独立连接，只有最后一条关闭才算离线。
2. **心跳超时**：兜底。处理 `kill -9`、合盖休眠、断网、Durable Object 被驱逐后 close 事件丢失。

只有标记没有新鲜度，崩溃退出会留下永久在线的幽灵设备；只有新鲜度没有标记，干净断开也要等窗口过期才变灰。

## 两个「不是在线」的概念

- `primaryExists`（30 天窗口）：能不能配对、能不能派活。主终端关机不该把分身锁死。
- `device_bots` 的 30 天 TTL：名册垃圾回收，不参与在线展示。

## 两个容易被误读成「掉线」的状态

- **本机云端未连接**：主终端不主动连 WS（首页只建探测实例，进「云端」页或点状态灯才连），
  没连上时服务端 90 秒后自然判 `offline`。所以「终端平台」页在本机行旁边单独显示
  「云端已连接 / 云端未连接」，并给「连接云端」按钮——不能让人以为主终端自己掉线了。
- **已绑定但从未上线**：`offline` 且 `last_seen_at == null`。典型成因是配对时服务端已经
  建好终端、设备却没把凭据存下来（钥匙串被拒、重装、手工删了 `chat/credentials.json`），
  于是这台设备永远连不上，而名额已经不可再生成配对码。界面单独标成
  **「已绑定 · 从未上线」** 并给一键**「重新配对」**（解绑 + 生成新码），
  不要和「关机掉线」共用一句话。

## 客户端只做展示，不自己推导

客户端可以拿房间推送（`device_status`）当**触发信号**，立刻重拉一次名额，
把「对面刚连上、这边还写着离线」的窗口从最多 20 秒压到 1 秒左右；
但推送里的 `online` 位不能直接拿来改展示状态——展示只认 `/api/terminals/slots` 的 `status`。

`lib/services/chat/cloud_credential_gate.dart` 是分身云端页唯一的起点判定，四种结论互斥：

| 结论 | 条件 | 界面动作 |
| --- | --- | --- |
| `ready` | 凭据可用且地址一致 | 直接连接 |
| `mismatch` | 凭据地址与配置不一致 | 「改用凭据里的地址」，不自动连 |
| `unreadable` | 凭据文件在但读不出来（钥匙串 / 密文损坏） | 提示已配对但无法解密，提供「重新读取」与「重新配对」（后者先清除损坏文件再回配对入口）；**不要**不清除文件就直接引导输配对码 |
| `needCredentials` | 没有凭据文件 | 分身去配对，主力端自动申领 |

`unreadable` 之所以必须独立：服务端可能正因为无头 worker 在心跳而显示「在线」，此时把用户丢回「请输入配对码」既没用也误导。

## 设备身份信息（主机名 / IP / 版本）

「终端平台」页要在每个平台下面列出在线实例（一台已配对设备 = 一个实例），需要知道
「这台实例是谁、在哪」，因此 `terminals` 表增加了四个只用于展示的列（`0010`）：

| 列 | 来源 | 说明 |
| --- | --- | --- |
| `hostname` | 设备 auth 帧 `device.hostname` | 主终端由客户端上报，分身由 agent 上报 `Platform.localHostname` |
| `ip` | 设备 auth 帧 `device.ips[0]` | 设备自报的第一个非回环 IPv4，用于局域网内定位 |
| `remote_ip` | 服务端 `cf-connecting-ip` | 服务器观测到的来源地址（公网出口）；本地部署可能为空 |
| `version` | 设备 auth 帧 `device.version` | 客户端 / Agent 版本，排查「对面跑的是哪一版」 |

- 这几个字段**不参与**鉴权、配对、在线判定与派发，旧服务端 / 旧客户端缺字段时界面
  显示「未知」，不能因此拒绝连接。
- 同一个 `terminalId` 可能同时有 chat 与 agent 两条连接（旧客户端 / 鸿蒙端；Windows 主终端与 daemon 已合并成一条 `roles: ['agent','chat']` 的连接）：chat 连接不带 `device`
  档案，认证时只更新 `remote_ip`，不能把 agent 写好的主机名 / 内网 IP 清掉。
- 代码对「0010 未执行」是兼容的：身份写入失败静默跳过，名额列表丢掉这四个字段
  照常返回。

## 数据与部署

- `terminals.online`（`server/migrations/0009_terminal_presence.sql`）与 `terminals.last_seen_at` 一起构成在线判定。
- 代码对「0009 未执行」是兼容的：写 `online` 失败会被静默忽略，判定退回只看 `last_seen_at`。
- 部署顺序：`npm run db:migrate:remote` → `npm run deploy`。先发代码也不会打挂心跳，只是失去「干净断开立刻离线」。
- 客户端无强依赖：旧服务端没有 `status` 时，客户端按 `terminalId` + `online` + `revokedAt` 本地兜底推导（拿不到 `pairing` 状态）。

## 连接实现单一来源（`ChatConnection`）

- 建连、握手帧发送、心跳（`{"type":"ping"}` / `pong`）、半死判定与重连退避只有一份
  实现：`packages/chat_core/lib/src/chat_connection.dart` 的 `ChatConnection` 与
  `ChatConnectionPolicy`（25s 心跳、75s 无 pong 判半死、1s 起翻倍上限 30s）。
- 主终端 / 共享聊天室的 `ChatSession`（无外部 `transport` 时）与无头 daemon 的
  `AgentWsClient`（executor / relay）都挂在这一份实现上；`ChatSocketBridge` 仍是
  「同进程另一条 socket 复用会话状态机」的接缝（合并连接时 `ChatSession` 不建连）。
- 每个消费者只保留三样：握手帧内容（`buildAuth`）、帧语义（`onFrame`）与状态命名。
- 门禁：`packages/chat_core/test/chat_connection_test.dart` 扫描 `lib/`、`agent/lib/`、
  `packages/chat_core/lib/`，除 `chat_connection.dart` 外再出现 `WebSocket.connect` 即失败。
- 鸿蒙主力端（ArkTS）不共享 Dart 代码，但按同一策略对齐：`DbConnectionPolicy.ets`
  镜像同样的 25s 心跳 / 75s pong 静默 / 1s 起翻倍上限 30s，`DbLink` 按它驱动心跳与
  重连（`DbSocket.ets` 只做 socket 薄封装）；数值漂移由同一条门禁测试扫描拦截。

## 禁止

- 用「有没有配对码 / 码有没有被用掉」表达在线。
- 在客户端再推一遍「是否已配对」——判定只允许在 `cloud_credential_gate.dart`。
- 新增第二个存在窗口常量，或按连接事件计数代替时间戳。
- 在客户端根据「有没有 terminalId」另造一套在线/离线判定；`status` 是唯一来源，
  界面只能补一层「已绑定但从未上线」这种**不影响在线判定**的展示态。

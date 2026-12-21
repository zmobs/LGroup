# 聊天内核下沉与 UI 前端化方案

> 状态：方案（待评审，2026-12-12）。这是 [satellite-cli-first-consolidation.md](./satellite-cli-first-consolidation.md)
> 「UI 只是前端」的下一步：把 `role=chat` 的连接、状态与凭据也交回常驻进程。
> **本文反转** [headless-agent-architecture.md](./headless-agent-architecture.md) §8 的既有结论
> （「聊天与历史是 UI 侧职责」），理由见 §1.3，评审通过后需同步改那份文档。
> 目标：`dobuilder-agent serve` 成为分身**唯一**的云端客户端（agent + chat 两条连接都由它持有），
> Flutter 分身退成纯前端，通过本机控制面拿快照、发命令。
> 关联：[agent-deploy.md](./agent-deploy.md)、[cloud-chat-dispatch-design.md](./cloud-chat-dispatch-design.md)、
> [satellite-runtime-engine-plan.md](./satellite-runtime-engine-plan.md)。

> 实施进度：**S1–S5 已完成**（2026-12-12）。chat_core 抽包、控制面 chat API、
> UI 前端化与分身切换、daemon 默认持有 `role=chat` 与系统通知、CLI/MCP 入口全部落地，
> 三门禁全绿；实施明细见 §9。

## 0. 结论

1. **可行，边界也干净**：聊天内核只依赖 `dart:*` + `http`；`ChatService` 唯一的 Flutter 依赖是
   `ChangeNotifier`（[chat_service.dart:39](../lib/services/chat/chat_service.dart)），剥掉就可在 daemon 里跑。
2. **形态必须是「UI 连本机控制面」**，不能是「UI spawn `dobuilder-agent chat` 再解析 stdout」。
   前者是进程间接口，后者是拿终端当 IPC，无法承载文件、进度、增量状态。
3. **最终收敛成一条 socket**（2026-12-15 已落地）：daemon 在 auth 帧里带
   `roles: ['agent', 'chat']`，聊天帧与派发帧共用同一条 WebSocket；UI 对云端 0 条。
   `ChatSession` 通过 `ChatSocketBridge` 复用 `AgentWsClient` 的 socket，心跳/重连/在线判定都只有一份。
   服务端只允许一条 `purpose=executor` 的 agent 连接写 `device_bots` / `terminals.online`；
   chat 与 `purpose=relay` 的只读中继不得登记能力或续 presence。历史上两条独立 socket
   各自刷新在线位，曾出现「设备在线，但运行的进程没有开放调用应用」。
4. **真先决条件是 Windows 控制面（P3）**。控制面是 Unix socket，Windows 上 `serve` 建不了、
   UI 也探测不到（[agent_daemon_bridge.dart:44-49](../lib/services/agent/agent_daemon_bridge.dart)、
   [control_server.dart:93-96](../agent/lib/src/control_server.dart)）。在 P3 完成前，
   本文只能落 S1（抽包）与 macOS/Linux 的 S2/S3，**不能宣布「全平台 UI 可选」**。
5. **工作量的大头不是协议，是 UI 的耦合面**：`ChatPage` 3524 行、对 `ChatService` 有近百处直调；
   收发帧 27 入站 / 25 出站。所以方案走「接口 + 快照 + 变更通知」，**不把 25 种帧镜像到控制面**。

## 1. 现状

### 1.1 每台分身可能有几条连接

| 连接 | 持有者 | 建连条件 | 身份 |
| --- | --- | --- | --- |
| chat | Flutter UI（`AgentRuntime.chatService`，[agent_runtime.dart:134-137](../lib/services/agent/agent_runtime.dart)） | 窗口打开且已配对 | `role=chat`（「这台终端的人」） |
| agent（内嵌） | Flutter UI（`RemoteBotAgent`） | 没有 daemon 且 `embeddedExecutionEnabled=true` | `role=agent` |
| agent（常驻） | `dobuilder-agent serve` | 服务常驻 | `role=agent` |

现行约定是「有 daemon 就降级成控制台、不建 `role=agent`」（[agent_runtime.dart:306-320](../lib/services/agent/agent_runtime.dart)），
靠每 20 秒探测 `worker.sock` 维持。聊天完全不在这套收敛里：窗口一关，`role=chat` 就断了。

### 1.2 聊天内核的依赖盘点

| 依赖 | 位置 | 搬迁处置 |
| --- | --- | --- |
| `ChangeNotifier` | `chat_service.dart` 唯一 Flutter 依赖 | 换成 core 自己的 listener 列表，宿主侧再桥回 `ChangeNotifier` |
| `AppLogger` | `core/app_logger.dart`（依赖 `flutter/foundation` 的 `debugPrint`） | core 定义 `ChatLogger` 接口；Flutter 侧注入 `AppLogger`，daemon 侧注入 `AgentLogger` |
| `ChatCredentialsStore` | `lib/services/chat/chat_credentials_store.dart`（钥匙串 / `secret_protector`） | **留宿主**；core 只收 `ChatCredentials` 值对象与一个 `AuthProvider` 回调 |
| `TaskCenterService` | 主力端任务页 | **留宿主**；core 通过回调上报「派发 / 结果」事件 |
| `DataQueryRegistry` | `role=agent` 执行主终端查询 | **留宿主**；core 暴露注入的 handler，daemon 侧由能力表提供 |
| `local_addresses` / `path` / `http` / `dart:io` | 纯 Dart | 直接搬进 core |
| `models/chat_models.dart` | 1307 行，**零 import**，纯 Dart | 搬进 core；主仓保留 re-export 保持调用点不变 |
| 协议帧 | `chat_service.dart` 内联（`case '…'` 27 种、发出 25 种） | 抽成 core 的编解码纯函数，配一份可测的帧清单 |

### 1.3 为什么反转「聊天留在 UI」

`headless-agent-architecture.md` §8 当时的判断是「聊天与历史是 UI 侧职责」。现在有四个理由改写它：

1. **关窗即失联**：daemon 常驻却收不到人工消息，也没有任何通知通道；消息要等下次开窗才补拉。
2. **凭据两处**：分身 UI 持钥匙串里的 chat 凭据（`main_agent.dart` 里那 8 秒钥匙串初始化超时兜底），
   daemon 又持一份 worker 凭据；macOS 上靠「复用分身凭据」把两份粘起来，Windows 根本没有这条路。
3. **身份歧义**：同一个 `terminalId` 由 UI 和 daemon 分别建连接，谁在线取决于窗口开没开。
4. **UI 卸不掉**：只要聊天留在 UI，Windows 上就永远卸不掉「UI 是唯一在线的那个进程」。

而反向代价很小：聊天不发 LLM 请求（分身 `structuredOnly`），只是房间成员、消息、已读、附件。

## 2. 目标架构

```
launchd / systemd / 命名管道
  └─ dobuilder-agent serve
       ├─ AgentCapabilities            role=agent（唯一执行内核）
       ├─ ChatSession  (chat_core)     role=chat（唯一聊天客户端）
       │    ├─ WS 连接 / 重连 / 帧编解码
       │    ├─ 消息、成员、主题、已读、附件传输
       │    └─ ChatNotifier 适配器     无订阅者时才发系统通知
       └─ 本机控制面（Unix socket / 命名管道）
            ├─ CLI 前端：pair / ctl / status / chat …
            └─ Flutter 前端：快照 + 命令 + chat.changed 通知
```

三种宿主，**同一套 core**：

| 宿主 | 场景 | 聊天实现 |
| --- | --- | --- |
| daemon | macOS / Linux 默认；Windows 在 P3 之后 | `ChatSession` in daemon |
| 进程内 | 主力端（Windows 主终端）；Windows 无 daemon 时兜底 | `ChatSession` in Flutter 进程 |
| CLI | 人不在 GUI 前 | 走控制面命令，不另起实现 |

「唯一通道」的准确含义：**唯一远端客户端**（daemon），不是唯一 socket。
UI 只连本机控制面；控制面若将来改 TCP，必须带本机鉴权（见 §6）。

## 3. 关键设计

### 3.1 包边界：`packages/chat_core`

新包 `dobuilder_chat_core`（纯 Dart，path 依赖，写法照抄 [pubspec.yaml:36-37](../pubspec.yaml) 与
`origin/refactor/agent-core` 分支上的包骨架：`analysis_options.yaml` + `lib/<name>.dart` 入口 + `lib/src/*`）。

**放进去**：

- `chat_models`（凭据、消息、成员、主题、bot、设备状态、文件、slot、远端工程）
- `chat_protocol`：25 种出站帧 / 27 种入站帧的编解码纯函数
- `chat_session`：连接、退避重连、认证失败、历史分页游标、已读回执、召回、主题选择
- `chat_transfer`：HTTP 上传 / 下载（含进度回调与取消）
- `ChatLogger` / `AuthProvider` / `Clock` 三个注入点
- 变更通知：`void addListener(void Function())`（不依赖 Flutter）

**不进去**：`ChatPage`、`ChatService`（Flutter 适配器）、`ChatCredentialsStore`、
`ChatSettingsService`（UI 偏好）、`TaskCenterService`、`DataQueryRegistry`、任何 `package:flutter`。

**反向依赖门禁**：core 源码出现 `package:flutter`、`dart:ui`、`../../lib/` 即失败（照抄
`headless-agent-architecture.md` §10 的做法）。

### 3.2 控制面 chat API（`kControlProtocolVersion` 升到 `'2'`）

原则：**粗粒度快照 + 变更通知**，不做帧镜像；每个快照带 `revision`，UI 合并 100ms 内的重复通知。

| 命令 | 入参 | 返回 |
| --- | --- | --- |
| `chat.status` | — | state / connected / lastError / terminalId / displayName / avatar / selfSlot / serverOwnerId / hasCredentials |
| `chat.snapshot` | `{revision?: int}` | 最近 50 条消息 + members / bots / devices / topics / activeGroupId / projects / readCursors / hasMoreOlder |
| `chat.history` | `{groupId?, before, limit}` | 一页消息 + hasMore + cursor |
| `chat.send` | `{text, groupId?, clientMsgId}` | 落地的消息（含 seq） |
| `chat.read` | `{seq}` | ok |
| `chat.selectGroup` | `{groupId?}` | snapshot |
| `chat.recall` / `chat.rename` / `chat.avatar` | 对应旧动作 | ok |
| `chat.topic.create` / `rename` / `update` | 对应旧动作 | topic |
| `chat.upload` | `{path, groupId?, transferId}` | 文件元数据；进度走事件 |
| `chat.download` | `{url, targetPath, transferId}` | ok；进度走事件 |
| `chat.events.subscribe` | `{sinceRevision?}` | 持续推送 `chat.changed {revision, reason}` 与 `chat.transfer {transferId, sent, total, done}` |

约束：

- 附件**走 daemon 传字节**，UI 不拿 token、不直连 HTTP（否则「UI 不持凭据」这条就破了）。
- 单条响应上限 256 KB，历史分页由 `limit` 控制；超过就分页而不是加大上限。
- 旧版 daemon / 新 UI 不兼容时，`chat.*` 整体报 `unsupported`，UI 退回 `LocalChatController`（§3.3），不留半残状态。

### 3.3 UI 侧：一个接口，两个实现

```dart
abstract class ChatController {
  // 状态：state / isConnected / lastError / hasCredentials / credentials(只读视图)
  // 数据：messages / groupMessages / topicMessages / members / bots / devices / topics / readCursors
  // 生命周期：connect / disconnect / attachCredentials / dispose
  // 动作：sendText / markRead / loadOlderGroup / selectGroup / recall / rename / setAvatar
  //      respondBotConfirm / requestReadStatus
  // 传输：uploadFile(onProgress) / downloadFile(file, target)
  // 通知：addListener / removeListener
}
```

| 实现 | 用在哪 | 组成 |
| --- | --- | --- |
| `LocalChatController` | 主力端（Windows 主终端）、Windows 无 daemon 兜底 | 包 `chat_core.ChatSession` + `ChangeNotifier` 桥 + `ChatCredentialsStore` + `TaskCenterService` |
| `DaemonChatController` | 分身端（daemon 在线） | 控制面客户端 + 本地快照缓存 + 乐观发送（`clientMsgId` 去重） |

`ChatPage` 的改动点（[chat_page.dart:42-69](../lib/screens/chat_page.dart)）：

- 构造参数 `ChatService? sharedChatService` → `ChatController? sharedController`；
- `_connect()` 里「自己 new ChatService / 读凭据 / 判断是否需要重连」（[chat_page.dart:477-518](../lib/screens/chat_page.dart)）
  收敛成 `controller.attachCredentials(...)` + `controller.connect()`，凭据读取只在 `LocalChatController` 里；
- 90 余处 `service.xxx` 调用只换类型，不改语义。

**主力端先切、分身后切**：主力端是 Windows 主终端，用户最多的那条路径，必须单独一轮回归。

### 3.4 凭据归属

| 平台 | daemon 凭据来源 | 状态 |
| --- | --- | --- |
| macOS | `--use-app-credentials`：读分身 `agent/chat/credentials.json` + `dobuilder-keychain` 解 `mek:v1:` | 已有（`agent/lib/src/app_credential_bridge.dart`） |
| Linux | `pair` 配对 + 口令文件加密 | 已有 |
| Windows | P3 之后另定：UI 首次配对经控制面交接，daemon 用 `credential_crypto` 的口令文件保管 | 待拍板（§7.5） |

S4 之后分身 UI 不再建 `role=chat`，`ChatCredentialsStore` 在分身侧退化为只读展示或删除。

### 3.5 通知

- core 只发「有新消息」事件，不感知平台。
- daemon 侧 `ChatNotifier` 接口三个适配器：macOS `osascript`、Linux `notify-send`、Windows 暂缺。
- 触发条件：**当前没有活跃的 `chat.events` 订阅者**才发，避免 UI 开着还弹系统通知。
- 分身 UI 自己不再发聊天通知（它只是前端）。

### 3.6 与执行开关解耦

`embeddedExecutionEnabled` 只管「UI 要不要当执行宿主」，**不再影响聊天**。
聊天走 IPC 之后，「控制台 / 未检测到 daemon」两态的文案要改：现在是「执行暂停」，将来是「聊天与执行都在 daemon」。

**已落地（daemon 硬依赖）**：默认形态（`embeddedExecutionEnabled: false`）下分身端不再自建
`role=chat`。探测不到 daemon 时 `AgentRuntime.chatController` 返回 `null`，界面整窗进入
「不可用」状态：给出稳定错误码（`AGENT_DAEMON_NOT_RUNNING` 未启动 /
`AGENT_DAEMON_UNREACHABLE` 地址存在但握手失败）、候选地址与失败原因，并提供「重新检测」；
聊天、任务、能力入口全部关闭，不再有「只能聊天」的降级态。只有显式打开
`embeddedExecutionEnabled` 的逃生路径才保留进程内聊天。

## 4. 分阶段实施

每一步都能独立验收、独立回滚，仓库始终保持门禁全绿。

### S0：Windows 控制面（前置，来自 P3）

- [ ] 控制面传输抽象：Unix socket（macOS/Linux）+ 命名管道（Windows）。
- [ ] `AgentDaemonBridge.detect` 去掉 Windows 短路；`ServeControlProvider` 的平台分支收口。
- [ ] 控制面本机鉴权：Windows 命名管道用安全描述符；若选 loopback TCP，必须带一次性 token。
- 验收：Windows 上 `serve` 起控制面，`ctl ping/status` 通，UI 能进控制台形态。

### S1：抽 `packages/chat_core`（行为不变）

- [x] 建包骨架 + `analysis_options.yaml` + 反向依赖测试 + CI job（照 `agent` job 写法）。
- [x] 搬 `chat_models`（主仓改 re-export，调用点零改动）。
- [x] 搬纯工具进 core：`localAddressStrings`、`kPrimaryDataQueryDomains` / `primaryDataQueryDomain` /
      `DataQueryErrorCodes` / `dataQueryArgsFromFrame`，以及 `ChatLogger` 日志出口
      （主工程用 `AppLogger` 适配，daemon 用 `AgentLogger` 适配，core 不认任何日志库）。
      主工程对应文件改 re-export / 薄适配，调用点不变。
- [x] 抽帧编解码为纯函数，配一份帧清单测试（入站 27 / 出站 25，改名/新增必须改清单）。
- [x] 搬连接与状态机 → `ChatSession`：core 内部监听器替代 `ChangeNotifier`，
      宿主经 `ChatLogger` / `ChatAuthProvider` / `ChatSettingsSink` / `ChatTaskSink` /
      `ChatDataQueryHandler` 注入五件事；假服务端下沉为 `package:dobuilder_chat_core/testing.dart`，
      新增 `dart test` 下的会话冒烟（连接、发消息、已读、改名、agent 档案、任务落账、断开）。
- [x] 上传下载不单拆：`ChatTransfer` 只有两百行 HTTP，和会话共用凭据与错误处理，
      留在 `ChatSession` 内（§3.1 的 `ChatTransfer` 一项作废）。
- [x] `ChatService` 退成宿主装配：`lib/services/chat/chat_service.dart` 只剩五个适配器
      （凭据 store / 偏好写回 / 任务台账 / 只读查询注册表+旧闭包 / AppLogger），
      `extends ChatSession implements Listenable`；`ChatConnectionState` / `ChatException`
      从 core re-export，`ChatPage`、`HomeStatusLights`、`RemoteBotAgent` 的调用点零改动。
- 验收：`test/chat_service_test.dart`（33 KB）与 `test/chat_page_test.dart`（32 KB）**不改一行**全绿；
  `test/support/fake_chat_server.dart` 迁到 core 测试并复用；core 在 `dart test` 下能跑完整聊天流程。
- 提交切片：包骨架 → models → protocol → session → transfer → 适配器，每个切片单独可回滚。

### S2：控制面 chat API（只读先行）

- [x] `chat.status` / `chat.snapshot` / `chat.history`（`kControlProtocolVersion` 升到 `'2'`）。
      变更事件复用既有 `events.subscribe` 推 `{"event":"chat","data":{"revision":N}}`，
      不另开订阅命令；`chat.history` 会先触发一次翻页（最多等 2 秒）再返回快照。
- [x] daemon 起 `ChatSession`：`serve --chat` 才启用，默认关闭——Flutter 分身自己也有一条
      `role=chat`，两边同时在线会抢同一个成员身份；未启用时三条命令统一回
      `{ok:false, code:'chat_unavailable'}`。
- [x] 写命令：`chat.send`（带 `clientId` 幂等）/ `chat.read`（`lastSeq`）/
      `chat.selectGroup`（`groupId`）；`ChatSession.sendText` 增加可选 `clientId`，
      控制面客户端用它做乐观渲染与重试去重。
- [x] 其余动作命令（S3 切换前置，一次补齐）：`chat.readStatus`、`chat.recall`、
      `chat.rename`、`chat.avatar`、`chat.topic.create|update|archive|rename|list`、
      `chat.dispatch`、`chat.confirm`、`chat.prefs`。未连接时统一回 false/null，
      不静默发帧；参数错误先于承载判断报错。
- 文件通道：`chat.upload` / `chat.download` 走**路径代理**——UI 只传本机路径，
  daemon 读盘并用自己的凭据出网，字节不穿过 IPC；进度经 `chat.transfer` 事件回传
  （`transferId` 对应到发起方回调）。取消走 `chat.transfer.cancel`：会话在每个分片处
  检查取消信号，中止时抛 `ChatException('已取消')`；下载中止会删掉半截文件。
  顺带修掉一个**存量 bug**：`StreamedRequest` 在 `send()` 之前 `await sink.close()`
  会永久挂起（单订阅流没有监听者时 `done` 不完成），上传曾经就是这么卡死的。
- `chat.prefs` 只作用于
  daemon 会话内存（持久化留给 S4 的宿主设置）。
- [x] CLI 入口：`ctl chat.status` / `chat.snapshot --limit` / `chat.history --limit` /
      `chat.send --text [--topic] [--client-id]` / `chat.read --seq` /
      `chat.selectGroup --group`（`ctl` 本来就是通用转发，补了参数映射与用法）。
- [x] `AgentChatHost`（`agent/lib/src/chat_host.dart`）把会话投影成快照、承接三条写命令，
      并做 100ms 事件合并；凭据直接用 daemon 自己的 `serverUrl/terminalId/token/room`。
- v1 快照范围：连接状态、消息、成员、群列表。机器人清单 / 设备就绪 / 工程清单随
  S3 的 `DaemonChatController` 补齐（那时 UI 才真正消费）。
- 验收：`agent/test/chat_control_test.dart` —— 未开启时六条命令回 `chat_unavailable`；
  参数校验先于承载判断；开启后 status/snapshot 反映连接与消息、`chat.send` 的
  `clientId` 成为消息 id、`chat.read` 只在连接时被接受、`chat.history` 能翻出更早的一页。

### S3：UI 前端化（大头）

- [x] `ChatController` 接口（`lib/services/chat/chat_controller.dart`，`implements Listenable`），
      `ChatService` 直接实现；`ChatPage`、`TopicsPage`、`TerminalPlatformsPage`、
      `HomeStatusLights` 的参数类型全部改成接口。接口只声明 UI 用到的成员，漏实现编译不过。
- [x] 本机助手（LLM）留在主力端：`_runBot` 只在 `service is ChatService` 时运行，
      分身接 daemon 会话时直接提示「本机助手只在主力端运行」，不再依赖具体实现。
- [ ] `LocalChatController`：目前 `ChatService` 就是本地实现（`extends ChatSession`），
      不再单独抽一层；S3 只需要再补 `DaemonChatController`。
- [ ] 主力端（Windows）全量回归：聊天、主题、成员、已读、召回、上传下载、审批卡。
- [x] `DaemonChatController`（`lib/services/chat/daemon_chat_controller.dart`）：走控制面
      `chat.*`，`connect` = status + snapshot + 事件订阅；事件带 revision → 100ms 合并后拉快照；
      乐观发送用自己生成的 `clientId`，快照回来按 id 去重（未被 daemon 确认的本地 pending 保留）。
      传输抽成 `ChatControlTransport`，测试注入内存实现，所以在 Windows 上也能覆盖全部逻辑。
      已读人数按需查（`chat.readStatus` 后缓存），快照里不带；文件通道见下方 S3b。
- [x] 分身端切换：daemon 托管时 `AgentRuntime.chatController` 返回 `DaemonChatController`，
      `chatService`（进程内会话）降级为「无 daemon」兜底并主动断开，避免两条 `role=chat`；
      控制器新增 `isDaemonBacked`，`ChatPage` 据此不自己 connect/attachCredentials
      （否则每次进页面都会把 daemon 会话断开重连）。
- [ ] `chatService` 完全退场：还剩「daemon 在但本机 UI 没有凭据」这一种形态需要
      配对视图改读 daemon（S4 一起做）。
- [x] 双宿主一致性测试：`test/chat_dual_host_consistency_test.dart` 用同一份房间数据，
      把 `AgentChatHost.snapshot()` 的产物喂给控制器的内存传输，断言消息（id/正文/seq）、
      成员、群、机器人、设备、显示名、主终端判定、翻页标记与本地会话完全一致 ——
      守的是「host 序列化 ↔ core 解析」这份契约，不需要 socket。
- 验收：分身端不建 `role=chat` 连接时聊天功能全在；关掉 daemon 时 UI 明确提示「常驻进程未运行」而不是静默空白。

### S4：daemon 接管连接与通知

- [x] daemon 常驻 `ChatSession`：`serve` **默认承载**（`--no-chat` 关闭）。
      前提是 UI 侧不再自建 `role=chat`（S3 已完成）；`chat.*` 在关闭时统一回
      `chat_unavailable`，错误文案也改成「serve 默认承载，检查是否用了 --no-chat」。
- [x] 配对与凭据视图改读 daemon：`ChatPage._bootstrap` 在 `isDaemonBacked && hasCredentials`
      时直接挂到控制器（只订阅、不读不写本机凭据），`_saved` 保持 null；
      daemon 未配对时仍回落配对视图走 `pairViaDaemon`。
- [x] 系统通知：`ChatNotifier`（macOS `osascript` / Linux `notify-send`，其余平台 no-op）+
      「无订阅者才通知」——控制面在订阅者增减时回调 `onSubscribersChanged`，
      `AgentChatHost.setUiSubscribed` 据此决定是否弹；只对**新** seq 弹一次，
      自己发的不弹，历史当基线不刷屏。
- [x] 删掉分身 UI 的 chat 凭据路径：`AgentRuntime` 的进程内会话改为**懒建**，
      daemon 托管时连实例都不创建（不读 `credentials.json`、不建 `role=chat`），
      `hasLocalChatSession` 暴露给测试守住这一点；控制台文案同步改成「聊天也来自 daemon」。
- [ ] `--allow-embedded`（P4 的逃生开关）只管执行，不管聊天 —— P4 尚未实施，
      这条是届时必须遵守的约束，本方案不含。
- 验收：关窗 72 小时，消息、未读、历史、通知全部正确；服务端只看到 daemon 的两条连接。
      （工程上已具备：默认承载 + 无订阅者才通知 + UI 不自建连接；72 小时实机验收待部署环境。）

## 9. 实施记录

按 §4 的顺序落地，每个切片独立提交、可单独回滚：

| 切片 | 提交 | 内容 |
| --- | --- | --- |
| S1a | `1fe87fc` | 建 `packages/chat_core`，模型搬家（43 处调用点零改动）、CI `chat_core` job、反向依赖测试 |
| S1b | `c3b7454` | 25 种出站帧收口到 `ChatProtocol`，27 种入站发服用 `ChatFrame` 常量，金样本 + 帧清单守卫 |
| S1c-0 | `4f67c46` | 地址采集、只读查询约定、`ChatLogger` 下沉 |
| S1c-1 | `0adec09` | 2200 行连接与状态机搬成 `ChatSession`（五个宿主接缝），假服务端下沉 |
| S1c-2 | `26c31e4` | `ChatService` 退成宿主装配，净删 2193 行，S1 收口 |
| S2a | `8ce4123` | 控制面 `chat.status/snapshot/history` + `serve --chat` + `AgentChatHost` |
| S2b | `cb94e1a` | `chat.send/read/selectGroup`（`clientId` 幂等） |
| S2c | `061cce8` | 主题 / 派发 / 确认 / 偏好 / readStatus 等动作命令，快照补 bots/devices/projects/self |
| S3a | `3c73815` | `ChatController` 接口，五个页面只依赖接口（主力端先行） |
| S3b | `99645f2` | `DaemonChatController`（内存传输可测） |
| S3b-文件 | 本次 | 文件通道：`chat.upload`/`chat.download` 路径代理 + `chat.transfer` 进度事件；修掉 `StreamedRequest` 上传挂死的存量 bug |
| S3b-取消 | 本次 | 传输取消：`chat.transfer.cancel` + 会话分片级中止 + 页面进度条「取消」按钮 |
| S3c | `c1a88bd` | 分身端切换：daemon 托管时 UI 不自建 `role=chat` |
| S3d | `932f391` | 双宿主一致性：快照往返后两个实现看到同一份会话 |
| S4a | （随 S3c） | 配对视图改读 daemon，页面不读写本机凭据 |
| S4b | `c1a88bd` 之后 | daemon 系统通知（无订阅者才弹） |
| S4c | `3071f73` | `serve` 默认承载聊天，`--no-chat` 关闭（`--no-chat` 登记为布尔开关） |
| S4d | `f0532f0` | 进程内会话懒建，daemon 托管时完全不碰 chat 凭据 |
| S5 | `8658614` | `ctl chat.members` + MCP 三个只读聊天工具 |

门禁（2026-12-12 收口）：

```
tool/check.ps1                 → 通过（format + analyze + 1734 tests）
cd agent && dart analyze/test  → 通过（155 tests）
cd packages/chat_core && ...   → 通过（38 tests）
dart run tool/check_architecture.dart → 通过
```

### S5：CLI / MCP 前端（可选）

- [x] CLI：`ctl chat.status|snapshot|members|history|send|read|selectGroup`，
      参数走 `--text/--topic/--client-id/--seq/--group/--limit`。
- [x] MCP：`chat_status` / `chat_members` / `chat_history` 三个只读工具，
      经本机控制面读 daemon，不新开连接、不碰凭据；daemon 没跑或 `--no-chat` 时
      工具仍在列表里，调用返回 `chat_unavailable` 文案（模型能看出"有但不可用"）。
- 约束：不做 ANSI 文本 UI；不做「让 UI 解析 CLI 输出」。

工期（单人，含自测）：S0 3–5 天、S1 1–2 周、S2 3–5 天、S3 2–3 周、S4 1 周、S5 2–3 天。
**合计 5–8 周**，风险集中在 S3。

## 5. 测试与门禁

- 根包：`./tool/check.ps1`（format + analyze + test）+ `dart run tool/check_architecture.dart`。
- 新包：`cd packages/chat_core && dart pub get && dart format --output=none --set-exit-if-changed . && dart analyze && dart test`
  （CI 新增 job，写法照 `agent` job）。
- 反向依赖：core 出现 `package:flutter` / `dart:ui` / `lib/` → 失败。
- 帧清单：`chat_protocol` 的入站/出站清单测试，帧类型增删必须同步改清单与文档。
- 控制面映射：`chat_control_mapping_test.dart` 断言每个 `chat.*` 命令 ↔ core 动作一一对应，避免「控制面有、core 没有」的漂移。
- 双宿主一致性：同一 fixture（登录、收消息、发消息、分页、断线重连、附件）跑 `LocalChatController`
  与 `DaemonChatController`（内存控制面），断言快照字段一致。
- 主力端回归清单（手工）：聊天首页、群列表、成员面板、已读回执、召回、上传/下载、审批卡、重连。

## 6. 风险与回滚

| 风险 | 缓解 |
| --- | --- |
| `ChatPage` 回归波及主力端 | 主力端先切接口并单独回归；`LocalChatController` 复用同一 core，行为差异只可能来自适配层 |
| 两套实现长期漂移 | `LocalChatController` 只是「宿主选择」，内部仍走 `chat_core`；不许出现第二份聊天逻辑 |
| 每帧拉全量快照放大流量 | revision 节流（100 ms 合并）；快照上限 50 条 + 分页；本机 socket 带宽足够，但事件风暴要有背压 |
| daemon 崩溃导致聊天整体不可用 | UI 明确提示并给启动引导；不静默空白，也不偷偷回退自建连接（会重新变成两条身份） |
| 大文件 / 断点续传退化 | `chat.upload`/`chat.download` 带 `transferId` 与进度、取消；单文件上限与失败重试写进文档 |
| Windows 控制面若用 loopback TCP | 必须本机鉴权，否则任意本地进程可冒充终端发消息 |
| 协议版本不兼容 | `kControlProtocolVersion` 升 `'2'`；`chat.*` 不支持时 UI 退 `LocalChatController`，不半残 |
| 既有决策反转后被误引 | §1.3 写明理由，评审通过后同步改 `headless-agent-architecture.md` §8 与 `AGENTS.md` |

回滚：

- S1 纯搬家，出问题按提交回滚，`ChatService` 原样可用。
- S3 加开关 `chatControllerMode = daemon | local`（配置文件 + 环境变量），默认 `daemon`，出问题切 `local`。
- S4 的删除项（UI 凭据路径、通知）单独提交，便于定点 revert。

## 7. 待拍板

1. **包位置**：`packages/chat_core`（推荐，语义清楚、可独立跑 `dart test`）vs `agent/lib/src/chat`
   （省一个 CI job，但主力端要从「分身运行时」包里 import 聊天内核）。
2. **Windows 顺序**：先做 S0（P3 控制面）再动 S3（推荐）vs 先只落 macOS/Linux。
   后者会让「聊天归 daemon」变成又一个平台不对称。
3. **附件通道**：daemon 传字节（推荐，UI 不持 token）vs UI 直连 HTTP（实现快，但破「UI 不持凭据」）。
4. **控制面传输**：Windows 命名管道（推荐）vs loopback TCP + 一次性 token。
5. **Windows daemon 凭据**：UI 首次配对经控制面交接后 daemon 用口令文件保管（推荐）
   vs 继续让 UI 持凭据、daemon 每次向 UI 要（多一条依赖，UI 关掉就断）。
6. **CLI 是否以「人」的身份发消息**：推荐允许，但消息标注来源为 CLI、名册里不新增身份。
7. **Windows 通知**：做 toast，还是先只支持 macOS/Linux（推荐先不做，S4 只落两个平台）。

## 8. 关联文档

- [satellite-cli-first-consolidation.md](./satellite-cli-first-consolidation.md)：执行内核收敛，本文是它的续篇。
- [headless-agent-architecture.md](./headless-agent-architecture.md)：§8「聊天留 UI」由本文反转，需同步修订。
- [cloud-chat-dispatch-design.md](./cloud-chat-dispatch-design.md)：聊天协议与派发语义的上游设计。
- [agent-deploy.md](./agent-deploy.md)：worker 安装、控制面命令、凭据来源。

# Primary Hub 交接文档（2026-12-29）

> 目的：给新对话接手用。设计真源仍是 [primary-hub-design.md](./primary-hub-design.md)；
> 本文件记录截至当前分支的落地状态、代码位置、已提交批次、验证方式与剩余任务。
> 当前分支：`feat/primary-hub-p1`（LGroup 仓）。

## 1. 当前总体状态

已完成：

- **P0**：`core/hub_core` 纯 Dart 包、SQLite schema/迁移、回环控制端点（`hub.endpoint.json` + token）、单实例锁、日志轮转、平台部署脚本、`hub.enabled` 开关。
- **P1**：Hub 本机智能对话（Room/Storage、记忆、本地助手名册、LLM Orchestrator、本机工具桥）与桌面 Hub 客户端（`HubChatController`）接入；`main.dart` 读取 `hub.enabled`；HomeShell 在 Hub 模式下创建客户端、跳过云端账号门禁与云端账号驱动连接；Hub 自动拉起；Hub 模式文案修正。
- **P2（hub_core 主体已落地，worker/真实分身端还未接）**：
  - 设备密钥（Ed25519 + X25519，`hub/identity.json`）；
  - `trusted_peers` pin 存储与撤销；
  - HubLink 握手（双向 pin、transcript 签名、时间戳/nonce 校验、X25519 ECDH + HKDF）与会话加密（AES-256-GCM，序号重放/篡改拒收）；
  - 传输无关 `HubLinkSession`（握手 + 加密收发 + 错误收敛）；
  - `HubLinkManager`（多链路 LAN 优先/relay 兜底、在线状态派生、入站业务帧汇聚、`HubTaskLinkPort`）；
  - LAN WebSocket 拨号器/监听端点/beacon 自动发现连接器；
  - Hub 入站会话（按 `trusted_peers` 动态校验 pin，供手机/客户端接入）；
  - Hub 本地审批策略 `HubTaskPolicy`、任务/事件/确认存储 `HubTaskStore`、任务引擎 `HubTaskEngine`；
  - Hub daemon 已装配 peer/device/link/task/attachment/blob 模块、定时任务超时扫描、控制命令（`hub.peers.*`、`hub.link.status`、`hub.devices.*`、`task.*`、`attachment.*`）；
  - 本地设备名册 `HubDeviceStore`（在线状态由 Link 派生，`link.changed` 自动同步 peer 档案）；
  - 本地内容寻址附件仓 `HubAttachmentStore` + 链路分块传输 `HubBlobTransferService`。
- **桌面端（Hub 模式）**：
   - `HubChatController`：消息/历史/主题/机器人名册（本地助手 + 远程设备投影）/设备名册/LLM 配置同步、`@助手` 由 Hub 编排、附件上传下载、写确认卡补弹与响应、任务派发/取消/结果回调、任务进度卡投影（`latestTaskProgress` / `appTaskProgress` / `refreshAppManageTasks`）、配对终端管理（`hubStatus`/`hubPublicKey`、`listHubPeers` / `pairHubPeer` / `revokeHubPeer` / `removeHubPeer`）、诊断快照；
  - `HubProcessLauncher`：Hub 未运行时自动查找并拉起 `lgroup-hub serve`；
  - `NetworkChannelSupervisor` 支持 `hubStatusProvider`，`<数据目录>/network/status.json` 含 `hub` 区块；
   - `lgctl hub status` / `hub.peers` / `hub.pair` / `hub.revoke` / `hub.remove` / `hub.devices` / `hub.device.upsert` / `hub.device.remove`。

未完成的大块见 §5。

## 2. 已提交批次（本轮及前序，新的在前）

```
afdb52b feat(主终端中心化): 任务进度卡投影落 Hub 消息并接入桌面客户端
66a7edd feat(主终端中心化): 桌面 Hub 客户端支持任务派发/取消与结果回调
eb915f0 feat(主终端中心化): 落地本地设备名册并投影在线状态到 Hub 客户端
4052106 feat(主终端中心化): 桌面 Hub 客户端接入写确认卡补弹与响应
9a9dca5 feat(主终端中心化): 桌面 Hub 客户端接入本机附件上传/下载
d6abd28 feat(主终端中心化): 接入链路附件分块传输与 attachment 控制命令
31dc9c3 feat(主终端中心化): 落地 Hub 本地附件仓与分块收发存储
c6c88ae feat(主终端中心化): 支持 Hub 入站会话按 trusted_peers 动态校验 pin
492caba feat(主终端中心化): status.json 并入 hub 诊断区块并接入 Hub 模式监督器
2db1453 feat(主终端中心化): 新增 lgctl hub status/peers 命令与 CLI 域
1f18487 feat(主终端中心化): daemon 持久化设备密钥并接入 LAN 自动发现
fe1e905 feat(主终端中心化): 新增 LAN WebSocket 链路拨号/监听与 beacon 自动发现
6fbd637 feat(主终端中心化): Hub daemon 装配链路/任务引擎与控制命令
dcdee7f feat(主终端中心化): 落地 Hub 任务存储/引擎与多链路管理器
f017bf4 feat(主终端中心化): 落地 P2 设备密钥、信任根与端到端握手加密
aadcb85 feat(主终端中心化): Hub 未运行时自动拉起并修正 Hub 模式文案
9905077 feat(主终端中心化): 落地 P1 本机智能对话与桌面 Hub 客户端
```

另有一个早期 P0 提交 `5832537`（Hub 内核、daemon 骨架与服务脚本）。

## 3. 代码地图

### 3.1 `core/hub_core`（纯 Dart，不 import Flutter；`test/no_flutter_import_test.dart` 守护）

- `lib/src/daemon/hub_daemon.dart`：daemon 装配与控制命令
  - 启动时创建：`HubKeyStore`、`HubPeerStore`、`HubDeviceStore`、`HubLinkManager`、`HubTaskEngine`/`HubTaskStore`、`HubAttachmentStore`、`HubBlobTransferService`、`HubChatRuntime`。
  - `linkManager.frames` 订阅 → `taskEngine.handleIncomingFrame` + `blobService.handleFrame`。
  - `events.stream` 监听 `link.changed` → 微任务里 `deviceStore.syncFromPeer` / `touchLastSeen`（避免同步总线重入）。
  - 控制命令：`hub.peers.list/pair/revoke/remove`、`hub.link.status`、`hub.devices.list`、`hub.device.upsert/remove`、`task.submit/approve/cancel/list/get/events/confirm.pending/confirm.resolve/sweep/redispatch`、`attachment.put/list/get`。
  - `status()` 含 `hubKey`/`hubKeyId`、`tasks`、`peers`、`blobs`（真实本地计数）。
  - `enableLanDiscovery` 默认 `false`（测试用）；`hub_cli.dart` 的 `serve` 传 `true`。
  - `enableLanInbound` 默认 `false`；`serve` 传 `true`，在 `lanInboundPort`（默认 48987，`kHubLanClientDefaultPort`）启动面向客户端/手机的入站监听（`HubLanInboundServer` + `HubLinkSession.forHubInbound`，动态校验 `trusted_peers`，握手后 `attachReadySession`）。
  - `enableRelay` + `relayEndpoint`（可选 `relayHeaders`）：启动时创建 `HubRelayConnector`，对 `onPeerJoined` 复用同一入站握手流程并登记链路；`status().relay` 输出 `connected/peers`。`lgroup-hub serve` 支持 `--relay-url` / `--relay-token` / `--lan-inbound-port`。
- `lib/src/link/`
  - `hub_keys.dart`：`HubIdentityKeys`（Ed25519/X25519、`signString`/`verifyString`）、`HubKeyStore`（`hub/identity.json`，损坏不覆盖）。
  - `hub_peer_store.dart`：`HubTrustedPeer` / `HubPeerStore`（pair/revoke/remove/verifyPin/touchLastSeen）。
  - `hub_handshake.dart`：`HubHandshake`（Hub/Peer 状态机，支持 Hub 入站 `peerLookup` 动态 pin）、`HubSessionCipher`（`hub_encrypted`，AES-256-GCM，严格序号）。
  - `hub_link_session.dart`：`HubLinkChannel`、`HubLinkSession`（`forHub` / `forHubInbound` / `forPeer`）、`frames` 流、`ready`/`done`。
  - `hub_link_manager.dart`：`HubLinkManager`（`attachSession` / `attachReadySession` / `removePeer` / `transportsFor` / `peerSnapshots` / `frames` / `HubTaskLinkPort`）。
  - `hub_lan_link.dart`：`HubWebSocketLinkChannel`、`HubLanDialer`（Hub 拨入 daemon，`connect` / `connectAndAttach`）、`HubLanClientDialer`（客户端/手机拨入 Hub 入站端点，按 pin 住公钥完成握手）、`HubLanInboundServer`（默认端口 48986，路径 `/hub-link`；Hub 客户端入站默认端口 `kHubLanClientDefaultPort=48987`）、`HubLanDiscoveryConnector`（beacon 过滤已配对 peer 并拨入）。
  - `hub_relay_link.dart`：`HubRelayPeerChannel`（`relay_envelope` 封装 `HubLinkChannel`）、`HubRelayConnector`（出站 `/api/hub/relay` + `relay_attach`，处理 `relay_peer_state/joined/left/offline/envelope`，`onPeerJoined` 供宿主起 Hub 入站握手）、`HubRelayClientDialer` + `HubRelayClientConnection`（客户端/手机经中继拨入 Hub 并完成握手）。
- `lib/src/task/`
  - `hub_task_policy.dart`：`HubTaskPolicy.decideParse/decideDispatch`、`HubTaskReview.fromFrame`、TTL、`userConfirmed` 白名单、审批原因等（从旧服务端规则移植的唯一实现）。
  - `hub_task_store.dart`：`HubTask` / `HubTaskEvent` / `HubConfirmation`、幂等建任务、事件序号、确认卡一次性解析与过期扫描、`botWriteCapabilities`。
   - `hub_task_projection.dart`：`HubTaskProgressProjector` / `HubRoomTaskProjector`（任务状态 → `prog_<taskId>` 进度卡消息，同卡更新、终态保留）。
    - `hub_task_engine.dart`：`HubTaskEngine.submitTask/resolveApproval/handleIncomingFrame/resolveConfirmation/resolveInteraction/cancelTask/sweepExpired/redispatchPeer/flushPendingTaskInputs/botTaskFrame`；`HubTaskLinkPort` 接口；可选 `HubTaskProgressProjector`。`task_input_deliveries`（schema v4）持久化交互回答待投递状态（pending/delivered/canceled），执行端离线保持 pending，`link.changed` 重连/`task.redispatch`/定时扫描自动补偿投递 `bot_task_input`，终态/超时/取消清理且幂等不重复。
- `lib/src/attachment/`
  - `hub_attachment_store.dart`：内容寻址 `<hub/attachments>/<sha[0:2]>/<sha>`、`putBytes`、分块 `beginUpload/putChunk/finishUpload/abortUpload`、`readChunks/readBytes`、统计与清理。
  - `hub_blob_service.dart`：`HubBlobTransferService`（`blob_put_begin/chunk/end`、`blob_get_begin/chunk/ack`、`blob_abort`，回 `blob_put_ack` 带 attachmentId）。
- `lib/src/roster/hub_device_store.dart`：`HubDevice`（`toJson`、`toStatusJson(online, transports)`）、`HubDeviceStore`（upsert 唯一名处理、`syncFromPeer` 保留已有字段、remove、touchLastSeen、`devices.updated` 事件）。
- `lib/src/room/`、`lib/src/orchestrator/`、`lib/src/chat/`：P1 Room/记忆/名册/LLM Orchestrator/LocalCapabilityBridge/HubChatRuntime 与 SSE 事件。
- `lib/src/storage/schema.dart` / `hub_database.dart`：schema 已含 `hub_meta/trusted_peers/devices/topics/messages/runs/run_steps/tasks/task_events/confirmations/attachments/command_dedupe/...`。
- `lib/src/testing/fake_hub.dart`：FakeHub/FakePeer。
- 测试：`hub_room_test`、`hub_chat_e2e_test`、`hub_link_test`、`hub_link_session_test`、`hub_link_manager_test`、`hub_lan_link_test`、`hub_inbound_link_test`、`hub_task_policy_test`、`hub_task_store_test`、`hub_task_engine_test`、`hub_daemon_task_link_test`、`hub_attachment_store_test`、`hub_blob_service_test`、`hub_device_store_test`、`hub_cli_test`、`hub_daemon_test`、`hub_database_test`、`hub_logger_test`、`command_dedupe_test`、`fake_hub_test` 等。

### 3.2 `core/chat_core`

- `lib/src/hub_protocol.dart`：Hub 帧常量与构造（hello 可选 `purpose/ephKey/hubId`）、`hub_encrypted`、`RelayEnvelope`、`ensureHubProtocol`。

### 3.3 `core/app_kit`

- `lib/services/hub/hub_chat_controller.dart`：桌面 Hub 客户端（实现 `ChatController`）
  - 连接：`HubProcessLauncher.ensureRunning` → SSE `/v1/events`，自动重连。
  - 命令：`chat.*`、`task.confirm.pending/resolve`、`attachment.put/get`、`hub.devices.list`、`hub.llm.configure`（含 `keyLocked`）。
  - SSE：`message.*`、`topic.*`、`bots.updated`、`confirm.requested/resolved`、`devices.updated`、`task.created/updated/result`。
  - `diagnosticSnapshot()` 供 `status.json` 的 `hub` 区块。
- `lib/services/hub/hub_process_launcher.dart`：查找 `lgroup-hub`（env `LGROUP_HUB_BINARY` → 安装目录 → 开发/发布 `dist/hub` → `hub/bin` 祖先搜索），未安装返回安装脚本引导文案。
- `lib/services/network/network_channel_supervisor.dart`：`hubStatusProvider` 可选，`toJson()`/快照签名含 `hub`。
- `lib/services/ctl/hub_ctl_commands.dart`：`hub.status` / `hub.peers` / `hub.pair` / `hub.revoke` / `hub.remove` / `hub.devices` / `hub.device.upsert` / `hub.device.remove`；`ctl_core` `kCtlDomains` 已加 `hub`。
- 测试：`hub_chat_controller_test`、`hub_chat_confirm_test`、`hub_ctl_commands_test`、`hub_network_status_test`、`ctl_coverage_test` 等。

### 3.4 `desktop`

- `lib/main.dart`：读取 `hub.enabled` 传入 `LGroupApp`；注册 `buildHubCtlCommands()`。
- `lib/app.dart` / `core/app_kit/lib/composition/app_scope.dart`：`hubEnabled` 透传。
- `lib/screens/home_shell.dart`：Hub 模式创建 `HubChatController` + 自有 `NetworkChannelSupervisor`（传入 `hub.diagnosticSnapshot`）；跳过云端账号门禁（`_sectionRequiresAccount`）与 `_syncAccountChatConnection`；终端页用 Hub 模式监督器；设置页注入 `hubEnabled` / `hubController`。
- `lib/screens/chat_page.dart`：Hub 模式不本地重跑 `@助手`；未连接提示改「未连接主终端 / 未连接到主终端服务」。
- `lib/screens/settings_page.dart`：Hub 模式设置页新增「主终端配对」分区（`SettingsSection.hub`），内嵌 `core/app_kit/lib/widgets/hub_pairing_panel.dart`：展示 Hub ID / Key ID / 公钥与复制、配对引导、手动添加设备 pin、列出已配对终端（在线 / 传输 / 已撤销）、撤销与移除（`showAppConfirm` 二次确认）；非 Hub 模式隐藏该分区。
- `core/app_kit/lib/services/hub/hub_pairing_controller.dart` + `hub_chat_controller.dart`：控制器新增 `hubPeers` / `hubPeersLoaded` / `hubPeersLoading` / `hubPeersError` / `hubPeerActionError` / `refreshHubPeers`（合并 `hub.peers.list` 与 `hub.link.status`，监听 SSE `peers.updated` / `link.changed` 自动刷新），pair/revoke/remove 成功后刷新缓存并暴露错误；原有 `listHubPeers` / `pairHubPeer` / `revokeHubPeer` / `removeHubPeer` / `hubPublicKey` 保持兼容。
- 配对契约与 worker/安装脚本待配合项见 `doc/primary-hub-pairing.md`。
- `doc/cli-first.md` 已补 `hub` 域表。
- 构建脚本：`desktop/scripts/build_hub_cli.{ps1,sh}` → `desktop/dist/hub/bin/lgroup-hub(+lib)`。

## 4. 验证方式与注意点

- `cd LGroup/core/hub_core && dart pub get && dart format --output=none --set-exit-if-changed . && dart analyze && dart test`（当前 109 项通过）。
- `cd LGroup/core/chat_core && dart format --output=none --set-exit-if-changed . && dart analyze && dart test`（此前 142 项通过；新增 hub_protocol 字段已跑）。
- `cd LGroup/core/ctl_core && dart format --output=none --set-exit-if-changed . && dart analyze && dart test`（22 项通过）。
- `cd LGroup/core/app_kit && flutter test test/hub_chat_controller_test.dart test/hub_chat_confirm_test.dart test/hub_ctl_commands_test.dart test/hub_network_status_test.dart test/ctl_coverage_test.dart` 与 `dart analyze` 相关文件通过；桌面 `dart analyze lib/main.dart lib/app.dart lib/screens/home_shell.dart lib/screens/chat_page.dart` 通过；`chat_page_test.dart` 40 项通过（P1 时验证）。
- 注意点：
  1. `HubEventBus.emit` 是同步广播；监听器内不要再次 `emit`，否则 `Cannot fire new event`。daemon 的 `link.changed → devices.updated` 已用 `Future.microtask` 推迟。
  2. 测试里 `HubDaemon(enableChat: false)` 不会注册 `chat.*` 命令；需要聊天命令的测试必须用默认 `enableChat: true`。
  3. `HubDaemon` 默认 `enableLanDiscovery = false`、`enableLanInbound = false`（避免测试绑端口/多播）；`hub_cli serve` 传 `true`。
  4. Hub 客户端 `HubChatController.uploadFile` 走回环 `attachment.put`（本机同数据目录），不是跨网分块/R2；跨网链路的 blob 分块是 `HubBlobTransferService`，两者独立。
  5. 桌面 `home_shell` Hub 模式创建的 `NetworkChannelSupervisor` 拥有空 channels + `hubStatusProvider`；不要和 `RemoteBotAgent` 的云端监督器重复写同一个 `status.json`（Hub 模式使用 `_hubNetworkSupervisor` 优先）。
  6. 工作区里出现过与本次无关的 `desktop/native/` 未跟踪目录和并行修改的 backup/browser 文件，提交时只 `git add` 本任务文件，不要顺手带上。
  7. 修改 `chat_core`/`runtime_core` 后按 AGENTS 要求同步 worker 仓副本（`lg-agent-worker/tool/sync_packages.*`）；目前新 `hub_core` 尚未加入 worker 同步列表/依赖。

## 5. 剩余任务（按设计稿 §11）

### P2 收尾（最高优先级）

1. ~~**Worker / 分身侧 HubLink 接入（`lg-agent-worker` 独立仓）**~~ 已完成：监听 48986 `/hub-link`、`HubLinkSession.forPeer` 握手加密、`bot_task` 执行与结果/进度/确认帧回传、持久任务账本、写确认发起与 `bot_confirm_result` 收敛、`hub pair`/`hub status` 与 pin 校验；已同步 `hub_core`/`chat_core`/`ctl_core`（worker 提交 `b7e911f`）。旧云端聊天路径保留兼容，`direct_ticket` 在配置 pin 时旁路。
   - ~~安装脚本自动编排调用 `hub pair`~~ 已完成：worker `agent/deploy/{install.sh,macos/install.sh,windows/install.ps1}` 解析 Hub pair 参数并在安装后调用 `dobuilder-agent hub pair` 写入 `<实例目录>/hub/pin.json`；可选 relay/backup/blob-stage 参数透传为服务环境变量/启动器。桌面 Hub 模式终端页（`terminal_platforms_page.dart` + `hub_install_pair_command.dart`）从 `hub.status`/Hub 配置生成带 Hub 参数的一键安装/配对命令，Hub 未运行给出引导。
   - 遗留：`lg-server/src/artifact_install.ts` 远端包装脚本尚需接受/透传 Hub 参数（或调用 `hub pair`）；一次性配对码会合端点；worker Dart 侧消费 `DOBUILDER_HUB_RELAY_*`/`BACKUP_*` 环境变量（当前 HubLink 仍以 LAN 为主）。
2. **配对 / 信任管理入口**
   - ~~桌面 UI 配对 & 撤销入口~~ 已完成：Hub 模式设置页「主终端配对」分区（`hub_pairing_panel.dart`）展示 Hub 公钥/配对引导、手动添加设备 pin、已配对终端列表（在线 / 传输）与撤销/移除二次确认；`HubChatController` 补齐 peers 列表状态、SSE 刷新与动作错误。
    - ~~安装脚本 + 配对码会合后自动写入客户端 pin Hub 公钥~~ 已完成客户端侧：安装脚本自动 `hub pair`，桌面 Hub 模式生成带 Hub ID/公钥/Key ID 与可选 relay/backup 参数的安装配对命令；Hub 侧设备公钥仍需本页手动配对或后续一次性邀请码自动写入 `hub.peers.pair`。契约见 `doc/primary-hub-pairing.md`。
    - 同网二维码离线配对可选（未做）。
3. **Desktop Hub 客户端剩余接线**
   - ~~`HubChatController` 的 `devices` 已接 `hub.devices.list`，但 `bots` 仍只有 Hub 本地助手~~ 已完成：设备名册投影为 `ChatBotDef(type=remote)` 合并进 `bots`，`localBots` 仍只含 Hub 本地助手。
   - ~~`latestTaskProgress`/`appTaskProgress`/`refreshAppManageTasks` 仍为占位；任务进度卡消息投影未在 Hub 层写 `messages`~~ 已完成：`HubRoomTaskProjector`（`hub_core/lib/src/task/hub_task_projection.dart`）把任务状态投影为 `prog_<taskId>` 进度卡消息（终态回写 `result_message_id`），daemon 装配到 `HubTaskEngine`；桌面 Hub 客户端从消息历史派生进度卡。
   - 任务多步 run / 任务群 / `remote_agent` / `controller` 本地投影（P3）。
4. ~~**跨网 relay**~~ 已完成：`HubRelayConnector`/`HubRelayClientDialer` 连接时携带 `?hubId=`，`lg-server` 新增 `/api/hub/relay` + `RelayHub` DO（只转发 `relay_envelope`、不落库，账号归属校验与超时清理，提交 `e166447`）；安装脚本已可透传：Hub `deploy/{linux,macos,windows}` 支持 `--relay-url/--relay-token`、`--backup-enabled/--backup-url/--backup-token/--backup-interval` 等传给 `lgroup-hub serve`（`hub_cli serve` 早已支持）；worker 安装脚本接受 relay/backup/blob-stage 可选参数并写入服务环境变量/启动器；桌面 Hub 模式命令从 Hub 配置/状态透传。遗留：`lg-server/src/artifact_install.ts` 包装脚本透传 + worker Dart 消费 `DOBUILDER_HUB_RELAY_*` 环境变量。
5. ~~**Hub daemon 真实 LAN 监听 Hub 客户端方向**~~ 已完成：daemon 在 `enableLanInbound` 时监听默认 48987（`lanInboundPort`/`lanInboundHost` 可配）并接受客户端 HubLink 入站握手；`hub_cli serve` 已开启；客户端侧 `HubLanClientDialer` 已落地（手机/桌面客户端后续接入直接复用）。

### P3

- 任务群多步 run、`remote_agent` 会话续接、`controller` 编排、进度/确认卡本地落 `messages` 投影。
- ~~附件消息引用与跨端分块~~ 已完成桌面侧：Hub daemon 新增 `attachment.blob.put/get.*` 分块控制命令（256 KiB 分块、进度、取消/abort），`HubChatController` 优先分块并回退整文件，`hub://attachment/<id>` 图片经下载后本地展示（`hub_attachment_blob_commands_test`）。
- ~~设备/名册本地管理 UI~~ 已完成：Hub 设置分区挂载 `HubDevicePanel`（查看设备/传输/在线，内联编辑审批模式与 allowWriteAuto/allowMediumAuto，移除二次确认）。
- 手机端（鸿蒙 `mobile/`）改为 Hub 客户端（LAN/relay 握手）；`HubLinkSession.forHubInbound` 已具备 Hub 侧入站能力。
  - ~~Hub 侧客户端业务帧分派与广播~~ 已完成：新增 `HubClientFrameDispatcher`（`core/hub_core/lib/src/chat/hub_client_frame_dispatcher.dart`）处理 `message`/`history`/`topic_list`/`topic_create`/`read`/`bot_confirm_response`，兼容扁平与 `message` 包装，发送者身份强制取握手 `peerId` 与名册名称；`HubLinkManager.readyLinks()` + 事件总线微任务广播向 ready 客户端链路推送消息/主题/确认/已读事件，排除分身与 `purpose=task`；握手 peer profile 经 `HubHandshake.remoteProfile`/`HubLinkFrame.profile` 透传。测试见 `hub_daemon_client_frames_test.dart`，契约更新见 `mobile/doc/primary-hub-mobile.md` §2/§3。遗留手机端消费 `read_ack`/`confirm_resolved` 等新帧与附件/进度卡完整 UI。
- R2 暂存端到端自动编排：`hub_core` 已有 `HubBlobStagingClient`、daemon `attachment.stage.*` 与 CLI `--blob-stage-*`（默认关闭）；跨网大文件自动选 R2 并经 HubLink 传密钥/ticket 的客户端/传输层接线仍待做。

### P4

- ~~`lg-server` `/api/hub/relay` + `RelayHub` DO~~ 已完成（`hub_relay.ts`，测试 6 项）。
- ~~R2 临时加密投递（方案 A）+ blob ticket~~ 服务端与 Hub 侧客户端已完成：`0055_hub_blob_tickets.sql`、`/api/hub/blobs/stage*`（一次性 PUT/GET、TTL、大小/绑定校验、scheduled 清理）、`HubBlobStagingClient`（`HUBBLOB1` 分块 AES-256-GCM，明文/密钥不交云端）；部署前需执行 D1 迁移；遗留端到端自动编排接线。
- 可选加密备份（默认关闭，`backup_outbox`/`backup_state` 表已有）；
- 旧 Room 消息/任务/审批/票据/`/files` 路径下线，默认切 Hub：`hub.enabled` 缺省为 `true`（未显式写入/读取失败安全默认开启并记日志；首次启动迁移旧配置显式写 `true`）；显式 `hub.enabled=false` 保留为兼容回退旧云端 Room 模式开关（设置页「启动与后台」可切换，重启生效）。Hub 未运行/未安装时主界面顶部显示安装/启动引导条（`HubServiceBanner`），不静默回落云端 Room；ChatPage 在 Hub 模式下忽略云端账号登录态变化，避免被踢回登录页。
- ~~Hub 模式启动与旧云端路径收敛（2026-12-31）~~ 已完成：
  - `main.dart` 在启动早期（创建任何代理/连接前）读取 `hub.enabled` 并生成 `HubStartupPolicy`；Hub 模式不构造/启动 `RemoteBotAgent`（即不启动进程内执行代理、账号聊天连接驱动、云端 `NetworkChannelSupervisor` 与旧 `LanDirectCoordinator`），不注入旧云端 `chatServiceProvider` / `networkSupervisorProvider` / 设备档案重注册回调；数据目录切换重绑也跳过 `RemoteBotAgent`。
  - 账号 / 应用市场 / 插件清单同步等云端能力仍作为可选基础设施异步运行；统一经 `runOptionalCloudInfra` 吞掉异常并记日志，不参与 Hub 在线/Task 门禁、失败不阻塞 Hub。
  - `HomeShell` Hub 模式不把 Hub 连接挂到云端账号数据读模型（`attachChat(null)`）、不注册旧 `SharedRoomChannel` 与 `cloud.connection` 会话指标；`cloud` / `satelliteDialog` / `terminalPlatforms` 分区不要求云端账号登录（`terminalPlatforms` 可直接打开 Hub 配对/设备页）。
  - `LanDirectCoordinator` 标 `@Deprecated`，`runtime_core/lib/src/lan_direct_host.dart` 标注已退役仅兼容旧模式；Hub 模式不创建、不调用任何旧 LAN 票据/协调器入口。
  - 策略与测试：`core/app_kit/lib/services/hub/hub_startup_policy.dart`、`core/app_kit/test/hub_startup_policy_test.dart`（覆盖 Hub 不启动旧云端路径、分区门禁、可选基础设施失败不抛不阻塞、旧模式行为不回归）。

### P5 / 其他

- ~~客户端持久只读缓存~~ 已完成桌面 Hub 客户端：`HubClientCacheStore`（`<数据目录>/hub_client_cache/`，按 hubId 隔离、schema 版本、跨进程锁 + 原子写、字节/数量上限、7 天 TTL、损坏忽略、`clearLocalCache` 隐私清理）；`HubChatController` 连接正常时增量缓存最近大厅/主题消息（含附件元数据/卡片字段）、主题、设备/助手名册，不可达时加载只读缓存并禁写，恢复后以权威数据刷新并清理过期缓存；ChatPage 展示「只读缓存 / 主终端服务未运行」标识与引导并禁用发送/派发/确认/撤回/写主题等写操作。测试见 `core/app_kit/test/hub_client_cache_test.dart`、`hub_chat_controller_test.dart`、`desktop/test/chat_page_hub_cache_test.dart`。
- Host 迁移、系统推送、本地静态加密评估、附件备份。
- 剩余 §10：`lgctl hub sync [--flush]`、`lgctl hub backup ...`、更多界面文案清理（首页顶部云端灯/终端页仍读云端通道状态；Hub 模式可继续收敛）。

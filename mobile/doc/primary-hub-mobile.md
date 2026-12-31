# 鸿蒙端 Primary Hub 客户端接入（最小闭环）

> 日期：2026-12-31
> 范围：仅 `LGroup/mobile`（独立 ArkTS 工程，bundle `com.dobuilder.primary`）。
> 协议真源：`LGroup/desktop/doc/primary-hub-design.md`、`LGroup/core/hub_core`、
> `LGroup/core/chat_core/lib/src/hub_protocol.dart`。

## 1. 已实现范围

### 1.1 连接与信任

- 新增 `entry/src/main/ets/hub/`：
  - `HubPure.ets`：协议常量、transcript 规范化 JSON、GCM nonce/AAD、relay/LAN 地址规整（纯函数、无 `@kit` 依赖）。
  - `HubTypes.ets`：Hub 帧宽松解析形状、`HubConfig`、`DbTopic`、错误类型。
  - `HubCrypto.ets`：基于 `@kit.CryptoArchitectureKit`（`cryptoFramework`）的设备密钥、Ed25519 签名验签、X25519 协商、HKDF-SHA256、AES-256-GCM、SHA-256；`@kit.ArkTS` 的 `util`/`buffer` 做 base64 与 UTF-8。
  - `HubHandshake.ets`：手机作为 Peer 的 HubLink 握手状态机（`hub_hello` → `hub_auth` → `hub_ready`）。
  - `HubLinkSession.ets`：与 `HubLinkSession.forPeer` 对等——握手后业务帧统一走 `hub_encrypted`（AES-256-GCM，`p2h/h2p` 独立密钥、确定性序号 nonce、AAD=`sid|dir|seq`、序号重放/乱序拒收）。
  - `HubWs.ets`：WebSocket 薄封装（支持自定义 header、open/超时/关闭等待）。
  - `HubClient.ets`：连接管理；LAN WebSocket（默认 `ws://<host>:48987/hub-link`）优先，失败或未配置时回退云端 relay（`/api/hub/relay`，`relay_attach {role:client}` + 外层 `relay_envelope`）；断线指数退避重连；保存/读取 Hub 配置与本机设备密钥（preferences）。
- 修改 `net/DbSocket.ets`：`connect(url, headers?)` 支持 WebSocket 自定义 header（relay 鉴权 `Authorization: Bearer ...` 或 `x-terminal-id`+`x-terminal-token`），旧调用不传 headers 行为不变。
- 修改 `pages/Index.ets`：
  - 「设置」页新增「Primary Hub 接入」分区：接入模式（云端 Room 兼容 / Primary Hub 切换）、Hub ID、Hub 公钥 pin（base64 Ed25519）、LAN host/port、Relay 地址与可选凭据；展示本机设备 ID / 配对公钥 / Key ID 便于在 Hub 侧配对；保存并连接 / 断开。
  - Hub 模式独立于云端登录启动连接；云端不可达时仍可经 LAN 或 relay 连接已配对 Hub；旧云端 `DbLink`（chat/agent）与附件/文件路径保持原样，作为可配置回退（`云端 Room（兼容）`）。
  - Hub 模式下聊天发送、确认响应、历史/主题请求走 `HubClient`；聊天页显示连接状态与主题条（大厅 + 主题列表），点击主题按 `topicId` 拉取历史；附件上传在 Hub 模式明确提示暂不支持。

### 1.2 HarmonyOS 加密 API 选型（已调研并可用）

使用 `@kit.CryptoArchitectureKit` 的 `cryptoFramework`（API 兼容工程 `compatibleSdkVersion 6.1.1(24)`）：

| 能力 | API |
| --- | --- |
| 长期设备密钥 | `createAsyKeyGenerator('Ed25519')` / `('X25519')`；私钥种子与公钥取 `getEncoded()` 尾部 32 字节，按 PKCS#8 / SPKI 前缀重建 |
| 握手签名/验签 | `createSign('Ed25519')` / `createVerify('Ed25519')`（`signSync`/`verifySync`） |
| 临时密钥协商 | `createKeyAgreement('X25519').generateSecretSync(priKey, pubKey)` |
| 会话密钥派生 | `createKdf('HKDF\|SHA256\|EXTRACT_AND_EXPAND')`，`key=sharedSecret`、`salt=SHA256(transcript)`、`info='lgroup-hub-session-v1:h2p' / ':p2h'`、`keySize=32` |
| 业务帧加密 | `createSymKeyGenerator('AES256')` + `createCipher('AES256\|GCM\|NoPadding')`，`updateSync` 取密文、`doFinalSync(null)` 取 16 字节 authTag；解密把 authTag 传入 `GcmParamsSpec.authTag` |
| 摘要/随机 | `createMd('SHA256')`、`createRandom().generateRandomSync(len)` |
| 编码 | `util.Base64Helper`、`buffer` UTF-8 |

没有使用明文降级；设备密钥字段与 Hub 侧 `HubIdentityKeys` 同格式（Ed25519 32 字节签名公钥 + X25519 32 字节协商公钥，`keyId = sha256(sigPub || agreePub)` 前 8 字节 hex）。

## 2. 已实现的业务帧

手机经 HubLink 加密会话发送（均带 `reqId` 时由 Hub 侧做幂等）：

| 方向 | 帧 | 说明 |
| --- | --- | --- |
| 手机 → Hub | `message` `{type,id,text,room,senderId,senderName,createdAt,reqId,topicId?}` | 文本消息（发送方生成稳定 `id`） |
| 手机 → Hub | `history` `{type,room,topicId?,before?,afterSeq?,limit}` | 历史/增量补拉 |
| 手机 → Hub | `topic_list` `{type,includeArchived}` | 拉主题列表 |
| 手机 → Hub | `topic_create` `{type,name,room,createdBy,reqId}` | 创建主题（预留） |
| 手机 → Hub | `read` `{type,lastSeq,room,topicId?}` | 已读水位（预留） |
| 手机 → Hub | `bot_confirm_response` `{type,id,confirmId,approved,resolvedBy}` | 确认卡响应（兼容旧帧名） |
| Hub → 手机 | `message` / `message_update`（`message` 为 `HubMessage.toJson()` 对象，或扁平字段） | 消息广播/更新 |
| Hub → 手机 | `message_ack` `{id,seq,reqId,message?}` | 发送确认 |
| Hub → 手机 | `history` `{messages,latestSeq,hasMore\|historyHasMore,topicId?}` | 历史页 |
| Hub → 手机 | `topic_list` / `topics_updated` `{topics}`；`topic_created/topic_renamed/topic_updated` `{topic}` | 主题名册/单条更新 |

入站解析兼容设计 §6.1 的 `chat_core` 帧语义；未知帧忽略。

## 3. 需要 Hub / worker / server 侧补齐的契约

**关键缺口：Hub 当前 HubLink 入站业务帧只分派给 `HubTaskEngine.handleIncomingFrame` 与 `HubBlobTransferService.handleFrame`（`core/hub_core/lib/src/daemon/hub_daemon.dart:787-789`），没有面向手机/客户端 UI 的聊天/主题/历史帧处理器。** 以下需 Hub 侧补齐后才能跑通端到端消息收发与历史/主题：

1. **HubLink 客户端业务帧分派器**：`linkManager.frames` 按 peer 来源区分客户端（peer 档案 `profile.kind=='mobile'` 或 `trusted_peers.kind=='mobile'`），把下列帧映射到 `HubChatRuntime` 命令并回帧/广播：
   - `message` → `chat.message.send`（`senderId` 强制为握手后的 peerId，不信任客户端自报身份）；回 `message_ack {id,seq,reqId}` 并广播 `message`。
   - `history` → `chat.history.list`（`room/topicId/afterSeq/before/limit`）；回 `{type:'history', messages, latestSeq, hasMore, topicId}`（建议回显 `topicId` 以便客户端丢弃过期响应）。
   - `topic_list` → `chat.topics.list`；回 `topic_list` / 广播 `topics_updated`。
   - `topic_create` → `chat.topic.create`；回/广播 `topic_created`。
   - `read` → `chat.read.mark`。
   - `bot_confirm_response` → 映射到 `task.confirm.resolve` 或 `HubChatRuntime` 确认收敛路径，并广播确认状态更新。
2. **客户端链路广播**：Hub 侧 `HubLinkManager` 需要有向所有 ready 的客户端 Link 广播消息/主题/确认帧的能力（目前 `HubLinkManager` 主要面向任务帧路由）。
3. **主题/消息响应字段**：历史帧回显 `topicId`；`message` 广播建议使用 `{type:'message', message: HubMessage.toJson()}`（客户端也兼容扁平字段）。
4. **握手 purpose**：Hub 入站（LAN 与 relay）当前固定 `purpose: 'lan'`（`hub_daemon.dart:259`），手机端按 `'lan'` 发送；若 Hub 后续按传输区分 `relay`，需同步协议版本/客户端。
5. **relay 鉴权**：手机发送 `Authorization: Bearer <relayToken 或账号 accessToken>`（可选），并在有终端凭据时同时带 `x-terminal-id` + `x-terminal-token`；server 侧已支持这两类凭据。Hub daemon 必须保持已 attach 到同一 `hubId` 的 relay，否则手机只能看到 relay 超时并回退/重试 LAN。
6. **附件/任务**：手机 Hub 模式仅实现文本与主题/历史；附件上传（`blob_*` / R2 暂存）未在手机端实现，UI 已明确阻断；Hub 若下发含 `file`/`attachments` 的消息，手机端只显示文件元数据卡片（沿用旧文件下载需云端 `/files`，Hub 模式不可用）。任务派发/审批/确认卡完整链路（`bot_task*` / 确认状态投影到消息）需 Hub 侧按 design 投影为消息广播后手机端才能展示。
7. **pairing 自动化**：手机端展示本机 `deviceId` / Ed25519 公钥 / `keyId` 供 Hub 侧 `hub.peers.pair`（或后续一次性邀请码）；Harness/安装脚本的自动写入手机 pin 不在本次范围。

## 4. 验证结果

- `devecocli check arkts`（改动及新增 `.ets` 文件）：**No errors found in 9 file(s)**（另有 57 条 warning，主要为 `cryptoFramework` 调用「may throw exceptions」提示及既有网络权限提示）。
- `devecocli build --product default --modules entry@default --build-mode debug`：**BUILD SUCCESSFUL**（exitCode=0，产物 HAP 已签名）。
  - 构建告警：`The system capacity of this api 'createSign' is not supported on all devices`（`Ed25519` 签名/验签 API 的系统能力提示）。未做伪实现或明文降级：设备若确实缺少该能力，握手会失败并在界面显示错误状态。
- 纯逻辑测试：新增 `entry/src/test/HubProtocol.test.ets`（transcript 字段顺序、GCM nonce 布局、AAD、relay/LAN URL 规整、hubId 校验、字节比较），已挂入 `entry/src/test/List.test.ets`；已通过 `devecocli check arkts`。devecocli 未提供单元测试执行子命令，当前环境也未启动模拟器/真机，因此未在本机执行 Hypium 用例（需在 DevEco 或模拟器/真机上运行）。

## 5. 遗留问题

- 上述 Hub 侧客户端业务帧分派与广播未实现前，Hub 模式只能完成**握手、链路保持与加密发送**；消息回显、历史、主题列表需 Hub 补齐后才有响应（发送端已做乐观展示）。
- 手机端未实现附件分块/R2 暂存、任务/确认卡完整投影、系统级推送、同网 beacon 自动发现（当前靠用户填写的 LAN host 或 relay）。
- Hub 模式不启动旧云端 `agentLink`（不做 `bot_parse` 解析），符合「手机只是 Hub 客户端」定位；如需兼容旧云端执行通道，切回 `云端 Room（兼容）` 模式。
- 本机设备密钥种子目前保存在 preferences（明文，受应用沙箱保护），未接入 HarmonyOS Asset/Keystore 加密仓；后续可迁移。
- 构建时出现 `createSign` 系统能力告警，需在目标机型上验证 Ed25519 实际可用性；若部分机型缺失，需要改用 HUKS 或预置密钥方案（不降级明文）。

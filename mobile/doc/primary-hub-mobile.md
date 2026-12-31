# 鸿蒙端 Primary Hub 客户端接入（业务闭环）

> 日期：2026-12-31
> 范围：仅 `LGroup/mobile`（独立 ArkTS 工程，bundle `com.dobuilder.primary`）。
> 协议真源：`LGroup/desktop/doc/primary-hub-design.md`、`LGroup/core/hub_core`、
> `LGroup/core/chat_core/lib/src/hub_protocol.dart`。

## 1. 已实现范围

### 1.1 连接与信任

- 新增 `entry/src/main/ets/hub/`：
  - `HubPure.ets`：协议常量、transcript 规范化 JSON、GCM nonce/AAD、relay/LAN 地址规整（纯函数、无 `@kit` 依赖）。
  - `HubTypes.ets`：Hub 帧宽松解析形状（含 `card/progress/meta/interaction/attachments` 与 blob/stage 字段）、`HubConfig`、`DbTopic`、错误类型。
  - `HubCrypto.ets`：基于 `@kit.CryptoArchitectureKit`（`cryptoFramework`）的设备密钥、Ed25519 签名验签、X25519 协商、HKDF-SHA256、AES-256-GCM、SHA-256（含流式 `Sha256Stream`）；`@kit.ArkTS` 的 `util`/`buffer` 做 base64 与 UTF-8。
  - `HubHandshake.ets`：手机作为 Peer 的 HubLink 握手状态机（`hub_hello` → `hub_auth` → `hub_ready`）。
  - `HubLinkSession.ets`：与 `HubLinkSession.forPeer` 对等——握手后业务帧统一走 `hub_encrypted`（AES-256-GCM，`p2h/h2p` 独立密钥、确定性序号 nonce、AAD=`sid|dir|seq`、序号重放/乱序拒收）。
  - `HubWs.ets`：WebSocket 薄封装（支持自定义 header、open/超时/关闭等待）。
  - `HubClient.ets`：连接管理；LAN WebSocket（默认 `ws://<host>:48987/hub-link`）优先，失败或未配置时回退云端 relay（`/api/hub/relay`，`relay_attach {role:client}` + 外层 `relay_envelope`）；断线指数退避重连；保存/读取 Hub 配置与本机设备密钥（preferences）；业务帧分派（消息/历史/主题/确认/附件）；断线时终止未完成附件传输。
  - `HubBlobPure.ets`：附件分块/暂存常量与帧构造纯函数（对齐 `hub_protocol.dart`、`hub_blob_staging_frames.dart`），`hub://attachment/<id>` 解析。
  - `HubBlobClient.ets`：手机端附件传输状态机：选文件/图库 → 复制到缓存 → 流式 SHA-256 → `blob_put_begin/chunk/end` 等待 `blob_put_ack`；`blob_get_begin` 接收 `blob_get_chunk` 写入沙箱并回 `blob_get_ack`；`blob_abort` 处理；`blob_stage_request/offer/ack` 的显式降级处理。
  - `HubMessagePure.ets`：Hub 消息投影纯逻辑（`confirm`/`meta.confirm`/`meta.confirmationId`/`meta.botId`、进度状态/阶段/终态判定）。
- 修改 `net/DbFiles.ets`：新增沙箱本地文件能力（本地图片缩略/大图解码、本地保存到用户选择位置/相册、本地系统预览、本地视频 URI）；原有云端上传/下载路径不变。
- 修改 `components/DbAttachmentCard.ets`：支持 `localPath/hubMode/stateText`，Hub 附件从沙箱本地路径生成缩略图并展示下载/缓存状态，不误走云端 `/files`。
- 修改 `common/DbTypes.ets`：`DbMessage` 增加 `card/progress/meta/interaction/attachments/updatedAt/rev`；`DbChatLine` 增加进度卡、确认卡、卡片、附件本地状态字段。
- 修改 `pages/Index.ets`：
  - Hub 模式附件：`＋` 入口选择文件/图片视频 → Hub 分块上传 → 发送携带 `file {id,name,size,contentType,url:'hub://attachment/<id>'}` 的消息；收到/历史加载到 `hub://attachment/<id>` 时自动经 `blob_get_*` 下载到应用沙箱并更新卡片状态；点击卡片可打开（图片查看器/视频/系统预览）与保存（用户选择位置/相册）；上传的本地缓存副本直接复用展示。
  - 任务/确认卡：聊天流渲染进度卡（标签、状态、阶段、说明、步骤、时间）与结果卡；确认卡展示动作/对象/发起人/处理人/过期状态，Hub 模式下点击批准/拒绝发送 `bot_confirm_response`（携带 `confirmId`、`botId`、`approved`、`resolvedBy`），提交后等待 `message_update` 状态更新再切到已确认/已拒绝/已过期；普通文本消息保持原渲染。
  - 主题/历史分页：切换大厅/主题时重置并请求；历史按消息 `id` 合并、按 `seq` 排序；有更早消息时显示「加载更早消息」按 `before=最旧seq` 向前分页；断线重连后按 `afterSeq=最后已知seq` 增量补拉并循环到 `hasMore=false`；链路关闭时进行中的下载/上传失败并回显到卡片/错误区。
  - 保留云端模式：`云端 Room（兼容）` 的登录、`DbLink` chat/agent、云端附件、确认响应与历史逻辑未改。
- 修改 `net/DbSocket.ets`：保持既有 `connect(url, headers?)` 支持 relay 鉴权 header。

### 1.2 HarmonyOS 加密 API 选型

使用 `@kit.CryptoArchitectureKit` 的 `cryptoFramework`（API 兼容工程 `compatibleSdkVersion 6.1.1(24)`）：

| 能力 | API |
| --- | --- |
| 长期设备密钥 | `createAsyKeyGenerator('Ed25519')` / `('X25519')`；私钥种子与公钥取 `getEncoded()` 尾部 32 字节，按 PKCS#8 / SPKI 前缀重建 |
| 握手签名/验签 | `createSign('Ed25519')` / `createVerify('Ed25519')`（`signSync`/`verifySync`） |
| 临时密钥协商 | `createKeyAgreement('X25519').generateSecretSync(priKey, pubKey)` |
| 会话密钥派生 | `createKdf('HKDF\|SHA256\|EXTRACT_AND_EXPAND')`，`key=sharedSecret`、`salt=SHA256(transcript)`、`info='lgroup-hub-session-v1:h2p' / ':p2h'`、`keySize=32` |
| 业务帧加密 | `createSymKeyGenerator('AES256')` + `createCipher('AES256\|GCM\|NoPadding')`，`updateSync` 取密文、`doFinalSync(null)` 取 16 字节 authTag；解密把 authTag 传入 `GcmParamsSpec.authTag` |
| 摘要/随机/流式摘要 | `createMd('SHA256')`（分块 `updateSync`/`digestSync`）、`createRandom().generateRandomSync(len)` |
| 编码 | `util.Base64Helper`、`buffer` UTF-8 |

没有使用明文降级；设备密钥字段与 Hub 侧 `HubIdentityKeys` 同格式。

## 2. 已实现的业务帧

| 方向 | 帧 | 说明 |
| --- | --- | --- |
| 手机 → Hub | `message` `{type,id,text,room,senderId,senderName,createdAt,reqId,topicId?,kind,file?}` | 文本消息与文件消息（文件消息带 `file {id,name,size,contentType,url}`，`url=hub://attachment/<id>`） |
| 手机 → Hub | `history` `{type,room,topicId?,before?,afterSeq?,limit}` | 历史/增量补拉/向前分页 |
| 手机 → Hub | `topic_list` / `topic_create` / `read` | 主题与已读帧（保持） |
| 手机 → Hub | `bot_confirm_response` `{type,id,confirmId,botId?,approved,resolvedBy}` | 确认卡响应；Hub 投影确认卡时带 `meta.botId` 则回传 |
| 手机 → Hub | `blob_put_begin` `{v,blobId,size,chunkSize}` / `blob_put_chunk` `{v,blobId,index,data(base64)}` / `blob_put_end` `{v,blobId}` | 附件分块上传（blobId=64 位小写 sha256，chunk=256 KiB） |
| 手机 → Hub | `blob_get_begin` `{v,attachmentId}` | 按附件 ID 请求下载（Hub 侧同时兼容 `blobId/attachmentId`） |
| 手机 → Hub | `blob_get_ack` `{v,blobId,receivedBytes,ok}` | 下载完成/失败确认 |
| 手机 → Hub | `blob_stage_request` `{v,reqId,hubId,direction,attachmentId?,sha256?,size?,name?,mime?}` | 大文件（≥4 MiB）跨网暂存协商请求 |
| 手机 → Hub | `blob_stage_ack` `{v,reqId,direction,ok:false,state:'disabled',error:'staging_unsupported',message}` | 收到 `blob_stage_offer` 时明确拒绝（不伪实现 R2 端侧加密） |
| Hub → 手机 | `message` / `message_update`（`HubMessage.toJson()` 或扁平字段） | 消息广播/更新（含进度卡 `kind:bot + progress`、确认卡 `kind:confirm + meta.confirm/meta.confirmationId`、结果卡 `card`、文件 `file`） |
| Hub → 手机 | `message_ack` `{id,seq,reqId,message?}` | 发送确认 |
| Hub → 手机 | `history` `{messages,latestSeq,hasMore\|historyHasMore,topicId?}` | 历史页 |
| Hub → 手机 | `topic_list` / `topics_updated` / `topic_*` | 主题名册/单条更新 |
| Hub → 手机 | `blob_put_ack` `{blobId,ok,attachmentId?,name?,mime?,size?,error?}` | 上传完成/失败 |
| Hub → 手机 | `blob_get_chunk` `{blobId,index,data(base64),last}` / `blob_abort` `{blobId,reason}` | 下载分块流与中止 |
| Hub → 手机 | `blob_stage_offer` / `blob_stage_ack` | R2 暂存通知/协商结果（手机端仅识别、明确拒绝并回退分块） |

## 3. 附件常量与降级边界

- 对齐 `core/chat_core/lib/src/hub_protocol.dart`：`kHubBlobChunkSize = 256 KiB`、`kHubBlobMaxChunkBytes = 256 KiB`。
- 对齐 `core/hub_core/lib/src/attachment/hub_blob_staging_frames.dart`：R2 暂存阈值 `4 MiB`、暂存上限 `90 MiB`；手机端上传/下载本地上限同为 `90 MiB`（超限直接明确报错，不分块空转）。
- 手机端**未实现 R2 端侧 AES-GCM 分块容器加解密**：大文件（≥4 MiB）会向 Hub 发起一次 `blob_stage_request` 协商：
  - Hub 回 `skipped` / `disabled` / `failed` / 超时：提示原因并**回退 HubLink 分块**（`blob_put_*` / `blob_get_*`）。
  - Hub 回 `blob_stage_offer`：手机回 `blob_stage_ack(ok:false,state:'disabled',error:'staging_unsupported')`，提示「手机端暂未接入 R2 端侧加密」，然后回退 HubLink 分块；不伪造 ticket 上传/解密结果。
  - Hub 回 `too_large`：明确报错终止。
- 手机端会拒绝 Hub 主动推送的 `blob_stage_offer` 并回 `blob_stage_ack`，避免 Hub 侧 ticket 悬挂（TTL 兜底）。
- Hub 附件仓 `blob_put` 协议帧本身不携带文件名/MIME；手机端发送消息时在 `file.name/contentType` 保留原始文件名/MIME（不使用 Hub `blob_put_ack` 返回的摘要式默认名覆盖）。

## 4. 需要 Hub / worker / server 侧补齐/保持的契约

1. **HubLink 客户端业务帧分派器**：Hub daemon 当前入站业务帧分派到 `HubTaskEngine` 与 `HubBlobTransferService`；仍需按 peer 来源（`profile.kind=='mobile'`）把聊天/主题/历史/确认帧映射到 `HubChatRuntime`/任务引擎：
   - `message` → `chat.message.send`（`senderId` 强制为握手后 peerId；接受并落库/广播 `kind`、`file`、`card/progress/meta/interaction/attachments` 字段；文件消息 `file {id,name,size,contentType,url:'hub://attachment/<id>'}` 应原样保存在 `HubMessage.file` 并随 `HubMessage.toJson()` 广播）；回 `message_ack`。
   - `history` → `chat.history.list`（支持 `before/afterSeq/limit`，回显 `topicId`；`messages` 使用 `HubMessage.toJson()`，含 `seq/from/file/card/progress/meta/confirm`）。
   - `topic_list/topic_create/read` → 对应 `HubRoom` 命令并回帧/广播。
   - `bot_confirm_response` → 映射到 `HubTaskEngine.resolveConfirmation`（按 `botId + confirmId`；若帧只带 `confirmId` 需 Hub 侧反查 `confirmations` 表），并广播 `message_update` 让客户端看到 `meta.confirm.status` 变更。
2. **客户端链路广播**：`HubLinkManager` 需向所有 ready 客户端广播 `message/message_update/topic_*/` 确认状态；`HubMessage.toJson()` 的 `progress`（`prog_<taskId>` / run 进度）与确认卡（`cf_<botId>_<confirmId>`，`meta.confirm/meta.confirmationId/meta.botId`）是手机端展示依据。
3. **附件路由与元数据**：`blob_put_*` / `blob_get_*` 已在 `HubBlobTransferService` 实现，需确保 Hub daemon 将这些帧路由到该服务并回发到发起 peer；`blob_stage_request` 默认可回 `disabled/skipped/too_large`，或回 `offer`（手机端会明确拒绝并回 `ack`）。`HubRoomTaskProjector` 在任务产物/附件投影中若引用附件，应写入与上传消息一致的 `file` 字段（`name/contentType/size/url`）。
4. **握手 purpose / relay 鉴权**：Hub 入站当前固定 `purpose: 'lan'`；relay 仍依赖 `Authorization: Bearer ...` 或 `x-terminal-id + x-terminal-token` 且 Hub daemon 已 attach 同一 `hubId`。
5. **pairing 自动化**：手机端展示本机 `deviceId` / Ed25519 公钥 / `keyId` 供 Hub 侧配对；自动写 pin 不在本次范围。

## 5. 验证结果

- `devecocli check arkts`（改动及新增 `.ets`，含测试）：**No errors found in 11 file(s)**（warnings 主要为 `cryptoFramework`/文件 API「may throw exceptions」提示及既有网络权限提示）。
- `devecocli build --product default --modules entry@default --build-mode debug`：**BUILD SUCCESSFUL**（exitCode=0，HAP 已签名）。
  - 构建告警：`createSign` 等系统能力提示；未做明文降级。
- 纯逻辑测试：
  - 既有 `entry/src/test/HubProtocol.test.ets`；
  - 新增 `entry/src/test/HubAttachmentAndCards.test.ets`（附件常量对齐、`hub://attachment/<id>` 解析、帧形状、stage 帧、分块切片边界、确认卡/进度卡投影纯函数），已挂入 `entry/src/test/List.test.ets`；已通过 `devecocli check arkts`。
  - 当前环境无连接设备/模拟器（`devecocli device list` 返回 `No active devices`），devecocli 也无单测执行子命令，因此 Hypium 用例未在本机执行；需在 DevEco 或真机/模拟器运行。
- 端到端：未连接真实 Hub/worker，附件上传/下载与确认卡状态更新依赖第 4 节 Hub 侧分派/广播契约。

## 6. 遗留问题

- 手机端未实现 R2 端侧 AES-GCM 分块容器加解密，也未接入云端 `/api/hub/blobs/stage` ticket 上传/下载；大文件跨网目前依赖 HubLink 分块（若 Hub 已启用 R2，手机端会发起协商并拒绝 offer 后回退，可能触发 Hub 侧一次暂存准备，后续可改为按 Hub 能力协商后再请求，避免无效暂存）。
- 任务交互卡（`interaction`）仅随 `DbMessage` 解析保留字段，尚未做专门交互 UI；任务进度卡展示 `progress.steps/events` 的摘要与步骤，完整事件时间线/产物附件列表可继续完善。
- 附件自动下载会在消息到达时触发所有 `hub://attachment/<id>` 的沙箱缓存下载，未做 LRU/容量回收；缓存目录由系统清理兜底。
- 历史补拉/分页为尽力而为：依赖 Hub 回显 `topicId` 与 `afterSeq/before` 语义，且以当前活跃主题为粒度记录 `latestSeq`；切换主题会重置补拉游标。
- 确认卡提交后等待 Hub `message_update` 的状态更新，无本地超时回滚；断线时需重新连接/重新拉取历史获取最终状态。
- 本机设备密钥种子保存在 preferences（明文，受应用沙箱保护），未接入 HarmonyOS Asset/Keystore 加密仓。
- 构建时出现 `createSign` 等系统能力告警，需在目标机型验证 Ed25519 实际可用性。

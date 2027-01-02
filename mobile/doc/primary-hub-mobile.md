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
  - `HubClient.ets`：连接管理；LAN WebSocket（默认 `ws://<host>:48987/hub-link`）优先，失败或未配置时回退云端 relay（`/api/hub/relay`，`relay_attach {role:client}` + 外层 `relay_envelope`）；断线指数退避重连；保存/读取 Hub 配置与安全存储的设备身份密钥；业务帧分派（消息/历史/主题/确认/交互/附件）；`bot_task_input` 交互回答帧发送；断线时终止未完成附件传输。
  - `HubKeyStore.ets`：Hub 设备密钥（Ed25519 签名种子/公钥 + X25519 协商种子/公钥）优先写入 HarmonyOS Asset Store Kit（`@kit.AssetStoreKit`，别名 `lgroup_hub_identity_v1`，`ACCESSIBILITY=DEVICE_FIRST_UNLOCKED`）。首次读到旧 preferences（`hubSigningSeed/hubAgreementSeed/hubSigningPub/hubAgreementPub`）时一次性迁移到 Asset 并写 `hubIdentityAssetMigrated=1`；旧 preferences 数据保留用于兼容/回退读取。Asset 服务不可用（非 `NOT_FOUND` 错误）时显式回退 preferences（`availability()` 可诊断），不伪实现加密存储；新身份在 Asset 可用时只写 Asset。
  - `HubBlobPure.ets`：附件分块/暂存常量与帧构造纯函数（对齐 `hub_protocol.dart`、`hub_blob_staging_frames.dart`）；`HUBBLOB1` 容器魔数/头部常量、AAD、`cipherSizeFor`、帧编码/容器解析、ticket 暂存 URL 解析、错误→暂存状态映射、`hub://attachment/<id>` 解析。
  - `HubBlobStagingCrypto.ets`：与 Hub 侧 `HubBlobStagingCrypto` 兼容的 `HUBBLOB1` 分块 AES-256-GCM 容器加解密（复用 `HubCrypto` 的 `aesGcmEncrypt/aesGcmDecrypt`，每帧随机 12B nonce、AAD=`hub-blob-staging-v1|<index>`，空明文也产出一帧；解密校验魔数/帧长/认证并支持明文大小与 SHA-256 校验）。
  - `HubStagingClient.ets`：云端 `/api/hub/blobs/stage/<ticket>` 密文 PUT/GET 客户端（`@kit.NetworkKit` HTTP），携带 ticket 绑定头，校验 ticket 过期/方向/大小；HTTP 请求不携带端侧密钥。
  - `HubBlobClient.ets`：手机端附件传输状态机：选文件/图库 → 复制到缓存 → 流式 SHA-256；小文件或暂存失败/禁用/超时回退 `blob_put_begin/chunk/end` 与 `blob_get_begin/chunk/ack`；跨网大文件（≥4 MiB）经 `blob_stage_request/offer/ack` 走 R2 端侧加密暂存：收到 `get` offer 下载密文→解密校验→写沙箱→回 `ack(stored)`；收到 `put` offer 读取登记明文→加密→上传密文→回 `ack(uploaded)`→等 Hub 最终 `ack(received)`；失败按 `hub_blob_staging_peer` 同口径回明确状态并清理 pending；附件缓存按 LRU/容量上限（256 MiB、最多 64 项）自动清理并回调通知 UI。
  - `HubCachePure.ets`：附件缓存 LRU 淘汰/总大小/触摸纯逻辑。
  - `HubMessagePure.ets`：Hub 消息投影纯逻辑（`confirm`/`meta.confirm`/`meta.confirmationId`/`meta.botId`、进度状态/阶段/终态判定；`interaction` 状态/类型标签、选项归一化（字符串或 `{id,label,risk}`）、自由文本/多选/过期判定）。
  - `HubPure.ets` 增加 Host 迁移纯逻辑：`parseHubEpoch` / `evaluateHubEpoch`（epoch 缺省/非法/首次/相同/增大/低于本地已见拒绝）与 `parseHubProtocolVersion`（协议主版本解析，缺失/非正整数/合法值区分）。
  - Host 迁移 / epoch / 重 pin 配合：
    - `HubHandshake` / `HubLinkSession`：接收并校验 `hub_hello`、`hub_ready` 的可选 `epoch`（语义对齐 `core/hub_core/lib/src/link/hub_handshake.dart` 的 `_checkRemoteEpoch`）：缺省接受；非法（非正整数）`bad_frame`；低于本地 `lastSeenEpoch` 以 `untrusted_peer` 拒绝并提示疑似旧主机回退/抢回权威；同一次握手 `hub_hello` 与 `hub_ready` 的 epoch 不一致 `bad_frame`。`remoteEpoch`/`epochKind` 可查询；`hubKey`/`hubId` 与本地 pin 不一致时记录候选 Hub 身份供手动确认，不静默接受。
    - `HubKeyStore`：新增 `HubEpochBinding`，把 `lastSeenEpoch` 与 `hubId` 绑定存入 HarmonyOS Asset Store（别名 `lgroup_hub_epoch_v1`，`SECRET` 存 JSON，`ACCESSIBILITY=DEVICE_FIRST_UNLOCKED`），同时镜像到 preferences（`hubLastSeenEpoch`/`hubLastSeenEpochHubId`）；读取优先 Asset，Hub ID 不匹配视为无记录；Asset 不可用时显式回退 preferences。
    - `HubClient`：加载时读取 epoch 绑定；握手就绪后应用远端 epoch——首次记录并提示；epoch 增大时持久化更新 `lastSeenEpoch` 并提示「主终端已迁移 / epoch 更新」（非阻断，不中断连接）；相同 epoch 正常连接；更低 epoch 由握手直接拒绝。Hub ID 变更时重置旧 Hub 的 epoch 记录。
    - 重 pin：握手 `untrusted_peer` 且候选公钥/Hub ID 与本地 pin 不一致时进入 `pin_mismatch` 状态并停止自动重连，回调 UI 明确提示「主终端可能已更换，需要重新配对或确认新公钥」。UI 展示旧/新公钥指纹与候选公钥，提供「手动确认新公钥并重连」（粘贴完整新公钥，或输入确认码=新公钥指纹前 8 位，且必须与本次握手观察到的候选公钥一致）、「重新配对」（清空旧 pin 并切到候选 Hub ID，待填写新公钥后保存）、「取消」（保留旧配置与 pin）与「恢复旧公钥备份」。确认前把旧 Hub ID/公钥/keyId 写入 `hubPinBackup*` 备份；确认后更新本地 pin/keyId/Hub ID 并保存重连；更新或清空时保留备份供恢复。
    - UI 状态展示：聊天页与设置页显示 `remoteEpoch` / 本地 `lastSeenEpoch`、当前主终端公钥指纹（SHA-256 前 16 字节 hex 分组）、epoch 迁移提示；公钥不匹配时聊天页显示警示条与「去处理」入口，设置页展示完整确认/重新配对/取消/恢复备份流程。
- 修改 `net/DbFiles.ets`：新增沙箱本地文件能力（本地图片缩略/大图解码、本地保存到用户选择位置/相册、本地系统预览、本地视频 URI）；原有云端上传/下载路径不变。
- 修改 `components/DbAttachmentCard.ets`：支持 `localPath/hubMode/stateText`，Hub 附件从沙箱本地路径生成缩略图并展示下载/缓存状态，不误走云端 `/files`。
- 修改 `common/DbTypes.ets`：`DbMessage` 增加 `card/progress/meta/interaction/attachments/updatedAt/rev`；`DbInteraction` 补齐 `answeredBy/answeredAt/multiSelect/allowFreeText/options(字符串或{id,label,risk})/details`；`DbChatLine` 增加进度卡、确认卡、交互卡、卡片、附件本地状态字段。
- 新增 `components/DbInteractionCard.ets`：交互卡专用组件，按 kind 展示「应用提问/权限请求」、状态（待回答/已回答/已拒绝/已过期/已取消）、prompt、details（工具/命令/路径/diff 摘要）、选项按钮（高风险红色；多选累计后提交）、自由文本输入与已有回答，点击回传答案。
- 修改 `pages/Index.ets`：
  - Hub 模式附件：`＋` 入口选择文件/图片视频 → Hub 分块上传 → 发送携带 `file {id,name,size,contentType,url:'hub://attachment/<id>'}` 的消息；收到/历史加载到 `hub://attachment/<id>` 时自动经 `blob_get_*` 下载到应用沙箱并更新卡片状态；点击卡片可打开（图片查看器/视频/系统预览）与保存（用户选择位置/相册）；上传的本地缓存副本直接复用展示。
  - 任务/确认卡：聊天流渲染进度卡（标签、状态、阶段、说明、步骤、时间）与结果卡；确认卡展示动作/对象/发起人/处理人/过期状态，Hub 模式下点击批准/拒绝发送 `bot_confirm_response`（携带 `confirmId`、`botId`、`approved`、`resolvedBy`），提交后等待 `message_update` 状态更新再切到已确认/已拒绝/已过期；普通文本消息保持原渲染。
  - 交互卡（Hub）：`kind=interaction` 消息渲染 `DbInteractionCard`，选项/自由文本答案经 `HubClient.sendInteractionResponse` 发送 `bot_task_input`（携带 `taskId/interactionId/answer/byId/reqId`），提交后既兼容 `message_update` 刷新，也直接消费 Hub 回包 `interaction_resolved`（按 `reqId/interactionId` 更新对应交互卡状态/答案/answeredBy，清除等待态）；提交带 20s 超时、网络断线/发送失败回滚与「重试提交」；`hub_error` 按 `reqId`/请求作用域错误码提示并回滚等待态，不误判断链，非致命 `hub_error` 不关闭会话（`HubLinkSession` 仅在握手阶段或 `fatal=true` 时失败）。确认卡提交同样带超时与失败回滚提示。组件在 `hubConnected` 且 pending 未过期时可操作，否则只读展示。
  - 离线只读缓存：新增 `HubClientCachePure.ets`（schema 版本、消息/主题白名单裁剪、字节/数量上限、序列化/校验、TTL、危险 URL 去参）与 `HubClientCache.ets`（`<filesDir>/hub_client_cache/`，按 `hubId` 哈希命名空间隔离，`active.json` 指针损坏回退扫描最新有效快照，临时文件+rename 原子写，损坏/过期自动清理）。正常连接时把最近主题列表、大厅/各主题最近消息（含附件元数据、卡片、交互/确认/进度摘要）缓存到本地，不写入任何密钥、token、设备身份或 Hub 配置凭据；Hub 不可达时从缓存恢复聊天记录与主题，顶部展示「只读缓存 / 未连接主终端」与缓存时间及「重连主终端」入口，禁用发送/上传/确认/交互回答/离线附件下载等写操作，只读查看缓存主题；恢复连接后先拉取权威主题与历史并覆盖刷新缓存。设置页提供「清除离线缓存」；退出登录 `clearAll()`，切换 Hub/切换接入模式时清理旧 Hub 缓存并重置内存状态。
  - 附件缓存回收：下载/上传缓存登记到 `HubBlobClient` 的 LRU（256 MiB / 64 项上限），超限淘汰最久未用文件并删除沙箱文件，经 `onCacheEvicted` 清理 `Index` 的本地路径映射并把卡片回退为「缓存已清理，点击重新下载」；`cachedPath`/命中缓存会刷新使用时间。
  - 主题/历史分页：切换大厅/主题时重置并请求；历史按消息 `id` 合并、按 `seq` 排序；有更早消息时显示「加载更早消息」按 `before=最旧seq` 向前分页；断线重连后按 `afterSeq=最后已知seq` 增量补拉并循环到 `hasMore=false`；链路关闭时进行中的下载/上传失败并回显到卡片/错误区。
  - 已移除旧云端 Room 兼容模式：接入模式固定为 Primary Hub，删除了云端 `DbLink` / `DbAgent` 聊天与执行连接、旧云端聊天/附件/确认分支和「云端 Room（兼容）」选择入口；账号登录（`DbHttp.login/provision`）与 Hub 客户端 LAN/relay 链路保留，登录凭证继续服务 Hub relay 鉴权。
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
| 手机 → Hub | `bot_task_input` `{type,taskId,interactionId,answer,byId,id}` | 交互卡回答（对齐 `app-session-protocol` 的 `bot_task_input`；Hub 侧需映射 `task.interaction.resolve`） |
| 手机 → Hub | `blob_put_begin` `{v,blobId,size,chunkSize}` / `blob_put_chunk` `{v,blobId,index,data(base64)}` / `blob_put_end` `{v,blobId}` | 附件分块上传（blobId=64 位小写 sha256，chunk=256 KiB） |
| 手机 → Hub | `blob_get_begin` `{v,attachmentId}` | 按附件 ID 请求下载（Hub 侧同时兼容 `blobId/attachmentId`） |
| 手机 → Hub | `blob_get_ack` `{v,blobId,receivedBytes,ok}` | 下载完成/失败确认 |
| 手机 → Hub | `blob_stage_request` `{v,reqId,hubId,direction,attachmentId?,sha256?,size?,name?,mime?}` | 大文件（≥4 MiB）跨网暂存协商请求 |
| 手机 → Hub | `blob_stage_ack` `{v,reqId,direction,ok,state,attachmentId?,error?,message?,attachment?}` | 暂存处理结果：`get` 下载解密落沙箱回 `stored`；`put` 加密上传后回 `uploaded`（附 `sha256/size/name/mime`）；失败/过期/超限/绑定不一致按状态明确回 `failed/expired/too_large/disabled/failed` |
| Hub → 手机 | `message` / `message_update`（`HubMessage.toJson()` 或扁平字段） | 消息广播/更新（含进度卡 `kind:bot + progress`、确认卡 `kind:confirm + meta.confirm/meta.confirmationId`、交互卡 `kind:interaction + interaction` 及 `meta.interactionId/interactionStatus`、结果卡 `card`、文件 `file`） |
| Hub → 手机 | `interaction_resolved` `{taskId,interactionId,status,answer,interaction,reqId?}` | 交互回答直接回包（含 `answered/expired/rejected/canceled` 当前状态；幂等重复回答回当前状态，不重复广播） |
| Hub → 手机 | `hub_error` `{code,message,fatal,reqId?,id?,interactionId?,taskId?}` | 业务错误非致命（`fatal=false`），回显请求关联字段供精确回滚；未知业务帧返回 `bad_frame`（附件/任务/握手帧不重复报错） |
| Hub → 手机 | `message_ack` `{id,seq,reqId,message?}` | 发送确认 |
| Hub → 手机 | `history` `{messages,latestSeq,hasMore\|historyHasMore,topicId?}` | 历史页 |
| Hub → 手机 | `topic_list` / `topics_updated` / `topic_*` | 主题名册/单条更新 |
| Hub → 手机 | `blob_put_ack` `{blobId,ok,attachmentId?,name?,mime?,size?,error?}` | 上传完成/失败 |
| Hub → 手机 | `blob_get_chunk` `{blobId,index,data(base64),last}` / `blob_abort` `{blobId,reason}` | 下载分块流与中止 |
| Hub → 手机 | `blob_stage_offer` `{reqId,hubId,direction,attachmentId,sha256,size,cipherSize,ticket,key,stagingEndpoint,name?,mime?}` | R2 暂存通知：`get` 下载密文用 `key` 解密，`put` 用 `key` 加密本地明文上传；密钥只来自该 HubLink 加密帧 |
| Hub → 手机 | `blob_stage_ack` | 最终暂存结果：`put` 上传后 Hub 回 `received` 才视为成功；失败则回退 HubLink 分块 |

## 3. 附件常量与降级边界

- 对齐 `core/chat_core/lib/src/hub_protocol.dart`：`kHubBlobChunkSize = 256 KiB`、`kHubBlobMaxChunkBytes = 256 KiB`。
- 对齐 `core/hub_core/lib/src/attachment/hub_blob_staging_frames.dart`：R2 暂存阈值 `4 MiB`、暂存上限 `90 MiB`；手机端上传/下载本地上限同为 `90 MiB`（超限直接明确报错，不分块空转）。
- 手机端已实现与 `HubBlobStagingCrypto` 兼容的 **R2 端侧 AES-256-GCM 分块容器（HUBBLOB1）**：
  - 容器：`HUBBLOB1` 魔数 + 帧序列；帧 `[4B 大端帧长][12B 随机 nonce][密文][16B MAC]`，帧长=12+密文+16；AAD=`hub-blob-staging-v1|<index>`；默认 256 KiB 分块，空明文也产出一帧；密钥 32 字节随机生成或来自 HubLink offer 帧。
  - 仅跨网（`relay`）且 ≥4 MiB 才主动发起 `blob_stage_request`（LAN 继续直接用链路分块）；90 MiB 以上直接报错终止。
  - `upload`：Hub 回 `blob_stage_offer(put)` → 手机读取本地明文 → 加密成 `HUBBLOB1` 密文 → 凭 ticket PUT 到 `stagingEndpoint`/ticket URL → 回 `ack(uploaded)` → 等 Hub 回 `ack(received)`（带附件 ID）才算成功；任一步失败/过期/禁用/超时则回 `ack` 明确状态并**回退 `blob_put_*` 分块**。
  - `download`：Hub 回 `blob_stage_offer(get)` → 手机 GET 密文 → 解密并校验 SHA-256/大小 → 写入沙箱缓存 → 回 `ack(stored)`；失败/禁用/超时**回退 `blob_get_*` 分块**；`too_large` 明确报错终止。
  - Hub 主动推送的 `get` offer 在已设置缓存目录时也会解密落缓存并回 `ack(stored)`；无对应待上传登记的 `put` offer 回 `ack(not_found)`，避免 Hub 侧 ticket 悬挂（TTL 兜底）。
  - 端侧密钥只出现在 HubLink 会话加密的 `blob_stage_offer` 帧中，绝不写入云端 HTTP 请求/日志；云端只接触 `HUBBLOB1` 密文。
- 附件缓存：默认上限 256 MiB / 64 项；下载、上传结果与暂存下载都会登记 LRU，超限淘汰最久未用文件并删除沙箱文件、通知 UI 清除本地映射；重构后 `cachedPath/downloadAttachment` 命中会刷新使用时间。
- Hub 附件仓 `blob_put` 协议帧本身不携带文件名/MIME；手机端发送消息时在 `file.name/contentType` 保留原始文件名/MIME（不使用 Hub `blob_put_ack` 返回的摘要式默认名覆盖）。

## 4. 需要 Hub / worker / server 侧补齐/保持的契约

1. **HubLink 客户端业务帧分派器**：Hub daemon 当前入站业务帧分派到 `HubTaskEngine` 与 `HubBlobTransferService`；仍需按 peer 来源（`profile.kind=='mobile'`）把聊天/主题/历史/确认帧映射到 `HubChatRuntime`/任务引擎：
   - `message` → `chat.message.send`（`senderId` 强制为握手后 peerId；接受并落库/广播 `kind`、`file`、`card/progress/meta/interaction/attachments` 字段；文件消息 `file {id,name,size,contentType,url:'hub://attachment/<id>'}` 应原样保存在 `HubMessage.file` 并随 `HubMessage.toJson()` 广播）；回 `message_ack`。
   - `history` → `chat.history.list`（支持 `before/afterSeq/limit`，回显 `topicId`；`messages` 使用 `HubMessage.toJson()`，含 `seq/from/file/card/progress/meta/confirm`）。
   - `topic_list/topic_create/read` → 对应 `HubRoom` 命令并回帧/广播。
   - `bot_confirm_response` → 映射到 `HubTaskEngine.resolveConfirmation`（按 `botId + confirmId`；若帧只带 `confirmId` 需 Hub 侧反查 `confirmations` 表），并广播 `message_update` 让客户端看到 `meta.confirm.status` 变更。
   - `bot_task_input` → 已完成：`HubClientFrameDispatcher` 识别 `{type,taskId,interactionId,answer,byId,reqId,id?}`（`interactionId` 兼容 `id` 回退），仅接受 ready 客户端链路（排除分身与 `purpose=task`），`resolvedBy/answeredBy` 强制取握手 `peerId`、忽略自报 `byId`；映射到 `HubTaskEngine.resolveInteraction`（先答者生效/幂等）。成功（或重复/过期）直接回 `interaction_resolved`；不存在/参数非法回 `hub_error`（`not_found`/`invalid_args`），不崩溃；回答后经 `task ownerTerminalId` 当前可用链路（LAN 优先/relay 兜底）转发执行端 `bot_task_input {taskId,interactionId,answer,byId}`，执行端 `runtime.deliverTaskInput` 唤醒等待中的能力。回答的待投递状态持久化在 `task_input_deliveries`（`status=pending/delivered/canceled` + `peerId/taskId/interactionId/answer/answeredBy/attempts`）：执行端离线或 `sendFrame` 失败保持 `pending`；`link.changed` peer 重连/就绪、`task.redispatch` 或定时 `sweepExpired` 扫描时自动按目标 peer 补偿重发并置 `delivered`，已投递/重复 flush 幂等不重发；任务终态/超时/取消清理 `pending` 为 `canceled` 且终态任务不再重发。交互卡创建/回答/过期（定时扫描或任务终态取消）写入/更新 `kind:interaction` 消息的 `interaction` 与 `meta.interactionId/interactionStatus`，并经 `message`/`message_update` 广播给所有 ready 客户端。
2. **客户端链路广播**：`HubLinkManager` 需向所有 ready 客户端广播 `message/message_update/topic_*/` 确认状态；`HubMessage.toJson()` 的 `progress`（`prog_<taskId>` / run 进度）、确认卡（`cf_<botId>_<confirmId>`，`meta.confirm/meta.confirmationId/meta.botId`）与交互卡（`int_<interactionId>`，`interaction.*`、`meta.interactionId/interactionStatus`）是手机端展示依据。
3. **附件路由与元数据**：`blob_put_*` / `blob_get_*` 已在 `HubBlobTransferService` 实现，需确保 Hub daemon 将这些帧路由到该服务并回发到发起 peer；`blob_stage_request` 由 `HubBlobStagingCoordinator` 处理并回 `offer/ack`（手机端已实现 get/put 端侧加密暂存，失败/禁用/非 relay 自动回退分块）。`HubRoomTaskProjector` 在任务产物/附件投影中若引用附件，应写入与上传消息一致的 `file` 字段（`name/contentType/size/url`）。
4. **握手 purpose / relay 鉴权**：Hub 入站当前固定 `purpose: 'lan'`；relay 仍依赖 `Authorization: Bearer ...` 或 `x-terminal-id + x-terminal-token` 且 Hub daemon 已 attach 同一 `hubId`。
5. **pairing 自动化**：手机端展示本机 `deviceId` / Ed25519 公钥 / `keyId` 供 Hub 侧配对；自动写 pin 不在本次范围。
6. **Host 迁移 epoch（手机端已配合实现）**：Hub 迁移后 `hub_hello` / `hub_ready` 附带可选 `epoch` 字段（`int >= 1`）；手机端已持久化 `lastSeenEpoch`（Asset Store 优先 + preferences 回退，与 `hubId` 绑定），收到更低 epoch 以 `untrusted_peer` 拒绝并提示回退攻击；首次记录；更高 epoch 更新本地记录并提示主终端已迁移/epoch 更新（非阻断）；同一次握手 hello/ready epoch 不一致拒绝。Hub 切换新身份密钥后旧 pin 握手以 `untrusted_peer` 失败并进入 `pin_mismatch`，不再自动重连/静默信任；UI 提示「主终端可能已更换，需要重新配对或确认新公钥」，用户可确认候选新公钥（完整公钥或指纹前 8 位确认码）或重新配对，确认前保留旧配置备份、可取消/恢复旧公钥。`epoch` 仍不纳入签名 transcript，保持与 Hub 侧既有握手兼容；Hub 侧无需改字段即可兼容（未上报 epoch 时手机端按缺省处理）。

## 5. 验证结果

- `devecocli check arkts`（本次改动及新增 `.ets`，含测试共 10 个文件）：**No errors found in 10 file(s)**（warnings 为 `cryptoFramework`/文件 API「may throw exceptions」提示及既有网络权限提示）。
- `devecocli build --product default --modules entry@default --build-mode debug`：**BUILD SUCCESSFUL**（exitCode=0，HAP 已重新打包并签名）。
  - 构建告警：`createSign`/文件 API 等系统能力提示；未做明文降级。
- 当前环境 `devecocli device list` 无连接设备/模拟器，Hypium 用例未在设备执行；需在 DevEco 或真机/模拟器运行验证 Asset epoch 读写、握手 epoch/重 pin 与 UI 流程。
- 纯逻辑测试：
  - 既有 `entry/src/test/HubProtocol.test.ets`、`entry/src/test/HubAttachmentAndCards.test.ets`；
  - 新增 `entry/src/test/HubStagingAndCache.test.ets`（`HUBBLOB1` 魔数/帧头/`cipherSizeFor`/AAD、帧编码与多帧容器解析、坏魔数/截断/空容器错误、暂存 URL 解析、错误→状态映射、`blob_stage_ack` 附件字段、缓存 LRU/条目上限/触摸纯函数、交互卡投影/选项归一化/状态与过期判定）；
  - 新增 `entry/src/test/HubClientCacheAndResponse.test.ets`（缓存消息白名单剥离/URL 去参、主题与消息数量及字节上限裁剪、序列化/反序列化往返、schema/hubId 不匹配/损坏 JSON/坏 topicMessages 恢复、TTL 判定、`interaction_resolved` 投影状态/答案/answeredBy 与 `hub_error` 文案映射），已与既有用例一并挂入 `entry/src/test/List.test.ets`；均通过 `devecocli check arkts`。
  - 新增 `entry/src/test/HubEpochVersion.test.ets`（epoch 缺省/非法/首次/相同/增大/低于本地已见拒绝及 hello/ready 不一致、协议版本缺失/非正整数/合法解析），已挂入 `entry/src/test/List.test.ets`。
  - 当前环境无连接设备/模拟器（`devecocli device list` 返回 `No active devices`），devecocli 也无单测执行子命令，因此 Hypium 用例未在本机执行；需在 DevEco 或真机/模拟器运行（实际 AES-GCM 加解密、fileIo 缓存读写需在设备/模拟器上验证）。
- 端到端：未连接真实 Hub/worker，附件暂存上传/下载、交互回答与确认卡状态更新依赖第 4 节 Hub 侧分派/广播契约；离线缓存文件 IO 与重连刷新需在真机/模拟器上做端到端验证。

## 6. 遗留问题

- Asset/Keystore：已接入 `@kit.AssetStoreKit` 真实 API；旧 preferences 数据保留用于兼容/回退读取（未强制删除），迁移标记 `hubIdentityAssetMigrated=1` 防止重复迁移；Asset 服务异常时显式回退 preferences（`HubKeyStore.availability()` 可诊断），需在目标机型验证 Asset 可用性；`hubPublicKey` 等公开 pin 配置仍在 preferences。
- Hub 侧 `HubClientFrameDispatcher` 已处理手机端 `bot_task_input`（映射 `HubTaskEngine.resolveInteraction`、回 `interaction_resolved`、广播 `message_update`、转发执行端）；手机端已消费 `interaction_resolved`/`hub_error` 直接回包并带 20s 超时回滚/重试。Hub 侧所有业务 `hub_error`（`invalid_args/not_found/bad_frame` 与未知帧）已回显请求关联字段 `reqId/id/interactionId/taskId`（有则带），`HubClient` 优先按 `reqId` 精确回滚/提示，缺省时才回退最近待处理请求；未知帧仅对非附件/任务/握手类帧报 `bad_frame`，不打断连接。
- 离线缓存写入当前在 UI 线程同步执行（按 300ms 防抖、快照上限 2 MiB），大消息量时仍可能造成短时卡顿；缓存只覆盖当前进程内见过的主题消息，首次离线冷启动未缓存过的主题不可见；跨重启附件沙箱缓存与离线消息缓存未做关联清理。
- 暂存上传/下载目前将明文/密文整体读入内存（上限 90 MiB），超大文件内存占用较高；后续可改为按 `HUBBLOB1` 帧流式加解密与分块 HTTP 上传/下载。暂存 HTTP 失败回退分块可能触发 Hub 侧一次 ticket 清理（TTL 兜底）。
- 交互卡多选当前以逗号拼接所选 option id 作为 `answer` 提交；若 worker 适配器要求其它格式需与 Hub/worker 对齐。
- 附件缓存淘汰只在本次进程内维护 LRU 元数据，重启后旧 `hub_dl_*`/`hub_up_*` 文件不自动纳入统计；缓存目录仍由系统清理兜底。
- 历史补拉/分页为尽力而为：依赖 Hub 回显 `topicId` 与 `afterSeq/before` 语义，且以当前活跃主题为粒度记录 `latestSeq`；切换主题会重置补拉游标。
- 确认卡/交互卡提交后等待 Hub `message_update` 的状态更新，无本地超时回滚；断线时需重新连接/重新拉取历史获取最终状态。
- 构建时出现 `createSign` 等系统能力告警，需在目标机型验证 Ed25519 实际可用性。
- 重 pin 的「确认码/配对码」当前为本地确认码（候选新公钥指纹前 8 位），用于防止误确认；Hub 侧尚无一次性配对码签发/校验协议，真正自动配对仍依赖用户在 Hub 侧信任新设备，后续如 Hub 增加 pairing code 需对接。重 pin 流程依赖 Hub hello 上报候选 `hubKey`（已实现）；`hub_ready` 仅在 hubId 不一致时补充候选 hubId，不携带 hubKey。
- `lastSeenEpoch` 防篡改优先依赖 Asset Store；Asset 不可用回退 preferences 时（`HubKeyStore.availability()=preferences-fallback`）本地偏好仍可能被直接改写，需在目标机型验证 Asset 可用性。不同 Hub ID 之间 epoch 独立；删除/更换 Hub ID 会重置本地 epoch 记录。
- epoch 迁移提示为非阻断通知；若 Hub 迁移后数据库/消息序号重置，消息补拉与离线缓存仍按现有 `hubId`/seq 语义处理，需要结合迁移包实际内容在真机验证。

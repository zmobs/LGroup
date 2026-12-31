# Hub Host 迁移 / 交接设计草案（P5 后续）

> 状态：设计草案（2026-12-31），对应 `primary-hub-design.md` §9.2 末条、§11 P5、§13.1 第 1 项。
> 已按本草案落地 H0/H1 最小闭环（`core/hub_core`）：离线加密迁移包导出/导入/校验、epoch+1 与新身份密钥、旧 Hub 只读交接与拒写；客户端/worker 的 epoch 持久化与重 pin 引导仍待配合（见 §3.4 与 §7）。

## 1. 目标与边界

目标：同一账号下把主终端 Hub 从旧桌面主机 A 迁到新桌面主机 B，保留对话/主题/任务/名册/信任/附件，
并让分身、手机、其他客户端安全地切到新主机、旧主机不再具备权威。

非目标：多 Hub 同时在线、跨账号迁 Hub、把 Host 迁到手机/云端。在线判定仍只看"设备是否连上当前 Hub"。

## 2. 现有可复用资产（代码依据）

- Hub 身份：`hub_meta` 的 `hub_id / primary_terminal_id / epoch / created_at`（`HubDatabase.ensureIdentity`，`HubPaths`）；`HubDaemon.status()` 已暴露 `hubId / primaryTerminalId / epoch / hubKey / hubKeyId`。
- 设备密钥：`hub/identity.json`（`HubKeyStore`，Ed25519/X25519 种子）；`HubPeerStore`（`trusted_peers` pin）；`HubDeviceStore`（`devices` 名册）。
- 数据：`hub.db`（`HubPaths.databaseFile`，含 `messages/topics/runs/run_steps/tasks/task_events/confirmations/attachments/...` schema v4）；
  附件字节 `hub/attachments/<sha[0:2]>/<sha256>`（`HubAttachmentStore`）；模型配置 `hub/llm.json`；备份密钥 `hub/backup.key.json`。
- 客户端 pin：手机 `mobile/entry/src/main/ets/hub/HubClient.ets`（preferences：`hubId/hubPublicKey/hubKeyId/hubLanHost/hubRelayUrl`）；
  worker `lg-agent-worker/agent/lib/src/cli.dart`（`dobuilder-agent hub pair` → `<实例>/hub/pin.json`，`HubLinkPin`）；
  桌面 UI 走本机回环控制端点（`HubProcessLauncher`），依赖本机 Hub，不是跨机 pin 客户端。
- 云端：`lg-server/src/hub_relay.ts`（`RelayHub` DO 按 `hubId` 路由，`hubSocket` 与 `peerSockets`）；`hub_backup.ts`（`hub_backup_items` 按 `hub_id` 归属 `owner_actor`，pull 按游标分页并可按 entity/category 过滤，迁移 0058 将 db/附件配额分类）；`hub_blobs.ts`（`hub_blob_tickets` 按 `hub_id` + `owner_actor`）；`hub_pairing.ts`（`hub_pairing_hubs` 按 `hub_id` 绑定 `owner_actor`）。
- 备份/恢复：`HubBackupService.verify/restore`（`monotonic_rev`，可写入指定 `targetPath`）可作迁移时的逻辑行校验参考，但不是整库快照工具。

## 3. 设计草案

### 3.1 交接语义：epoch+1 + 单权威

- 同一逻辑 Hub 保留 **同一个 `hub_id`**（避免云端路由/备份归属/配对归属与客户端缓存命名空间全部失效）；`hub_meta.epoch` 从 N 升到 **N+1**，`hub_meta.primary_terminal_id` 写为新主机终端 ID。
- 新主机上线后为唯一权威；旧主机必须停止 daemon、断开 relay、拒绝/拒绝服务，且不得再写 `hub.db`。
- 协议增量（待实现）：`hub_hello` / `hub_ready` 增加 `epoch`；客户端记录 `lastSeenEpoch`，收到更高 epoch 进入"重新信任/更新端点"流程；收到更低 epoch 或同 epoch 的不同 hubKey 一律拒绝（防旧主机抢回权威）。
- 旧主机降级：交接确认后旧主机 `hub.enabled=false` 或仅保留本地归档副本可读；不得自动重新连 relay（否则 `RelayHub` 同一 `hubId` 两个 hubSocket 会冲突）。

### 3.2 快照转移（hub.db + attachments）

- 流程：用户在旧主机发起"迁移"（新主机在线可达或通过加密介质），旧主机进入只读/维护态（停止接收写、等待 in-flight 任务收敛或标记为待核对）。
- 传输方式二选一（首期建议离线加密包，少依赖云端）：
  1. **离线包（建议）**：旧主机 `hub.db` 使用 SQLite backup API/停库拷贝得到一致快照（连同 `-wal` 处理），与 `attachments/` 打包；用用户口令（PBKDF2/AES-256-GCM，可复用 `HubBackupCrypto` 原语）加密为迁移包；新主机解密导入到 `<数据目录>/hub/` 并执行 `HubDatabase.open` 迁移校验。
  2. 在线直传（备选，后续）：经新主机临时 relay/局域通道分块传输，复用 `HubBlobStagingCrypto` 分块容器思路。
- 必须一起迁移：`hub.db` + `attachments/` 字节 + `hub/backup.key.json`（继续能解密云端备份）+ `hub/llm.json`（或让用户在新机重填）。
- 速算：`attachments` 表已含 `sha256/local_path/state`；导入后跑一致性校验（每个 `local` 行对应文件存在且 sha256/size 匹配，`HubAttachmentStore` 可加只读校验命令）。
- 导入后核对未终态 `runs/tasks`：按 `primary-terminal-id` 变化标记待核对；peer 重连后按 `taskId` 重发/超时收敛（复用 `HubTaskEngine.redispatchPeer` / `sweepExpired`）。

### 3.3 身份 / 密钥 / 信任 / 名册

- 决策点：新主机是否复用旧 `identity.json`？
  - **建议默认不复用私钥**：新主机生成新 Ed25519/X25519（`HubKeyStore.loadOrCreate`），`hub_id` 沿用、`hub_meta.primary_terminal_id` 更新、`epoch+1`。这样私钥不跨机扩散；代价是客户端与 peer 必须重新 pin 新 Hub 公钥（见 3.4）。
  - 备选（高便利、低安全）：用加密迁移包携带 `identity.json` 到新机，客户端 pin 不变、只需更新端点；仅作为显式勾选项并提示"设备私钥已复制"。
- `trusted_peers` 与 `devices` 随 `hub.db` 迁移（信任关系针对 peer 自身公钥，与 Hub 密钥无关）。新 Hub 首次握手仍校验本地 pin。
  - 若选择了新 Hub 密钥：所有 peer 只需更新"Hub 侧 pin"（客户端保存的 `hubPublicKey`），peer 侧设备密钥不变。
- `hub_meta.hub_id` 不变时，`hub_pairing_hubs` / `hub_backup_items.owner_actor` / `hub_blob_tickets.owner_actor` 的账号归属仍匹配（同一账号/终端凭据），无需清空云端旧数据；建议旧备份数据保留、新主机继续增量。

### 3.4 客户端重连与 peer 重 pin

- 桌面 UI：新机本地 `HubProcessLauncher` 直接拉起新 Hub（本机回环），无跨机 pin；启动后读取新 `hubId/key/epoch`。
- 手机（`HubClient.ets`）：迁移后需更新 `hubLanHost/hubRelayUrl/hubPublicKey/hubKeyId`，并校验 `hub_hello.hubId` 与 pin 一致、`hubPublicKey` 与新 pin 一致（已有逻辑 `HubHandshake.ets`）、`hub_ready.epoch`。
  - 交互：若 Hub 公钥变化，客户端首次握手失败文案应为"主终端已更换，请重新配对/确认新公钥"，不能静默信任；pin 更新走配对码或手动输入新公钥指纹。
  - `HubClientCache.ets` 按 `hubId` 命名空间隔离：`hubId` 不变则旧只读缓存可继续展示（TTL 仍生效）；如改变 `hubId`（不推荐）应清旧缓存。
- 分身 worker：`hub/pin.json`（`hubId/hubKey/hubKeyId`）由 `dobuilder-agent hub pair` 重写；安装/升级脚本已有透传基础。重连后按 `HubLinkSession.forPeer` 重新握手，任务账本保留（按 `taskId` 去重）。
- 云端 relay：新 Hub 用同一 `hubId` 出站连 `/api/hub/relay`（`RelayHub` 按 `hubId` 路由）；旧 Hub 必须先断 relay 并下线。
- 多客户端一致：Hub 广播 `peers.updated/link.changed`；客户端诊断快照中展示 `epoch`。

### 3.5 回滚与失败处理

| 阶段 | 失败/中断 | 处理 |
| --- | --- | --- |
| 生成快照/迁移包 | 旧库不一致、附件缺失 | 终止迁移，旧主机保持权威可用；报告缺失 sha256 列表 |
| 新主机导入 | schema 版本更高/损坏 | 拒绝启动，保留旧库备份（`HubDatabase.open` 已有 `schema_too_new/migration_failed`）；清理半成品目录 |
| 新主机上线 | 客户端未完成重 pin | 旧主机仍处维护只读，不自动恢复写；提供"取消交接"入口 |
| 切换后 | 新主机故障 | 回滚 = 在旧主机用迁移前快照恢复（若旧机数据未被新机写回）并在旧机 `epoch` 保持原值或再 +1 明确权威；**不支持新旧双写/双向合并** |
| 交接超时 | 长时间只读 | 超时自动取消（可配置），恢复旧主机；已在新机落库的数据废弃 |

- 回滚硬原则：任一时刻只有一台主机对外宣称权威；不接受"两台都能收消息"。

## 4. 实施分期（后续排期）

- **H0 协议与数据准备**（待实现）：`hub_hello/hub_ready` 增加 `epoch`；`HubDaemon` 增加迁移只读模式/停机切换命令；`HubBackupService` 思路的迁移包导出/导入工具（`lgroup-hub migrate export/import/verify`）。
- **H1 离线包迁移 + 手工 pin**：导出加密包 → 新机导入/校验 → 新密钥（默认）→ 手机/worker 重新 `hub pair` → 旧机下线。
- **H2 云端协作**：可选在线直传；relay 侧旧连接主动踢下线；客户端"新 Hub 公钥确认"引导 UI（桌面设置页 + 手机配对页）。
- **H3 自动化**：按账号可信设备列表一键迁移、进度与失败回滚 UI。

## 5. 验收清单（未来实现时）

- [ ] 迁移前后 `hub_id` 一致、`epoch` 严格 +1、`primary_terminal_id` 为新终端；旧机不再连 relay/不接受写。
- [ ] 消息 `local_seq`、`messages.id`、`topics`、`tasks/runs`、`confirmations` 完整保留；分页/补拉游标不跳变。
- [ ] `attachments` 每条 `state=local` 的文件存在且 sha256/size 一致；历史消息附件可预览/下载。
- [ ] 未终态任务在 peer 重连后按 `taskId` 重发且仅执行一次；超期正常收敛。
- [ ] 新机新密钥时，旧 pin 客户端被明确拒绝并引导重 pin；重 pin 后手机/分身/CLI 正常收发与附件。
- [ ] 迁移包口令错误/篡改、附件缺失、schema 过新、磁盘中断均能安全失败且不破坏旧机。
- [ ] 云备份在新机继续增量（`hub_id` 归属匹配）；`backup.key.json` 迁入后可解旧备份。
- [ ] 回滚路径实测：新机故障后按迁移前快照恢复旧机，无双向数据合并。

## 6. 风险与待办

- 风险：`epoch` 目前仅存 `hub_meta` 并出现在 `status()`，握手未携带，存在旧客户端/旧 Hub 绕过风险，H0 必须先补协议。
  - 已落地（`core/hub_core`）：`HubHandshake` 在 `hub_hello` / `hub_ready` 附带 `epoch`；Peer 侧 `lastSeenEpoch` 拒绝更低 epoch（`untrusted_peer`），握手完成可读 `remoteEpoch`。为兼容既有手机/worker 握手，`epoch` 暂未写入签名 transcript，客户端持久化 `lastSeenEpoch` 与重 pin UI 待后续接入。
- 风险：手机/worker 需重新配对，用户体验成本高；且依赖云端配对码会合（`hub_pairing.ts`）或离线指纹确认。
- 风险：SQLite WAL 下拷贝 `hub.db` 必须先停库或改用 backup API，直接复制文件可能丢最近事务。
- 待办：确认"是否允许复用 `identity.json`"的产品安全边界；定义迁移包格式版本与密钥派生；给 `HubAttachmentStore` 加只读一致性校验命令。

## 7. 已实现接口（H0/H1 最小闭环）

- 迁移包：`LGHUBMIG1` 二进制信封（`magic || headerLen(u32 BE) || headerJson || ciphertext`）；头部含 `format/formatVersion/hubVersion/schemaVersion/hubId/epoch/primaryTerminalId/identityIncluded/salt/iterations/cipher/manifest(sha256)/ciphertextSha256`。文件内容用用户口令 PBKDF2-HMAC-SHA256(120000) 派生密钥 + AES-256-GCM（AAD 绑定 `hubId/epoch/formatVersion`）加密，明文/密钥不落盘。载荷含 `hub.db`（`VACUUM INTO` 一致快照）、`attachments/<sha[:2]>/<sha>`、`backup.key.json`、`llm.json`，默认不含 `identity.json`（可选 `--include-identity`）。
- 导出：控制命令 `hub.host.export {filePath, passphrase, includeIdentity?}`；CLI `lgroup-hub host export <file> --passphrase PASS [--include-identity]`。导出前校验 `attachments state=local` 文件存在且 sha256/size 一致，失败终止并报告缺失/损坏。
- 导入：控制命令 `hub.host.import {filePath, passphrase, dataDir?, force?, primaryTerminalId?, reuseIdentity?}`；CLI `lgroup-hub host import <file> --passphrase PASS [--data-dir DIR] [--force] [--primary-terminal-id ID] [--reuse-identity]`。校验格式/版本/口令/清单摘要；在临时目录打开 `hub.db` 执行 schema 校验与迁移、`epoch+1`、写入新 `primary_terminal_id`（缺省生成新终端 ID）并清除 `handoff_*` 标记；目标已有 `hub.db` 默认 `target_exists` 拒绝，`--force` 先备份为 `hub.db.bak.<ts>` 再覆盖；默认生成新 `identity.json`（旧身份不扩散），`--reuse-identity` 才复用包内旧身份。导入后再次打开校验 schema/hub_meta。
- 校验：控制命令 `hub.host.verify {filePath, passphrase?}`；CLI `lgroup-hub host verify <file> [--passphrase PASS]`。
- 旧机只读交接：控制命令 `hub.host.handoff {migratedTo?, note?}` / `hub.host.handoff.cancel`；CLI `lgroup-hub host handoff [--migrated-to TEXT] [--note TEXT] [--stop]` / `host handoff-cancel`。持久化 `hub_meta.handoff_state=readonly`，断 relay/LAN 入站/发现与现有链路，拒绝除只读查询外的所有命令（`handoff_readonly`, HTTP 423），重启仍保持只读且不自动重开传输；`hub.status` 增加 `handoff` 区块。取消仅清标记，传输恢复需重启 daemon。
- 客户端/worker 配合（遗留）：手机/worker 需持久化 `lastSeenEpoch`（握手已可读取 `remoteEpoch`）、更新 `hubPublicKey/hubKeyId` 重 pin 引导与端点；新 Hub 公钥变化时握手返回 `untrusted_peer` 并提示"主终端可能已更换，请重新配对/确认新公钥"。

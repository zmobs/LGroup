# Hub 附件加密备份方案（P5 后续）

> 状态：方案稿（2026-12-31），对应 `primary-hub-design.md` §5.2 第 8 条、§7.6、§13.2 第 4 项。
> 结论先行：**建议作为可选项（默认关闭）后续立项，不进入首期**；不复用现有 D1 行式备份通道存字节，
> 新增独立附件备份通道；默认关闭、内容寻址增量、端侧加密、配额/TTL 可配。

## 1. 现状盘点（代码依据）

| 部件 | 位置 | 现状 |
| --- | --- | --- |
| 附件仓 | `HubAttachmentStore`（`hub_core/lib/src/attachment/hub_attachment_store.dart`） | 内容寻址 `<hub>/attachments/<sha[0:2]>/<sha256>`；`attachments` 表索引（`sha256/size/mime/name/local_path/state/source/created_at/last_used_at`）；去重幂等 |
| 行式加密备份 | `HubBackupService`（`backup/hub_backup_service.dart`）、`HubBackupCrypto` | 扫所有表逻辑行，AES-256-GCM 逐行加密写 `backup_outbox`，推 `POST /api/hub/backup/push`；云端 `lg-server/src/hub_backup.ts` 存 D1 `hub_backup_items`（默认 TTL 30 天、单 Hub 20000 条 / 64 MiB、单批 500）。**不含附件字节** |
| 备份密钥 | `HubBackupKeyStore`（`backup/hub_backup_crypto.dart`） | `hub/backup.key.json`，支持 `file/dpapi/passphrase`；`keyId` 仅诊断指纹 |
| R2 临时投递 | `HubBlobStagingClient`（`attachment/hub_blob_staging.dart`）、`lg-server/src/hub_blobs.ts` | `hub-blobs/<hubId>/<ticketId>`，一次性 ticket、TTL 24h、默认阈值 4 MiB、上限约 90 MiB；`HUBBLOB1` 分块 AES-256-GCM；**是投递缓存，不是备份** |
| 远端存储 | `lg-server` 已有 R2 `FILES` 桶（hub_blobs.ts 使用） | 可用于独立备份前缀，但当前无附件备份端点/配额 |

关键事实：`HubBackupService._scanRows` 会备份 `attachments` 表的索引行，但字节在文件系统，**不随 `hub.db` 备份**。
因此只恢复 `hub.db` 时会出现"索引在、字节缺失"：`HubAttachmentStore.fileOf` 返回 null，读取报
`not_found`（"附件字节已丢失"）。这是本方案要解决的核心问题。

## 2. 方案设计

### 2.1 定位与关系

- **与现有 `hub_backup` 的关系**：附件字节**不塞进** D1 `hub_backup_items`（配额 64 MiB/Hub、逐行 JSON/base64
  不适合大文件）。复用同一套密钥保管思路与端侧 AEAD 原语（`HubBackupCrypto` 的 AES-256-GCM /
  `HubBackupKeyStore`），但新增独立清单与 R2 对象通道。`hub.db` 行式备份保持原样（继续包含
  `attachments` 索引行），并记录附件清单版本/游标便于恢复时对齐。
- **与 R2 blob staging 的关系**：staging 是"短期一次性投递"，对象消费即删、TTL 24h，**不适合备份**；
  附件备份使用独立前缀与独立生命周期，不复用 `hub_blob_tickets` / `hub_blobs/stage` 路由，
  避免把备份对象误当一次性投递清理。可复用 `HUBBLOB1` 分块容器格式作为大对象密文的编码方式。

### 2.2 增量与去重

- 内容寻址天然增量：按 `sha256` 判定；只对"已上传清单（本地 `backup_state` 记录）中不存在、且
  `attachments.state='local'` 且文件存在且校验通过"的对象上传。
- 上传清单：建议新增本地表（schema v5）`attachment_backup_outbox` 或复用 `backup_state` 存
  `attachment_manifest`（`sha256 → size/mime/name/key_id/uploaded_at/remote_key`）与游标；每项包含
  `sha256、size、cipher_size、alg、key_id、uploaded_at`。
- 删除语义：附件默认只增不删；若用户清理本地附件/索引，备份侧可选标记墓碑或保留到 TTL 到期
  （首期建议保留，恢复后按索引可见性过滤，不做"删除传播"）。
- 大文件分块加密（建议沿用 `HUBBLOB1` 分块格式，分块 256 KiB，AAD 绑定序号；或每文件独立随机密钥）。

### 2.3 端侧加密与密钥管理

- 端侧加密，云端只存密文：明文与密钥不出主终端。
- 密钥方案二选一：
  1. **复用现有备份主密钥**（`hub/backup.key.json` + `HubBackupKeyStore`）：对每个附件用
     `HKDF(masterKey, salt=sha256)` 派生独立内容密钥（或每文件随机 DEK 再用主密钥包裹），保证同一
     `sha256` 密钥确定、去重可校验。**建议**，减少密钥数量；恢复时必须同时拿到 `hub.db` 备份与
     同一 `backup.key.json`（或其口令/DPAPI 用户上下文）。
  2. 独立附件备份密钥文件（`hub/attachment_backup.key.json`）：隔离度更高，但用户需多保管一份密钥。
- 密钥丢失/口令错误 = 附件无法解密；需在开启时明确告知并引导用户导出/记住口令。
- 云端不接触密钥，只按 `hubId` 归属（参考 `hub_backup.ts` 的 `owner_actor` 绑定）鉴权。

### 2.4 云端接口与配额 / TTL

- 建议在 `lg-server` 新增独立模块（如 `hub_attachment_backup.ts`），复用 `authenticateRelay`：
  - `POST /api/hub/attachments/backup/put`：签发或携带短时上传（或直接 PUT 密文），带 `hubId、
    sha256、size、cipherSize、keyId、alg`，按 `(hub_id, sha256)` 幂等 upsert（已存在且大小一致则跳过）。
  - `POST /api/hub/attachments/backup/list`：返回已上传 `sha256` 清单/游标，供增量核对。
  - `POST /api/hub/attachments/backup/get`：按 `sha256` 下载密文（恢复用，分块/流式）。
  - `POST /api/hub/attachments/backup/delete`（可选，用户主动清理）。
- 存储：R2 `FILES` 桶新前缀（如 `hub-attachment-backups/<hubId>/<sha[0:2]>/<sha256>`），对象元数据
  记 `hubId/sha256/size/cipherSize/keyId/expiresAt`。
- 配额 / TTL（**默认值建议可配，立项时压测定稿**，不要写死）：
  - 默认关闭；开启需用户确认配额提示。
  - 单 Hub 总量/对象数上限（例如按账号套餐配置），超限返回 `quota_exceeded` 并停止上传、保留本地 outbox/清单；
  - TTL 默认与行备份同口径（`hub_backup.ts` 默认 30 天）或更长，可配；到期由 Worker scheduled
    清理（参考 `purgeExpiredHubBackups` / `purgeExpiredHubBlobs` 模式）；建议备份对象 TTL 长于 staging，避免换机前被清空。
  - 单文件大小上限沿用/显式配置，超限明确报错不空转。

### 2.5 恢复流程

1. 新主机/空 Hub 完成初始化（schema 版本匹配），并放入同一 `backup.key.json`（或输入口令）。
2. 先恢复 `hub.db`（现有 `HubBackupService.restore` / `lgroup-hub backup restore`，`monotonic_rev`），
   得到 `attachments` 索引行。
3. 拉取附件备份清单，对索引中 `state='local'` 的每个 `sha256` 检查本地文件：缺失则下载密文 →
   解密 → 校验 sha256 与 size → 原子写入 `attachments/<sha[0:2]>/<sha256>`（`HubAttachmentStore` 的
   `.tmp` + rename 路径）。
4. 汇总报告：恢复/缺失/失败（密钥错误、密文篡改、配额或 TTL 已清）列表；缺失项在界面标明
   "附件不可恢复"，不静默伪造文件。
5. 恢复期间不参与在线读路径；完成后 `HubAttachmentStore` 一致性校验通过。

## 3. 与现有代码的落点（未来实现）

- `hub_core`: 新增 `attachment/hub_attachment_backup_service.dart`（清单/增量/加密/上传/恢复协调）、
  复用 `HubBackupCrypto`（或抽公共 AEAD/key store）；`schema.dart` v5 清单表；`hub_cli.dart` 增加
  `attachment-backup <status|run|restore|verify>`；`HubDaemon` 仅在显式开启时装配（与 `enableBackup` 同模式，默认不创建）。
- `lg-server`: 新增 `hub_attachment_backup.ts` + 路由注册 + scheduled 清理 + 对应 D1 迁移（如需对象清单表；
  若仅靠 R2 list+metadata 可减少 D1 依赖，但 `list` 成本需评估）。
- `desktop`: 设置页/配对页增加开关、配额与恢复入口；诊断 `status.json` 增加 `attachmentBackup` 区块
  （enabled/pending/uploadedBytes/lastAckAt/error，不含密钥）。

## 4. 验收与风险

验收（未来实现时）：

- [ ] 默认关闭时零副作用（不产生 outbox 行、不建密钥、不发起请求）。
- [ ] 重复/重启/部分失败后重试不重复上传同 `sha256`；清单幂等。
- [ ] 上传密文可在云端被校验为密文；云端无明文/密钥；错误密钥或篡改密文解密失败并明确报告。
- [ ] 恢复后每条 `attachments.state='local'` 的文件存在且 sha256/size 一致，历史消息附件可读。
- [ ] 配额、TTL、过期清理、归属越权（不同账号/terminal）均返回明确错误且不影响在线路径。
- [ ] 撤销/关闭备份后行为明确（停止上传；已上传数据的保留/删除策略符合用户选择）。

风险：

- 配额/TTL 与 R2/Worker 成本需实测；大文件上传/下载建议流式分块，避免整文件入内存（现有 staging 也有同类遗留）。
- `hub.db` 与 `backup.key.json` 必须同时可恢复；丢失密钥等于附件不可恢复，需要产品流程保障。
- 附件只增不删会占用长期配额；删除传播与多设备一致性复杂度高，首期不做。
- 恢复顺序与 schema 迁移耦合：目标库版本过新/过旧时的处理需与现有 `HubBackupService.restore` 校验口径一致。

待办：确认密钥复用策略（主备份密钥 vs 独立密钥）；定稿云端前缀/配额/TTL 默认值；评估 D1 清单表 vs R2 list；
在 `HubAttachmentStore` 补只读一致性校验命令供迁移与恢复共用。

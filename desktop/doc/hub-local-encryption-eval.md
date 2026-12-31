# Hub 本地静态加密评估（P5 后续）

> 状态：评估稿（2026-12-31），对应 `primary-hub-design.md` §9.1 / §13.2 第 1 项。
> 结论先行：**不推荐把 `hub.db` 整体改为应用层加密（含 SQLCipher 全库加密）作为当前必做项**；
> 建议先做低成本基线加固，把"全库加密"保留为可选的后续阶段，并以明确威胁模型作为触发条件。

## 1. 现状盘点（代码依据）

| 数据 | 位置 / 类 | 当前保护 |
| --- | --- | --- |
| 对话、主题、名册、任务、确认、附件索引 | `HubPaths.databaseFile` → `<数据目录>/hub/hub.db`，`HubDatabase.open`（`lib/src/storage/hub_database.dart`） | SQLite 明文；`journal_mode=WAL`、`synchronous=NORMAL`；仅依赖 OS 账户 ACL |
| 附件字节 | `HubPaths.attachmentsDirectory` → `hub/attachments/<sha[0:2]>/<sha256>`（`HubAttachmentStore`） | 明文文件；内容寻址 |
| Hub 设备密钥 | `hub/identity.json`（`HubKeyStore`，Ed25519/X25519 种子 base64） | 非 Windows `chmod 600`；Windows 仅依赖 ACL |
| 模型配置/API Key | `hub/llm.json`（`HubPaths.llmConfigFile`） | 非 Windows 0600；不进 `hub.db` |
| 加密备份密钥 | `hub/backup.key.json`（`HubBackupKeyStore`） | 已有 `file / dpapi / passphrase` 三种保护，**可作为其他数据密钥保护的现成范式** |
| 云端备份 | `HubBackupService` → `lg-server/src/hub_backup.ts`（D1 `hub_backup_items`） | 行级 AES-256-GCM 密文（`HubBackupCrypto`），云端只见密文 |
| 跨网投递 | `HubBlobStagingClient` → R2 `hub-blobs/<hubId>/<ticketId>` | 端侧 `HUBBLOB1` AES-256-GCM 密文，一次性 ticket |
| 客户端只读缓存 | `<数据目录>/hub_client_cache/`（`HubClientCacheStore`）/ 手机 `HubClientCache.ets` | **明文缓存消息正文**，TTL 7 天，按 hubId 隔离 |

关键事实：

- 当前 `hub.db` **没有** FTS/全文检索表或虚拟表（`schema.dart` v1–v4 仅普通表与 B-tree 索引）。检索如果未来做，需另建索引。
- `HubBackupService._scanRows` 会遍历 `sqlite_master` 所有表做逻辑行加密；本地 `hub.db` 本身仍是明文。
- 云端两处存储（relay 只转发不落库；blob staging 与 backup 都是端侧密文）**不暴露明文**。
- 因此本地静态加密的真实收益主要针对"设备/磁盘被拿走但 OS 账户未登录"这一类威胁；对已登录会话中的恶意进程、屏幕读取、客户端明文缓存无效。

## 2. 威胁模型

| 威胁 | 现有保护是否足够 | 说明 |
| --- | --- | --- |
| 笔记本/磁盘丢失、关机后被拆盘读取 | 取决于是否开启系统全盘加密（BitLocker/FileVault/LUKS）；未开启时不足 | 这是全库应用层加密最主要的价值点 |
| 云端/中继/备份提供方窥探 | 足够 | relay 不落库（`hub_relay.ts`），blob/backup 均端侧加密 |
| 同机其他 OS 用户读取数据目录 | 部分足够（ACL/0600） | Windows 需确认数据目录 ACL 只授予当前用户 |
| 应用内日志/诊断泄露 | 设计上已有日志脱敏，`status.json` 不含正文 | 需保持 |
| 客户端只读缓存被他人拿到 | **不足** | `hub_client_cache/` 与手机缓存是明文副本，全库加密不解决 |
| 已登录用户会话内的恶意程序/root/管理员 | 应用层加密基本无效 | 密钥在同一用户上下文可被读取 |
| 换机/备份文件被拷贝 | 备份默认关闭且已加密；本地备份拷贝仍明文 | 依赖备份密钥与目录 ACL |

## 3. 方案对比

### 3.1 方案 A：保持明文 SQLite + 基线加固（推荐，当前阶段）

- 数据继续保持 SQLite 明文，依赖 OS ACL +（建议开启的）系统全盘加密；把已成熟的 `HubBackupKeyStore` 保护方式扩展到 `identity.json` / `llm.json`。
- 优点：零查询/写入改造；无迁移风险；未来 FTS5、增量备份、`HubBackupService` 逐行哈希扫描都不受影响；性能最优。
- 缺点：未开 FDE 的失窃磁盘可直接读出正文。

### 3.2 方案 B：字段级/选择性应用层加密（部分推荐，可选）

- 仅对少量高敏字段（如 `hub_memory.text`、`hub_bots.system_prompt`、`tasks.script/args_json`、`topic_handoffs.context_json` 等）在 DAO 层加解密。
- 优点：实现量中等，可按字段开关；不用改 SQLite 引擎。
- 缺点：破坏 SQL 层等值查询/索引/排序；字段在多个查询路径出现（`HubRoom`、`HubTaskStore`、`HubRunStore`），容易漏加解密；备份扫描到的是密文，恢复路径需配套；一旦正文字段加密，**全文检索只能做"加密前提取的独立索引"或放弃**。
- 结论：**不推荐在首期对 `messages.text` 做字段加密**（收益相对全盘加密有限、对检索与迁移伤害大）；仅当出现明确合规要求时再对个别字段做。

### 3.3 方案 C：整库应用层加密 / SQLCipher（不推荐现在做，列为待验证备选）

影响评估：

- **全文检索**：SQLCipher 提供透明页加密，SQL 与 FTS5 在连接内仍可用，但需要 `sqlite3` FFI 换成支持加密的构建（`sqlcipher_flutter_libs` / 自编译），并确认 `sqlite3` 包的 native asset 加载路径在 Windows/macOS/Linux 与 `hub_core` 测试环境可用。**待验证**：目标三平台的加密库（含 Windows DLL 分发）与 Dart FFI 兼容性。
- **性能**：每次页读写都经过页级加解密，对高频写入（`messages.local_seq`、`task_events`）有额外 CPU 与页缓存开销；WAL 文件、`-wal`、`-shm` 都会是加密页，但 WAL 模式下密钥/事务细节需压测。**待验证**：大历史量（10 万条消息 + 任务事件）写入与分页延迟基线。
- **密钥保管**：密钥不能放 `hub.db` 内。可复用 `HubBackupKeyStore`（`hub/kek.json`，`dpapi/passphrase`）；需处理"密钥丢失 = 全库不可读"、无人值守 daemon 自启时是否能自动解锁（passphrase 需用户交互，DPAPI 只能 Windows；macOS Keychain/Linux Secret Service 需另接）。这是最大落地障碍。
- **迁移**：需要一次性 `hub.db` → 加密库重写（`sqlcipher_export` 或逐表复制），保留旧库备份与失败回滚；已有 `HubBackupService` 的 `backup_outbox`/`manifest`、`HubDatabase._migrate`（`PRAGMA user_version`）需兼容加密连接；`HubBackupService.restore` 打开目标库也要用加密打开路径。
- **工具链**：`HubDatabase` 的 `raw` 被 `HubBackupService`、各 store 直接使用，改打开方式集中在一处（`HubDatabase.open`）可控，但原生依赖变更影响三平台发布与测试夹具。

## 4. 推荐结论与分阶段方案

**结论**：

1. **建议**：本期不做 `hub.db` 全库应用层加密；继续明文 SQLite + OS ACL，并在安装/设置中明确建议用户开启系统全盘加密。
2. **建议**：把已有 `HubBackupKeyStore` 的 `file / dpapi / passphrase` 模式复用到 `identity.json`、`llm.json`（至少 Windows DPAPI 默认），并收紧 `hub/hub.db*`、`hub/attachments/`、`hub_client_cache/` 目录权限（Windows ACL / 非 Windows 0700/0600）。
3. **不推荐**：首期对 `messages.text` 做字段级加密（与全文检索/查询路径冲突）。
4. **待验证 / 备选**：仅在"目标用户明确要求未开 FDE 的失窃磁盘防护"时立项 SQLCipher 整库加密，先做 3.3 的原型验证。

分阶段：

- **阶段 0（现在，低成本）**：权限收紧；`identity.json`/`llm.json` DPAPI/口令包裹；文档化"建议开启 FDE"；客户端缓存退出清理与 TTL 保持。
- **阶段 1（按需，可选）**：对合规敏感字段做选择性加密（白名单字段 + DAO 统一编解码 + 单独检索索引），不动 `messages.text`。
- **阶段 2（待验证后）**：SQLCipher 整库加密原型：三平台构建、密钥保管（DPAPI/Keychain/Secret Service）、`HubDatabase.open/restore` 适配、迁移与回滚演练、性能基线；通过后再决定是否作为可选开关（默认关闭）。

## 5. 待办与风险

待办：

- [ ] 核查 Windows 数据目录 ACL（安装脚本 `core/hub_core/deploy/windows/install.ps1`）与三平台默认权限。
- [ ] 评估把 `HubKeyStore` / `LlmConfigStore` 接入 `HubBackupKeyProtector`（DPAPI/口令）。
- [ ] 写清"加密丢失密钥不可恢复"的用户告知与备份密钥口令恢复流程。
- [ ] 如立项阶段 2：先跑 SQLCipher FFI + FTS5 + 大库性能/迁移原型，再排期。

风险：

- 密钥与数据同机同用户时，应用层加密对已登录攻击者几乎无增益，容易给出错误安全感。
- 字段加密会破坏查询/索引并大幅增加 DAO 改造与回归面。
- 原生加密库分发（Windows DLL、macOS/Linux 动态库、CI 测试环境）会引入发布复杂度。

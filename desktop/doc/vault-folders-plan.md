# 保险箱托管文件夹实施方案

## 背景与目标

用户有一批服务器密钥 / 用户名 / 配置目录（当前在 `D:\DQQ\server-config`），需要：

1. 由「保险箱」托管，放在应用数据目录，**本地加密**；
2. 对可信的外部 agent（workbuddy）**读写友好**：解锁后 agent 直接用普通文件方式读写；
3. 解锁期间工作目录对 agent / CLI **完全透明**：可直接读取、写入、新增、删除任意文件（包括更换 SSH 私钥）；安全边界是「静态本地加密 + 锁定后无明文」，不承诺防止同机进程或 agent 读取内容；
4. 备份沿用现有机制：本地一份真相，点击备份后**向每个启用的仓库各推一份**（现有为百度网盘 + 本地目录），不新增特殊备份逻辑；
5. 生成 agent 可读的操作手册 / skill，写清楚用法与同步规则。

明确的非目标：不做 ssh-agent 注入，不代管 SSH 连接与密钥使用，SSH 配置/登录由外部软件自行处理；不追求「密钥字节不进 agent 模型上下文」；不接阿里云 OSS；不做 A/A1/A2 多层快照；不把密钥放进 `password_entries` 表；不放到日记（日记本地明文）。

## 总体架构

```
解锁（主密码，复用 VaultSession）
   │
   ├─► VaultFolderService.loadFolders()
   │      只读 registry + 解密 manifest 元数据（名称 / slug / 文件数）
   │      不解密对象、不建工作目录、不建别名（默认保持密文态）
   │
   ├─► 用户对某个文件夹凭据点「进入明文」→ mountFolder(id)
   │      解密 manifest + objects → 写入明文工作目录
   │      建立 by-name/<slug> 别名，启动轮询同步（约 2s）
   │      生成 AGENTS.md / SKILL.md（app 托管，不参与同步）
   │      开始倒计时（默认 60 分钟，到期自动回密文）
   │
   ├─► agent / 外部软件 在工作目录读写、增删、轮换密钥
   │      → SyncEngine 加密回密文存储
   │
   └─► 倒计时到期 / 点「立即加密」/ 锁定 → 停止轮询 → 最终 flush → 删除工作目录与别名

备份：backup_scanner 扫描 vault_folders/（仅密文）
      → backup_service 原样上传（不二次加密）→ 每个启用仓库各一份
恢复：restore_service 原样写回 vault_folders/ → 下次解锁只读元数据，进入明文阶段时再重建工作目录
```

## 目录布局

```
<dataDir>/vault_folders/                  # 密文存储，唯一备份源
  registry.json                           # 明文：id / salt / 创建时间（无秘密，不放名称）
  <folderId>/
    manifest.dbfm                         # 加密的清单
    objects/<sha256(相对路径)>.<version>.dbl
<dataDir>/vault_workspaces/<folderId>/    # 明文工作视图，仅解锁期间存在
  (用户文件)
  AGENTS.md                               # app 生成，排除同步
  SKILL.md                                # app 生成，排除同步
  .dobuilder/workspace.json               # app 生成：id / 名称 / 稳定路径 / 同步参数
  .dobuilder/state.json                   # app 生成：同步水位（version / pending / syncedAt）
 <dataDir>/vault_workspaces/by-name/<slug>   # 指向 <folderId> 的目录联接，给 agent 的稳定入口
```

- 对象名用相对路径 SHA-256，**密文存储中不泄露文件名**；文件名只存在于加密的 manifest 中。
- `AppPaths` 提供 `vaultFoldersDirectory` / `vaultWorkspacesDirectory`，由调用方 `create(recursive: true)`。
- `copyDirectory`（`app_paths.dart:97-119`）是通用递归实现，无需改动。

## 稳定路径与同步水位（给 agent 的契约）

agent 侧不需要任何专用读写 API，只用文件系统；缺的是「路径可发现」和「知道什么时候落盘了」。这两件事都由普通文件承担：

- **稳定路径**：`vault_workspaces/by-name/<slug>`。id（`vf_<微秒>_<随机>`）每次导入都会变，slug 不会，所以交给外部的是别名。slug 在导入时定下后**不再变化**：显示名只是别名，改名不会作废已经交给 agent 的路径。Windows 用目录联接（`mklink /J`，普通用户可建，不需要管理员或开发者模式），其他平台用符号链接；创建失败只记 `WARN` 并退回按 id 的路径，绝不阻断导入。同名按 `-2` / `-3` 递增，别名目录在每次挂载时重建（`VaultWorkspaceLink.removeAll`），锁定/退出随 `vault_workspaces/` 一起消失。旧数据没有 slug 时按当时的名称补一个，路径与旧版一致。
- **同步水位**：`.dobuilder/state.json` 写入 `version` / `fileCount` / `pending` / `syncedAt`。`pending` 是「已观测到但还没连续两次扫描稳定」的文件，`version` 每次提交 +1；agent 写完文件后轮询它，看到 `pending` 为空且 `version` 变大即可确认已加密落盘，不必猜 2 秒。内容没变化时不重写该文件（按 `version|fileCount|pending` 的签名去重）。
- `.dobuilder/` 整体被 `VaultFolderSync._isAppManaged` 排除，不会进 manifest，也不会被当成用户文件加密。

## 加密与文件格式

新建 `lib/services/vault/vault_folder_cipher.dart`，复用 `cryptography: ^2.9.0`（`pubspec.yaml:40`），参照 `backup_cipher.dart:17-173`：

- 每个托管文件夹生成 16 字节随机 salt（`Random.secure()`），明文写入 `registry.json`（salt 不是秘密）。
- `PBKDF2-HMAC-SHA256` 从主密码 + 该 salt 派生文件夹密钥，迭代次数与备份一致（120000）；再经 `HKDF-HMAC-SHA256`，`info = utf8.encode('DoBuilder vault folder <id>')`，与备份密钥域分离。
- AES-256-GCM：**每次写入使用新的随机 12 字节 nonce**，附 16 字节 tag。
- 文件格式：`DBVF1` + nonce(12) + ciphertext + tag(16)。manifest 同样按此格式加密为 `manifest.dbfm`。
- manifest（解密后）为 JSON：`version`、`name`（显示名）、`slug`（稳定路径标识）、`files: [{path, object, size, hash, nonce?}]`；`version` 每次提交递增。文件夹名称与 slug 放在加密 manifest 中，避免随 `registry.json` 原样备份到云端泄露。
- 私钥、配置等均按普通文件内容走同一加密流程，无特殊处理。
- 密钥只缓存在服务实例内存中；`dispose()` 时清空。

## 数据模型与注册

- 新增 `lib/models/vault_folder.dart`：`id`（uuid）、`salt`、`createdAt`、`workspaceRelativePath`；`name` 从加密 manifest 读取，仅解锁后可见。
- 新增 `lib/data/vault_folder_repository.dart`：对 `registry.json` 做原子读写（`lib/core/atomic_file.dart:10-20`），支持 add / remove / list。
- 新增 `lib/services/vault/vault_folder_service.dart`：文件夹生命周期（挂载 / 卸载 / 列表 / 打开工作目录 / 导入）。
- 导入语义：选择本地目录后**复制**进密文存储并加密，**不删除源目录**；导入过程写日志（`AppLogger`，tag `VaultFolder`）。

## 同步引擎行为（`vault_folder_sync.dart`）

因项目无文件监听依赖（`pubspec.yaml` 无 `watcher`，全仓无 `FileSystemEvent`），采用轮询，约 2 秒一次：

1. 挂载：解密 manifest → 逐文件解密写入工作目录 → 建立基线 `path → (size, mtime, hash)`。
2. 轮询扫描工作目录（递归），跳过 app 托管文件（`AGENTS.md` / `SKILL.md` / `.dobuilder/`）。
3. 新建或修改（含用新私钥覆盖同名文件）：要求 size+mtime 连续两次轮询稳定（避免读到半写文件）→ 写新 object → 更新 manifest → 原子提交 → 清理旧 object。
4. 删除：从 manifest 移除并删除对应 object。重命名按「删除+新增」处理（可接受）。
5. 密钥轮换：外部软件覆盖同名 key、删除旧 key、新增新 key，均按上述新建/修改/删除规则处理，无需特殊逻辑。
6. 冲突：解锁期间工作目录是唯一真相；备份只读密文存储。
7. 回退（可选，默认开）：每个逻辑文件保留**上一版 object**（manifest 提交成功后再清理更旧版本），app 内提供「恢复上一版」。若需极简可在实现时关掉。

## 解锁 / 锁定集成

- `lib/services/vault_session.dart:10-27`：增加 `masterPassword`（只读）、`vaultFolderService`；`dispose()`（`:21-26`）中卸载所有工作目录。
- `lib/app.dart:_unlockWithPassword`（`:211-215`）构造 `VaultSession` 后调用 `loadFolders()`（只加载元数据，不解密明文）；失败时记录 `AppLogger.error` 但不阻断其他功能。
- **明文阶段按文件夹手动触发**：`mountFolder(id)` 进入明文并记录 `plaintextUntil`（默认 60 分钟）；`VaultFolderTile` 显示秒级倒计时，到期 / 点「立即加密」/ 锁箱都走 `lockFolder(id)`（停止轮询 → 强制同步落盘 → 删别名与工作目录）。到期判断按墙上时钟周期检查，系统睡眠恢复后也能及时收口；到期时间不持久化，重新解锁后一律回到密文态。
- `lib/app.dart:_disposeVaultSession`（`:244-256`）经 `VaultSession.dispose()` 统一覆盖：显式锁定、切换数据目录、恢复前准备、app 退出。
- 锁定动作：停止轮询 → 最终 flush → 递归删除明文工作目录（best-effort；SSD 无法保证物理擦除）。
- 应用启动时（首次解锁前）无条件清理 `vault_workspaces/` 残留：进程崩溃/强杀时 `dispose()` 不保证执行，避免明文目录常驻。
- 导入 / 新建完成后立即 `lockFolder` 回到密文态；重命名在密文态只改加密 manifest 的 `name`（不碰密文对象）。
- 主密码不新增持久化；不重复弹窗（明文阶段的触发不要求重新输入主密码，密钥仍只在本解锁会话内存中）。

## 备份集成（沿用现有机制，无特殊逻辑）

1. `lib/models/backup_models.dart:263-271` 枚举 `BackupItemKind` 增加 `vaultFolder`。
2. `lib/services/backup/backup_scanner.dart`（仿 `:168-185`）扫描 `vaultFoldersDirectory` 下的 `registry.json` / `manifest.dbfm` / `objects/*`，`dateKey` 固定 `'vault_folders'`；**绝不扫描工作目录**。
3. `BackupItem`（`backup_models.dart:274-307`）增加 `isPreEncrypted` 判断（与 `isDatabase` `:300` 并列）。
4. `lib/services/backup/backup_service.dart:1054-1086`：该类文件**原样上传、不二次加密**（与数据库一致）；其余哈希比对、旧文件入回收站、状态记录、`_syncDestination`（`:945-971`）逻辑不变 —— 每个启用的仓库（`:261-262`）自然各得一份。
5. 备份一致性：`BackupService.syncNow()` 先调 `VaultFolderService.flushAll()` 把工作目录里未提交的改动强制落盘（备份读的是密文，不刷盘就会漏一版），再取同步锁扫描，避免扫描到半提交状态。刷盘失败只记 `WARN`，不阻断备份。
6. `BackupSummary`（`backup_models.dart:310-361`）与备份页计数相应扩展。

## 恢复

- `lib/services/backup/restore_service.dart:20-41` `RestoreSession` 增加密文文件列表；`_buildSession`（`:430-450`）填充；`_buildRestoreData`（`:134-266`）按普通文件循环原样写入 `vault_folders/`（校验格式/GCM）。
- 密码校验继续用已有的 DB 真实查询（`:145-155`），不需要单独弹窗。
- 恢复后工作目录不在暂存阶段生成，留到下次解锁重建。
- 更新确认摘要文案 `lib/screens/data_security_dialog.dart:326-332`。

## Agent 手册 / Skill

挂载时生成到工作目录（app 托管，排除同步，锁定删除，每次挂载重新生成）：

**`AGENTS.md`**
- 身份：写明这是由 LGroup 解锁的加密托管工作目录，并给出稳定路径 `by-name/<slug>`。
- 用途：可直接按普通文件读取、写入、新增、删除；改动约 2 秒后自动加密回保险箱，下次解锁恢复。
- 落盘判据：写入后读 `.dobuilder/state.json`，`pending` 为空且 `version` 变大才算加密完成（大文件或连续写入可能远超 2 秒）。
- 能力：SSH 私钥、配置文件等都是普通文件，可自行使用；密钥轮换（覆盖同名文件 / 删除旧文件 / 新增新文件）同样直接操作文件即可。
- 规则：不要手动回退版本（回退由用户在 app 内操作）；不要修改或删除 `AGENTS.md` / `SKILL.md`（会被重新生成）；目录可能随锁定消失，别长期持有路径。

**`SKILL.md`**（带 frontmatter `name` / `description`，供支持 skill 的 agent 使用）
- 触发条件：需要读写该托管目录或轮换密钥时。
- 步骤：直接列出 / 编辑目录内文件 → 轮询 `.dobuilder/state.json` 等待 `pending` 清空、`version` 增长 → 报告结果。
- 同样的规则。

模板代码放 `lib/services/vault/agent_doc.dart`，用 `writeStringAtomically`（`atomic_file.dart:10-20`）生成。手册本身不枚举主机、不内嵌密钥内容，具体文件由外部软件直接查看目录获得。

SSH 访问：
- 本功能不注入 ssh-agent、不生成或修改 `~/.ssh/config`、不代管 SSH；外部软件直接使用工作目录内的 key / config（如 `ssh -F <workspace>/config 别名` 或 `ssh -i <workspace>/id_xxx`）。
- 若 Windows 上 OpenSSH 因权限过宽拒绝使用工作目录内的私钥，可提示用户用 `icacls` 把权限收紧到当前用户；这是可选手工步骤。

## UI

- `lib/screens/data_security_dialog.dart` 的 `build`（`:489-641`）中，在「数据目录」（`:538-585`）与「恢复备份」（`:589-629`）之间新增「托管文件夹」区：添加（用已有 `file_picker: ^10.3.10`）、列表、打开工作目录、复制稳定路径、恢复上一版、移除。不设手动「立即同步」（轮询自动提交、备份前刷盘、锁定/退出强制提交），也不设「生成手册」（每次挂载自动重写）。回调按现有方式从 `home_shell.dart:364-370` / `app.dart:165-175` 透传。
- 后续把该区抽成 `lib/widgets/vault_folder_section.dart`，与「保险箱」页共用同一份实现：保险箱页上半段是托管文件夹，下半段是凭据管理。弹窗与页面行为一致。
- 界面命名：托管文件夹在 UI 上称「文件夹凭据」，密码条目区称「密码凭据」；代码、日志与备份分类仍沿用 vault folder / 托管文件夹的内部叫法，改名只动用户可见文案。两类内容的统一抽象（「依据」模型与新增步骤）见 [vault-basis.md](./vault-basis.md)。
- 每项默认加密态，只显示「进入明文（60 分钟）」；明文阶段显示倒计时与 by-name 稳定路径，提供「打开目录」（优先打开别名）、「复制路径」（写到剪贴板）与「立即加密」。「更多」菜单里可重命名（密文态也可改名，只改加密 manifest 的显示名，by-name 路径不变）；「恢复上一版」只在明文阶段且确有上一版时出现。
- 保险箱页只有一个凭据模型：文件夹凭据不再有独立行 / 独立新建入口 / 类型筛选器，而是账号（密码凭据）自定义选项里的 `folder` 类型（值存 `folderId`，每个账号最多一个）。列表按分组 → 服务卡片 → 账号展示（`lib/widgets/vault_mixed_list.dart`），卡片标题与账号行显示文件夹名称、加密态或明文阶段倒计时；挂载 / 进入明文 / 打开目录 / 移除在账号详情页 `asset_detail_view.dart` 的「自定义选项」区完成。旧版本遗留的独立文件夹在解锁时由 `adoptOrphanVaultFolders` 幂等收编成挂载它的账号凭据。账号挂着文件夹时禁止直接删除账号。详见 [vault-basis.md](./vault-basis.md)。
- 备份页（`backup_page.dart:256-275` / `backup_settings_cards.dart`）显示该类型的条目计数，沿用现有卡片模式。

## 文件改动清单

| 文件 | 动作 | 要点 |
|---|---|---|
| `lib/data/app_paths.dart` | 修改 | 新增两个目录 getter |
| `lib/models/vault_folder.dart` | 新增 | 不可变模型 + JSON |
| `lib/data/vault_folder_repository.dart` | 新增 | registry 原子读写 |
| `lib/services/vault/vault_folder_cipher.dart` | 新增 | PBKDF2+HKDF+AES-GCM，域分离 |
| `lib/services/vault/vault_folder_service.dart` | 新增 | 生命周期、导入、挂载/卸载、稳定别名、`workspace.json` |
| `lib/services/vault/vault_folder_sync.dart` | 新增 | 轮询同步、版本、回退、`state.json` 同步水位 |
| `lib/services/vault/vault_workspace_link.dart` | 新增 | `by-name` 目录联接 / 符号链接 + 名称清洗 |
| `lib/services/vault/agent_doc.dart` | 新增 | AGENTS.md / SKILL.md 模板生成 |
| `lib/services/vault_session.dart` | 修改 | 注入密码与服务，dispose 卸载 |
| `lib/app.dart` | 修改 | 解锁挂载、锁定卸载 |
| `lib/models/backup_models.dart` | 修改 | 枚举 + `isPreEncrypted` + 摘要 |
| `lib/services/backup/backup_scanner.dart` | 修改 | 扫描密文目录，排除工作目录 |
| `lib/services/backup/backup_service.dart` | 修改 | 原样上传分支、扫描前刷盘 + 取锁 |
| `lib/services/backup/restore_service.dart` | 修改 | 原样写回分支 |
| `lib/screens/data_security_dialog.dart` | 修改 | 托管文件夹管理区 + 确认文案 |
| `lib/widgets/backup_settings_cards.dart` / `lib/screens/backup_page.dart` | 修改 | 条目计数/说明 |
| `test/*` | 新增/修改 | 见下 |

## 测试

- `test/vault_folder_cipher_test.dart`：仿 `test/backup_cipher_test.dart:23-110`，测往返、错误密码、nonce 唯一、篡改检测、不同文件夹密钥隔离。
- `test/vault_folder_sync_test.dart`：临时目录测新建 / 修改 / 删除 / 重命名 / 密钥轮换（覆盖同名 key、删除旧 key、新增新 key）、版本递增、上一版回退、密文目录无明文、`state.json` 的 `version` / `pending` 变化，且它不参与加密。
- `test/vault_folder_service_test.dart`：断言导入后 `by-name/<slug>` 可读到解密内容、`workspace.json` 字段正确、shutdown 后别名与工作目录一起消失、重新挂载后别名按 slug 重建、改名只改显示名而不动路径、旧数据缺 slug 时迁移出的路径与旧版一致。
- `test/vault_folder_backup_test.dart`：用 `test/support/fake_backup_provider.dart:7` 断言 scanner 只产出密文项、`backup_service` 不二次加密、每个 destination 各一份、restore 原样写回。
- `test/vault_folder_agent_doc_test.dart`：断言手册包含读写增删与密钥轮换说明，且不内嵌具体密钥内容。
- 更新 `test/vault_unlock_test.dart` 覆盖挂载/卸载钩子。
- 最后执行质量门禁 `./tool/check.ps1`。

## 阶段划分

1. **阶段 1**：路径 + 模型 + registry + cipher + 单测。
2. **阶段 2**：VaultFolderService / SyncEngine + VaultSession/解锁锁定接入 + 导入。
3. **阶段 3**：agent 手册（`AGENTS.md` / `SKILL.md`）+ 启动时清理工作目录残留 + 测试。
4. **阶段 4**：备份枚举/扫描/原样上传/恢复 + 备份测试。
5. **阶段 5**：设置 UI 与备份页展示。
6. **阶段 6**：全量门禁 + 手工验收（读写增删 / 密钥轮换能同步、锁定后工作目录消失、备份两个仓库各一份、恢复后可用）。

## 风险与约束

- 工作目录解锁期间是明文（含私钥），同用户进程与外部软件均可读写；这是「对 agent 友好」的必要代价。安全边界是「静态本地加密 + 锁定后无明文」，不是「防同机进程」。
- 进程崩溃/强杀时 `dispose()` 不一定执行，靠启动时清理 `vault_workspaces/` 兜底。
- 轮询不是实时；约 2 秒延迟，靠 size+mtime 稳定判断避免半写文件。密钥轮换若产生临时文件，会在稳定后同步；改名按「删除+新增」处理。
- 锁定删除工作目录是 best-effort，SSD 无法保证物理擦除。
- `by-name` 别名是目录联接：删除链接不会碰目标（`rmdir` 已验证），`vault_workspaces/` 整体递归删除也不会穿链接；建立失败（无权限、磁盘不支持）时只降级为按 id 的路径并记 `WARN`。
- 别名由 `VaultWorkspaceLink.sanitize` 生成：剔除 Windows 禁用字符与保留设备名、去首尾点/空格、截断 60 字符；重名按 `-2` / `-3` 递增，顺序取决于挂载顺序。
- `.dobuilder/state.json` 只是观测值，不是锁：它是 after-the-fact 水位，agent 看到 `pending` 为空仍可能刚好有下一个未扫描到的改动。
- 本功能不管理 SSH 连接；外部软件的 key 使用、权限（如 Windows `icacls`）由外部自行负责。
- 备份的密文文件用同一主密码派生密钥，主密码丢失则无法恢复。

## 待确认

1. 本地是否保留上一版 object 并暴露「恢复上一版」UI（方案默认：保留）。
2. agent 实际读取的手册文件名（方案按 `AGENTS.md` + `SKILL.md`；若 workbuddy 用其他文件名需适配）。
3. 轮询间隔默认 2 秒是否可接受；是否需要 UI 展示工作目录内的文件列表与大小。

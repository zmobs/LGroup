# 保险箱「依据」模型

## 概念

**依据**（`VaultBasisKind`）是保险箱内容的上位概念：凡是用户需要依赖、由保险箱加密
保管、解锁后以某种方式取用的东西，都是一条依据。

依据目前**不是一张表，也不是一种存储格式**，而是「种类 + 展示元数据」的目录：
两类依据的持久化方式完全不同，代码里也没有 `vault_basis` 表。抽象的目的只有一个 ——
让「新增一类依据」变成补登记 + 补一个行渲染分支，而不是在页面、弹窗、文案里到处找硬编码。

## 当前种类

| 种类 | 界面名称 | 存储 | 取用方式 | 备份 |
|---|---|---|---|---|
| `VaultBasisKind.folder` | 文件夹凭据 | `vault_folders/` 下的密文（`registry.json` + 加密 `manifest` + `objects/`） | 解锁期间生成明文工作目录，外部软件直接读写 | 密文原样上传 |
| `VaultBasisKind.password` | 密码凭据 | SQLCipher 数据库的 `password_entries` 表 | 应用内编辑；自定义选项与密钥项默认只在本机保管，逐项开启后可由本机 CLI 用 keypass 只读 | 整库一致性快照 |

存储仍按种类分开，但**列表是统一的**：保险箱页把两类依据渲染成同一个混合列表
（`lib/widgets/vault_mixed_list.dart`），行模型 `VaultListRow` 按种类分派，
顶部筛选器可以只看其中一种。

## 统一列表

- **一行 = 一个凭据容器**：文件夹凭据是一整个目录，密码凭据是同一服务名下的若干账号。
  两种行结构同构（类型图标 + 名称 + 副标题 + 行内操作）。文件夹凭据保持通栏一行一个；
  密码凭据一行两张，展开账号的卡片自动占满整行，账号行不被半宽挤压。
- **类型区分**：每行副标题带类型名（`文件夹凭据 · 3 个文件` / `密码凭据 · 2 个账号`），
  顶部筛选器用 `vaultBasisCatalog` 登记的图标与标题。
- **密码分组可收起**：同一服务名下的账号归为一组，分组**默认收起**，标题行给出服务名与
  账号数量，点标题行或右侧箭头展开；展开后组内账号左侧留出缩进（账号行图标正好对齐分组
  标题文字的起点），层级一眼可辨。展开状态由分组自己持有，列表按更新时间重排不会丢。
- **凭据分组（用户自建）**：分组名落在 `password_entries.group_name`（空串 = 未分组），
  空分组另由 `vault_groups` 表持久保存；分组名取两处并集，兼容老库只写在凭据上的分组。
  列表按「分组标题 → 组内服务 → 账号」三级组织：显式分组按组内最近更新时间倒序（空分组
  按名称排在有内容的分组之后），「未分组」固定排最后。分组标题行带管理菜单（重命名 / 删除），
  删除分组只把账号移入「未分组」，账号本身不动。顶部工具栏有「新建分组」入口，可先建空组
  再往里添加凭据；编辑表单里可手输分组名，也可点已有分组（含空分组）快速选中。
- **自定义选项**：`password_entries.options` 列存 JSON 数组
  `[{key, value, secret?, cliReadable?}]`；密码是内置字段、不可删除。编辑表单可增删
  key-value 行，默认只在本地保管；每行尾部的终端图标可逐项开启「允许本机 CLI 读取」。
  历史数据里的 `external` 字段读出时忽略，不会自动迁移成 `cliReadable`。
- **密钥项（PEM / 长文本）**：自定义选项可加「密钥」，值用 `secret: true` 标记
  （`PasswordOption.secret`），支持多行；编辑页默认收起，只显示行数与字节数，展开后才
  出现多行输入框与「从文件导入」。保存前会拒绝缺 `END` 行的半截 PEM（下载/复制中断的
  典型形态）。一条凭据可加多个密钥项，例如 `private_key` 与 `app_private_key` 并存。
  密钥项默认不对外开放；开启 `cliReadable` 后也只能由 5 分钟、最多 20 次的 secret
  keypass 读取，普通 keypass 仍不可读。
- **跨种类搜索**：一个搜索框同时作用于两类。密码按账号字段搜（标题 / 账号 / 手机号 /
  邮箱 / 网站 / 备注，数据库侧 `LIKE`）；文件夹**只按显示名搜**——文件名在密文 manifest
  里，逐个扫会把「搜保险箱」变成「扫所有托管目录」。
- **新建入口**：顶部一个「新建凭据」菜单，两种依据都从这里进：密码走表单，
  文件夹走「选目录 → 起名 → 导入」；旁边另有「新建分组」入口，用于先建空分组。

## 名称、别名与稳定路径

文件夹凭据有三个彼此独立的概念：

| 概念 | 位置 | 能否改 | 影响 |
|---|---|---|---|
| 显示名（`name`） | 加密 manifest | 随时可改 | 只影响界面显示与 AGENTS.md |
| 稳定路径标识（`slug`） | 加密 manifest | 导入时定下后不变 | 决定 `by-name/<slug>` |
| 源目录名 | 不进保险箱 | 无关 | 只是导入时的默认命名建议 |

- **显示名是别名**，与它托管的目录没有必然关系：导入时弹窗让用户起名，目录名只是
  默认建议值；起完名后可以随时改。
- **改名不再作废稳定路径**。`slug` 在导入时定下就固定，改名只改 `name`，
  `by-name/<slug>` 保持不变，已经交给 agent 的路径继续有效（这是本次拆分 slug 的
  主要目的）。
- 旧数据没有 `slug` 字段时，挂载时按当时的名称补一个并写回密文，`by-name` 路径与
  旧版完全一致。

密码凭据的「服务名称」是每条记录自己的标题（`password_entries.title`）；同一服务名称
下的多条账号记录会在保险箱列表中自动归为一组展示，与文件夹名称互不影响。服务之上的
「凭据分组」是用户自建的（`group_name` 列），只影响列表组织，不参与加密与备份结构。

## 代码位置

- `lib/models/vault_basis.dart`：种类枚举、目录（标题 / 图标 / 顺序）、名称查询与并列
  文案拼装。**这是界面名称的唯一来源**，页面副标题、筛选器、解锁提示、恢复摘要、
  Agent 手册都从这里取。
- `lib/models/vault_folder.dart` / `lib/services/vault/vault_manifest.dart`：文件夹模型与
  密文清单（`name` 显示名 + `slug` 稳定路径标识 + 文件列表）。
- `lib/services/vault/vault_folder_service.dart`：托管文件夹生命周期、slug 分配、
  名称搜索、改名（只改显示名）。
- `lib/screens/assets_page.dart`：保险箱页——搜索框、类型筛选器、统一新建入口，
  按筛选器与搜索词组装行数据。
- `lib/widgets/vault_mixed_list.dart`：混合列表与行渲染，行按 `VaultListRow` 穷尽分派。
- `lib/widgets/vault_folder_tile.dart`：文件夹凭据行（打开目录 / 复制路径 / 更多菜单）。
- `lib/widgets/vault_folder_section.dart`：「数据与安全」弹窗里的托管文件夹区，复用同一
  份行组件。
- `lib/widgets/vault_name_dialog.dart`：名称输入弹窗（导入起名与重命名共用）。
- `lib/widgets/vault_folder_import.dart`：「选目录 → 起名 → 导入」完整流程。
- `lib/models/password_entry.dart`：密码凭据与自定义选项模型；`secret` 标记、
  `normalizeSecretText`（换行统一 / 去 BOM）与 `secretTextIssue`（半截 PEM 检测）都在这里，
  保持纯 Dart，不依赖 Flutter。
- `lib/screens/asset_detail_view.dart`：密码凭据编辑页，密钥项的收起 / 展开 / 从文件导入。
- `test/asset_detail_secret_test.dart`：密钥项收起不露内容、半截 PEM 拒绝保存、完整 PEM 能存。
- `test/vault_basis_test.dart`：目录契约测试（每个种类都登记、无重复、顺序与标题固定）。

## 新增一种依据

1. 在 `VaultBasisKind` 加枚举值，并在 `vaultBasisCatalog` 登记标题、图标与显示顺序；
2. 在 `widgets/vault_mixed_list.dart` 的行渲染 switch 补分支。**漏了编译不过**，
   与 `core/nav_sections.dart` 的页面映射是同一套约定；
3. 需要持久化时补模型 / 仓库；需要备份时补 `BackupItemKind`、`backup_scanner` 扫描与
   `restore_service` 的原样写回；需要给应用内模块取用时走 `AuthManager` 白名单；
   如果它有自己的存储目录，在 `AppPaths` 增加 getter；
4. 恢复确认对话框里的「内容」摘要、备份概览卡片的统计项需要同步补一行；
5. 更新 `test/vault_basis_test.dart` 与本文档。

## 明确的非目标

- 不为依据建统一表：存储归各自种类，抽象只落在「种类 + 元数据 + 行模型」这一层；
- 不在 `AuthManager` 里加统一入口：授权仍按「服务 → 字段」白名单发放，与依据种类无关；
- 不按文件名搜索托管目录：文件名在密文里，搜索代价与收益不成比例。

## 什么时候该新增一种依据

适合：需要静态加密保管、解锁后才能取用、值得参与备份的东西（例如令牌、证书、笔记）。

不适合：运行期状态、日志、可随时重建的缓存 —— 这些应该放在 `config.json`、`logs/`
或数据库的普通表里，不要塞进保险箱。

## 对外能力：本地工作目录、插件存储与身份依据、本机 CLI keypass

保险箱不把凭据内容发给远程消费方：文件夹跨设备临时共享、旧版密码凭据「对外发放」、
`vault.credential.read` 与旧 broker 的令牌读取仍然保持删除。当前保留以下**本机**能力：

- **文件夹本机工作目录**：解锁期间的外部软件读写（`by-name/<slug>`），安全边界就是解锁；
- **插件存储与身份依据**：保险箱内有两张插件专属表——`vault_plugin_store` 按
  `(plugin_id, key)` 存加密 key-value 文本，`vault_plugin_keys` 存插件名下的 Ed25519
  身份依据，私钥只在宿主、永不返回插件。宿主动作 `vault.store.*` / `vault.key.*` 按
  `pluginId` 隔离，需要插件单独声明 `vault.store` / `vault.key` 权限；未解锁报
  `vault_locked`。保险箱「数据与安全」里有按插件汇总的「插件存储」区块。
- **本机 CLI 只读访问**：密码凭据里逐项开启 `cliReadable` 的自定义选项/密钥项，可由用户
  生成的 keypass 通过 `127.0.0.1` 只读查询。keypass 一次性显示、只存 SHA-256、可撤销、
  带过期时间；普通 keypass 默认 30 分钟，secret keypass 固定 5 分钟且最多读 20 次。
  保险箱锁箱后服务立即停止；密码字段、账号、备注等内置字段永不返回。

CLI 服务只在保险箱解锁期间监听，锁箱即停；入口是「设置 → 安全 → 本机 CLI 访问」。
CLI 协议、keypass 生命周期与威胁模型见 [vault-cli-access.md](./vault-cli-access.md)。

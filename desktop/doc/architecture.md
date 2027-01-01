# 架构与分层

> **插件宿主边界**：内置插件、终端与云端派发统一遵循 [plugin-host-boundary.md](./plugin-host-boundary.md)——插件只在桌面主终端加载 / 安装 / 执行，非宿主（分身 / 移动主终端 / 未知平台）在服务层被拦截，UI 只做展示。

## 产品分层（设计口径）

三层，依赖只能自上而下：展示层 → 能力层 → 底层支撑。跨层捷径（页面直接读数据库、
模块直接调页面）一律不允许。

```
展示层    快捷入口 · 实时面板 · 主工作区
             ↑ 只组合能力层暴露的能力与状态
能力层
  云端模块   多终端任务 / 信息通讯器
  数据模块   日记 · 保险箱 · 资料库 · 备份
  能力模块   文件 · 工程 · 插件 · 应用 · 任务 · 数据大盘
             ↑ 只依赖底层支撑；模块之间按稳定 id / 事件协作
底层支撑   日志采集 · 数据加密 · 通讯能力
```

| 层 | 组成 | 代码位置 |
| --- | --- | --- |
| 底层支撑 | 日志采集 | `core/app_logger.dart`、`logs/dobuilder.log` |
| 底层支撑 | 数据加密 | SQLCipher（`do_builder.db`）；`diary_annotations.db` 是明文元数据库（随备份整体加密）；`core/vault_key_guard.dart`、`services/backup/backup_cipher.dart`、`AppConfig` 的 DPAPI 保护 |
| 底层支撑 | 通讯能力 | `services/chat/chat_service.dart`、`services/chat/remote_bot_agent.dart`、`server/src/room.ts`（房间 Durable Object） |
| 云端模块 | 多终端任务 / 信息通讯器 | 终端聊天室、协作主题、设备机器人与跨设备任务派发 |
| 数据模块 · 日记 | 信息快捷记录：对人类友好的传统编辑器 UI，以及对人类 / CLI 友好的主题操作 | `screens/diary_page.dart`、`data/diary_repository.dart`、`diary_annotations.db` 的 `topics` |
| 数据模块 · 保险箱 | 加密凭据管理与授权管理 | `models/vault_basis.dart`、`screens/assets_page.dart`、`data/password_repository.dart` |
| 数据模块 · 资料库 | 文件管理：相册 / 文件分类展示 / 屏幕截图入库 | `services/library_service.dart`、`services/screen_capture_service.dart`、`screens/library_page.dart`、`library/library.db` |
| 数据模块 · 备份 | 数据备份能力 | `services/backup/backup_service.dart`、`screens/backup_page.dart` |
| 能力模块 · 文件 | 任意目录浏览与统一打开方式 | `screens/files_page.dart`、`services/file_open_registry.dart`、`widgets/project_file_tree.dart` |
| 能力模块 · 工程 | 本地源码项目全周期管理 | `data/project_repository.dart`、`screens/project_workspace.dart`、`services/project_capability_service.dart` |
| 能力模块 · 插件 | 软件内置能力集合 | `services/plugins/`、`composition/plugin_registry.dart` |
| 能力模块 · 应用 | 软件外置能力集合 | `services/apps/app_manager_service.dart`、`services/apps/app_invocation_service.dart` |
| 能力模块 · 任务 | 软件内部任务调度器 | `modules/task/` |
| 能力模块 · 数据大盘 | 数据采集、整理、汇总 | `modules/dashboard/` |
| 展示层 | 快捷入口 / 实时面板 / 主工作区 | `services/quick_tools_service.dart`、`modules/dashboard/presentation/dashboard_panel.dart`、`screens/home_shell.dart` + `core/workspace_layout.dart` |

边界补充：

- 云端模块是「通讯能力」的唯一使用方与出口：任务、应用、机器人需要跨设备时都经它派发，不各自建连接。
- 数据模块之间不互相 import；日记引用资料库条目只存 `library://item/<id>` 引用，不持有文件路径。
- 能力模块不得 import `screens/`；页面需要的能力由模块以服务/模型形式暴露，展示层负责组合。
- 底层支撑不反向依赖任何业务概念：日志只收 tag + 文本，加密只收明文与密钥。

## 分层

```
lib/                    主应用：入口 + 主终端界面 + 组合根
  app.dart              组合根：打开数据库、创建会话、注入依赖
  composition/          上层装配：插件注册表、大盘面板目录等需要引用页面的清单
  screens/              页面级编排与交互
  main.dart / main_agent.dart

packages/app_kit/lib/   共享 Flutter 层（包名 lgroup_app_kit）
  composition/app_scope.dart   依赖容器（AppScope / AppDependencies）
  core/                 无业务状态的通用能力（日志、主题、格式化、异步守卫）
  data/                 持久化与文件格式（SQLite、Markdown 解析/序列化）
  models/               不可变数据模型
  modules/              业务模块（task 任务调度与执行记录、dashboard 大盘与提醒）
  services/             业务服务（备份、Git、恢复、插件工具等）
  widgets/              可复用 UI 组件
```

为什么分成两层：主终端界面（`screens/`）与分身 UI 都需要同一份 `data` / `services` /
`widgets`；把它们放进 `packages/app_kit` 后，分身 UI 只依赖共享层，不再依赖主终端页面。
`packages/app_kit` **不得** import `package:lgroup/`（`architecture_guard` 的
`package-boundary` 规则 + 包内 `no_app_import_test` 双向守着）。

依赖方向（层号越小越底层，只能依赖同层或更底层）：

```
  core 0 · models 0        共享内核，两者可以互相引用
  data 2
  services 3 · modules 3   同一层；modules/**/presentation/** 按 4 算（它本身就是界面）
  widgets 4
  screens 5
  composition 6            装配清单，可以引用所有层
  入口 7                   main.dart / app.dart / main_agent.dart

正常方向：screens → widgets → services/modules → data → models / core
```

业务模块的边界：

- `modules/task/` 只负责通用调度与执行记录，**不得** import `dashboard`、提醒、页面或 `material.dart`；
- `modules/dashboard/` 依赖 `task`（提醒到点、拉取型面板刷新都注册成任务），可以依赖 `data` / `core`；
- `composition/` 只放装配清单（插件注册表、大盘面板目录与卡片绑定），允许依赖界面层，避免 `services -> screens` 的反向依赖。

上面三条不只写在文档里：`tool/architecture_guard.dart` 会把它们连同「只能依赖同层或更底层」
「不允许只含 `export` 的转发文件」「`models/` 与 `data/` 不引入 Flutter」「共享层不得反向依赖
主应用」一起扫一遍，`lib/` 与 `packages/app_kit/lib` 各扫一次，
由 `test/architecture_gate_test.dart` 挂进 `check.ps1` / CI。层号见 `layerTiers`：
`core`/`models`(0) → `data`(2) → `services`/`modules`(3) → `widgets`(4) → `screens`(5) → `composition`(6)，
`modules/**/presentation/**` 与 `widgets` 同层（它们本身就是界面）。

现状只剩一类反向依赖：`composition/` 同时是「装配清单」和「依赖容器」，`app_scope` 与
`plugin_registry` 需要引用页面、页面又要读它们，单向分层表达不了这种双向关系。
`app_scope` 已随共享层进 `packages/app_kit`，`plugin_registry` 留在 `lib/composition`
（它绑定 5 个插件页，只被 `main.dart` 引用，不会形成 app_kit → lib 的反向边）。
这些存量登记在 `layerDirectionBaseline`，按「只减不增」维护——扫描发现某文件实际条数
低于基线时会提示下调。历史上的 18 个 `export` 转发垫片与 2 个 `typedef` 兼容别名
（`DiaryReminderBanner` / `DiaryReminderDialog`，旧名改叫 `ReminderBanner` / `ReminderDialog`）
已于 2026-12-11 全部清掉，同一个类型现在只有一个入口路径。

页面不应直接操作数据库连接或备份服务生命周期；这些资源统一由 `VaultSession` 持有。

## 组合根与会话

`app.dart` 只负责：

1. 打开数据库并完成明文迁移；
2. 创建 `PasswordRepository`、`BackupService`；
3. 把它们聚合成 `VaultSession`；
4. 构造 `AppDependencies`，通过 `AppScope`（`InheritedWidget`）提供给 `HomeShell`。

`VaultSession` 保证“解锁成功”和“资源可释放”是同一个状态，避免多个 nullable 字段只清理一部分。锁定、切换数据目录、恢复备份时都通过 `_disposeVaultSession` 统一释放。

`HomeShell` 不再接收十几个构造参数，只从 `AppScope` 读取依赖；页面仍通过显式参数接收自己需要的那部分，便于单独测试。

## 日记编辑

一天一个目录，**一段 Segment 一个文件**：

```
diary/YYYY-MM-DD/
  YYYY-MM-DD.md          # 主文件：散文本 + `- [标题](seg_xxx.md)` 引用行
  seg_xxx.md             # Segment：头部带 id/title/status/global/tags/created（global="1" 为全局 Segment）
  attachments/           # 当天附件，链接相对当天目录
```

- 旧布局（`diary/YYYY-MM-DD.md`、`diary/attachments/YYYY-MM-DD/`）仍可读；
  写入时自动搬进日期目录，解锁后还会跑一次全量整理。
- 读写分层在 `data/diary_repository.dart`：`contentFor` 把引用行**展开**成内联标记块，
  `save` 再把内联块**拆**回各自文件，所以编辑器和预览看到的始终是一段正文。
- `data/diary_segment_markdown.dart` 负责 Segment 标记的解析与序列化，
  `splitBlocks` / `joinBlocks` 必须互逆。
- `data/diary_segment_file.dart` 负责 Segment 文件名与引用行；`data/diary_repair.dart`
  负责对账（孤儿文件只报告、断链保留原行、标题漂移按文件回写、主文件丢失时重建清单）。
- `data/diary_content_blocks.dart` 把正文拆成可编辑块（正文 + 附件引用行）；提醒行在迁移后不再出现在正文里。
- `widgets/diary_block_editor.dart` 只负责块级编辑、折叠、插入和删除，通过 `DiaryBlockEditorController` 与页面通信。
- `widgets/diary_preview.dart` 负责只读渲染：普通文本交给 Markdown 渲染器，Segment 渲染为可折叠卡片。
- `widgets/diary_side_panel.dart` 负责日历、当天 Segment/提醒、全局 Segment 和附件列表；上方栏目占用面板的剩余高度，当天文件区按附件数量取有界高度（最多 190），文件只在自身小列表里滚动，不会把日历、提醒和全局 Segment 挤到一半空间；`widgets/diary_editor_toolbar.dart` 负责编辑器顶部的字数、保存状态、字号调整和视图切换；`widgets/diary_special_footer.dart` 负责底部的提醒/附件只读区。
- 正文格式全部手写 Markdown，编辑器不提供格式工具栏：标题、加粗、列表、代码块等直接在正文里敲 `##`、`**`、`-`、```` ``` ```` 即可。
- `screens/diary_page.dart` 负责日期选择、加载/保存编排、附件与提醒、一次性迁移编排。异步加载用 `LatestRequestGuard` 丢弃过期结果，自动保存用 `DebouncedSaver` 延迟触发并串行写入。

设计取舍与迁移记录见 [diary-segment-model.md](./diary-segment-model.md)。

## 日记元数据

所有日记元数据都在数据目录下的 `diary_annotations.db`（当前 schema v13）：`tag_catalog`（标签目录）、`taggings`（多态标签关联，目标只有 Segment / 提醒）、`reminders`（提醒，独立于 Segment）、`segment_index` / `segment_tags`（Segment 派生索引，可随时重建）、`topics` / `topic_variables` / `topic_variable_changes`（主题、变量定义与变更流水）、`app_meta`（一次性迁移标记）。**密码库 `do_builder.db` 是 SQLCipher 加密的密码条目库，不放任何日记表。**

`DiaryPage` 与 `DiaryReminderService` 共用同一个 `DiaryMetaDatabase` 连接；只有自己创建连接的页面负责关闭它。

- 主题（Topic）：主题是 `diary_annotations.db` 里的数据库记录（`topics` / `topic_variables` / `topic_variable_changes` + 派生表 `segment_deltas`），**不再是一条带 `global="1"` 的 Segment，也不占碎片文件**。碎片头部用 `topic="tp_xxxxxxxx"` 归属主题，`topicName` 只是可过期快照；主题名与变量定义只存 DB。主题改名只改 `topics.name`、不重写碎片；删除为主题软删（`archived_at`），碎片与归属保留、可恢复。主题编辑面板是 `widgets/diary_topic_edit_dialog.dart`，与碎片编辑弹窗分离。定稿决策见 [diary-topic-entity.md](./diary-topic-entity.md)。
- 迁移链：`data/diary_global_migration.dart` 先把历史 Topic 折叠为全局 Segment（`topics_to_global_segments_v1`），`diary_topic_progress_migration.dart` 整理进展，再由 `diary_topic_entity_migration.dart` 把全局 Segment 收敛为 DB 主题记录；三步都在 `DiaryPage` 里按标记一次性执行，失败不写标记、下次继续。`global` / `vars` 作为旧数据垫片只原样写回、不再新增。
- Segment：文件里的 `<!-- segment:… -->` 标记块，在 `widgets/diary_segment_edit_dialog.dart` 中编辑标题、状态、正文、进展、标签与主题归属（碎片编辑里不再有「可见范围」和变量定义）；标签只存在文件头部，DB 侧 `taggings(segment)` / `segment_index` 为派生索引可重建；变量增量写在碎片头部 `deltas`，当前值由增量求和得出、不落盘。
- 提醒：`modules/dashboard/application/reminder_service.dart`（`ReminderService`，保留 `DiaryReminderService` 兼容别名）是唯一数据源，负责 CRUD、到点通知、每日提前提醒去重，以及把旧版提醒行和 `reminders.json` 一次性导入数据库。它不再自建轮询定时器，而是把每条待触发提醒注册成 `modules/task` 的一次性任务（`reminder:<id>`），到点由通用调度器分发并写执行记录；`checkDue()` 只保留为启动补跑与测试入口。
- 标签：统一模型见 [diary-tags.md](./diary-tags.md)；右上角的「标签」入口把标签搜索与标签管理合并成一个工作区（`screens/diary_tag_dialogs.dart`），标签名会与 Segment 文件头部保持同步（改名/删除时重写文件）。

## 资料库（四桶 + 全局后缀规则 + 类型总览）

资料库共用一套本地对象库 `library/`：物理文件只存 `library/objects/<sha前2>/<sha3-4>/<sha>.<ext>` 一份，元数据在 `library/library.db`。分类由**全局后缀规则表** `type_rules` 决定：一个后缀只属于一个桶（`photo` 照片 / `video` 视频 / `document` 文档 / `attachment` 其他文件），没有规则的后缀兜底到 `attachment`；图片、视频后缀锁定。规则改动会把该后缀的现有条目整体搬到新桶（只改元数据）。页面按「类型总览 → 类型子页」两段展示：首页是四张类型卡片（数量 + 最近条目预览），进入类型子页后才出现左栏（全部<类型> / 未分类 / 文件夹树）与搜索；日记引用不再是左栏类目，而是总览页入口的「按日历看」月历视窗（跨类型、只读、按引用日期汇总）。

- 日记新附件不再复制到 `diary/<日期>/attachments/`，而是 `LibraryService.importForDiary` 入库后写 `library://item/<id>`，目标桶仍由后缀规则决定。旧附件保持原样，不强制迁移。
- 日记引用是按需扫描 `diary/**/*.md` 得到的索引（`services/library/library_reference_index.dart`，按文件 mtime 缓存，支持 `referencedDates` / `itemIdsByDate()` 按日期聚合），不落库；移除引用即从日历视窗消失。
- 删除资料库条目先扫描日记 `library://item/<id>` 引用，有引用则阻止；移除日记引用只删 Markdown 行，文件仍保留。
- 旧 `album/album.db` + `album/originals/` 由 `LibraryMigrator` 一次性并入 `library/`，迁移成功后旧相册改名 `album.db.migrated` 并清理原图；备份扫描在 `library/library.db` 存在时只扫 `library/`，否则继续兼容旧 `album/`。
- 备份新增 `libraryFile` / `libraryDatabase`，`library.db` 走 SQLite 一致性快照，`dateKey` 固定 `library`。恢复旧备份后由启动迁移并入资料库。
- 页面：单一 `screens/library_page.dart`，页内三视图（`overview` 类型总览 / `bucket` 类型子页 / `calendar` 按日历看），不新增路由；入口接线在 `home_shell.dart`（`onOpenTextFile` / `onOpenWithPlugin`）。总览卡片在 `widgets/library_type_overview.dart`；类型子页左栏是一棵统一节点树（`widgets/library_folder_rail.dart`，节点由纯函数 `services/library/library_node_tree.dart` 组装，模型在 `models/library_node.dart`，两个派生节点为「全部<类型>」与「未分类」），内容区图片网格在 `widgets/library_grid.dart`、其余类型共用列表 `widgets/library_file_list.dart`；日历视窗在 `widgets/library_calendar_view.dart` + `widgets/library_reference_day_list.dart`（复用 `widgets/month_calendar.dart`）；右键菜单 `widgets/library_context_menu.dart`，移动目标选择 `widgets/library_folder_picker.dart`，规则编辑在 `widgets/library_type_rules_dialog.dart`。方案见 [library-buckets-plan.md](./library-buckets-plan.md) 与其中的「后续调整（2027-01-01）」。
- **条目打开统一走 `FileOpenRegistry`**：`LibraryPage` 实现 `FileOpenHost`（图片 → `ImageViewerDialog`，文本 → 工作区编辑器，插件 → `onOpenWithPlugin`，系统 → `ShellService`），`_openItem` 与 `files_page.dart` 同构：`handlersForPath` 的 primary 是内置实现器或只剩一个候选时直接 `open`，否则弹共享的「选择打开方式」对话框（`widgets/file_open_handler_dialog.dart`）。heic/heif 因 `ProjectFileService.isImageFile` 不认而落到系统默认程序（页内本就不能解码）。不要在资料库页按 `item.isImage` / `isTextFile` 另写分发。

### 三个维度与左栏统一树

资料库有三种切法，但数据性质不同：桶是**规则算出来的分类**，文件夹是**用户写入的归属关系**，日记引用是**运行时扫描出来的派生索引**。前两者持久化在 `library/library.db`，第三者不落库。类型子页左栏只画「全部<类型>」「未分类」两个派生节点和用户文件夹树；合并展示不改变存储性质——这三个派生节点都不是 `groups` 表里的行；只有自定义文件夹可以重命名、删除和作为移动目标。

| 切法 | 本质 | 存哪 | 成员互斥性 | 成员由谁改 | 删除后的影响 |
| --- | --- | --- | --- | --- | --- |
| 照片 / 视频 / 文档 / 其他文件 | 后缀规则算出的分类 | `type_rules`、`items.bucket` | 互斥，一个条目只有一个桶 | 改「文件类型规则」（图片 / 视频锁定） | 改规则把该后缀的条目整体搬桶，不动物理文件 |
| 全部<类型>（视图） | 当前类型内的范围视图 | 不落库，按 `items.bucket` 实时过滤 | 与文件夹视图并列，是「不限定文件夹」的范围 | 点左栏节点切换 | 无持久影响 |
| 未分类（虚拟根） | `folder_id` 为空或悬空（指向已删除文件夹）的条目 | 不落库，`items.folder_id IS NULL` 即成员 | 与自定义文件夹互斥，一个条目要么在某个文件夹、要么在未分类 | 移动文件 / 删除文件夹时自动退回 | 无持久影响，是文件夹的兜底归属 |
| 文件夹 | 用户写入的归属关系 | `groups` + `items.folder_id` | 单归属，一个条目最多一个文件夹 | 类型子页新建 / 移动 / 改名 | 删文件夹只把成员退回「未分类」，条目仍在（`LibraryDatabase.deleteGroup`） |
| 日记引用（按日历看） | 扫描日记正文得到的派生索引 | 不落库，来自日记里的 `library://item/<id>` | 可重叠 0..N 天，且与文件夹并存 | **不在资料库页改**：在日记里插入 / 删除引用 | 日记删掉引用即从日历视窗消失，文件保留 |

两条常见误解：

- **日记引用不是「只读集合」，而是写入入口不在资料库**：在日记里插入附件或「从资料库引用」就是往里加，删掉那一行就是从里删；它不落库，所以也没有「成员行」可以在资料库页改。历史 v2 曾把「日记附件」做成储存型的只读系统分组（导入时打标记、从不移除），结果日记里删了引用、文件仍留在组里，v3 才改成按日记正文实时派生（问题清单见 [library-buckets-plan.md](./library-buckets-plan.md)）。同理，「未分类」也不能做成 `groups` 行——那会重演 v2 系统分组失效的老路。
- **「不可删除」来自引用保护，不来自只读**：`LibraryService.deleteItem` 先扫日记引用，命中就抛 `LibraryItemReferencedException`；放在文件夹里的条目没有这层保护，可以正常删除。日历视窗只读展示，不提供删除入口；其他视图里被引用的条目右键删除置灰。

## 文件分区

「文件」是通用文件浏览器（`screens/files_page.dart`）：选择任意文件夹作为根，左侧 `widgets/project_file_tree.dart` 懒加载目录树，右侧用 `widgets/file_viewer_panel.dart` 页内预览/编辑；文本可编辑保存，图片可缩放预览。文件「怎么打开」由 `services/file_open_registry.dart` 的 `FileOpenHandler` 注册表统一判定：内置实现器（文本编辑、图片预览）、插件在 `manifest.fileOpeners` 里注册的实现器（随安装/启用态注册与注销）与系统默认程序实现器按「内置 → 插件 → 系统兜底」排序，一个实现器可覆盖多个扩展名；页面只消费 `handlersForPath` 返回的有序候选，不再按文件类型写分发 switch。右键菜单保留「加入资料库」「交给系统默认程序」，插件条目由 `ToolsPageController.openPlugin(pluginId, params: {openPath, openAction})` 打开插件页并透传路径。新增格式只改注册表或插件 manifest，不要在页面里另写扩展名表。

数据目录（`<数据目录>` 子树）在选根、列目录、打开三处都被挡住，不允许借通用浏览器绕过保险箱门禁；门禁判定同时比较规范化路径与 `resolveSymbolicLinksSync` 的真实路径。「文件」不参与分身端侧栏（`kSatelliteNavSections`），只属于主力端。

## 工程工作区

`screens/projects_page.dart` 负责工程列表与批量推送；页头在 `widgets/projects_header.dart`，单个工程卡片在 `widgets/project_card.dart`，Git/推送提示条在 `widgets/project_banners.dart`，远程地址对话框在 `widgets/remote_url_dialog.dart`。

`screens/project_workspace.dart` 负责编辑器、Git 变更和历史编排。顶部栏在 `widgets/project_workspace_header.dart`，编辑器面板在 `widgets/project_editor_panel.dart`，文件树在 `widgets/project_file_tree.dart`，变更列表与提交历史分别在 `widgets/project_changes_list.dart` 和 `widgets/project_history_list.dart`，拖放提示层在 `widgets/project_drop_overlay.dart`，纯展示的对话框与行组件在 `widgets/project_workspace_dialogs.dart`，Git 状态徽标和颜色映射分别在 `widgets/git_file_badge.dart` 与 `core/git_colors.dart`。

打开外部文件（文本/图片）是全局能力，不属于任何分区、也不再是插件页卡片：入口为全窗口拖拽与命令行/系统文件关联转发，统一落到日记分区的工作区标签（`widgets/file_viewer_panel.dart` + `core/workspace_layout.dart`）；打开成功后主壳会切到日记分区并提示，避免标签开在后台。顶部快捷入口只保留固定「文件浏览」入口，打开的路径输入/文件选择统一在「文件」分区完成（见上一节）。资料库只负责「导入」与打开自己持有的条目，打开方式与「文件」分区共用 `FileOpenRegistry`（文本进编辑器、图片进内置查看器、插件声明类型走插件、其余交系统默认程序）。

**双屏**：快捷入口内置「双屏」（`QuickToolKind.dualScreen`，`services/quick_tool_providers.dart`）开启左右分栏。默认落右屏的分区必须在 `NavSection` 声明 `supportsCompactPane`（右屏恒为 compact 窄栏；契约见 `doc/ui-conventions.md` §1.4）；任意右栏固定分区都可经页头「移到左屏」换到主屏。`core/app_kit/lib/widgets/dual_pane_frame.dart` 只负责分栏与可拖分隔条，且**始终**在 `HomeShell` 主内容树里（单屏时 `right == null`），保证开关双屏不重建左栏 `IndexedStack`。左栏照旧按 `_selectedIndex` 渲染；右栏固定 `_pinnedSection`，被固定的分区在左栏换成 `SizedBox.shrink()` 占位，保证同一分区只挂载一份。固定/取消固定/退出双屏、访问门禁（`_ensureSectionAccess`）与插件键盘运行时收尾（`_stopHiddenPluginRuntime`）都在 `screens/home_shell.dart`；侧栏通过 `AppSidebar.pinnedId` 置灰固定项、`draggableSections` 暴露拖拽源。双屏状态与固定分区不持久化。

**右栏宽度**：右栏是固定基准窄栏（默认 420，可拖 360–460，窗口缩放时宽度不变），始终落在 `compact` / `viewportClass == xs`；比 1100px 窄时右栏被动隐藏并保留内容。右栏内置面板（日历）保留右栏标题栏；固定分区页不套右栏标题栏，由页面自身页头承载，宿主经 `PaneShellScope`（`core/app_kit/lib/widgets/pane_chrome.dart`）注入「移到左屏 / 取消固定 / 退出双屏」，避免双页头。分栏角色（`main` / `side` / `single`）由 `PaneViewport.paneRole` 下发并写入插件 `env.pane`。

## 工程能力

「工程」与「应用」是两个独立分区：工程分区管本地源码目录（Git 只读查看 + 工程声明的能力），应用分区管第三方应用的检测与安装（见「应用管理」）。工程默认不具备任何能力，能力清单由工程自己维护在 `<工程根>/.dobuilder/capabilities.json`：`models/project_capability.dart` 定义 `CapabilityKind`（build / run / open / publish）、`RunMode`（artifact / server / static，运行入口的执行形态）、`CapabilityScript`、`ProjectCapability` 与 `ProjectCapabilities`；`data/project_capabilities_manifest.dart` 负责读取并丢弃无效 / 重复项。

`services/project_capability_service.dart` 是编排核心：读取清单与 Git 指纹（`SourceFingerprintService`），计算哪些构建可复用（指纹与上次成功记录一致且产物仍能匹配）、哪些运行目标可用，再按种类与运行形态执行——构建走 `QuickToolsService`（任务来源 `appBuild`）；运行的开产物形态 / 打开解析最新产物或打开网址（`ShellService.openUrl`），运行的开发服务器 / 静态托管形态起常驻进程并按 URL 的 host/port 轮询就绪后打开浏览器（最多 120s）；发布直接跑自带构建与上传的脚本。只有源码指纹、指纹算法版本、构建配置签名与执行时间属于本机状态，存在 `recent_projects.json` 的 `capabilityStates` 里，不写回工程清单。

界面入口：工作区顶部「能力」进入 `widgets/project_capability_panel.dart`，工程列表卡片（`widgets/project_card.dart`）的能力菜单按就绪状态显示「构建 / 打开产物 + 重新构建 / 运行（打开产物或开发服务器）/ 打开 / 发布」。工程列表按分组渲染，分组模型是纯函数 `core/project_grouping.dart`，分组顺序持久化在数据目录的 `project_groups.json`（`data/project_groups_store.dart`），工程自身的分组名记在 `recent_projects.json` 记录上；分组默认折叠，展开状态存在 `screens/projects_page.dart` 的 `_expandedGroups`（仅当前会话，不落盘）。脚本路径与产物通配符既可以是绝对路径，也可以相对工程根（`core/build_paths.dart`）；`ScriptRunner` 启动脚本时注入 `DOBUILDER_PROJECT_ROOT`。

工程清单同时有账号级投影：`services/projects/project_extension_sync.dart` 在别名 / 分组变化时把 `alias`、`grp` 写回 `/api/me/projects`，身份按规范化 Git remote 匹配；绝对路径、构建状态与能力指纹仍只在本机。工程页从 `/api/me/inventory` 读取账号目录，把本机没有 remote 对应记录的工程列成「未下载」，用户可克隆到本地。presence 上报仍由 `role=agent` 握手负责，两处不重复写同一字段。

完整能力清单与脚本契约见 [engineering-module.md](./engineering-module.md#工程能力)，现状距「源码版本管理 → 构建 → 发布 → 部署」全流程的缺口见 [engineering-module-review.md](./engineering-module-review.md)。

## 应用管理

「应用」分区管**外部三方应用**：本软件不实现它的能力，只做标准化管理（安装包、安装状态、调用文档）与受控调用。它和插件的边界是能力来源与可用性契约——插件是本软件内实现、能力必然具备；应用允许因未安装而调用失败，`notInstalled` 是**规范失败分支**，不抛异常、不自动安装。

应用与插件都有账号级启用清单：`AppConfigSyncService` 上传 `user_apps.enabled`，`PluginExtensionSync` 上传 `user_plugins` 的启用状态与安装版本；应用页按 `/api/me/inventory` 标注「账号已启用」，插件管理里列出「账号已启用 · 本机未安装」。安装包、绝对路径、运行选项与插件密钥仍只留在本机。账号条目的 `enabled=false` 有两种含义，靠 `installedVersion` 区分：带版本是用户主动停用（新装后 `applyCloudPreference` 保持停用），空版本是卸载留痕（`markRemoved` 写的，重装时应忽略，否则卸载后立刻重装会装回停用态）。

账号切换只切换**云端意图**：旧账号的 `cloud_inventory.json` 缓存会清掉，工程页 / 应用页监听账号状态重新拉取清单。已安装的应用、插件包与本地工程目录是设备级事实，不随账号搬移；换账号后它们仍在本机可见，只是不再冒充新账号的启用清单。

- **单一真源**：应用展示、使用说明、检测路径、安装渠道与订阅关系来自应用目录（服务端签名定义 + `assets/apps/snapshot.json` 离线快照）；运行时由 `packages/app_kit/lib/services/apps/app_catalog_store.dart` 的 `AppCatalogStore` 合并「快照 + 服务端定义 + 账号清单」，页面、机器人与分身 UI 都从这一份目录取应用。机器人能力面仍只取 `subscribedApps`。代码侧 `packages/app_core/lib/src/app_runtime_contract.dart` 保留受控调用 argv 与官方脚本安装渠道，服务端定义只能通过 `capabilityPack` 引用，不能新造命令。每条 `ManagedApp` 的 `invokes: List<AppInvokeSpec>` 仍是「调用文档」：`description` + JSON Schema `parameters` 同时给模型、程序与界面读，`argvTemplate` 是**参数列表**（字面量 + `{param}`），不是 shell 命令。应用页直接渲染 `AppDefinition.instructions` 的使用说明，不存在第二份手写文档。
- **应用页 = 公共库图标网格**：`AppsPage` 展示 `AppCatalogStore.libraryLatest`（公共库全部应用，按 appId 取最新版），用 `AppEntryState` 统一判定三态：已订阅且已安装为彩色，已订阅未安装半灰，未订阅灰显；点图标打开 `AppDetailDialog`，订阅、安装、打开与只读调用说明都在弹窗里完成，`重建环境` 仍在页头；安装包归档、静默参数与运行选项属于管理动作，只放在独立管理台（见 [manage-console-plan.md](./manage-console-plan.md)）。安装态优先读便携安装器 `PortableAppInstaller.readState`（`jdk21` / `jadx` 的 `detect` 为空，旧检测会误判为不兼容），便携应用启动走 `AppLaunchService` → `PortableAppExecutor` 注入依赖环境，系统安装的应用仍走 `AppCatalog.open`。未订阅应用只出现在网格里，**不进入** `app.invoke` / `app.open` 的能力面。安装包、绝对路径、运行选项仍只留在本机，安装 / 卸载不进机器人能力。离线安装包按「平台 × 格式」交给纯 Dart 的 `InstallerRegistry`：Windows `exe` 走 `Start-Process -Verb RunAs`、`msi` 显式走 `msiexec /i ... /qn /norestart`，macOS `dmg` 挂载后复制到 `/Applications`、`pkg` 交给 `installer`。`managedInstall=false` 的应用（如微信）只检测与启动，不显示安装包区。`AppCatalog.resolveExecutable` 是全项目唯一的系统安装应用可执行文件定位入口，本机 ID 探测（`RustdeskIdService`）与受控调用都复用它。
- **受控调用服务**：`AppInvocationService` 把「spec 归属 → 平台支持 → 参数校验（schema、`enum` / `items.enum`、长度、正则）→ 解析可执行文件 → 渲染 argv → 进程执行 → 结果分类」固定成一条链，进程启动 / 安装探测 / 路径定位都可注入替身以便单测。可执行文件永远由代码决定，模型不能传路径；输出按上限截断，日志不记完整 prompt。
- **机器人调用**：`app.invoke`（`write`、默认关闭、`scriptable: false`）由 `BotCapabilities` 用 `app` + `action` + `args` 调用，执行端按 `app.invokeSpec(actionId)` 二次校验归属。它同时登记在 `BotWritePolicy.alwaysConfirmActionIds`：即使 owner 配了信任成员，也**每次都要本机确认**；确认卡片显示触发者、应用/动作和截断的参数摘要。另有只读的 `app.status`（`standard`、默认开启），只查 catalog 内应用的安装状态，不泄漏全量软件清单。
- **启动应用**：`app.open`（`write`、默认关闭、`scriptable: false`）只接受应用目录里 `launchable=true` 的应用 id，不接受路径或命令；执行端由 `AppCatalog.open` 按平台走 `open -a` / 直接启动，Flutter 侧同样登记在 `alwaysConfirmActionIds`。微信就是通过这个能力进入白名单的，不在 `app.invoke` 里伪造一个「打开」动作。
- **电源控制**：`system.power`（`write`、默认关闭、`scriptable: false`）支持关机 / 重启 / 锁屏 / 注销 / 撤销已排期操作；关机与重启默认延迟 60 秒执行（10~600 秒可调），工具回执先发回聊天室、倒计时内还能反悔。平台命令集中在 `lib/services/chat/system_power.dart`（Windows `shutdown /s|/r /t`、`/l`、`LockWorkStation`；macOS AppleScript + CGSession；Linux `shutdown -h|-r +m`、`loginctl`），macOS 没有关机撤销命令。它同时登记在 `BotWritePolicy.alwaysConfirmActionIds` 与 `everyTimeConfirmActionIds`：复杂任务的 10 分钟免确认窗口也不放行。
- **启动自定义程序**：`app.launch`（`write`、默认关闭、`scriptable: false`）只接受 owner 在「本机助手 → 可启动程序」里登记的 id 或名称，路径与启动参数由 owner 决定、模型不能传；清单落在 `<数据目录>/chat/launch_targets.json`（`LaunchTargetStore`），工具说明与参数按清单动态生成，变更后重新注册。它同时进 `alwaysConfirmActionIds`。
- **打开网址**：`system.open_url`（`write`、默认关闭、`scriptable: false`）只接受 `http` / `https` / `mailto`，拒绝 `file:` / `javascript:` / `data:` 等协议；Windows 走 `rundll32 url.dll,FileProtocolHandler`，macOS `open`，Linux `xdg-open`，实现集中在 `lib/services/chat/system_url_open.dart`。
- **两端能力一致**：`packages/app_core` 同时被 Flutter 与 `agent/` 依赖；daemon 在 `serve` 里注册 `app.status` / `app.open`，Flutter 在 `BotCapabilities` 里注册同名动作。`app.invoke` 仍按 B 决策不迁入 daemon，需要 CLI 类调用时走 runtime 脚本。
- **运行选项**：支持会话复用的应用（当前为 WorkBuddy）在「应用 → 运行选项」提供 owner 本机开关：是否追加 `-y`、是否用 `--resume <session_id>` 续接上次 CLI 会话、是否清空已记录会话。它们保存在 `apps/config.json` 的 `_runtime` 段，默认关闭，模型与远程请求者都不能传这些开关或会话 id；CLI 成功返回的 `session_id` 由 `AppInvocationService` 自动记录，使同一会话可以跨多轮聊天室任务继续沟通。
- **程序调用**：自动化任务通过 `TaskApiHost.dispatch` 的 `app.invoke` / `app.status` 调用，由任务级 `TaskCapability.apps` 授权（任务编辑页的「允许调用已注册应用」开关），**不弹每次确认**——任务脚本是用户保存过的，不能现场生成命令或路径。两者与机器人共用同一个 `AppInvocationService`，规则不写两遍。注意 `AppInvokeSpec.timeout` 默认 120 秒可能长于 `AutomationTaskRunner` 的默认 10 秒任务超时，长调用需调大任务超时。
- **装配**：`main.dart` 创建唯一的 `AppManagerService` / `AppInvocationService`，并通过 `AppCatalogRegistry` 惰性读取组合根创建的 `AppCatalogStore`；`app.dart` 持有 `AppCatalogStore` 并注入 `AppDependencies`、`RemoteBotAgent`、`BotCapabilities` 与 `AutomationTaskScheduler`；数据目录切换时重建这些服务，避免指向旧目录。`app_core` 不持有数据目录，只读定义、执行契约与本机文件系统。

数据模型、能力分级与分阶段落地见 [apps-capability-plan.md](./apps-capability-plan.md)。

**使用面与管理面分开**：主力端应用页只做使用（订阅、安装、打开、只读说明）；
插件页保留「插件市场」「插件管理」入口，可下载安装/更新市场插件、安装本地插件包
并启停/回退/卸载。安装包归档、静默参数与运行选项在独立管理台 `manage_console/`
（现 `lg-admin/`，owner 账号登录，会话只存内存）；管理台插件页只读浏览市场目录与发布。
管理台与主程序共享同一份数据目录，写 `installed.json` 走 `PluginInstallService` 的
跨进程锁文件，主程序用 `LocalManageWatch` 轮询文件签名热加载；服务端管理接口接受
`ADMIN_TOKEN` 或 owner 会话（`resolveAdminActor`），审计记 `owner:<userId>`。
方案与分区见 [manage-console-plan.md](./manage-console-plan.md)。

## 标签工作区

日记分区的主显示区是一个标签工作区：日记本身是第一个标签，外部文本/图片文件是后续标签。

- `core/workspace_layout.dart` 是纯 Dart 模型：`WorkspaceTab`（日记/文件）、`WorkspaceGroupNode`（一条标签栏 + 一块内容区）、`WorkspaceSplitNode`（左右或上下拆分的两个子节点），以及管理它们的 `WorkspaceController`（开关标签、跨组移动、拆分、合并空分组、未保存标记）。树结构用二叉拆分表示，拖到分组边缘就是“把标签拆到新分组”。
- `widgets/workspace_view.dart` 负责把标签树画出来：标签栏、内容区、拖拽落点高亮。文件标签拖到内容区左右上下边缘会拆出第二栏，拖到中间则并入该分组；标签右键菜单里有“关闭标签 / 在右侧分屏打开 / 在下侧分屏打开 / 保存 / 复制路径”。日记标签不参与拖拽，但多标签打开时可在右键菜单里选左右/上下分屏（拆的是已有标签，不会复制出同一天的第二个编辑页）；分组里只剩一个标签时不提供分屏入口，避免产生空面板。
- `widgets/workspace_scope.dart`（`WorkspaceScope`）把工作区控制器下发给页面，页面里的“打开文件”入口直接复用它开标签，不再弹独立窗口。
- `widgets/file_editor_session.dart`（`FileEditorSession`）保存单个文件的内容、光标与未保存状态；`widgets/file_viewer_panel.dart` 只是会话的视图。这样标签在分屏之间搬家时界面会重建，但内容不会丢。
- 关闭带未保存修改的标签时会先弹确认框（保存 / 放弃 / 取消）；标签上有小圆点提示未保存，`Ctrl+S` 保存。

## 系统文件关联

- `services/file_association_service.dart` 用 `win32` 的注册表 API 在 `HKEY_CURRENT_USER` 下写三类键：`Software\Classes` 里的 ProgID（图标与 `shell\open\command`）和 `Applications\<exe>` + `SupportedTypes`（出现在“打开方式 → 选择其他应用”列表），以及 `...\Explorer\FileExts\<ext>\OpenWithList`（右键“打开方式”推荐列表）。全部只影响当前用户，不需要管理员权限，也不会抢走系统默认打开方式——双击 `.bat` 仍执行脚本。注意两个 Windows 陷阱：不能在扩展名键（如 `.bat\shell`）下注册自定义动词（会覆盖 ProgID 默认动作）；不能在 `HKCU\Software\Classes\<ext>\OpenWithProgids` 里引用第三方 ProgID（Windows 会拒绝回退默认 ProgID，双击弹“打开方式”选择框）。旧版本写入的这两类残留由 `register`/`unregister` 清理，清理时只删自己的值，不动其他软件的注册项。
- 注册项由设置里的开关控制（`screens/settings_dialog.dart`），发布版启动时会按配置自动同步一次，调试运行不自动注册，避免把开发中的程序写成默认打开方式。
- `services/single_instance_service.dart` 负责单实例：主实例独占打开配置目录下的锁文件，并在回环地址上开一个带令牌的监听端口；再次启动时（资源管理器“用 LGroup 打开”会带上文件路径）新实例把路径转发给正在运行的实例并激活它的窗口，然后自己退出。`windows/runner/main.cpp` 不再提前结束进程，否则 Dart 侧收不到要打开的文件。
- 命令行参数解析在 `SingleInstanceService.parseFileArguments`，启动时的文件由 `main.dart` 传给 `DoBuilderApp`，再交给 `HomeShell` 在工作区里开成标签。

## 应用痕迹

清理规则由插件包内的 `cleanup.json` 声明，`manifest.cleanup` 指向该文件（例如 `../lg-plugin/com.dobuilder.opencode/cleanup.json`），具体目录、进程名和默认重装命令不再硬编码在 Dart 里。`packages/plugin_core` 的 `parsePluginCleanupSpec` 在加载/安装时校验路径模板、可用变量、`childrenPrefix`、进程名等。宿主 `services/trace_cleaner_service.dart` 只提供通用扫描、删除、结束进程与执行重装命令的能力；`services/plugins/app_trace_actions.dart` 把这些能力暴露为 `app_traces.*` 动作，动作只使用调用方插件自己的 `PluginInvocationContext.cleanup`，不接受动作参数传入目标路径。`$HOME`、`$APPDATA`、`$LOCALAPPDATA`、`$TEMP` 等固定变量由宿主展开，展开后的路径仍经过 `isSafeCustomPath` 过滤。旧的 `AppTracesPage` 及其对话框/展示组件已删除。

## 网络信息

本机 IP 已迁为随包分发的声明式插件（`../lg-plugin/com.dobuilder.network/`，默认不安装），页面由包内 `ui.json` 声明，`PluginUiActionRegistry` 提供 `network.load` / `network.public_ip` / `network.clear_history` 宿主动作；公网出口查询与局域网地址读取在 `services/network_info_service.dart`，历史记录存 `data/network_ip_repository.dart`。分身后台动作 `network.public_ip` 由 `PluginCatalog.hostActions` 独立声明，不随插件卸载消失。

## Hosts 编辑

Hosts 已迁出为声明式插件包 `../lg-plugin/com.dobuilder.hosts/`（默认不安装，未安装时插件页不出现，卸载后同样消失）。页面由包内 `ui.json` 声明，宿主动作 `hosts.load` / `hosts.save` / `hosts.apply` 在 `services/plugins/hosts_actions.dart`：`apply` 只对传入文本做结构化的启用/停用/删除/新增/编辑，不接受路径参数；`save` 才写系统文件并复用 `HostsService` 的备份与 UAC 提权。动作只允许官方插件调用。旧原生页面与内置包已删除。

## SQLite 编辑工具

SQLite 编辑工具已迁出为声明式插件包 `../lg-plugin/com.dobuilder.sqlite_editor/`（默认不安装，未安装时插件页不出现）。SQLite 驱动留在宿主（`sqflite_common_ffi`），通过 `sqlite.open/close/tables/table/page/row.*/exec` 这组 **Host API** 暴露：`sqlite.open` 校验 SQLite 文件头并建立 `PluginSessionStore` 会话，插件只保存 `sessionId`；表名、列名、rowid 与 values 都由宿主按 schema 校验，原始 SQL 只走 `sqlite.exec` 并由页面二次确认。DSL 增加 `dataGrid.columnsBind` 支持动态列，插件 SDK 口径见 [plugin-sdk.md](./plugin-sdk.md)。

## 插件事件订阅

`lg-plugin-engine/packages/plugin_engine/lib/src/plugin_event_bus.dart`（私有引擎仓）是宿主侧的事件总线：事件流是「宿主 → 插件页」的单向通道，插件不需要发起动作调用就能收到事件。插件页在 `ui.json` 顶层声明 `subscriptions`（`id` / `source` / `channel?` / `onEvent?`），`widgets/plugin_ui/plugin_page_host.dart` 在页面打开时订阅、销毁时取消；事件到达后由 `plugin_ui_controller.dart` 写入 `state.events.<id>`（信封含 `name` / `source` / `at` / `data`），并按 `onEvent` 调用处理动作。宿主动作可用 `PluginInvocationContext.publishEvent(...)` 往通用源 `plugin.event` 广播；首个真实事件源是 `reminder.due`（`modules/dashboard/application/reminder_service.dart` 在提醒到点时推事件，频道为提醒来源）。契约见 [plugin-ui-spec.md](./plugin-ui-spec.md) §3.3。

## 启动项管理

启动项已完全迁出为声明式插件包 `../lg-plugin/com.dobuilder.startup/`：未安装时插件页不出现，也没有原生 Dart 回退。页面由包内 `ui.json` 声明，宿主动作 `startup.load` / `startup.set_enabled` / `startup.delete` / `startup.add` / `startup.copy_command` / `startup.export` 在 `services/plugins/startup_actions.dart`，底层仍是 `services/startup_item_service.dart` 的注册表与启动文件夹读写。这些动作在 Host API spec 里限制为官方发布者 + 市场/内置来源，且不信任插件传来的位置：条目必须落在 `StartupItemService.isTrustedItem` 的白名单内（三个 Run 键、三个 StartupApproved 键、两个启动文件夹）。

## 清理

C 盘清理已迁出为声明式插件包 `../lg-plugin/com.dobuilder.cleaner/`（默认不安装，未安装时插件页不出现，卸载后同样消失）。页面由包内 `ui.json` 声明，宿主动作 `cleaner.scan` / `cleaner.clean` 在 `services/plugins/cleaner_actions.dart`：扫描逐项上报进度，清理只接受已知清理项 id（或按行布尔数组映射），删除仍在 isolate 里执行。旧原生页面与汇总/分类卡片已删除。

## 数据安全

`screens/data_security_dialog.dart` 负责数据目录切换与恢复编排；恢复前输入主密码的对话框在 `widgets/backup_password_dialog.dart`。

保险箱内容按「依据」组织：`models/vault_basis.dart` 是种类目录（文件夹凭据 / 密码凭据）与界面名称的唯一来源，保险箱页按目录顺序渲染、用 switch 穷尽分派区块；新增种类的步骤与边界见 [vault-basis.md](./vault-basis.md)。

## 备份

`screens/backup_page.dart` 只保留配置与同步编排，备份位置的状态文案在 `core/backup_destination_text.dart`，备份概览在 `widgets/backup_overview_card.dart`，备份位置条目在 `widgets/backup_destination_tile.dart`，百度配置与备份说明在 `widgets/backup_settings_cards.dart`，统计卡片、面板、状态标签等展示组件在 `widgets/backup_widgets.dart`。

备份会同时上传日记正文、附件与 `diary_annotations.db`（加密为 `diary/diary_annotations.db.dbb`），恢复时一并写回；恢复前后由 `DiaryReminderService.suspend()` / `resume()` 释放并重开元数据库连接。

宿主不再有任何内置音乐概念：曲目、歌单与音频文件统一由资料库 `library/`（`library.*` 插件 API）托管并随资料库备份，不再单独扫描 `music_data/` 或 `music.db`。历史遗留的 `music_data/` 与 `music.db` 由官方音乐插件 `com.dobuilder.music` 首次打开时通过通用宿主动作 `files.data.resolve / list / rename` 与 `sqlite.open / table / exec / close` 自行读取，再用 `library.item.import` 入库、`library.item.resolve` 换算 `library://item/<id>` 引用迁移歌单；宿主只提供通用数据目录/数据库/资料库能力，不再保留 `library.music.*` 特判。通用播放能力 `audio.playback.*` 落在 `services/audio_playback_service.dart`，只按文件路径播放，不依赖任何曲库模型。

`services/backup/backup_service.dart` 是备份域的编排入口。配置/状态、加密、传输、回收站和快照已分别拆到 `backup_config_store.dart`、`backup_cipher.dart`、`backup_transport.dart`、`backup_trash.dart` 和 `backup_snapshot.dart`；`BackupService` 仍负责位置管理、待同步扫描、同步编排、容量查询和回收站 UI 状态。同步过程会往任务中心写一条带实时进度的记录，任务页能看到每个备份位置的完成数和错误原因。百度网盘容量通过 `BaiduDriveClient.fetchQuota()` 调用官方 `GET /api/quota`（复用现有 token 自动刷新，无需新凭据），由 `BackupService.refreshQuota()` 缓存并通知界面；备份页的百度卡片展示总容量/已用/剩余、占比条与到期提醒，失败可点刷新重试。容量查询与上传、回收站共用同一个 HTTP client，并发调用共享同一次请求。进一步拆分、大文件流式备份等优化项见 [optimization-backlog.md](./optimization-backlog.md)。

## JS 控制台（官方插件）

应用内没有内置 shell 终端；QuickJS 命令行已改为官方声明式插件 `../lg-plugin/com.dobuilder.js_console/`（`manifest.json` + `ui.json`），不再占顶部内建快捷入口。运行时仍在宿主：`services/js_console/js_console_service.dart` 持有按数据目录缓存的常驻 QuickJS runtime（`flutter_qjs_next`），负责表达式判定、括号未闭合时续行、历史记录与输出缓冲；`services/plugins/js_console_actions.dart` 暴露 `js_console.load / submit / clear / reset / recall`（仅 `com.dobuilder` 官方插件可调用），把输出行、历史命令与状态映射为插件页 `state`，承接输入框 `form.input` 与按钮动作。每行执行有 3 秒中断和 64 MiB 堆上限，避免死循环冻住界面；历史命令仍存在 `config.json` 的 `consoleHistory`。

## 终端聊天室

「终端聊天室」页供同一个人名下的多台终端互发文本和文件、协调跨设备操作，不是面向多用户的社交群聊。终端凭据由本机向固定 Worker 自动申领，Worker 地址写死为 `kDefaultChatServerUrl`（`https://chat.laizutuan.com`），客户端不提供修改入口；服务器部署与运维属于独立管理员客户端，不在主客户端设置里。

- `models/chat_models.dart` 是协议与纯逻辑的唯一来源：凭据与消息模型、显示名规范化（`normalizeChatDisplayName`，长度上限与服务端一致）、消息分组规则（`startsNewChatGroup`：换人、换类型、系统提示、间隔超过 5 分钟就另起一块）、日期分隔（`chatDayStarts` / `chatDayLabel`）。
- `services/chat/chat_service.dart` 是一台终端的连接：WebSocket 收发文本与文件、上传下载、断线自动重连。显示名分两段：用户自定义名存在 `ChatCredentials.displayName`（凭据文件经 DPAPI 保护），握手时随 `auth` 帧上报；改名走 `rename` 帧，服务端改掉成员名并广播，客户端据此同步自己的名字。
- `screens/chat_page.dart` 只做页面编排：连接与重连、消息列表（分组显示、日期分隔、新消息自动贴底）、输入框（回车发送，Shift+回车换行）、上传进度、成员抽屉与改名对话框。聊天页固定使用一个房间（`kChatDefaultRoom` = `lobby`）：房间不提供切换入口，连接时也固定用默认房间，不看凭据里存的房间名；服务端仍是「一个房间一个 Durable Object」，多房间能力留着但客户端不用。`widgets/chat_member_sheet.dart` 是成员抽屉本身。
- 群组（会话单位）：聊天页左侧是群列表，默认群「大厅」= 不带 `topic_id` 的消息，所有终端可见、没有删除入口；「任务群」是手工协作主题，创建时指定参与终端（至少一个，主终端可后改）。群列表由 `TopicsPage(navigation: true)` 渲染，**只列任务群**。自动主题已退役（2026-12-11）：大厅 `@` 分身不再偷偷建隐藏主题，任务不挂主题、结果与审批卡都回大厅，存量自动主题由服务端归档并在 30 天后清理。`ChatService.groupMessages` 按当前群给出会话视图：默认群从房间消息流过滤 `topicId == null`，任务群用 `topic_messages` 时间线；顶部翻页（`loadOlderGroup`）、机器人上下文（`list_messages` / `_systemPrompt`）都跟着当前群走。**这是视图层分组**：服务端仍按房间广播、`topic_messages` 也不校验群成员，真正的进群权限（L1）尚未实现。
- 复杂任务（`kind=complex`，2026-12-13）：任务群之外的第二类会话，**唯一执行分身 × 一个应用动作 × 一个项目 的持续对话**。创建时强制「终端恰一台、应用动作与项目必填」，动作必须带 `instruction` 参数；每条消息直接派发给那台分身（跳过 `bot_parse`），应用会话 id 存在 `topics.app_session_id` 上、随任务下发并回写，确认交给执行端本机闸门（首次确认 + 本任务 10 分钟免确认）。它与任务群共用同一套时间线/分页/归档，但消息、群列表与首屏历史都按 `canSeeTopic` 做 1:1 过滤（只有创建者与执行分身可见）。设计与边界见 [complex-task.md](./complex-task.md)。
- 服务端在 `server/src/room.ts`：一个房间一个 Durable Object，`auth` 帧校验终端凭据后回 `ready`（含最新一页历史、成员、群与设备名册），`rename` 帧改本连接的名字、写回 D1 的 `terminals.display_name`，并广播一条系统消息让房间里的人看到改名。
- 设备助手：每台装了 App 的终端由常驻代理 `RemoteBotAgent` 自注册一个「用户名 + 的机器人」，默认同时具备两组能力——房间级聊天工具（`list_messages` / `list_members`，读常驻代理已加载的聊天窗口）与本机领域动作。**派发权限是固定规则**：分身只接受主终端调用，主终端不接收其他终端的任务（自己 @ 自己的设备助手除外）；客户端不再提供「允许远程助手使用本机」或「允许其他成员使用」这类开关，非主终端的派发由服务端入口直接拒绝。`services/chat/bot_capabilities.dart` 注册领域动作，`services/chat/bot_capability_catalog.dart` 是能力名称/领域分组（`BotCapabilityDomain`）/风险级别/默认开关的唯一来源，`services/chat/bot_capability_settings.dart` 把 owner 改过的开关存到 `chat/bot_capabilities.json`（`standard` 默认开、`sensitive` 默认关、`write` 默认开但每次经聊天确认卡片授权）。关闭的能力不上报给服务端、不进给模型的工具列表，脚本沙箱同样过滤。`app.invoke` / `app.status` 是外部应用能力（见「应用管理」），前者默认关闭且强制每次确认，后者只读默认开启。`BOT_DEFS` 默认为空；需要房间级公共助手时才配 `type=local` 的静态条目。聊天页「本机助手 → 能力设置」（`widgets/bot_capability_dialog.dart`）是唯一入口；改动后 `RemoteBotAgent.refreshRegistration()` 更新设备档案并重连。
- 历史消息存在每个房间 DO 内置的 SQLite `messages` 表，按自增 `seq` 做 keyset 分页（不用 `OFFSET`）：`ready` 只回最新 50 条，客户端滚动到顶部再用 `history` 帧向前翻；服务端 `PAGE_LIMIT = 50`（上限 100），保留 `RETENTION_DAYS = 400` 天，由 DO alarm 每天清理。旧版本的 `history` KV 数组在 DO 初始化时自动导入并删除；客户端内存里不再按固定条数裁剪。

改名是两层的：本地保存保证下次重连沿用，服务端写回保证换设备或重装后仍是同一个名字。客户端上报空串表示「没有自定义名」，服务端回落到终端记录里的名字，再回落到终端标签（设备名）。终端身份由远端固定，客户端不提供重新申领入口；换 Worker 地址时沿用已保存的自定义名，避免把用户起的名字冲回设备名。

测试：`test/chat_service_test.dart` 用本机假 Worker（`test/support/fake_chat_server.dart`，真的 WebSocket 连接）验证握手帧、改名帧与消息帧；`test/chat_page_test.dart` 验证回车发送、Shift+回车换行、改名落盘、未读提示，以及「只有一个房间」（页面无切换入口，握手始终用默认房间）。

「主力端 / 分身端」双构建产物方案见 [dual-artifact-design.md](./dual-artifact-design.md)：同一仓库产出带数据的主力端与无数据的后台 Agent，分身不做数据同步或角色替换；分身任务只允许持有控制权租约的主终端派发。分身的执行器定位、组成与当前能力边界见下一节。

「终端」（终端平台）是主力端管理终端的唯一入口（`lib/screens/terminal_platforms_page.dart`）：平台目录来自 `core/platform_core/lib/terminal_platforms.dart`——**主终端平台**当前 Windows / 鸿蒙；**分身平台** macOS / Linux / Windows 均已支持（Windows 只出无头 worker，无独立 Flutter 分身 UI，真机回归遗留项见 `doc/windows-agent-plan.md`），与 `core/agent_platforms.dart` 的配对就绪状态保持一致。平台是静态目录，实例是账号下的席位；四个名词（主终端平台 / 主终端实例 / 分身平台 / 分身实例）见 [terminal-management.md](./terminal-management.md) §0。页面顶部先放账号资源卡（当前账号、主终端实例 x/2、分身实例 y/4、在线与激活摘要）；主终端按槽位展示：桌面主终端与移动主终端各 1 个槽位固定占一行（桌面 2/3、移动 1/3），未登录只显示空槽位、不展示在线状态，登录后显示实例与真实平台（移动槽位可能是 Android 或鸿蒙）；分身去掉平台分组，直接按席位网格展示、一行 4 个，空席位以占位卡呈现——**未接入 / 待配对 / 离线 / 已停用都要列**，一台设备 = 一个名额 = 一个实例；主终端实例在线时标「激活 / 待机」。角色由构建产物决定，页面不提供切换；分身端不显示该页。应用页按应用声明的平台标注「主终端 / 分身」，映射也走这份目录。插件与插件动作也声明终端兼容性（角色 / 平台两维，空集合表示不限），工具页、快捷入口与 `plugin.invoke` 在各端按同一份声明过滤。名额状态、配额、配对码回读与「已绑定但从未上线」判定见 [terminal-management.md](./terminal-management.md)：`terminal_slots` 是唯一席位账本，写入统一走 `server/src/seats.ts`，一个账号 2 个主终端席位 + 4 个分身席位，终端与账号页读同一份 `limits`。内置像素头像见 [pixel-avatar.md](./pixel-avatar.md)。

群列表另有独立入口「下属聊天室」（`lib/screens/cloud_rooms_page.dart`）：列出大厅、任务群与复杂任务，点选后回到终端聊天室；它复用首页持有的同一条连接，不新建房间、不切换 WebSocket。Windows 主终端的聊天与执行也已合并成一条 WebSocket（auth 帧 `roles: ['agent','chat']`）：`RemoteBotAgent` 创建唯一的 `ChatService`，首页 / 聊天页借用同一实例，不再各建一条；旧客户端与鸿蒙主终端仍是 chat / agent 两条。主终端的两个大模型 agent 配置集中在「智能代理」（`lib/screens/brain_page.dart`），Key 仍由保险箱加密。

鸿蒙端（`harmony_primary/`）是**第二台主终端**，与 Windows 共用同一套账号与终端名额：登录邮箱 + TOTP 后按 `artifact=primary` 领取终端，聊天连接（`role=chat`）负责收发消息、心跳续租与接管/让出控制权，执行连接（`role=agent`，`deviceKind=primary`）接收 `bot_parse`、调用云端 LLM 解析后回 `bot_parse_result`。控制权用服务端 `control_lease`（`holder_terminal_id` + `epoch`）保证同一时刻只有一台主终端处于激活状态，由其解析、派发与审批；另一台在线待机。激活者可在控制权横幅中指定在线继任主终端定向移交（`control.handoff`），掉线 120s 后服务端按主终端席位顺序自动交给在线待机主终端；激活者在线时待机端不能强抢，原激活者回线不自动抢回。鸿蒙第一版只做云端模块（聊天、分身派发、审批、控制权），不注册本机能力、不执行任务、不读写本机日记 / 工程 / 保险箱。替身（`role=proxy`、一次性替身码与 `stand_in/` 网页）已下线，详见 [multi-primary-terminal-plan.md](./multi-primary-terminal-plan.md) 与 [stand-in-design.md](./stand-in-design.md)（历史设计）。

## 分身：分布式远端执行器（satellite）

分身不是「第二台主力端」，而是**由主终端编排的受控执行节点**：一台机器 = 一个名额 = 一条云端 WebSocket（auth 帧声明 `roles: ['agent', 'chat']`，执行与聊天复用同一条连接）；主终端把结构化任务或现场脚本派下来，分身在本机执行并回报。多台分身各占一个名额、按设备定向派发，**不做负载均衡与故障转移**（一次任务只落一台设备）。

三个部分，边界固定：

| 部分 | 落点 | 职责 |
| --- | --- | --- |
| 常驻内核 | `lg-agent-worker` 仓库的 `agent/`（纯 Dart，`dobuilder-agent serve`） | 协议、凭据、连接、能力白名单、控制面、项目注册表；不 import Flutter，**也不 import QuickJS** |
| 运行时 | `dobuilder-runtime` sidecar | 承载 QuickJS（vendored FFI）执行 `runtime.run` 脚本，提供 `app.fs` / `app.exec` / `app.git` / `app.project` 宿主 API |
| 前端（可选） | CLI（`pair` / `serve` / `status` / `rekey` / `ctl`）与 Flutter 分身 App | 只做托管与可视化；不注册能力、不持有 `role=agent`（收敛目标，现状见 [satellite-cli-first-consolidation.md](./satellite-cli-first-consolidation.md)） |

两条通道，不能混：

- **远端**：`wss://<worker>/ws`，握手 `role=agent`（可选 `roles: ['agent','chat']`、`purpose=executor|relay`）并上报 `capabilities` / `capabilitySpecs` / `writeCapabilities` 与设备信息；承接 `bot_task`、回报任务状态、接收 token 轮换、处理只读 `*.query` 中继帧。只有 `purpose=executor` 的连接能写 `device_bots` 与 `terminals.online`，其余连接不得覆盖设备在线状态与能力清单。`capabilitySpecs` 里每项是 `{id, description, write, risk, parameters}`，元动作（`app.invoke` / `plugin.invoke`）额外带 `actions: [{id, description, parameters}]` 子动作清单——子动作的参数 Schema 才是真实契约，服务端按条透传、解析提示词逐条打印，不要写回 description（描述会被截到 240 字，见 [apps-capability-plan.md](./apps-capability-plan.md) §7.2）。设备信息里的 `version` 不是语义版本，而是 `AgentBuildInfo.label`（`0.1.0+<sha7>.<yyyyMMdd>[-dirty]`，≤32 字符）：分身是编译产物，装到目标机后代码就冻住了，只报 `0.1.0` 时主终端无法判断设备是旧构建还是新构建。
- **本地**：Unix socket `worker.sock` 控制面，CLI 与 Flutter 前端读状态 / 任务 / 日志、提交配对与改名。Windows 尚无控制面，当前 Windows 上 UI 仍是执行宿主（P3 待补）。

定位边界（防止再被当成通用 RCE）：

- **不是任意远程执行**：能力由 daemon 注册表声明，服务端只投递声明过的动作。分身默认注册 `runtime.shell`（通用 shell 通道，Linux / macOS / Windows），桌面主终端的 `BotCapabilities` 也注册同名能力（默认关闭，需在设备能力里显式开启），因此边界明确落在「**审批由名额策略决定**（`confirm` 人工确认、`auto` 复核器 approve + `allowWriteAuto`、`trust` 完全信任；执行端只接受 `user` / `llm` / `trusted`）+ **非特权系统用户 + `NoNewPrivileges`（Linux）+ 目录 jail（工程 / 实例目录 / `shell.roots`）+ 平台各自的文件系统隔离**」上，而不是命令白名单；`runtime.run` 的路径 jail、force-push 守卫、写前快照 / 回滚 / replay 继续保留。
- **不持有主力端数据层**：`diary.*` 只是查询中继，解密与读取都在主终端执行，分身不解密、不落库；宿主不再提供 `music.*` 只读查询领域（音乐已插件化，音频元数据走资料库）。
- **能力面仍在收敛**：`reminder.create` / `notify` / `app.status` / `plugin.invoke` / `automation.run` 未迁入 daemon；`project.push` / `app.invoke` 按 B 决策由 runtime 脚本覆盖（明细见 [satellite-cli-first-consolidation.md](./satellite-cli-first-consolidation.md) §1.2 / §4）。

### 远程动作回执硬规则（禁止假成功）

任何远程动作（主终端派发的机器人工具调用）回执必须**严格区分「已受理」与「已执行」**，以下表述一律算假成功，禁止出现：

1. **"受理即 `ok:true`"**：进程 fork 完、命令拼完、排期登记好就立刻回 `ok:true`，不等待执行结果。排期类动作（关机/重启带延迟）可以立刻回 `ok:true + scheduledAt`，但必须有真实的排期证据（daemon 记录、系统命令返回、AppleScript/helper 触发），不能只是"我打算做"。
2. **detached / nohup 丢弃 stderr**：`Process.start(mode: ProcessStartMode.detached)` 或 `&` 末尾执行的命令，如果不捕获 stderr / 退出码，一律算假成功。macOS 关机 helper 缺失时必须回到「分身进程计时 + 前台 osascript」，不能再 detached 丢结果。
3. **静默回落本地**：远程设备缺能力、离线、锁屏、helper 缺失时，不能悄悄改在执行端本机执行（`system.power` 变成本机关机）。必须明确回 `ok:false + code:unsupported|device_offline|target_locked|helper_missing`。
4. **空载荷 / 通用错误**：执行端拿不到真实结果时不能回一个"操作完成"的壳子。任何 `ok:true` 必须带以下证据之一：`exitCode:0`（进程返回）、`scheduledAt`（真实排期时刻）、`text`（可读输出）、或者在审计文件里有对应记录。

**实现指引**：

- `SystemPowerController` 是所有电源动作的统一出口（`packages/app_kit/lib/services/chat/system_power.dart`），必须由它保证回执真实性；macOS 无 helper、锁屏、自动化权限被拒三种情况都必须回 `ok:false`。
- 其他动作（`app.invoke`、`runtime.run`、`app.launch`、`system.open_url`）各自的执行器必须直接 `await Process.run` 拿退出码，禁止 `Process.start` 不读结果。
- 新增 `BotActionAuditor`（`bot_capabilities.dart` 内）统一写 `chat/device_action_audit.jsonl`，所有写动作在返回前追加一条。**审计记录本身不决定 ok/fail，但 ok:true 必须在审计里能找到对应 entry**。
- CI 门禁 `tool/check.ps1` 在 `grep_forbidden_patterns` 里加一条 `Process\.start\(mode:\s*ProcessStartMode\.detached\)`；`test/remote_bot_agent_test.dart` 里有一条"假成功算回归"的用例，断言执行端 detached 路径不可达。

相关文档：运行时引擎设计 [satellite-runtime-engine-plan.md](./satellite-runtime-engine-plan.md)、当前架构与提交 [satellite-runtime-engine-handoff.md](./satellite-runtime-engine-handoff.md)、部署与自检 [agent-deploy.md](./agent-deploy.md)。四盒子与五条不变量见 [satellite-runtime-architecture.md](./satellite-runtime-architecture.md)。

## 任务基础层

`modules/task/` 提供通用调度与执行记录，供需要「离散到点动作」的模块复用：

- 纯值对象放在 `lib/models/task/`（`task_definition.dart` 的任务定义与 `task_status.dart` 的状态机），因为它们被 `models/task_record.dart`、`models/device_task_snapshot.dart`、自动化任务共用；运行实例 `models/task_run.dart` 带 `ChangeNotifier`，属于运行态，仍留在模块内。这样 `models/` 不会反向依赖 `modules/`。
- `scheduler/task_scheduler.dart`：内存中的待触发任务表，周期轮询到点分发；同一 id 重复注册只覆盖定义，周期任务间隔未变时保留原来的下次触发时间；上一次还没结束时下一次到期只记跳过，不并发执行；`runNow(id)` 供「立即刷新 / 测试提醒」使用；时钟与 tick 间隔可注入，便于测试。到点任务可声明 `TaskPrecondition`（引用指标观察模块的布尔指标）：不满足且 `deferWhenUnmet` 为真时进入内存延迟队列，指标满足后由指标监听补跑一次，超过 `deferDeadline` 按过期跳过并触发 `onDeferredExpired`；`runNow` 手动执行绕过前置条件。延迟队列不落盘。
- `scheduler/scheduled_job.dart` + `task_schedule.dart` + `task_precondition.dart`：任务 id（全局唯一、稳定）、归属模块 `owner`、展示名、一次性 / 周期计划、执行回调、可选的执行记录来源与前置条件。业务模块按 id 重排、取消或立即执行，不用列表下标。
- `records/task_center_service.dart`：跨会话执行记录中心（配置目录 `tasks.db`，最多 200 条，高频来源单独限量），任务页 `screens/tasks_page.dart` 按状态筛选展示。`begin` + `completeSuccess/completeFailed/completeSkipped` 用于有「进行中」状态的任务，`recordFinished` 用于一次性触发记录。
- 业务定义仍由各模块自己持久化，应用启动时重新注册；任务模块只持有内存调度，不保存待办。高频连续数据（音乐进度、系统信息流、倒计时数字）不进入任务调度。

## 数据大盘、提醒中心与实时面板

`modules/dashboard/` 承载两块职责：数据大盘整理并展示用户关心的数据流，提醒中心负责按时或按条件提醒用户。对外展示名分别为「数据大盘」「提醒中心」，内部 id、配置键与目录保持 `dashboard`。

- `domain/`：`DashboardPanel`（面板定义 + 指标 id + 展示类型 + 受控样式，不含 Widget）、`DashboardMetric`、`DashboardDataSource`、`DashboardRefreshResult`、`DashboardSnapshot`（全部面板 + 首页独立选择的 4 块 + 指标 + 刷新结果）、`AttentionRule` / `AttentionRuleState` / `AttentionEvent`（条件提醒规则、状态机与触发事件）。
- `application/`：`DashboardService` 管目录、页面/顶部选择、数据源生命周期与快照汇总；`PanelScheduler` 把拉取型刷新接到任务模块；`ReminderService` 管日记提醒；`AttentionRuleService` 评估规则并产出事件，`AttentionDelivery` 统一投递（toast / 确认弹窗 FIFO / 托盘 / 系统通知 / 提示音 / 静默，见下节）。
- `data/`：条件规则**定义**随提醒落在 `reminders/reminders.json`（`kind=condition`，账号级同步）；运行状态与未确认事件仍落在数据目录的 `dashboard_rules.json`（原子写入，按设备本地维护）。提醒本身也在 `reminders/reminders.json`，`data/core_reminder_repository.dart` 负责 UI 模型与内核模型的映射。
- `presentation/`：`dashboard_page.dart`（全部面板 + 提醒区段，首屏前 12、可展开）、`dashboard_panel.dart`（首页顶部 4 槽位）、`dashboard_manager_dialog.dart`（顶部面板与刷新设置）、`attention/`（规则编辑、确认弹窗、待确认列表、无界面宿主）、`reminders/`、`cards/`。

CLI 优先收口（2026-12-14）：三个内置模块共用纯 Dart 包 `packages/module_core`。它提供数据目录解析、`<数据目录>/<module>/snapshot.json` 原子快照、数据大盘纯 Dart 契约与 `ModuleBackends` 接口；`capability_core` 的 `builtin.tasks.records` / `builtin.reminder.*` / `builtin.dashboard.snapshot` 由它组装成同一份描述符，agent 与 Flutter 各自注入 backends。UI 不 spawn CLI：提醒直接走 `reminder_core` 的同一份 JSON；任务中心与数据大盘由 Flutter 在写入/刷新后导出只读快照，CLI 读同一份文件。任务写操作与实时采集仍归主力端，详见 [capability-module-plan.md](./capability-module-plan.md)。

`composition/dashboard_catalog.dart` 是内置装配点：把内置贡献与插件贡献合并成面板目录、数据源与内置面板的声明式卡片绑定，校验 id 唯一、指标前缀与数据源存在，并按 `TerminalCompatibility` 过滤。插件通过 `AppPlugin.dashboardContributionId` 关联 `composition/dashboard_contributions.dart` 中的声明；声明只有元数据、指标和数据源，不含 Widget，卡片统一由声明式 UI 引擎渲染。内置声明式包与已安装插件则在 `composition/plugin_dashboard_bridge.dart` 按 manifest 的 `dashboard.panels` 动态补面板，启用/停用、安装/卸载后经 `DashboardService.applyCatalog()` 热替换目录；`main.dart` 在 `runApp` 前依次调用 `DashboardCatalog.install()` 与 `PluginDashboardBridge.install()`，随后装配 `AttentionRuleService` / `AttentionDelivery` 并订阅 `DashboardService` 快照，方案见 `doc/plugin-standardization-plan.md`。

widget 宿主化（2026-12-14，2026-12-16 扩展；2026-12-20 全面移除宿主专用卡）：插件与内置面板都用 `ui.json` 提供卡片组件与配置界面，由 `modules/dashboard/presentation/dashboard_card_ui.dart` 用 `PluginUiRenderer` / `PluginPageHost` 渲染，经 `DashboardCardRegistry.registerDsl` 按面板 id 注册；安装态插件由 `composition/plugin_dashboard_bridge.dart` 动态注册，卸载时 `unregisterDsl` 清理。`DashboardCardRegistry` 只接受声明式绑定，没有任意 Widget 构建器；没有卡片的面板统一落到 `DashboardMetricCard` 的四选一模板。快照指标注入 `state.metrics`（指标 id 按 `.` 拆成嵌套 map）、`state.metric`（面板首指标）、`state.result`（刷新结果）与 `state.panel`，顶部/页面区分注入 `env.compact`；卡片宿主统一加内边距，宿主动作 `dashboard.refresh` / `dashboard.open_settings` 由 `DashboardCardDispatcher` 补齐，其余委托插件执行器。manifest 的 `dashboard.panels[].tick` 由宿主定时调插件动作，`format: countdown` / `duration` 在 Dart 侧重绘，脚本不持有定时器；`color`、`tone`、`icon` 支持 `state` / `form` 绑定，`progress` 另有 `tone` / `thickness`，`column` 支持 `justify`，`button` 支持 `icon` / `tooltip` / `compact`。外壳尺寸、三态与组件白名单仍由宿主控制（见 `doc/plugin-ui-spec.md` §4.7），方案与迁移状态见 `doc/plugin-standardization-plan.md`。

刷新与记录：`DashboardService.attach()` / `detach()` 由首页面板与大盘页共同引用计数。拉取型数据源由任务调度器按间隔刷新并写执行记录；流式数据源只订阅通知，收到通知时把指标增量写入同一份快照。页面固定展示全部面板，首屏默认前 12 块；顶部 4 块由账号级面板配置 `dashboard_panels.json`（`DashboardPanelStore`）独立选择并随 `dashboard_panels` 模块同步，`config.json` 旧键 `dashboardHomePanelIds` / `dashboardPlugins` 只在首次加载迁移一次并清掉。首页与大盘页消费同一份 `DashboardSnapshot`，规则引擎也只消费这份快照。

`services/plugins/app_plugin.dart` 定义工具型插件：标题、图标、页面/动作、配置入口，以及可选的 `dashboardContributionId`（只关联数据声明，不持有 Widget）。`composition/plugin_registry.dart` 仍是工具插件的唯一注册点，`screens/tools_page.dart` 按注册表渲染卡片。

OpenCode Go 额度与清理已合并为声明式随包插件 `com.dobuilder.opencode`（`../lg-plugin/com.dobuilder.opencode/`，默认不安装）。额度能力位于 `services/plugins/opencode_quota_service.dart`，请求 `GET https://opencode.ai/zen/go/v1/usage`，Key 保存在 `plugins.opencode_quota.apiKey`，由 `AppConfig` 统一做 DPAPI 保护；401/403 分别表示 Key 无效和未订阅 Go。四个额度面板全部由包内 `ui.json` 卡片渲染（`card_window.json` 与 `card_summary.json`，不再有宿主 `OpencodeQuotaCard`），数据源按大盘设置的刷新间隔拉取，只有面板被选中时才发请求。清理动作在 `services/plugins/app_trace_actions.dart`，插件只声明 `uses`，宿主按调用方插件包内的 `cleanup.json` 规则执行扫描/删除/结束进程/重装；规则由 `packages/plugin_core` 校验，路径模板只接受固定变量，展开后仍经过安全路径过滤。系统级动作仅官方插件可调用。

座右铭插件是纯本地、无需联网的面板示例：`services/plugins/motto_service.dart` 把座右铭列表、滚动间隔与样式保存在 `plugins.motto` 下（`mottos`、`intervalSeconds`、`fontFamily`、`fontSize`；旧版单条 `text` 会在加载时并成一条），通过 `ChangeNotifier` 通知订阅方。`composition/builtin_dashboard_cards.dart` 为旧版市场包提供通用声明式兜底卡（`motto.status` 兜底动作 + 1 秒 tick），轮播、样式绑定和编辑入口仍走 `ui.json` 组件与插件自己的配置界面；宿主不再保留 `MottoCard` 或 `MottoConfigDialog`。`models/motto_style.dart` 定义有限的字体/字号档位并在反序列化时归一化，避免手工改配置后下拉菜单无法匹配；卡片的行数与尺寸由固定高度的通用卡片模板约束。该面板不声明数据源，内容由用户手动修改，不参与定时刷新。座右铭已改为纯市场分发：内置包、`PluginCatalog` 描述符与 `PluginRegistry` 条目均已移除。插件包 `../lg-plugin/com.dobuilder.motto/`（1.0.2 起）自带 `card.json` 并在 manifest 里声明 `dashboard.panels`，卡片正文的切换用 `transition: {type: slide, direction: up}` 做上下衔接；轮播状态由宿主 `motto.status` 动作提供（`services/plugins/motto_card_status.dart`，字号按槽位封顶），插件只声明 `motto.load` / `motto.save` / `motto.status`。`composition/builtin_dashboard_cards.dart` 的兜底卡只保留给 manifest 里仍只写 `dashboard.contributionId` 的旧版市场包：`PluginDashboardBridge` 按 `PluginDashboardContributions.legacyPanelsByContributionId` 补面板声明，并给它接上内置兜底卡片（共用同一份轮播状态，过渡仍是淡入）。

提醒相关的展示统一收在 `modules/dashboard/presentation/reminders/`：`reminder_center_page.dart` 是侧栏「提醒中心」分区，分「通知」「日记提醒」与「条件提醒」三个区块（「通知」来自提醒中心内核，外部应用经 `remind` CLI 或收件箱投递、待确认后消失，见 `notice_section.dart`），顶部可配置全局提醒方式（默认方式、提示音、音量、后台托盘、后台系统通知），单条条件规则仍可在编辑器里覆盖。`reminder_panel_dialog.dart` 列出全部待提醒与历史，两个页签共用 `ReminderService`；`reminder_format.dart` 只放纯函数（排序、触发时刻兜底、倒计时与日期文案），供提醒中心与弹窗共用，不依赖任何 Widget。原来的 `reminder_dashboard_card.dart` 已删除——它既注册在大盘网格里又重复展示提醒列表，职责与新分区冲突。提醒到点由 `modules/task` 分发；日期标记与当日列表仍由日记页展示，但不再拥有调度。

### 提醒到达链路（唯一允许主动打扰的功能）

「提醒」与「聊天消息到达」是产品里仅有的两个允许主动打扰的来源，其余模块的提示只在自己页面里出现。提醒落到代码上分三层：

1. **到点 / 触发**：`ReminderService` 按每条提醒向任务调度器注册一次性任务；启动与恢复时调 `checkDue(aggregate: true)` 补跑，一次命中多条只出一条汇总横幅（`DiaryReminderNotice.summaryCount`），避免开一夜后逐条补弹。
2. **投递**：应用内横幅（`reminder_banner.dart`）只是第一层；`DiaryReminderService.onNotify` 在主力端接 `AttentionDelivery.deliverReminder`——前台只补提示音，后台/最小化时按偏好写托盘提示（`TrayService.notifyAttention`）、发系统通知（`services/desktop_notification_service.dart`：Windows PowerShell toast + 登记 AUMID、macOS `osascript`、Linux `notify-send`），任何一步失败都降级到下一层。全局默认方式选「静默」就是提醒总开关：只留应用内列表，不打扰。
3. **确认**：到点只写 `notifiedAt`（`isNotified`，语义是「已提醒」），用户点「完成」/「稍后」/「顺延」后才进 `done`。侧栏「提醒中心」角标、托盘角标与 `DeviceRuntimeStatus.reminders.unconfirmedCount` 统计的是「待确认」= 到点未确认的定时提醒 + 待确认通知（侧栏/托盘再加上条件提醒的待确认数），横幅自动收起不会让提醒无声消失。
4. **聊天消息到达（第二个受控主动打扰源）**：`ChatSession.onIncomingMessage`（App 级常驻连接，聊天页没打开也能收到）→ `ChatMessageAttention`。只提醒别人发来的文本/文件/助手结果，自己发送的回显与系统消息不提醒；窗口前台且正停在同一条会话时不打扰。规则：提示音默认播（内置音在 `<数据目录>/sounds/chat_message.wav`，可换成自定义文件），托盘图标闪烁只在窗口不在前台时做，**窗口回到前台（`TrayService.onWindowFocus` / `showWindow`）立即停止**。偏好存 `chat_notify_preferences.json`，与提醒投递偏好分开——改提醒音不会连带改聊天音。多条消息按 900ms 合并成一次提醒。入口在智能对话页头「更多 → 消息提醒」。

DeepSeek 时段插件已迁为官方随包分发的插件包 `../lg-plugin/com.dobuilder.deepseek_peak/`（`manifest.json` + `ui.json` + `card.json` + `main.js`，默认不安装）：时段判断、法定节假日数据、配色读写与在线补齐都在包内 QuickJS 脚本，面板由 `composition/plugin_dashboard_bridge.dart` 按 manifest 的 `dashboard.panels` 动态注册，安装/卸载后无需重启即可出现或消失。判定仍按官方计费口径（`https://api-docs.deepseek.com/zh-cn/quick_start/pricing/`）：北京时间周一至周五（不含中国法定节假日）9:00–12:00、14:00–18:00 为高峰，其余时段（含周末与法定节假日全天）为空闲，空闲时段价格为高峰的一半；法定节假日内置 2024–2027 年，缺少年份时由脚本按需在线拉取并缓存，失败继续使用内置数据。面板每 30 秒由宿主 tick 调脚本 `status`，倒计时由宿主按 `format: countdown` 每秒本地重绘，配色存 `PluginStorage` 的 `colors`；该面板不注册数据源。原先的 Dart 实现（`models/deepseek_peak_*`、`models/china_holidays.dart`、`deepseek_holiday_service.dart`、`deepseek_peak_card.dart`、`deepseek_peak_config_dialog.dart` 等）已删除，验证与迁移记录见 `doc/plugin-standardization-plan.md` §7。

`qr_code` 插件已迁为官方随包分发的插件包 `../lg-plugin/com.dobuilder.qr_code/`（`manifest.json` + `ui.json` + `main.js`，默认不安装）：页面由声明式 `ui.json` 渲染，`main.js` 编排参数并调用宿主动作 `qr.generate` / `qr.save`；二维码编码与 PNG 输出复用纯 Dart 包 `packages/builtin_core`（与 daemon 的 `builtin.qr.generate` 同一份实现），输入最多 256 个字符，可另存为图片，全程不联网。原先的 `screens/qr_code_page.dart`、`PluginRegistry` 与 `PluginCatalog` 中的 `qr_code` 条目已删除，卸载后页面与入口不再出现。

「音乐键盘」插件（`keyboard_music`）是目前唯一带原生实现的插件。`windows/runner/keyboard_music.cpp` 在**独立线程**安装 `WH_KEYBOARD_LL` 低级键盘钩子并返回 1 拦截按键——钩子要求安装线程自己泵消息，放到 UI 线程会被界面卡顿连累，超时还会被系统静默摘钩；`windows/runner/keyboard_music_audio.cpp` 用 winmm waveOut 输出启动时合成的音色，混音也在独立线程，不经过 Dart。音色分三种风格（`style`：木琴 `marimba` 默认、8-bit 芯片音 `chip`、打字机 `typewriter`），只有字母/数字/符号键换音源，鼓组共用；木琴与芯片音预生成五声音阶的 12 个音，每一行独立按扫描码从左到右升音，行与行之间不累积。Dart 侧 `services/plugins/input_keyboard_capture.dart` / `audio_synth.dart` 把原生能力包成通用端口，`keyboard_music_service.dart` 只负责通道与窗口兜底；插件包 `../lg-plugin/com.dobuilder.keyboard_music/` 的 `main.js` 用 `ui.keyGrid` 画虚拟键盘，高亮由宿主状态通道直接推送。**不要在同一进程注册键盘 Raw Input（`RegisterRawInputDevices`）：Windows 会因此不再给该进程的 `WH_KEYBOARD_LL` 钩子派发按键，捕获会立刻失效。** 原生侧曾用 Raw Input 做钩子存活看门狗，结果反过来让钩子收不到按键，已移除；钩子是否还在工作改用“自证”观察：钩子回调每收到一次 `HC_ACTION` 就把 `hook_events_` 加一并记下 `GetTickCount`，Dart 侧 `KeyboardMusicService` 每 2 秒取一次 `diagnostics` 快照（钩子计数、最近一次按键距今、音频状态、写失败与重开次数），页面的接管提示下显示“钩子心跳：最近一次按键 N 秒前”，日志每 30 秒落一条 DEBUG 快照；停止捕获时先抓快照再停，所以“偶发被打断”在日志里能看出停之前钩子到底有没有在收键。每个停止入口都带原因（用户点击、离开插件页、被其它路由覆盖、切换分区、最小化/关闭到托盘、系统睡眠），写在同一行 INFO 日志里。**系统睡眠要能看得出来**：窗口收到 `WM_POWERBROADCAST` 时，`PBT_APMSUSPEND` 先记下 `GetTickCount` 再就地停捕获，向 Dart 发 `power{suspend}` 与 `stopped{systemSleep}`；`PBT_APMRESUMEAUTOMATIC` 用两次 tick 的差算出睡了多久，发 `power{resume, seconds}`。这样「按了某个键 → 屏幕闪一下 → 回到锁屏、软件像重启又不是重启」在 `dobuilder.log` 里能直接对上：睡眠时长、捕获停止原因、进程没有重启这三件事同一时刻可查。捕获期间还会在 UI 线程调用 `SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED)` 占住唤醒锁并在停止时释放——用户弹奏时可能长时间不碰鼠标，不占锁会被 Windows 判成闲置而息屏/睡眠；它只挡闲置计时，**挡不住键盘上的电源/睡眠键**：这类键走 HID System Control（本机罗技接收器的 `HID-compliant system controller`），不经过 `WH_KEYBOARD_LL`，任何低级钩子都拦不住，页面「使用须知」与开启确认都写明了这一点。Dart 侧另有兜底：两次心跳的墙钟间隔超过 10 秒就落一条 WARN，万一原生收不到电源通知，日志里也留得下证据。钩子线程消息循环意外退出（`GetMessageW` 返回 -1 等）与音频设备重开三次仍失败会经 `WM_APP + 0x53/0x54` 回到 UI 线程：就地停捕获并向 Dart 发 `stopped`（`hookexit` / `audiolost`），页面显示原因，不再出现“状态还显示捕获中、实际已经不工作”。音频侧 `waveOutWrite` 的返回值不再被忽略：写失败即 `waveOutReset` + 关闭设备，隔 400ms 重开（计入 `audioReopens`），连续三次失败才停捕获并提示，输出设备被切换/拔出不会再变成“键盘被吞、却没有声音”。**合成按键必须和物理按键一样吞掉**：键盘厂商软件（实测罗技 Options+ 的接收器键盘，`VID_046D&PID_C52B`）会把某些键改写成 `SendInput` 合成序列——按 F4 时钩子收到的是带 `LLKHF_INJECTED` 的一对 Alt+F4，早期版本把注入事件直接 `CallNextHookEx` 放行，结果窗口被关到托盘、捕获跟着停止，用户看到的是“按一下 F4 程序就退了”。现在注入事件只额外计数（`injected_events_`，进 `diagnostics` 的 `injectedEvents`），拦截与发声一视同仁。安全约定：只在插件页开启期间生效，离开插件页、切换到其他导航分区、最小化到托盘或关闭窗口都会停止；`Ctrl+Alt+Q` 是捕获期间唯一的纯键盘紧急退出；以管理员身份运行的程序不受钩子拦截（UIPI）。按键到音色的映射同时存在于原生 `SoundFor` 与插件包 `main.js` 的 `KEY_ROWS`，改动时需要两处同步。

**播放模式**：曲目与音级到 vk／扫描码的映射都在插件包 `main.js`，`audio.sequence.play` 由宿主 `AudioSequenceService` 按拍调度并写任务中心，`audio.sequence.stop` 取消；页面只拿 `runId` 与进度，不再持有 Ticker/定时器。播放与捕获互斥：捕获进行中播放按钮禁用，开始捕获前先停止序列。原生侧 `startAudio` / `stopAudio` / `playNote` 仍是通用音频端口的实现，播放不装钩子、不拦截键盘，复用同一套音源与音色。离开插件页时 `PluginSessionStore` 关闭捕获会话，播放任务随 `audio.sequence` 取消/结束归还音频设备。

## 快捷入口

顶部快捷入口由 `services/quick_tools_service.dart` 统一注册：

- “打开文件”是内置入口，`QuickTool.builtIn` 为 true，管理界面不可编辑或删除。
- “JS 控制台”已迁为官方插件入口（`kind: plugin`，`pluginId: com.dobuilder.js_console`），在插件页里以声明式界面渲染输出、输入框、执行/清屏/重置按钮与历史命令回填；见上一节「JS 控制台（官方插件）」。
- 插件类快捷入口（JS 控制台／OpenCode 额度／二维码／音乐／音乐键盘／网址收藏）跟随账号插件清单与本机安装态：账号已启用但本机未安装、本机停用、不兼容或缺少前置组件时仍保留入口但置灰不可点（悬停给出原因），两边都没有时不显示；账号清单来自 `AccountDataStore.inventory`，经 `services/plugins/plugin_account_inventory.dart` 同步给 `QuickToolsService`，首页在登录且终端凭据就绪后刷新并监听插件目录变化。
- 脚本入口保存在 `config.json` 的 `quickTools` 中，记录图标 key、文案、脚本路径、参数、工作目录、是否后台运行，以及可选的产物通配符 `artifactPattern`。
- 打包这类脚本每次输出到带时间戳的新目录，写死路径隔天就失效，所以 `artifactPattern` 允许写通配符（`*` 同层、`**` 递归），例如 `dist\debug\admin\*\geo_client_admin.exe`；`core/artifact_resolver.dart` 在脚本成功后取最新的那个文件，挂到任务记录上。
- “任务”页对带产物的记录显示“打开最新”按钮：`ShellService.openPath` 对 exe 直接启动、对目录交给资源管理器、其他文件交给系统默认程序；产物被删除或换包后按钮自动隐藏。
- 同一个入口还提供“热重载”：`services/hot_reload_tool.dart` 从产物往上找客户端仓的 `ui/geo-client/tool/attach_packaged.ps1`，转交 `start`/`reload`/`restart`/`stop`。脚本启动包内 exe 并捕获它打印的 Dart VM service 地址，再起一个常驻 `flutter attach`，于是**打包出来的 debug 包也能热重载**（实测 start ~15s、reload ~3s，而重新打包要 ~2 分钟）。只热更 Dart；native/pubspec/种子资源仍要重新打包，磁盘上的包不会变。产物不在客户端仓布局里（找不到脚本）时该按钮不出现。
- “二维码”是随包分发插件对应的入口，`kind` 为 `plugin`，通过 `pluginId` 指向 `com.dobuilder.qr_code` 并按侧栏插件页打开；该插件默认不安装，快捷入口按 `PluginCatalogService` 中的安装/启用态显隐（安装后出现、卸载或停用后消失）。新增同类入口只需补一个 `QuickTool(kind: plugin, pluginId: ...)`。
- “网址收藏”同样是随包分发插件对应的入口，`kind` 为 `plugin`，通过 `pluginId` 指向 `com.dobuilder.web_bookmarks` 并按侧栏插件页打开，入口随插件安装/启用态显隐（默认不安装）。原先宿主内置的快捷入口弹窗、编辑弹窗与图标头像组件已删除，宿主只保留 `services/plugins/bookmark_service.dart` 的数据服务与 `web_bookmarks.*` Host API，管理界面完全由插件包承担。
- `services/script_runner.dart` 用 `Process.start` 在独立进程里执行脚本，实时收集输出并支持终止进程树，因此不会阻塞界面；运行记录保存在内存中，通过设置中的“运行记录”查看。顶部入口栏只保留工具按钮与运行时的“运行中 N”状态，“管理入口”和“运行记录”常驻在设置弹窗的“快捷入口”分区。
- 每次运行结束都会把完整输出落到 `logs/quick-tools/<yyyymmdd-HHmmss>-<入口名>.log`（`core/quick_tool_logs.dart`，保留最近 60 份，超出部分截断保留末尾），路径记进任务记录的 `logPath`。这样后台打包脚本“点完就没输出可看”的问题才有解：失败时自动弹出日志窗口，成功时完成提示带“查看日志”，任务页每条记录也常留日志入口。
- `widgets/quick_tools_dialogs.dart` 负责运行输出、运行记录和入口管理/编辑界面，`screens/home_shell.dart` 只负责渲染入口并分发动作。

## 指标观察模块

`core/metrics/` 提供进程内的指标契约与广播表（只观察、不驱动业务）：

- `metric_value.dart` / `metric_descriptor.dart` / `metric_ids.dart`：`MetricValue`（bool/int/double/string 标量）、`MetricDescriptor`（稳定 id `<owner>.<name>`、归属 owner、展示名、类型、`exposeToPlugins` 预留位）与内置 id 常量（`vault.unlocked`、`task.running`、`llm.*`、`cloud.connection`、`account.signedIn`、`backup.auto.*`）。
- `metric_registry.dart`：`MetricRegistry` 支持注册/覆盖来源、拉取型 `listenable` 自动重读、推送型 `publish`、快照读取、广播变更流 `watch`/`watchWhere`、`unregisterOwner`；值相等不重复广播，晚订阅先补发当前快照，不落盘。生产用 `MetricRegistry.instance`，测试注入独立实例。
- `services/metrics/builtin_metrics.dart` 是适配层：主终端常驻指标（保险箱/LLM/任务/备份）在 `main.dart` 启动阶段注册，会话级指标（云端连接/账号登录态）在 `home_shell.dart` 随 `_chatService`/账号控制器建立与替换注册、释放前注销。核心注册层在 `core`，适配层在 `services`，不违反分层方向。
- 右上角状态灯（`widgets/home_status_lights.dart`）只做只读订阅：统一 `ListenableBuilder(listenable: MetricRegistry.instance)` 读取指标，不再直连 `AppConfig` / `VaultState` / `ChatService` / `AccountController`；指标未注册时按中性默认值展示。
- 插件宿主 API 出口留到下一期：本期 `exposeToPlugins` 全部为 false，`snapshots(publicOnly: true)` 已按该标记过滤。

## 任务中心

`modules/task/runtime/task_manager.dart` 是主终端耗时任务的统一管理器与调度器：`submit` 提交 `TaskSpec` + 执行体，由它统一维护优先级队列（high > normal > low，同级 FIFO）、全局并发上限（默认 3）与资源通道限流（`process` / `io` / `cpu` / `device` / `network` / `default`）、同定义去重策略（`queue` / `skipIfRunning` / `replace`）、超时、取消（排队中直接取消，运行中先 `stopping` 再收口）、进度/产物/审计回填与终态收口。脚本/打包、工程本地与远程构建、推送、备份同步、自动化任务、插件音频序列与内置运行器/静态服务器都通过它托管；执行体本身仍留在各业务模块。台账写到配置目录的 `tasks.db`（SQLite，最多 200 条；旧的 `task_records.json` 首次启动导入后改名），任务页（`screens/tasks_page.dart`）按状态筛选展示，排队中/运行中且可中断的记录带取消入口（排队项显示「取消排队」）。加载时残留的「进行中/排队中」记录统一标记为失败并注明「应用关闭，任务中断」；并发 `load()` 共享同一次读取，加载期间先写入的本会话记录会合并保留，写盘也排在加载之后，避免首刷写入被清空。不经过本地队列的外部记录（远程派发、聊天任务、提醒触发等）继续用 `begin` + `complete*` / `recordFinished` 只记账；`modules/task/records/task_center_service.dart` 仅保留为兼容垫片，内部委托给 `TaskManager`。

通用调度器 `modules/task/scheduler/task_scheduler.dart` 保留到点、前置条件、延迟补跑与 `record=false` 语义，触发后构造 `TaskSubmission`（`definitionId = job.id`、`queuePolicy = skipIfRunning`）交给 `TaskManager`，不再自己写台账；提醒与拉取型面板刷新都通过它调度。定时备份 `services/backup/auto_backup_scheduler.dart` 也已接入通用调度器：默认每天 08:00 一个时点，每个到点时点注册成一次性任务并声明前置条件 `vault.unlocked`；未解锁时保留为延迟任务、不写跳过也不标记时点已处理，当天解锁后补跑一次，次日零点仍未解锁则按过期写「当天未解锁」跳过记录。备份服务在 `app.dart` 解锁流程中先 `attach(backupService)` 再翻转 `VaultState`，避免指标触发补跑时服务尚未就绪。

### 对外契约（`packages/task_core`）

任务中心不产生「执行」：执行体留在各业务模块（脚本用 `Process.start`、备份是进程内异步、自动化走 QuickJS），管理器负责托管与记账。给 CLI / 机器人 / 分身控制台读的**唯一形状**在纯 Dart 包 `packages/task_core`（`lgroup_task_core`）：

- `TaskState`：状态 id + 展示文案。id（`succeeded` / `failed` / `timeout` / `skipped`…）落盘、对外发过就不再改，中文只在 `label`；判断用 `isFinished` / `isFailure`，不匹配中文。
- `TaskKind`：`schedule`（计划定义）与 `record`（执行记录），取代旧契约里 `owner != 'taskCenter'` 的魔法字符串。
- `TaskScope`：`running` / `planned` / `finished` / `all`，就是 `tasks.list` 的 `scope` 参数；`running` 含 `pending`（未结束即算，无头端入队即可见）。
- `TaskEntry` / `TaskSnapshot`：字段集合与 `toJson` 只在这里定义一次；计数（全量）与裁剪（limit）统一走 `TaskSnapshot.fromEntries`，主终端与无头端不再各算一套。
- 运行提交契约：`TaskSpec`（来源、定义幂等键、优先级、通道、超时、可取消、队列策略、是否记账）、`TaskPriority`、`TaskQueuePolicy`、`TaskOutcome`（含 `cancelled` / `timeout`）、`TaskRunView`（队列/任务页/快照共用的运行视图）。

接入方式：主终端 `lib/models/device_task_snapshot.dart` 只做转发（保留本机运行态 `DeviceRuntimeStatus`），`services/device_task_registry.dart` 把调度器、提醒、定时备份与执行记录归一成 `TaskEntry`；无头 worker 的 `agent/lib/src/task_feed.dart` 直接产 `TaskEntry`，`tasks.list` 与控制面 `tasks` 共用同一份 JSON。两端的字段集合由主仓 `test/task_contract_parity_test.dart` 与 worker 仓库的同名测试共同守住，契约字段与状态取值由 `packages/task_core/test/task_contract_test.dart` 守住。分身控制台（`lib/models/agent_task_record.dart`）保留自己的口语化文案，但状态语义改读 `state` id，旧的中文 `status` 仍做兜底解析。

`models/task_record.dart` 的 `TaskRecordSource` 用字符串 id + 展示文案代替固定枚举，旧记录的 id 保持不变；新模块只要声明自己的来源常量即可接入，未知 id 反序列化时原样保留。实时面板刷新使用 `dashboardRefresh` 来源，这类高频记录单独限量 20 条，避免把打包、提醒记录挤出列表。每条刷新记录的 detail 包含触发方式、数据源数量、耗时和各数据源的成功/失败原因。

`TaskRecord` 还有可空的 `progressCompleted / progressTotal`，供长任务上报通用进度；`TaskExecutionContext.reportProgress` 只替换详情文案不追加，并把高频写盘合并。任务卡片在“进行中”且有进度时显示进度条。备份同步使用 `backup` 来源：一次 `syncNow()` 对应一条记录，按备份位置汇总“已完成/总数”与各自状态，成功/失败/异常都会收口；`BackupService` 构造时可注入 `TaskManager` 以便测试隔离。取消运行与快照的 `cancelable` 都从 `TaskManager` 的队列/运行表读取，`RunRegistry` 只保留给旧兼容测试。

### 设备任务快照（机器人只读）

`services/device_task_registry.dart` 把计划任务、日记提醒、定时备份和执行记录聚合成一份归一化只读快照，供机器人回答「现在在跑什么 / 将要跑什么 / 刚跑完什么」。提醒条目的 `triggerAt` 取 `ReminderService.nextTriggers`（已包含每日提前提醒与补跑），再回退到 `scheduledAt`，不在聚合层自己猜。它不接管调度也不改存储；`tasks.list` 的 `scope` 参数与 `device.runtime.status` 能力都走这一个入口。设计细节见 [device-task-snapshot.md](./device-task-snapshot.md)。

## 自动化任务（建设中）

面向“按计划执行手写脚本”的能力层：QuickJS 只负责执行 ECMAScript，`app.http` / `app.storage` / `app.notify` / `app.invoke` 等宿主能力由 `services/automation/task_api.dart` 按任务授权、校验参数并限制资源，不向脚本暴露原始文件/进程/网络对象。`app.invoke` / `app.status` 由任务级 `TaskCapability.apps` 授权（见「应用管理」），与外部应用共用同一条调用链。任务定义与调度状态存在配置根目录的 `automation_tasks.json`，每个任务的 `app.storage` 单独落盘到 `automation_storage/<taskId>.json`；`services/automation/task_scheduler.dart` 每 30 秒检查一次、错过周期只补跑一次（它仍是自动化专用调度，与 `modules/task` 的通用调度器并存）。任务页的「计划任务」视图支持新建/编辑/启停/删除/立即执行，脚本在表单里手写，保存前由 `script_validator.dart` 用 QuickJS 只编译做语法预检，用户确认后才写入。

完整的能力清单、权限模型、URL/SSRF 策略与错误码见 [automation-task-api.md](./automation-task-api.md)。

## 内置插件

「插件」在本项目里指**随程序内置、每个终端（主终端 / 分身）都可能拥有的能力**，与「应用」（外部应用，见应用管理）对应；不是第三方可插拔扩展。唯一数据源是 `services/plugins/plugin_descriptor.dart` 的 `PluginCatalog`：纯 Dart、无 Flutter 依赖，主终端与分身共用同一份清单。

一个插件最多有三种面，按 `TerminalCompatibility` 各自决定谁可用：

| 面 | 声明位置 | 谁渲染 |
| --- | --- | --- |
| 界面面（页面 / 对话框 / 配置） | `AppPlugin`（`services/plugins/app_plugin.dart`，绑定 descriptor + 图标 + 页面） | 主终端插件页 `screens/tools_page.dart` |
| 动作面（输入输出契约，可后台跑） | `PluginActionDeclaration`，执行体在 `services/plugins/plugin_actions.dart` 按 `插件id.动作id` 绑定 | 分身 `screens/agent/agent_catalog_views.dart`、机器人能力 |
| 大盘贡献面 | `dashboardContributionId` | `composition/dashboard_catalog.dart` |

约束：插件页只负责画界面面；应用自身元信息（版本、关于）与纯诊断界面不是能力，不进 `PluginCatalog`。运行日志是宿主只读能力 `logs.tail`：主终端与 worker 各自读自己的日志文件，接口在 `packages/app_kit/lib/core/app_log_tail.dart`，不再挂在插件目录下；查看入口在设置「关于」。音乐已彻底插件化：左侧不再有 `NavSectionId.music` 分区，内置 `MusicSectionHost` / `MusicPlayerPage` / `music_data` 曲库与 `MusicTrack` 模型全部移除；官方脚本 UI 插件 `com.dobuilder.music` 在插件页打开（曲目走资料库 `library.*`，播放走 `audio.playback.*`，歌单存 `plugin.storage` 的条目引用），自己声明大盘面板 `music_player.now_playing`（`dashboard.panels` + `card.json`）、`fileOpeners` 音频打开方式与随安装态显隐的快捷入口。动作注册表从目录与宿主声明生成；官方插件已全部移出内置目录（`PluginCatalog.all` / `PluginRegistry.all` 为空），一致性由 `test/plugin_registry_test.dart` 守住。

## 其他内置工具

- 保险箱资产页：`screens/assets_page.dart` 是侧栏「保险箱」解锁后的主界面，只列密码凭据（分组 → 服务卡片 → 账号，`widgets/vault_mixed_list.dart`）；条目详情在 `screens/asset_detail_view.dart`，文件夹凭据作为账号的自定义选项（`type: folder`）挂载与操作（`widgets/vault_folder_tile.dart`），卡片与账号行显示文件夹状态与明文倒计时。`models/vault_basis.dart` 仍保留种类标题等展示元数据。
- SQLite 编辑：管理界面是声明式插件包 `../lg-plugin/com.dobuilder.sqlite_editor`，驱动与连接在宿主 `sqlite.*` Host API，见本节前文。
- 启动项管理：`screens/startup_items_page.dart` 与 `services/startup_item_service.dart` 读写注册表 Run 与启动文件夹。
- 网址收藏：管理界面与首页快捷入口都随声明式插件包（`../lg-plugin/com.dobuilder.web_bookmarks`，默认不安装，卸载后页面与入口一起消失）；宿主只保留 `services/plugins/bookmark_service.dart` 的数据服务与 `web_bookmarks.*` Host API，数据随数据目录走。页面用 `dialog` 弹窗新增/编辑、按分组平铺列表（宿主动作把分组拍平成带表头的 `state.rows`）；只填网址时 `web_bookmarks.save` 会抓网页标题并缓存站点图标（以 `data:image/png;base64,...` 回给 DSL 列表），图标缓存在数据目录 `bookmark_icons/`。
- 大模型：`services/llm/llm_service.dart` 连接 OpenAI 兼容接口；配置入口是侧栏「智能代理」分区（`screens/brain_page.dart`，对话框 `widgets/llm_config_dialog.dart`，唯一的配置入口，设置页不再重复），按两个内置 agent 分开配置：`chat`（聊天室助手 / 设备助手 / 任务解析）与 `review`（命令自动审核），存在 `llm.agents.<id>`；旧的单份 `llm` 配置在启动时自动复制到两个 agent，并继续作为读取兜底（`AppConfig.ensureLlmAgentsMigrated`）。每个 agent 的 `apiKey` 由保险箱主密码派生的密钥加密（`core/vault_key_guard.dart`，`vault:v1:` 格式，salt 存在各自的 `keySalt`），锁箱时无法解密，机器人与配置写入均会被拒绝并提示先解锁。
- 大模型请求记录：`services/llm/llm_trace.dart` 在每次请求（`complete` / `completeWithTools` / `ping`）完成或失败时留一条记录，包含实际发出的 system 提示、用户指令、工具定义、返回文本与工具调用、耗时、错误与 token 用量；内存保留最近 100 条并追加到 `logs/llm-traces.jsonl`，重启后可恢复。token 优先取服务端 `usage`（兼容 OpenAI / Anthropic / Ollama / DeepSeek 缓存字段，见 `models/llm_usage.dart`），服务端不回时按中英文字符估算并标记「估算」，界面上不会把估算值当精确账单。查看入口是「智能代理」分区里各 agent 卡片上的「请求记录」（`screens/llm_trace_page.dart`），列表顶部汇总当前记录的输入/输出 token，排查机器人答非所问、没调工具、成本异常时先看这里。
- 关于与运行日志：版本、构建日期与应用说明收在设置页「关于」分区（`screens/settings_page.dart`），运行日志入口也从这里打开 `screens/log_page.dart`。日志采集本身始终在 `core/app_logger.dart`，机器人侧通过只读能力 `logs.tail` 读取（`core/app_log_tail.dart`），都不经过插件注册表；`about` / `logs` / `llm_trace` 都不是插件卡片。
- 系统信息面板：`services/plugins/system_info_service.dart` / `widgets/system_info_card.dart`；云端用量数据由 `services/chat/chat_usage_service.dart` 提供。

## 分栏响应式布局

- `DualPaneFrame` 负责左右分栏与可拖动比例；每个分栏外各包一层 `PaneViewport`（见 `home_shell.dart`），由局部约束计算 `PaneLayoutClass`（`compact < 480`、`medium < 760`、`expanded >= 760`，30px 迟滞）。
- 模块通过 `PaneViewport.metricsOf(context)` 读档位并声明自己的布局规格；禁止用 `MediaQuery` 宽度判断分栏布局（门禁 `pane-layout-mediaquery`）。已落地模块：智能对话（`chat_page.dart`，窄栏隐藏左侧会话列表改为弹层）、千里眼（`dashboard_page.dart`，窄栏头部图标化、面板单列、元信息可省略）、日记（`diary_page.dart`，窄栏隐藏右侧日历/引用面板，改由顶栏按钮打开底部弹层）、智能代理（`brain_page.dart`，窄栏收紧边距并单列槽位）、资料库（`library_page.dart`，总览卡片窄栏单列、类型子页窄栏隐藏文件夹树改为弹层、页头动作收进更多菜单、日历视窗窄栏上下堆叠）。
- 插件页宿主（`PluginPageHost` / `PluginScriptPageHost`）把有效视窗的 `env.viewportClass` / `env.pane` / `env.width` / `env.height` / `env.textScale` / `env.minWidth` / `env.minHeight` 注入 `PluginUiController.env`（`layoutClass` / `compact` 仅兼容保留），脚本 UI 在尺寸或分栏变化后重渲染；仪表盘卡片宿主注入 `env.sizeClass` / `env.pane` / 槽位尺寸与 `env.layoutClass`（取祖先分栏档位，兼容保留）。插件规范见 `doc/ui-conventions.md` §1.4、`doc/plugin-ui-spec.md` §4.8、`doc/plugin-page-shell-spec.md` 与 `doc/dashboard-card-size-contract.md`。

## 质量门禁

- `analysis_options.yaml` 启用 `always_declare_return_types`、`avoid_dynamic_calls`、`prefer_final_locals`、`unawaited_futures`。
- `.gitattributes` 统一文本文件为 LF，Windows 脚本保留 CRLF。
- CI 与本地 `tool/check.ps1` 都执行格式检查、静态分析和测试。
- 两条规范门禁挂在测试里，`check.ps1` 因此自动生效：
  - UI 规范：`tool/ui_conventions_scanner.dart` 的 7 条规则（`test/ui_conventions_gate_test.dart`，含分栏响应式的 `pane-layout-mediaquery`）；
  - 架构边界：`tool/architecture_guard.dart` 的 4 条规则（`test/architecture_gate_test.dart`），
    本地也可以单独跑 `dart run tool/check_architecture.dart`。

## 后续演进

1. 继续拆 `diary_page.dart`、`project_workspace.dart`、`projects_page.dart`、`backup_service.dart` 等大文件；`home_shell.dart` 的快捷入口条、状态灯、锁定占位与紧凑标题已拆到 `widgets/`。
2. 备份域二次拆分、大文件流式备份与同步可靠性优化，见 [optimization-backlog.md](./optimization-backlog.md)。
3. 为解锁、备份恢复、数据目录切换补充端到端集成测试。

# 资料库分类重整：四桶 + 全局后缀规则 + 日记引用镜头

> 状态：**已实施（2026-12-11）**。分类口径先与用户逐项确认，再按 §8 一次性落地；
> `library.db` 升到 v3（`space`/`folder_type`/`system_key`/`group_items` 已移除）。
> 实施方式：§8 的 P0/P1/P2 合并为同一批改动，没有分三次发布。
> 取代：[library-plan.md](./library-plan.md) 的「相册 / 云盘」双空间与双「日记附件」系统分组、
> [library-folders-plan.md](./library-folders-plan.md) 的文件夹类型（`media` / `any`）与桶内文件夹。
> 目标：让「资料库」只剩三个互不干扰的维度；把「分类」收敛成**一张全局后缀规则表**，
> 页面按**四个互斥桶**展示，日记只作为一层**跨桶的实时镜头**。
>
> **后续调整（2026-12-13）**：类型轴加了中性的「混合」页签（不是第五个桶，只是不按
> 类型筛），成为默认落点；左栏「本库全部 / 日记引用 / 默认文件夹」收拢为顶部三个派生
> 视图，实体文件夹去掉「默认文件夹 /」前缀后顶格；日记引用由「跨桶镜头」改为与类型轴
> **叉积**（选相册时只看被引用的图片），不再是切类型就退回的独立视图。本文其余章节是
> 2026-12-11 定稿时的原始设计，作为历史记录保留；术语以 `doc/ui-conventions.md` 为准。

> 增补（2026-12-14）：资料库条目支持**拖拽到左栏文件夹**。三个视图（相册网格 / 文件列表 /
> 日记引用）的条目都是 `Draggable`，载荷 `LibraryDragPayload` 携带条目 id（多选时整批）；
> 左栏「文件夹」与「默认文件夹」是 `DragTarget`，派生视图（本库全部 / 日记引用）不接收。
> 落下复用 `LibraryService.moveItemsToFolder`，与右键「移动到文件夹」同一套落库与提示。
> 实现见 `lib/widgets/library_drag_feedback.dart`、`lib/models/library_drag_payload.dart`
> 与 `lib/screens/library_page.dart` 的 `_dropItemsToFolder` / `_commitMoveToFolder`。

> **后续调整（2027-01-01）**：分类展示改为「类型总览页 → 类型子页」。顶部四桶页签与
> 「混合」取消，首页是四张类型卡片（照片 / 视频 / 文档 / 其他文件，数量 + 最近条目预览），
> 点卡片进入类型子页；子页左栏 = 全部<类型> / 未分类 / 文件夹树（默认落未分类），
> 「默认文件夹」改名「未分类」，「全部」节点文案为 `全部<类型>`（其他文件为 `全部文件`）。
> 「日记引用」不再是左栏节点，改为总览页页头入口「按日历看」的跨类型月历视窗
> （只读，按引用日期汇总；`LibraryReferenceIndex` 新增 `referencedDates` / `itemIdsByDate()`）。
> `LibraryBucket.label` 改名：相册→照片、视频库→视频、文档库→文档、其他附件→其他文件
> （`databaseValue`、schema 与插件 `library.*` 契约不变）。资料库条目打开统一走
> `FileOpenRegistry`（实现 `FileOpenHost`，与 `files_page.dart` 共用
> `widgets/file_open_handler_dialog.dart`），heic/heif 改交系统默认程序。
> 删除 `widgets/library_bucket_tabs.dart` 与 `widgets/library_diary_reference_list.dart`。

---

## 1. 已确认的决策

| # | 决策 | 结论 |
| --- | --- | --- |
| 1 | 桶的数量与构成 | **四个**：相册（图片）/ 视频库 / 文档库 / 其他附件。相册不再收视频 |
| 2 | 文档库范围 | 先支持 `md` / `txt` / `pdf`；后续可新增自定义后缀 |
| 3 | 后缀归属 | **全局互斥**：一个后缀只能属于一个桶，由规则表主键保证 |
| 4 | 手动调整 | **只允许改后缀规则**，不允许单个文件改桶；图片、视频后缀锁定不可改 |
| 5 | 文件夹归属 | **跨桶共享**：文件夹只做组织，不属于任何桶；不做「按桶拆树」 |
| 6 | 日记附件 | 改为**实时**语义：当前被日记 `library://` 引用的条目，不再是导入时打的累积标记 |
| 7 | 视频库视图 | 先用**列表**（类型图标 + 时长/分辨率/大小/时间），暂不做首帧缩略图 |
| 8 | 页面命名 | 统一叫**资料库**；「日记云盘」「云盘」退役（「云端」留给聊天与云端备份） |

---

## 2. 现状：一个页面里叠了四套分类

| 概念 | 维度 | 是否互斥 | 由谁决定 | 现在存在哪 |
| --- | --- | --- | --- | --- |
| 相册 / 云盘 | 文件类型 | **是** | 扩展名，导入时固定 | `items.space`，DB 有 `CHECK (space IN ('album','drive'))` |
| 文件夹（可嵌套） | 用户组织 | 桶内互斥 | 用户 | `groups.parent_id` |
| 文件夹类型 `media` / `any` | 文件类型（与第一行重复） | — | 从父级继承 | `groups.folder_type` |
| 日记附件 | 日记关联 | **否，可叠加** | 导入时打标记 | `group_items` 成员（两个系统分组，页面合并展示） |
| 筛选 chip | 视图 | — | 固定枚举 | `models/library_filter.dart` |

具体乱在六处：

1. **互斥项与叠加项平级**：「日记附件」跨相册/云盘，却和互斥的相册/云盘放在左侧同一棵树。
2. **「相册」有三个身份**：类型空间 `space=album`、内置文件夹 `sys_folder_album`、页面树节点；
   「云盘」同样，还兼职整页名字（导航「资料库」、页头「日记云盘」、备份卡「资料库（相册/云盘）」）。
3. **`folder_type` 是给重复建模打的补丁**：因为相册空间只收媒体，才需要「子文件夹不能比父文件夹更宽」
   这类规则（`LibraryService.createGroup`）。
4. **「日记附件」名不副实**：只在导入时加成员、从不移除，日记里删掉引用后文件仍留在里面
   （`doc/library-plan.md` §4.6 明确如此），用户必然理解成「当前日记用到的附件」。
5. **死 UI**：云盘筛选行会渲染「图片 / 视频」chip，但云盘里永远没有图片
   （`LibraryFilter.forFolderType` 把「文件夹能收什么」和「桶里实际有什么」混为一谈）。
6. **撞词**：「云盘」与「云端」；「其他附件」与「日记附件」。

---

## 3. 目标模型

### 3.1 三个正交维度

| 维度 | 机制 | 互斥性 | 归属判定 |
| --- | --- | --- | --- |
| **类型**：这是什么文件 | 后缀规则表 + 四个桶页签 | 严格互斥 | `bucket = rule(extension) ?? attachment` |
| **组织**：放在哪 | 统一左栏树：默认文件夹 + 全局文件夹，单归属 `items.folder_id` | 一个文件只在一个文件夹；未归档的在默认文件夹 | 用户；默认文件夹是空归属的兜底 |
| **日记**：和哪天有关 | 实时引用索引，跨桶镜头 | 可重叠 0..N | 日记正文里的 `library://item/<id>` |

三个维度各占一块界面，左栏合并成一棵树但数据性质仍分开：

```
资料库
┌ 相册 128 · 视频库 12 · 文档库 40 · 其他附件 9 ┐   ← 类型：四桶，互斥
│
│ ▸ 本库全部 128                  ← 组织：当前桶跨文件夹
│ ▸ 日记引用 37「只读」            ← 日记：跨桶、实时、可叠加
│ ───────────────────────────
│ ▾ 默认文件夹 21                 ← 组织：空归属兜底（虚拟根）
│    项目方案 40
│     └ 2026Q4 12
│ + 新建文件夹
└ 筛选：只看收藏 / 搜索
```

### 3.2 四个桶

数据库存英文值，界面只认 label；`label` 的唯一来源是 `LibraryBucket` 枚举。

| 桶 | DB 值 | 视图 | 内置后缀 | 规则可改 |
| --- | --- | --- | --- | --- |
| 相册 | `photo` | 图片网格（沿用） | `jpg jpeg png gif webp bmp heic heif` | **锁定** |
| 视频库 | `video` | 列表 + 时长/分辨率/大小/时间 | `mp4 mov m4v avi mkv webm wmv flv mpg mpeg 3gp ts m2ts` | **锁定** |
| 文档库 | `document` | 列表；文本进内置编辑器，PDF 走系统打开 | `md markdown txt pdf` | 可改 / 可新增 |
| 其他附件 | `attachment` | 列表 | 兜底：没有规则的后缀都落这里 | 可改 / 可新增 |

内置清单的取舍原则：

- **图片按「Flutter 能渲染」收**：`avif` / `tiff` / `svg` 暂不进相册，否则网格只能显示加载失败。
- **视频按「能外部打开」收**：列表不解码视频，所以白名单可以放宽，避免 `wmv`、`flv` 掉进「其他附件」。
- 复合后缀按最后一段处理（`a.tar.gz` → `gz`），与现有 `LibraryMediaTypes.extensionOf` 一致。

### 3.3 后缀规则表

- 主键是 `extension`，所以「一个后缀只能属于一个桶」由 schema 保证，不靠代码到处判断。
- 没有规则的后缀不写行，直接兜底到 `attachment`；新增自定义后缀时才建行。
- `locked = 1` 的行（全部图片、视频后缀）不能改桶、不能删除。
- **改规则会整体搬移**：把 `md` 从文档库改成其他附件，所有 `.md` 条目一起换桶。只改元数据，
  不动 `library/objects/` 里的物理文件；确认框必须显示受影响数量：
  「`.pdf` 现有 12 个文件，改后一起移到其他附件」。
- 规则表变更后写 `app_meta['type_rules_revision']` 便于诊断；规则与条目搬移在同一事务里完成，不需要启动对账。

### 3.4 不变量（测试要守住）

1. 每个条目**恰好**属于一个桶：`bucket == resolve(extension)`，没有单文件例外。
2. 文件夹不属于任何桶；一个条目最多一个 `folder_id`；同一父级下文件夹同名不区分桶。
3. 日记引用是派生视图，不落库；同一条目可以被 0..N 天引用。
4. 物理文件路径与桶无关；改规则、改文件夹、改日记引用都不移动文件。

---

## 4. 数据模型与迁移（v3）

### 4.1 DDL

```sql
-- 新增：全局后缀规则
CREATE TABLE type_rules (
  extension  TEXT PRIMARY KEY,          -- 小写、不带点、只取最后一段
  bucket     TEXT NOT NULL
             CHECK (bucket IN ('photo','video','document','attachment')),
  locked     INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL
);
CREATE INDEX idx_type_rules_bucket ON type_rules(bucket);

-- items：去掉 space，加入 bucket 与 extension（重建表）
CREATE TABLE items_v3 (
  id            TEXT PRIMARY KEY,
  sha256        TEXT NOT NULL UNIQUE,
  bucket        TEXT NOT NULL
                CHECK (bucket IN ('photo','video','document','attachment')),
  extension     TEXT NOT NULL DEFAULT '',
  media_kind    TEXT NOT NULL,
  file_name     TEXT NOT NULL,
  relative_path TEXT NOT NULL,
  mime          TEXT NOT NULL DEFAULT '',
  size_bytes    INTEGER NOT NULL DEFAULT 0,
  width         INTEGER NOT NULL DEFAULT 0,
  height        INTEGER NOT NULL DEFAULT 0,
  duration_ms   INTEGER NOT NULL DEFAULT 0,
  taken_at      INTEGER NOT NULL DEFAULT 0,
  imported_at   INTEGER NOT NULL,
  source_path   TEXT NOT NULL DEFAULT '',
  source_kind   TEXT NOT NULL DEFAULT '',
  note          TEXT NOT NULL DEFAULT '',
  favorite      INTEGER NOT NULL DEFAULT 0,
  folder_id     TEXT
);
CREATE INDEX idx_items_bucket     ON items(bucket);
CREATE INDEX idx_items_extension  ON items(extension);
CREATE INDEX idx_items_folder     ON items(folder_id);
CREATE INDEX idx_items_imported   ON items(imported_at DESC);
CREATE INDEX idx_items_kind       ON items(media_kind);
CREATE INDEX idx_items_source     ON items(source_path);

-- groups：去掉 space / folder_type / system_key（重建表）
CREATE TABLE groups_v3 (
  id            TEXT PRIMARY KEY,
  name          TEXT NOT NULL,
  note          TEXT NOT NULL DEFAULT '',
  cover_item_id TEXT,
  sort_order    INTEGER NOT NULL DEFAULT 0,
  parent_id     TEXT,
  created_at    INTEGER NOT NULL,
  updated_at    INTEGER NOT NULL
);
-- 根级（parent_id 为 NULL）也要参与同名去重，用表达式索引
CREATE UNIQUE INDEX idx_groups_sibling_name
  ON groups_v3(COALESCE(parent_id, ''), name COLLATE NOCASE);
CREATE INDEX idx_groups_parent ON groups_v3(parent_id);

-- 删除：group_items（文件夹改为单归属后不再需要多对多）
```

`app_meta` 新增：`type_rules_revision`、`v3_migrated_at`。

### 4.2 迁移步骤（`LibraryDatabase.onUpgrade`，单事务）

1. 建 `type_rules`，写入内置默认（`INSERT OR IGNORE`，图片/视频带 `locked=1`）。
2. 重建 `items`：`space` → 丢弃，新增 `bucket`（初值 `attachment`）与 `extension`。
3. **按后缀规则回填 bucket**，不能按旧 `space` 回填：
   旧相册里的 `mp4` 要进视频库，旧云盘里的 `pdf` 要进文档库，`docx` 落其他附件。
   逐行用 `file_name` 取后缀查规则；规则表一次读进内存。
4. 折叠 `group_items` 到 `items.folder_id`（只补 `folder_id IS NULL` 的条目）：
   同一条目属于多个旧分组时，取 `sort_order` 最小、再 `created_at` 最早的文件夹。
5. 重建 `groups`：丢弃 `space` / `folder_type` / `system_key`。
6. 删除四个系统行：`sys_folder_album`、`sys_folder_drive`、`sys_album_diary_attachments`、
   `sys_drive_diary_attachments`（连同其在 `group_items` 里的成员）。
7. `DROP TABLE group_items`。
8. 写 `v3_migrated_at` 与 `type_rules_revision = 1`。

物理文件、`diary/` 目录一律不动。

### 4.3 失败与兼容

- 升级本身在 sqflite 的版本事务里，任何一步抛错即整体回滚，`user_version` 仍是 2，下次启动重试；
  页面显示错误 + 重试，日志 tag `LibraryMigrate`。
- **不提供降级**：v3 之后旧版应用打不开 `library.db`。备份是加密文件快照，恢复不受影响。
- 一致性：改写规则与 `items.bucket` 搬移在同一个事务里完成，进程中断不会留下「规则已改、条目没搬」的半更新；
  `type_rules_revision` 只作诊断用，启动时不做全量重算。
- 新增内置后缀（后续版本）只靠 `onOpen` 里的 `INSERT OR IGNORE`，不需要再 bump schema。

---

## 5. 服务层

| 改动 | 内容 |
| --- | --- |
| 新增 `models/library_bucket.dart` | `LibraryBucket` 枚举（DB 值 / label / 图标 / 默认视图形态） |
| 新增 `data/library_type_rules.dart` | 内置清单、锁定集合、后缀规范化与校验、`resolve` 纯函数 |
| 改写 `services/library_service.dart` | 去掉 `space` 相关 API；新增 `itemsForBucket` / `rules` / `setTypeRule` / `deleteTypeRule` |
| 简化 `itemsForFolder` | 只按 `folder_id` + 后代文件夹取，去掉旧分组成员、内置空间匹配等兼容分支 |
| 删除 `models/library_filter.dart` | 类型筛选由四桶页签取代；只留「收藏」与搜索 |
| 删除 `LibraryFolderType` | 连带删除「子文件夹不能比父文件夹更宽」的校验 |
| 新增 `services/library/library_reference_index.dart` | 一次扫 `diary/**/*.md` 建 `itemId → [日期]` 映射，按文件 mtime 增量 |
| `deleteItem` 引用保护 | 优先查索引；索引未建时回落到现有 `LibraryReferenceScanner` |
| `LibraryItem` | `space` → `bucket`；新增 `extension`；`copyWith` 同步 |

规则变更的事务边界：

```dart
Future<int> setTypeRule(String extension, LibraryBucket bucket) async {
  // 1. 校验：规范化、locked、存在性
  // 2. 事务：UPDATE type_rules SET bucket = ? / UPDATE items SET bucket = ? WHERE extension = ?
  // 3. 事务外：bump app_meta.type_rules_revision、notifyListeners
  // 返回受影响的条目数，供确认框与提示文案使用
}
```

---

## 6. 界面

### 6.1 页面骨架

- 页头：`资料库`；副标题改为「文件按类型分为四个库；默认文件夹和自定义文件夹单归属；日记里的引用会自动出现在『日记引用』」。
- 顶部：四个桶页签（带条目数）。
- 左侧栏：一棵统一节点树（`widgets/library_folder_rail.dart`，节点由 `services/library/library_node_tree.dart` 纯函数组装），自上而下：
  1. **本库全部**（视图，当前分类跨文件夹，带条目数）；
  2. **日记引用**（视图，带「只读」角标，跨四桶）；
  3. 分隔线；
  4. **默认文件夹**（虚拟根，`folder_id` 为空或悬空）；
  5. 自定义文件夹树，挂在默认文件夹下，按 `sortOrder` / 创建时间排序；
  6. 底部固定一行「+ 新建文件夹」。
  视图节点、日记引用与默认文件夹都是派生节点，不落 `groups` 表；只有自定义文件夹带改名 / 删除菜单。
- 打开页面和切换桶后默认落在**默认文件夹**；切桶保留当前范围（全部 / 默认 / 某个文件夹），只有日记引用会退出到「本库全部」。
- 筛选行：`只看收藏`、搜索框。**不再有类型 chip**（类型就是页签）。有关键词时跨当前分类全量搜索（不限制文件夹范围），避免「归档过的文件搜不到」。

### 6.2 四个桶的视图

| 桶 | 复用的组件 | 说明 |
| --- | --- | --- |
| 相册 | `widgets/library_album_grid.dart` | 只会有图片；视频相关分支删除 |
| 视频库 | 新的 `library_video_list.dart`（或复用通用文件列表） | 列：名称、时长、分辨率（未知显示 `—`）、大小、时间 |
| 文档库 | `widgets/library_drive_list.dart` 泛化为 `library_file_list.dart` | 双击：文本进编辑器，PDF 走 `ShellService().openPath` |
| 其他附件 | 同上 | 双击走系统打开 |

### 6.3 日记引用视图

- 跨四桶；按**最近引用日期**排序，避免同一条目在多组重复出现、干扰多选。
- 行上显示：桶徽标、引用次数、「引用 3 篇」可展开日期列表（点击跳到当天日记）。
- 计数 = 去重后的条目数。
- 只读：行上不提供删除（列出的条目必然被日记引用，删除一定失败）；右键菜单按只读处理，删除项不出现。
- 空态：「日记里还没有引用资料库文件」+ 说明如何插入引用。

### 6.4 右键菜单（两处）

外部文件（所有类型，不再只限图片）：

- 工作区标签右键、图片内容区右键：`加入资料库`。按后缀自动落桶，提示「已加入文档库：x.pdf」。
- 已在资料库的条目：隐藏该项（或置灰显示「已在资料库（文档库）」）。
- 非图片的文件内容区目前没有右键菜单，本期不改；标签右键已覆盖「打开外部文件」场景。

资料库条目右键（列表、相册网格、日记引用视图三处统一，`widgets/library_context_menu.dart`）：

- `打开` / `打开所在位置` / `复制路径` / `移动到文件夹…` / `移回默认文件夹`（条目已在文件夹里时才显示）/ `删除`。
- 命中多选时，右键已选中条目作用于整个选择，否则只作用于当前条目，不强制进入选择模式。
- 日记引用视图不显示删除；其他视图里被日记引用的条目删除置灰，并标注「（被日记引用）」。
- **没有「移动到其他桶」**：桶由后缀决定，要改就去「文件类型」里改规则。

### 6.5 文件类型对话框

入口：资料库工具栏「文件类型」。

- 表格：后缀 / 归类（下拉）/ 是否锁定 / 来源（内置 / 自定义）。
- 锁定行：下拉只读 + 锁图标；不能删除。
- 新增后缀：输入框 + 桶选择；已存在的后缀直接提示「`.pdf` 已属于文档库」，
  改成别的桶时要求确认并显示受影响条目数。
- 底部说明：「没有列出的后缀默认归入其他附件」。

### 6.6 文案与术语

| 旧 | 新 |
| --- | --- |
| 日记云盘（页头） | 资料库 |
| 云盘（空间） | 视频库 / 其他附件（按类型具体化） |
| 日记附件（系统分组） | 日记引用 |
| 未分组 / 全部（左栏） | 默认文件夹 / 本库全部 |
| 「只移除日记里的这处引用，文件仍保留在相册/云盘」 | 「…文件仍保留在资料库（文档库）」 |

同步 `doc/ui-conventions.md` 术语表：新增「资料库 / 四个库 / 日记引用」，明确「云盘」退役。

---

## 7. 其他模块影响

| 位置 | 影响 |
| --- | --- |
| `widgets/diary_side_panel.dart` | 「从相册引用 / 从云盘引用」两个按钮合并为一个「从资料库引用」，选择器内用四桶页签 |
| `widgets/library_item_picker.dart` | `space` 参数 → `initialBucket`，加四桶切换 |
| `screens/diary_page.dart` | `_pickLibraryReferences(space)` → 一个入口；「仍保留在…」文案取 `item.bucket.label` |
| `widgets/diary_segment_attachments.dart` | 同上，取 `bucket.label` |
| `screens/home_shell.dart` | `_addPathToAlbum` / `_isPathInAlbum` → `_addPathToLibrary` / `_isPathInLibrary` |
| `widgets/file_viewer_panel.dart`、`workspace_view.dart` | `onAddToAlbum` → `onAddToLibrary`，去掉图片判断 |
| `widgets/backup_overview_card.dart` | 副标题「资料库（相册/云盘）」→「资料库（四个文件库）」 |
| `services/backup/**` | **不需要改**：仍按 `library/` 整目录扫，`library.db` 走快照 |
| `data/app_paths.dart`、`AlbumLibraryService` | 不涉及；旧相册迁移链路（`LibraryMigrator`）只补 `bucket` 字段 |

---

## 8. 分阶段实施

### P0：右键「加入资料库」泛化（可独立先上，低风险）

- `file_viewer_panel.dart` / `workspace_view.dart`：`onAddToAlbum` → `onAddToLibrary`。
- `home_shell.dart`：去掉 `ProjectFileService.isImageFile` 判断，按现有规则选目标；
  提示改为「已加入资料库：x.pdf」。
- 测试：标签右键对 md/pdf 显示入口、已在库隐藏、图片行为不回退。
- 此时仍在旧模型上（视频进相册），属过渡态。

### P1：日记引用实时化（独立于桶模型）

- 新增 `library_reference_index.dart`，替换 `diaryAttachmentItems()` 的成员制实现。
- 删除两个「日记附件」系统分组的补建与 `addToDiarySystemGroup` 写入路径（表先留着）。
- 文案：「日记附件」→「日记引用」；移除引用后立即从视图消失。
- 测试：加引用出现、删引用消失、跨两个空间（当时）都能出现。

### P2：四桶 + 全局规则 + 跨桶文件夹（一次大改，不建议拆中间态）

- v3 schema 与迁移（§4）。
- 规则表 CRUD + 文件类型对话框。
- 页面重排：四桶页签、文件夹树全局化、筛选简化。
- 视频库列表、文档库双击行为。
- 入口回调、日记侧栏、选择器、备份页文案。
- 文档：`doc/architecture.md` 资料库小节改写；`doc/ui-conventions.md` 术语表；
  本文状态改为「已实施」；`doc/README.md` 索引更新。

### 后续（不在本期）

- 视频时长/分辨率探测、首帧缩略图。
- 规则表导入/导出、按后缀批量筛选。
- 日记引用索引落库（`item_references`），替代每次启动扫描。

---

## 9. 测试清单

| 文件 | 新增/修改 |
| --- | --- |
| `test/library_type_rules_test.dart`（新） | 后缀规范化、内置默认、锁定项拒改、未知后缀兜底、同后缀互斥 |
| `test/library_database_migration_test.dart`（新） | 用 v2 夹具库升级：照片/视频分桶、pdf→文档库、docx→其他附件、`group_items` 折叠、系统行与 `group_items` 删除、文件夹同名保留 |
| `test/library_service_test.dart` | 改规则搬移条目 + 计数 + revision；跨桶文件夹可见；删除引用保护 |
| `test/library_pages_test.dart` | 四页签互斥、计数、空态、视频库列表、文件夹在多个桶下都能看到 |
| `test/library_reference_test.dart` | 实时索引：加/删引用、多条引用计数、按最近引用日期分组 |
| `test/library_filter_test.dart` | **删除**（枚举移除） |
| `test/file_viewer_panel_test.dart` / `test/workspace_view_test.dart` | 任意文件显示「加入资料库」、已在库隐藏 |
| `test/diary_page_test.dart` / `diary_side_panel_test.dart` | 单入口选择器、文案取 bucket |

## 10. 总验收

1. 右键任意外部文件 →「加入资料库」→ 落在正确桶，提示带桶名。
2. 四个页签内容互斥，`相册 + 视频库 + 文档库 + 其他附件 == 条目总数`。
3. 把 `md` 规则改成其他附件：所有 `.md` 移动、提示数量、文件夹归属不变、物理文件不动。
4. `png` 的规则下拉只读，无法改到别的桶。
5. 新增 `epub → 文档库` 后，已有 `.epub` 条目出现在文档库。
6. 日记里插入/移除引用，`日记引用` 视图实时增删。
7. 旧数据升级：旧相册视频进视频库、旧云盘 PDF 进文档库、用户文件夹与层级完整保留。
8. 备份/恢复行为不变（现有备份测试不改也能过）。

## 11. 不做什么

- 单个文件改桶（已明确否决，避免同后缀散落多桶）。
- 跨桶多归属、同一文件同时出现在两个库。
- 多文件夹归属（不做 `group_items`）；一个文件最多在一个自定义文件夹，其余都在默认文件夹。
- 视频内置播放、首帧缩略图、EXIF。
- 在线网盘 / 实时同步盘。
- 旧日记附件（`diary/<日期>/attachments/`）迁移。
- 把 `library.db` 放进保险箱加密（维持本地明文 + 备份加密）。

## 12. 风险

1. **P2 面大**：页面、服务、schema、入口同时改，必须一次落地并跑全量 `./tool/check.ps1`；
   P0/P1 先上可以拿到大部分体验收益，也压低 P2 的回归面。
2. **规则改动是批量操作**：确认框必须给数量，改完立即通知页面刷新；事务外再 bump revision。
3. **内置后缀清单**：新格式（如 `wmv`）漏登记会被当成「其他附件」，上线前按 §3.2 一次补全。
4. **v3 不可降级**：需要在发布说明里写清；备份恢复路径不受影响。
5. **日记引用索引性能**：首次扫全量日记可能到百毫秒级，按文件 mtime 缓存；条目多了再考虑落库。
6. **术语迁移**：`docs/` 与界面里残留的「云盘」要一次清干净，否则用户和文档会各说各话。

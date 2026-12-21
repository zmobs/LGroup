# 资料库（相册分组 + 云盘 + 日记引用）实施方案

> **分类模型已被 [library-buckets-plan.md](./library-buckets-plan.md) 取代（2026-12-11 已实施）**：
> 「相册 / 云盘」双空间与双「日记附件」系统分组改为四桶 + 全局后缀规则 + 跨桶文件夹；
> 本文保留为历史记录，实现以新方案为准。
>
> 状态：**实施中（2026-12-10）**：P0 资料库底座、相册/云盘互斥空间、双「日记附件」系统分组、相册/云盘页面、日记新附件单份引用、备份/恢复主体已落地；P3 旧附件迁移/导出未做。
> 目标：把现有「相册」升级为统一本地资料库；新增「云盘」文件视图；相册与云盘都支持分组；日记附件改为资料库中的**单份共享引用**，不再复制多份。
> 已确认：本地文件库（不做在线网盘）；接受把现有相册并入统一资料库；日记附件采用单份共享；**相册与云盘各有一个不可删除的系统分组「日记附件」**，分别收集日记里的图片/视频与其余文件；**相册/云盘互斥**，图片/视频只进相册，其余文件只进云盘，同一条目不会同时出现在两个空间；旧日记附件不迁移；本地明文可接受；单文件上限 200 MB。

---

## 1. 结论先行

1. **不再维护两套存储**。新建 `library/` 对象库：文件物理上只存一份，`library.db` 存元数据；「相册」和「云盘」是两个**互斥空间**（`space = album / drive`），不是两个目录、两套数据库，也不是可重叠的标签。
2. **相册 = 媒体空间**：只收图片/视频，网格浏览，按事件分组；分组是用户自建的多对多关系；另有一个**系统分组「日记附件」**，自动收集日记里的图片/视频。
3. **云盘 = 非图片/视频文件空间**：除图片/视频外的任意文件，列表浏览；同样有一个**系统分组「日记附件」**，自动收集日记里的非图片/视频附件。
4. **日记附件改引用**：新附件导入资料库一次，日记 Markdown 只写 `library://item/<id>`；相册/云盘里看到的是同一个物理文件。日记不再把附件复制进 `diary/<日期>/attachments/`。
5. **旧数据不强制迁移**：现有 `album/` 在升级时一次性并入 `library/`；旧日记附件继续按原样可读，提供可选的「迁移旧日记附件」命令，避免一次性重写全部日记。
6. **备份必须同步改**：`library/objects/` 与 `library/library.db` 接入现有加密备份；`library.db` 走 SQLite 一致性快照；旧备份里的 `album/` 仍可恢复，恢复后由启动迁移并入资料库。
7. **不做在线网盘**。云盘是本地文件库，随现有「百度网盘 / 本地目录」备份目标加密上传，不是实时同步盘，也不是可在线浏览的远端文件系统。
8. **现在迁移成本最低**。相册 P0 刚落地（方案文档标注 2026-12-07），数据量通常很小；等相册/云盘各存了大量文件后再合并，迁移和备份切换风险会高得多。

---

## 2. 概念与边界

| 概念 | 含义 |
| --- | --- |
| 资料库（Library） | 本地唯一的文件对象库，负责物理文件、元数据、分组、引用 |
| 空间（Space） | `album` / `drive` 两个互斥分区；一个条目只能属于其中一个 |
| 条目（Item） | 资料库中的一条文件元数据；一个 SHA-256 只对应一个条目 |
| 对象（Object） | `library/objects/` 下的物理文件；全库唯一 |
| 分组（Group） | 用户自建的扁平分组；相册/云盘各自独立 |
| 系统分组 | 代码维护、不可删除的分组；相册和云盘各有一个「日记附件」，按空间隔离 |
| 引用（Reference） | 日记 Markdown 里的 `library://item/<id>`，只记 id，不复制文件 |

### 2.1 非目标

- 不做在线网盘、跨设备实时同步、分享链接、在线预览服务。
- 不做嵌套文件夹；分组是扁平的。将来要层级再加 `parent_id`，不在本期。
  **后续（2026-12-10）**：已在 [library-folders-plan.md](./library-folders-plan.md) 的第一阶段补上 `parent_id`，并把相册/云盘收敛为内置文件夹；本节的扁平描述仅作历史记录。
- 不做图片/视频缩略图预生成、EXIF 解析、视频内置播放；沿用现有相册 P0 的能力。
- 不做人物/地点/内容识别聚类。
- 不把资料库放进保险箱加密库；本地明文存储的取舍见 §16.2 第 2 点。

---

## 3. 数据布局

```text
%APPDATA%/DoBuilder/data/
├── library/
│   ├── objects/
│   │   └── <sha256前2位>/<sha256第3-4位>/<sha256>.<ext>
│   └── library.db
├── diary/                         # 日记正文与旧附件；新附件不再写入
├── album/                         # 迁移完成后仅保留 album.db.migrated，不再参与备份
└── do_builder.db                  # 密码库，不动
```

- 物理文件按 SHA-256 分两级目录，避免单目录文件过多；扩展名只用于方便识别，路径以 hash 为准。
- `library.db` 是明文 SQLite（与 `album.db` 同样的取舍），保存条目、空间、分组、迁移标记。
- 不把文件内容或缩略图存进数据库 BLOB。
- 数据目录可整体搬移：数据库里只存 `relative_path`（如 `objects/ab/cd/abcd...jpg`），不存绝对路径。
- 导入使用 `objects/.tmp/` 临时文件 + 原子 rename；备份扫描和相册/云盘列表都必须跳过 `.tmp/`，避免把半截文件当正式条目。
- 备份是**加密快照**，不是把明文原文件直接镜像到备份目录；需要明文导出时另做「导出资料库/导出日记」功能。

---

## 4. 数据模型

`library.db` 使用 `PRAGMA user_version = 1`；后续 schema 变更按版本递增，在 `onUpgrade` 中处理。

### 4.1 `items`

```sql
CREATE TABLE items (
  id            TEXT PRIMARY KEY,          -- 稳定 id，16 字节随机 hex
  sha256        TEXT NOT NULL UNIQUE,      -- 全库内容唯一
  space         TEXT NOT NULL CHECK (space IN ('album', 'drive')),
  media_kind    TEXT NOT NULL,             -- image / video / audio / document / archive / other
  file_name     TEXT NOT NULL,             -- 原始显示名
  relative_path TEXT NOT NULL,             -- 相对 library/，如 objects/ab/cd/<sha>.jpg
  mime          TEXT NOT NULL DEFAULT '',
  size_bytes    INTEGER NOT NULL DEFAULT 0,
  width         INTEGER NOT NULL DEFAULT 0,
  height        INTEGER NOT NULL DEFAULT 0,
  duration_ms   INTEGER NOT NULL DEFAULT 0,
  taken_at      INTEGER NOT NULL DEFAULT 0,
  imported_at   INTEGER NOT NULL,
  source_path   TEXT NOT NULL DEFAULT '',  -- 导入来源，用于「是否已在库中」
  source_kind   TEXT NOT NULL DEFAULT '',  -- album / drive / diary / workspace / file / directory / drop
  note          TEXT NOT NULL DEFAULT '',
  favorite      INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX idx_items_imported ON items(imported_at DESC);
CREATE INDEX idx_items_kind ON items(media_kind);
CREATE INDEX idx_items_space ON items(space);
CREATE INDEX idx_items_source ON items(source_path);
```

- `space` 是单一归属：`image`/`video` 只能 `album`，其余只能 `drive`；由服务层统一判定，数据库可用 `CHECK` 兜底。
- 不允许同一条目同时出现在两个空间；如果导入入口与类型不匹配（例如把图片拖进云盘），提示「图片请导入相册」，不创建跨空间条目。
- 同内容重复导入时复用已有条目；不会因为换入口而改 `space`。同一 SHA 若以不同扩展名/类型再次导入，沿用首次的 `media_kind` 与 `space`，只提示「已在资料库」，不复制第二份。
- `sha256` 唯一是「单份共享」的硬约束；同内容重复导入只补对应空间的分组，不再复制。
- `file_name` 只用于显示与日记默认标签；之后改名不影响物理路径。
- `media_kind` 是相册/云盘分流和图标选择的依据，不直接用扩展名散落判断。

### 4.2 空间归属与互斥

- 空间不是成员表，而是 `items.space` 上的单一字段；这比 `item_spaces` 多对多更简单，也从结构上保证互斥。
- 归属规则：
  - `media_kind = image / video` → `space = album`；
  - 其他所有类型 → `space = drive`。
- 分组成员必须与条目的 `space` 一致；跨空间加组直接拒绝，不做「自动补空间」。
- 删除条目就是删除唯一的空间归属，不存在「从相册移除但保留在云盘」的中间态；只想保留文件时，应使用「移出分组」而不是删除。

### 4.3 `groups`

```sql
CREATE TABLE groups (
  id            TEXT PRIMARY KEY,
  space         TEXT NOT NULL,           -- album / drive
  name          TEXT NOT NULL,
  note          TEXT NOT NULL DEFAULT '',
  cover_item_id TEXT,
  sort_order    INTEGER NOT NULL DEFAULT 0,
  system_key    TEXT,                    -- 系统分组标记；用户分组为 NULL
  created_at    INTEGER NOT NULL,
  updated_at    INTEGER NOT NULL
);
CREATE UNIQUE INDEX idx_groups_name ON groups(space, name COLLATE NOCASE);
CREATE UNIQUE INDEX idx_groups_system ON groups(space, system_key);
CREATE INDEX idx_groups_space ON groups(space, sort_order);
```

- 同一空间内分组名不区分大小写唯一；用户可重命名。
- `system_key` 非空表示系统分组；相册与云盘各有一个 `diary_attachments`，靠 `(space, system_key)` 区分，名称都叫「日记附件」；用户分组的 `system_key` 为 NULL，不受唯一索引限制（SQLite 唯一索引允许多个 NULL）。
- `note` 用于「这组照片说明同一件事」的说明文字；相册分组必填可选，云盘分组也支持。
- `cover_item_id` 仅相册用户分组使用；为空时取组内第一张图片或图标。

### 4.4 `group_items`

```sql
CREATE TABLE group_items (
  group_id   TEXT NOT NULL,
  item_id    TEXT NOT NULL,
  sort_order INTEGER NOT NULL DEFAULT 0,
  added_at   INTEGER NOT NULL,
  PRIMARY KEY (group_id, item_id)
);
CREATE INDEX idx_group_items_group ON group_items(group_id);
CREATE INDEX idx_group_items_item ON group_items(item_id);
```

- 多对多：一张照片可以同时属于「旅行」「家人」。
- 删除分组只删 `groups` 与 `group_items`，条目与文件保留。
- 删除条目时清掉所有 `group_items`；条目本身的 `items.space` 随行删除。

### 4.5 `app_meta`

```sql
CREATE TABLE app_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
```

用途：`album_migrated_at`、`diary_attachments_migrated_at`、未来 schema 标记。

### 4.6 系统分组「日记附件」（相册 / 云盘各一个）

- 固定 id：`sys_album_diary_attachments`（`space = album`）与 `sys_drive_diary_attachments`（`space = drive`）。
- 两个分组的 `system_key` 都是 `diary_attachments`，名称都是「日记附件」；靠 `(space, system_key)` 区分。
- 初始化时两个都不存在则创建；每次打开资料库时补齐。
- 补齐时如果同空间已有同名用户分组（理论上只可能来自异常数据），把用户分组改名为「日记附件（旧）」并记日志；用户不能再把新分组命名为「日记附件」。
- **不可删除、不可重命名、不可手动移入/移出**；UI 行带锁图标和说明。
- 成员规则：
  - 相册「日记附件」：日记附件导入时，`media_kind` 是 `image`/`video` 的条目自动加入；
  - 云盘「日记附件」：`media_kind` 不是 `image`/`video` 的条目自动加入。
- 用户仍可把条目加入自己的相册/云盘分组，系统分组成员关系保留。
- 「未分组」统计时排除对应空间的系统分组；因此日记附件不会同时出现在「未分组」里。
- 从日记里移除引用后，文件仍留在对应系统分组（资料库是独立文件库）；要移出/删除，需在相册/云盘里删除该文件。UI 说明必须写清这一点，避免「移了引用怎么还在」。
- 两个分组同名但属于不同空间，页面分组栏各自显示；不要把它们合并成一个跨空间分组。

> 推荐用「真实成员表 + 自动写入」，不要用纯查询虚拟组：这样「未分组」、组内排序、未来批量操作都简单，且备份只依赖 `library.db`。

---

## 5. 相册与云盘的组织差异

| 维度 | 相册（album 空间） | 云盘（drive 空间） |
| --- | --- | --- |
| 内容 | 图片、视频 | 非图片/视频文件 |
| 布局 | 网格 + 分组侧栏 | 列表 + 分组侧栏 |
| 默认分组 | 系统分组「日记附件」（日记图片/视频） | 系统分组「日记附件」（日记其余文件） |
| 排序 | 拍摄时间倒序 | 导入时间 / 名称 / 大小 / 类型 |
| 封面 | 分组封面、可换 | 分组图标/首个文件，不强制封面 |
| 入口 | 相册页导入 | 云盘页导入、工作区右键「加入云盘」 |
| 日记附件 | 图片/视频进入相册空间 +「日记附件」 | 其余文件进入云盘空间 +「日记附件」 |

- 相册导入只接受图片/视频白名单；云盘接受除图片/视频外的任意扩展名。
- 云盘只接受非图片/视频；把图片/视频拖进云盘会被拒绝并提示去相册。相册只接受图片/视频，也不接受文档。
- 两个空间各有一个同名系统分组「日记附件」，分别收图片/视频和其余文件；这是「来源分组」，与用户自建的「事件分组」并存，不互相替代。
- 空间互斥：同一条目只会出现在一个空间里，因此不存在「同一张照片既在相册又在云盘」的列表重复。

---

## 6. 日记集成（单份共享）

### 6.1 新附件流程

```text
选择文件
→ LibraryService.importForDiary(paths)
  → 算 SHA-256
  → 已存在：复用 item
  → 不存在：复制到 library/objects/，写 items
  → 图片/视频：space = album，并加入相册「日记附件」分组
     其余文件：space = drive，并加入云盘「日记附件」分组
→ 返回 LibraryItem
→ 正文追加 ![显示名](library://item/<id>)（图片）
   或 [显示名](library://item/<id>)（其他文件）
```

- 日记不再调用 `DiaryRepository.addAttachment` 复制到 `diary/<日期>/attachments/`。
- 导入失败的文件不写引用，逐个提示原因，不静默丢弃。
- 同一文件重复添加：复用已有 item，只补对应空间的分组（空间已由首次导入固定）；提示「已在资料库中」。
- 已存在的条目按类型落在唯一空间：图片/视频在相册，其余在云盘；从日记引用时只加对应系统分组，不改 `space`，也不会出现跨空间副本。
- 源文件已经在 `library/objects/` 里时按重复处理，不复制自己；与现有相册的 `isInsideLibrary` 判定同理。

### 6.2 引用格式

- 图片：`![显示名](library://item/<id>)`
- 其他文件：`[显示名](library://item/<id>)`
- id 只含 `[0-9a-zA-Z]`，不做 URL 编码；显示名按现有规则转义 `[`、`]`、`\`。
- 不写绝对路径、不写 `..`、不依赖数据目录位置；换数据目录/换设备后引用仍有效。

### 6.3 `DiaryAttachmentMarkdown` 扩展

新增纯函数：

- `isLibraryTarget(String target)`：`library://item/<id>` 且只有一段 path；
- `libraryTarget(String itemId)` / `libraryReference(itemId, label, isImage)`；
- `parseLibraryTarget(String target)` 返回 itemId；
- `isReferenceLine` 兼容 `attachments/...` 与 `library://item/...`；
- `parseReferenceLine` 对 library 目标返回 label + target；
- `removeTargetReferences` 已能按目标删除，直接复用；
- `titleForTarget` 已通用，直接复用。

保留现有 `attachments/...`、旧布局、碎片路径逻辑；**不删除旧解析分支**，旧附件继续可读。

### 6.4 预览、打开与侧栏

- `DiaryAttachmentImage` 增加 `resolveLibraryPath` 回调：
  - `http/https` 仍走网络图；
  - `library://` 通过 `LibraryService` 解析为 `File`；
  - 其他仍走 `DiaryAttachmentMarkdown.resolveLocalPath`；
  - 文件不存在时显示占位「文件已不在资料库」。
- `DiaryPage._openMarkdownLink` 增加 library 分支：
  - 图片走 `ImageViewerDialog`；
  - 其他文件走系统默认程序；
  - 条目不存在时提示，不抛异常。
- `DiarySidePanel` 增加 `libraryReferences`：
  - 「本地旧附件」与「资料库引用」分区展示，或一个列表带来源徽标；
  - 旧附件显示大小/额度；资料库引用显示「相册/云盘」来源与大小；
  - 移除资料库引用的确认文案必须写清「只移除日记引用，文件仍保留在相册/云盘」。
- `DiarySpecialFooter` 继续解析 `attachmentLines`；library 行也能显示与点击打开；图标优先用 label 的扩展名，必要时由页面传入解析回调。

### 6.5 碎片（Segment）附件

- `DiarySegmentAttachments` 新增附件时也走 `LibraryService.importForDiary`，引用写进碎片正文；不再写入 `seg_xxx/attachments/`。
- 删除碎片引用只删正文行，不删资料库文件。
- 删除碎片/日记不再级联删除资料库文件；旧碎片附件仍按旧逻辑随碎片目录处理。
- 旧碎片附件迁移与主日记附件同一套可选迁移命令，见 §9.2。

### 6.6 额度与限制

- 新资料库引用不再受 `DiaryRepository.maxAttachmentBytes`（20 MB）与 `maxDailyAttachmentBytes`（100 MB）限制；这两个额度只继续约束旧附件。
- 资料库单文件上限 P0 继续用 200 MB，与现有相册一致；原因是现有备份会把整个文件读入内存再加密。超过上限明确提示，不做截断。
- 侧栏不要把资料库引用计入「当天 x MB / 100 MB」；分开显示，避免用户误解。

### 6.7 删除与引用完整性

- **删除日记中的资料库引用**：只删 Markdown 行；文件保留在相册/云盘，提示「文件仍保留」。
- **删除资料库条目**：
  1. 扫描 `diary/**/*.md` 中的 `library://item/<id>`；
  2. 有引用时阻止删除，提示「被 N 篇日记引用，请先在日记中移除引用」；
  3. 无引用才删文件与 `items` 行，并清掉所有 `group_items` 成员关系；如果该条目是某个分组的封面，清空封面或回退到组内第一项。
- 引用扫描只在删除/查看引用数时执行，不放在列表渲染里；扫描结果可作为后续「引用位置」弹窗的基础。
- 条目文件丢失时，不自动删元数据；UI 显示「文件缺失」，允许用户删除记录或从备份恢复。
- 删除日记某天/某个碎片不自动删资料库条目；后续提供「清理未被引用的日记附件」维护项。

### 6.8 旧日记附件

- 升级后旧附件仍留在 `diary/.../attachments/`，按原逻辑显示、打开、删除，备份仍按日记附件加密。
- 提供**可选**的「迁移旧日记附件到资料库」：
  - 逐文件导入资料库（按类型分流、去重）；
  - 把正文/碎片正文中的旧 target 替换为 `library://item/<id>`，保留显示名；
  - 确认没有残留引用后删除旧文件；
  - 失败则保留旧文件，不破坏现有链接。
- 不自动执行：迁移会改写 Markdown、影响备份 key，必须让用户明确触发并看到数量/体积。

### 6.9 导出与可移植性

- `library://` 是应用内协议，外部 Markdown 阅读器无法解析。日记 Markdown 被单独拷走时，图片会显示为普通链接/占位。
- 后续提供「导出日记（含文件）」：复制 Markdown 和引用文件到目标目录，把 `library://` 改写为相对 `attachments/...`。
- 本期先保证应用内可用；导出列入 P3，不阻塞主链路。

---

## 7. 相册分组

### 7.1 交互

- 相册页左侧分组栏：
  - 「全部」
  - 「日记附件」（系统分组，锁图标，自动收集日记图片/视频）
  - 「未分组」
  - 用户分组
  - 底部「新建分组」
  - 分组行显示封面缩略图、名称、条目数。
- 顶部工具条：搜索、媒体筛选（全部/图片/视频/动图）、导入文件/文件夹、批量选择。
- 批量选择：
  - 进入选择模式后网格出现 checkbox；
  - 「全选/取消全选」；
  - 底部或顶部操作条：「加入分组」「移出分组」「删除」。
- 分组详情：
  - 头部封面、名称、说明、条目数；
  - 编辑分组（名称/说明/封面）、删除分组；
  - 组内拖拽排序（可选，P2）。

### 7.2 规则

- 新建分组：名称必填、同空间唯一；说明可选；封面可选。
- 「日记附件」是系统分组：不可删除、不可重命名、不可手动移入/移出；只自动收日记图片/视频。
- 删除用户分组：只删分组和成员关系，照片保留在「全部/未分组」。
- 相册条目的空间固定为 `album`，不存在「同时还在云盘」的情况。
- 「移出分组」只删相册分组成员，不删文件；「从相册删除」按 §6.7 检查日记引用，无引用才删文件与条目。
- 按钮文案区分「移出分组」与「删除文件」，不要一律写「删除」。

---

## 8. 云盘

### 8.1 页面结构

- 左侧分组栏：
  - 「全部」
  - 「日记附件」（系统分组，锁图标）
  - 「未分组」
  - 用户分组
  - 「新建分组」
- 顶部：搜索、类型筛选（全部/文档/图片/音频/视频/压缩包/其他）、导入文件、导入文件夹、排序。
- 列表列：选择框、类型图标、文件名、分组标签、来源徽标（日记/相册/导入）、大小、修改时间、更多菜单。
- 更多菜单：打开、打开所在位置、复制路径、加入分组、从云盘移除/删除。
- 空态：
  - 全部为空：「还没有文件」+ 导入；
  - 日记附件为空：「日记里的非图片/视频附件会自动收进这里」；
  - 搜索为空：清空筛选。

### 8.2 规则

- 导入非图片/视频文件；文件夹递归扫描时跳过图片/视频并汇总提示「请到相册导入」。
- 单文件上限 200 MB（P0，见 §6.6）；超限提示。
- SHA-256 去重；同内容重复导入只提示并补对应空间的分组，不改空间。
- 云盘「日记附件」系统分组不可手动增删成员；用户可在其他分组里再归类。
- 云盘分组与相册分组独立：同名可以存在，互不影响。
- 云盘条目的空间固定为 `drive`，不存在「同时还在相册」的情况。
- 「移出分组」只删云盘分组成员，不删文件；「从云盘删除」按 §6.7 检查引用后删除文件与条目。

### 8.3 工作区入口（可选 P1）

- 文件标签右键按类型显示一个入口：图片/视频「加入相册」，其余「加入云盘」；不会同时出现两个入口。
- 已存在判断按 `source_path` / SHA-256；已在库中则不重复复制，也不改空间；类型不匹配时提示去对应入口。
- `FileViewerPanel` 现有 `onAddToAlbum` / `isPathInAlbum` 泛化为 `onAddToLibrary` / `isPathInLibrary`：由文件类型自动选空间，调用方不能指定错误空间；图片走相册，其余走云盘。

---

## 9. 迁移

### 9.1 相册 → 资料库（必须，一次性）

触发时机：第一次创建 `LibraryService`（打开相册/云盘页，或日记首次解析资料库引用）时；`library/library.db` 不存在且 `album/album.db` 存在。未打开资料库时备份仍按旧 `album/` 扫描。

步骤：

1. 读取 `album/album.db` 的 `assets` 行，逐条校验文件存在、SHA-256 与 `sha256` 一致。
2. 复制到 `library/objects/<前2>/<3-4>/<sha>.<ext>`：
   - 目标已存在且 hash 一致则复用；
   - 复制先写临时文件，再原子 rename；
   - 任何一条失败都中止迁移，保留旧相册不动；成功后再统一删旧文件。
3. 在临时库 `library/library.db.tmp` 建 schema，写入：
   - `items`（沿用旧 `assets.id` 作为 item id，`space = album`，保留来源/拍摄时间/备注/收藏）；
   - 两个系统分组「日记附件」（相册/云盘各一个）；
   - `app_meta.album_migrated_at`。
4. 关闭临时库，原子 rename 为 `library/library.db`。
5. 旧的 `album/originals` 文件在确认全部入库后删除；`album/album.db` 改名为 `album/album.db.migrated` 保留一个版本，便于审计/回滚。
6. 迁移失败：删除临时库；旧相册继续可用；下次启动重试。备份扫描在迁移完成前仍按旧 `album/` 扫描，避免数据空窗。

注意：

- 旧 `assets.group_id` / `asset_groups` 是 P1 Live/连拍技术分组，当前没有用户数据；本期不迁移，保留字段不读。
- 旧相册没有用户分组，全部条目迁移后处于「未分组」。
- 迁移是**全有或全无**：不要先写 `library.db` 再逐条补，否则备份扫描会同时看到两套数据。

### 9.2 旧日记附件 → 资料库（当前不做）

- 已确认：升级后旧附件保持原样，不自动迁移，也不提供强制迁移入口；新附件才走资料库。
- 下面步骤仅作为未来可选项保留，不在本期交付。
- 先统计：日期数、文件数、总体积，二次确认。
- 逐文件处理：
  1. 导入资料库（按类型分流，去重）；
  2. 在主正文/碎片正文中把旧 target 替换为 `library://item/<id>`；
  3. 确认无残留引用后删除旧文件；
  4. 失败保留旧文件并记录日志。
- 支持中断续跑：已迁移的文件下次跳过。
- 未引用文件不自动导入；可在结果里列出，由用户清理。

### 9.3 备份兼容

- 新版本能恢复旧备份：旧 `album/` 恢复后，启动迁移并入 `library/`。
- 旧版本不能识别新备份里的 `library/`；发布说明要写「升级后备份需要新版本恢复」。
- 新旧路径切换时，`backup_service` 的 `relocatedKeys` 可能把旧 `album/originals/...` 与新 `library/objects/...` 按内容哈希认作搬迁，避免误进回收站；需要测试覆盖。

---

## 10. 备份与恢复

### 10.1 新备份项

```dart
const String libraryDateKey = 'library';

enum BackupItemKind {
  // ...
  libraryFile,
  libraryDatabase,
}
```

- `library/objects/**`：`libraryFile`，`dateKey = libraryDateKey`，`remoteRelative = <相对路径>.dbb`。
- `library/library.db`：`libraryDatabase`，`dateKey = libraryDateKey`，`remoteRelative = library/library.db.dbb`。
- `BackupItem.needsSqliteSnapshot` 加入 `libraryDatabase`。
- `backup_support.contentHashes` 跳过 `libraryDatabase`（快照与明文哈希对不上）。
- 扫描规则：
  - `library/library.db` 存在：只扫 `library/`，**不再扫** `album/`；
  - 否则：按旧逻辑扫 `album/`；
  - 旧 `album/album.db.migrated` 不扫；`library/objects/.tmp/` 不扫。
- `cleaner_service` 不得把 `library/` 当缓存清理；新增清理分类时守住这条。

### 10.2 汇总与界面

- `BackupSummary` 增加 `libraryCount` / `libraryBytes`，计入 `totalCount` / `totalBytes`。
- 备份概览卡片：
  - 新增/替换「文件库」统计块：条目数 + 体积；
  - 旧 `albumCount` 仅用于旧备份/迁移期，正常为 0 时可隐藏；
  - 副标题文案加入「云盘」。
- 备份明细弹窗可按 `libraryFile` / `libraryDatabase` 列出；P1 可只做汇总。
- 机器人 `backup.summary` 若暴露统计，补 `libraryCount`（可选）。

### 10.3 恢复

- `RestoreSession` 增加 `libraryFiles`；`_buildSession` 用 `listTree('${remoteRoot}/library')` 拉取，缺失按空处理（老备份）。
- `applyTo` / `_buildRestoreData` 增加 library 循环：
  - 只接受 `library/` 前缀与 `.dbb`；
  - `safeLocalBackupFile` 防路径逃逸；
  - 解密后写回 `library/`，同步写 `BackupFileEntry`。
- `RestoreSession.libraryCount`：`library/objects/` 下的 `.dbb` 数，不含 `library.db`。
- `totalBytes`、恢复确认摘要、`data_security_dialog` 文案补「N 个文件库文件」。
- 旧 `albumFiles` 恢复逻辑保留；恢复完成后由启动迁移并入 `library/`。

### 10.4 恢复/切目录时释放句柄

`LibraryService` 持有 `library.db` 连接。恢复前必须关闭，否则 Windows 上无法整体替换数据目录：

- `app.dart` 的 `_prepareRestore` 增加 `LibraryService.sharedFor(_paths.dataDirectory).close()`；
- `_handleDataDirectoryChanged` 重建/关闭旧服务；
- `_handleRestored` 后重新打开。

---

## 11. 删除与引用完整性

| 动作 | 行为 |
| --- | --- |
| 删除日记里的引用 | 只删 Markdown 行；文件保留；提示「仍保留在相册/云盘」 |
| 从相册删除 | 空间固定为 album；扫描日记引用；有引用则阻止；无引用才删文件与元数据 |
| 从云盘删除 | 空间固定为 drive；扫描日记引用；有引用则阻止；无引用才删文件与元数据 |
| 移出分组 | 只删该分组成员关系；条目与文件保留 |
| 删除分组 | 只删分组和成员关系；条目保留 |
| 删除日记某天/碎片 | 不级联删资料库；后续提供未引用清理 |
| 文件缺失 | 显示占位「文件缺失」；允许删记录/从备份恢复 |

引用扫描实现：

- `LibraryReferenceScanner.scan(diaryDirectory)` 遍历 `diary/**/*.md`（主文件、碎片文件），解析 `library://item/<id>`，返回 `itemId -> [日期/文件/行号]`。
- 只在删除条目或「查看引用」时调用；不在列表渲染里调用。
- 后续可加缓存（按文件 mtime），P0 不需要。

---

## 12. UI / 导航 / 文案

### 12.1 导航

- 新增 `NavSectionId.drive`，标题「云盘」，归 `NavSectionGroup.data`，放在「相册」之后；`requiresUnlock = false`。
- 不复用 `NavSectionId.cloud`（那是聊天/远程入口，且需要解锁），避免语义冲突。
- `home_shell._buildSectionPage` 增加 `NavSectionId.drive => DrivePage(...)`；漏了编译不过。
- `nav_sections_test.dart` 更新 id、标题、分组、顺序断言。
- 新增分区会让 Ctrl+1~9 的映射整体后移；实现时检查快捷键提示，必要时把云盘放到数据组末尾或单独调整，避免用户肌肉记忆错位。
- **后续（2026-12-10）**：相册 `NavSectionId.album` 与云盘 `NavSectionId.drive` 已合并为单一 `NavSectionId.library`（标题「资料库」），页内用空间切换区分相册/云盘。本节关于两个独立分区的描述仅作历史记录，现状以 [library-merge-plan.md](./library-merge-plan.md) 与 `lib/core/nav_sections.dart` 为准。

### 12.2 文案与术语

- 侧栏/页头：「云盘」；副标题明确「本地文件库，随备份加密上传」。
- 相册副标题：「照片和视频只存一份，用分组整理」。
- 系统分组：相册和云盘各一个「日记附件」；相册说明「日记里的图片/视频会自动收进这里」，云盘说明「日记里的非图片/视频附件会自动收进这里」。
- 删除引用：「仅移除日记中的引用，文件仍保留在相册/云盘」。
- 删除条目被引用：「有 N 篇日记正在引用，请先移除引用」。
- 不要使用「网盘」「同步盘」等容易与百度网盘/云端混淆的词。

### 12.3 三态与反馈

- 相册/云盘/分组详情都要加载中、空态、错误 + 重试（按 `doc/ui-conventions.md`）。
- 导入结果统一汇总：新增 / 重复 / 跳过 / 失败。
- 破坏性操作统一 `showAppConfirm`；轻提示统一 `showAppFeedback`；日志统一 `AppLogger`，tag 用 `Library` / `LibraryMigrate` / `LibraryRef` / `Diary`。

---

## 13. 代码改动清单

### 13.1 新增

- `lib/models/library_item.dart`：条目模型、空间枚举、媒体类型。
- `lib/models/library_group.dart`：分组模型、系统分组常量。
- `lib/models/library_reference.dart`：`library://` 解析与生成（也可并入 markdown 文件）。
- `lib/data/library_database.dart`：schema、CRUD、系统分组补齐、迁移标记。
- `lib/data/library_media_types.dart`：图片/视频/音频/文档/压缩包判定，供相册、云盘、日记共用。
- `lib/services/library_service.dart`：导入、去重、空间、分组、引用解析、删除、通知。
- `lib/services/library/library_migration.dart`：album → library、旧日记附件迁移。
- `lib/services/library/library_reference_scanner.dart`：日记引用扫描。
- `lib/screens/drive_page.dart`：云盘页。
- `lib/widgets/library_group_rail.dart`：分组侧栏（相册/云盘共用）。
- `lib/widgets/library_group_dialog.dart`：新建/编辑分组。
- `lib/widgets/library_item_picker.dart`：日记里的相册/云盘选择器。
- `lib/widgets/library_item_tile.dart` / `library_file_row.dart`：网格卡片/列表行。

### 13.2 修改

- `lib/core/nav_sections.dart`、`lib/screens/home_shell.dart`：新分区、页面映射、工作区「加入云盘」。
- `lib/data/app_paths.dart`：`libraryDirectory` / `libraryObjectsDirectory` / `libraryDatabaseFile`；`directoryHasData` 把 `library/` 也算作用户数据，避免只含资料库的数据目录被误判为空。
- `lib/data/album_database.dart`、`lib/services/album_library_service.dart`、`lib/models/album_asset.dart`：退化为迁移读取或删除；相册页改用 `LibraryService`。
- `lib/screens/album_page.dart`：分组侧栏、批量选择、library 查询。
- `lib/data/diary_attachment_markdown.dart`：library target 解析/生成。
- `lib/data/diary_content_blocks.dart`：library 引用行归入特殊内容。
- `lib/data/diary_repository.dart`：新增引用读写辅助；旧附件方法保留。
- `lib/screens/diary_page.dart`：新附件导入、引用列表、打开/预览、删除引用。
- `lib/widgets/diary_side_panel.dart`、`diary_special_footer.dart`、`diary_attachment_image.dart`、`diary_segment_attachments.dart`、`diary_segment_edit_dialog.dart`：引用展示与打开。
- `lib/widgets/file_viewer_panel.dart`、`workspace_view.dart`：`onAddToAlbum` 泛化为 `onAddToLibrary`，按文件类型自动选空间。
- 备份：`models/backup_models.dart`、`services/backup/backup_scanner.dart`、`backup_support.dart`、`restore_service.dart`、`widgets/backup_overview_card.dart`、`screens/data_security_dialog.dart`。
- `lib/app.dart`、`lib/composition/app_scope.dart`：创建/释放 `LibraryService`；恢复前关闭。
- `doc/architecture.md`、`doc/README.md`、`doc/album-plan.md`：更新架构与索引。

---

## 14. 分阶段交付

### P0：资料库底座（必须先做）

- `library.db` schema、`LibraryService`、`AppPaths`。
- `album → library` 一次性迁移（全有或全无）。
- 备份扫描/快照/恢复接入 `library/`；旧 `album/` 兼容。
- 相册页改为读 library album 空间（先不做分组，功能与现在等价）。
- 验收：
  - 旧相册数据完整迁移，hash 校验通过；
  - 相册导入/浏览/删除行为不回退；
  - 备份包含 library，恢复后文件可打开；
  - 迁移失败时旧相册仍可用，日志明确。

### P1：相册分组 + 云盘页面

- 分组 schema/CRUD、相册分组侧栏、批量选择。
- 云盘页、导入、两个系统分组「日记附件」、用户分组。
- 工作区「加入云盘/加入相册」。
- 验收：
  - 相册可建组、批量加入/移出、改封面/说明、删组不删图；
  - 云盘可导入非图片/视频文件、去重、分组、搜索；
  - 相册和云盘的「日记附件」系统分组都自动出现且不可删。

### P2：日记引用（新附件单份）

- 新附件导入资料库 + `library://` 引用。
- 预览/打开/侧栏/底部只读区。
- 碎片附件同样走资料库。
- 删除引用只删链接；删除条目检查引用。
- 验收：
  - 日记添加图片/文件后，资料库只有一份物理文件；
  - 图片/视频在相册「日记附件」，其余文件在云盘「日记附件」；
  - 重启/换数据目录后引用仍可打开；
  - 删除被引用条目被阻止并提示。

### P3：旧附件迁移、清理与导出

- 旧日记附件迁移（当前不做；如未来需要再按 §9.2 执行）。
- 未引用文件清理、缺失文件检查。
- 日记导出（含文件）与 `library://` 链接改写。
- 大文件流式备份（如需要把上限提到 200 MB 以上）。
- 验收：
  - 未引用文件清理不误删仍被日记引用的条目；
  - 导出目录在应用外可正常查看图片/附件。

> 不建议先给旧 `album.db` 做 v2 分组再迁移到 library：分组会做两遍，且迁移时要再搬一次。

---

## 15. 测试清单

### 15.1 数据与迁移

- `library_database_test`：建库、相册/云盘两个「日记附件」系统分组补齐、同名不同空间可共存、唯一约束、schema 版本。
- `library_migration_test`：
  - 旧相册条目/文件全部迁移；
  - hash 不一致/文件缺失时中止且旧数据不动；
  - 重复启动不重复迁移；
  - 迁移失败后重试成功；
  - 旧 `asset_groups` 不误当用户分组。
- `library_service_test`：
  - 导入去重、同内容不同名复用；
  - 图片/视频进 album + 相册「日记附件」，其余进 drive + 云盘「日记附件」；
  - 同一条目只落一个空间；把图片导入云盘、把文档导入相册都被拒绝；
  - 两个系统分组互不串组；
  - 分组多对多、删组不删条目；
  - 删除条目前的引用检查。

### 15.2 日记引用

- `library_reference_test`：target 生成/解析、非法 target 拒绝、label 转义。
- `diary_library_reference_test`：
  - `parseReferenceLine` 识别 library 行；
  - `DiaryContentBlocks.split` 把 library 行归入底部只读区；
  - 预览 imageBuilder 解析到 library 文件；
  - 链接点击打开/缺失提示；
  - 移除引用只删 Markdown，不删条目。
- `diary_attachment_migration_test`：
  - 旧附件迁移后正文 target 改写、旧文件删除；
  - 迁移失败保留旧文件与旧链接；
  - 中断后再次执行跳过已完成项。

### 15.3 备份/恢复

- `backup_scanner_test`：
  - library 文件与 `library.db` 被扫描；
  - 每条 `dateKey == libraryDateKey`；
  - `libraryDatabase` 需要快照；
  - library 存在时不扫旧 album；
  - old album 存在且 library 不存在时仍扫 album。
- `restore_service_test`：新备份恢复 library；旧备份恢复 album 后迁移；`totalBytes`/计数正确。
- `backup_service_test`：album → library 路径切换按内容哈希识别为 relocation，不误进回收站。
- `backup_overview_card_test`：文件库统计块。
- `data_security_dialog_test`：恢复摘要包含文件库。

### 15.4 UI 与导航

- `nav_sections_test`：新增 `drive` 的 id/标题/分组/解锁/顺序。
- `album_page_test`：相册「日记附件」系统分组、批量加入、删组不删图、空态。
- `drive_page_test`：云盘「日记附件」系统分组、导入、搜索、删除引用保护。
- `diary_page_test` / `diary_side_panel_test`：资料库引用列表、移除文案、附件额度不混淆。
- `workspace_view_test` / `file_viewer_panel_test`：加入云盘/相册的回调与重复判断。
- `quick_tool_navigation_test`：数据目录切换时关闭 `LibraryService`。

### 15.5 质量门禁

- `./tool/check.ps1`（format + analyze + test）。
- 新增代码不允许裸 `print`；日志走 `AppLogger`。
- 迁移/备份路径必须通过 `AppPaths`，不手拼 `library` 字符串。

---

## 16. 风险与取舍

### 16.1 主要风险

1. **迁移是高风险步骤**：必须全有或全无、hash 校验、失败可重试；不要边迁移边让备份扫描两套目录。
2. **备份恢复是数据安全底线**：library 目录/数据库、`dateKey`、快照、恢复摘要、旧备份兼容都要有测试；历史上相册备份就是白名单漏接。
3. **Windows 文件句柄**：`library.db` 与图片预览会占用文件；恢复/切目录前必须关闭服务，否则整体替换失败。
4. **引用扫描成本**：删除时扫描全部日记 Markdown；日记很多时可能慢，但只在删除时发生，可接受；后续加缓存。
5. **单份共享的删除语义**：用户容易以为「删相册 = 删文件」；UI 必须区分「从相册移除」与「删除文件」，并在被日记引用时阻止。
6. **大文件**：现有备份整文件读内存，200 MB 上限是硬约束；云盘放大文件前要先做流式加密/上传。

### 16.2 已确认的取舍

1. **旧日记附件不迁移**：升级后旧附件继续按原逻辑读写，新附件才走资料库；不强制改写旧日记。
2. **本地明文可接受**：`library.db` 与 `library/objects` 默认不加密（与相册一致），备份加密；敏感文件另做保险箱方案。
3. **单文件上限 200 MB**：与现有备份整文件读内存的能力匹配；以后要放大文件再补流式备份。
4. **相册/云盘互斥**：图片/视频只进相册，其余文件只进云盘；同一条目不会同时出现在两个空间，也不提供「跨空间同时保留」。

### 16.3 明确不做的事

- 不把资料库塞进 `do_builder.db`（未解锁不可用，且与密码库生命周期绑定）。
- 不用「云端」分区承载云盘（云端是聊天/远程，需要解锁）。
- 不做「相册一份、云盘一份、日记一份」的三份复制；这正是本方案要消除的。
- 不在资料库里存绝对路径或原始文件引用；源文件删掉后资料库仍可用。

---

## 17. 一句话验收

升级后，用户把一张照片和一个 PDF 加进日记：

- 资料库里各只有一份物理文件；
- 照片出现在相册「日记附件」，PDF 出现在云盘「日记附件」，两者不会串到对方空间；
- 日记正文只有两条 `library://` 引用，重启、换数据目录、备份恢复后仍能打开；
- 删除日记引用不会删文件；删除文件前会提示被哪几篇日记引用；
- 备份页能看到「文件库」的条目数与体积，恢复后相册和云盘都完整。

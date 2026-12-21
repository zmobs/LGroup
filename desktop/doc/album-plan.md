# 相册分区实施方案

> 状态：P0 已实施（2026-12-07）；P1 / P2 待开工。
> **后续方向已调整为统一资料库：相册分组、云盘与日记引用见 [library-plan.md](./library-plan.md)。**
> 目标：左侧新增「相册」分区，存放图片、短视频，以及手机拍摄的 Live Photo / 连拍 / 动态照片。

---

## 1. 结论先行

1. **新增 `NavSectionId.album`**，界面叫「相册」，排在「音乐」之后；只改 `lib/core/nav_sections.dart` 一处配置 + `home_shell.dart` 的 switch 分支，不动下标映射。默认**不要求解锁**，但文件落在数据目录里、随备份一起加密上传；隐私需求后续用一个布尔配置切换即可，不用改 id。
2. **文件复制到应用数据目录，不引用原路径**。手机导出的照片常在临时目录 / U 盘，引用式管理会大量失效。
3. **元数据独立 SQLite**（`data/album/album.db`），不塞进 `do_builder.db`：后者是保险箱加密库，未解锁时打不开，会让相册在未解锁状态下完全不可用。
4. **「连续动图」拆成三种情况分别处理**，不要糊成一个类型：iPhone Live Photo（静帧 + MOV）、安卓动态照片（JPG 内嵌视频）、连拍（多张序列）。三者共用「资产组」概念，但识别方式不同。
5. **备份必须显式接入**：`backup_scanner.dart` 是白名单扫描，不注册 `album/` 目录的话照片永远不会进备份，这是最容易漏的一环。
6. **视频内置播放放 P1**：P0 先用系统默认播放器（`ShellService.openPath`），避免为一个新分区引入原生视频依赖导致本就已经脆弱的 Windows 构建/测试环境再出问题。
7. **打开任意图片可右键加入相册**：应用内「打开文件」打开的本地图片，支持在标签右键菜单与图片内容区右键菜单「加入相册」，复制去重后进入相册，与相册页导入共用同一条链路（见 §4.1）。

---

## 2. 数据布局

```
%APPDATA%/DoBuilder/data/
├── album/
│   ├── originals/2026/12/<sha256前12位>.<ext>   # 原样保存，按年月分目录
│   ├── thumbs/<sha256前12位>.jpg                 # 预生成缩略图（P1 才建，P0 见 §5）
│   └── album.db                                   # 元数据（独立库）
└── do_builder.db                                  # 保险箱加密库，不动
```

- **去重**：导入时算 SHA-256，命中已有记录就跳过并提示「已存在，跳过 N 个」，避免重复复制。
- **原文件优先保留**：编辑/删除前走 `showAppConfirm`，删除资产时同时删原文件、数据库行（P1 有缩略图时一并删）；缩略图可随时重建。
- **不要存缩略图到数据库 BLOB**：会让 `album.db` 迅速膨胀、备份快照变慢；P1 起把缩略图文件放 `thumbs/`。
- **P0 不预生成缩略图**：网格直接用 `Image.file(..., cacheWidth: ...)` 渲染原图，不建 `thumbs/`；`thumbs/` 目录 P1 随图片处理依赖一起引入（见 §5）。

### 2.1 表结构

```sql
CREATE TABLE assets (
  id            TEXT PRIMARY KEY,          -- uuid
  kind          TEXT NOT NULL,             -- image / video / live / burst / motion
  sha256        TEXT NOT NULL UNIQUE,
  file_name     TEXT NOT NULL,
  relative_path TEXT NOT NULL,             -- 相对 album/，便于换数据目录
  mime          TEXT NOT NULL DEFAULT '',
  width         INTEGER NOT NULL DEFAULT 0,
  height        INTEGER NOT NULL DEFAULT 0,
  size_bytes    INTEGER NOT NULL DEFAULT 0,
  duration_ms   INTEGER NOT NULL DEFAULT 0,
  taken_at      INTEGER NOT NULL,          -- P0 取「复制前源文件」的修改时间；P1 再改读 EXIF（缺失同样退回该值）
  imported_at   INTEGER NOT NULL,
  group_id      TEXT,                      -- live/burst/motion 的关联组
  is_cover      INTEGER NOT NULL DEFAULT 0,
  favorite      INTEGER NOT NULL DEFAULT 0,
  note          TEXT NOT NULL DEFAULT '',
  source_path   TEXT NOT NULL DEFAULT '',  -- 导入来源原始路径（溯源、防重复加入）
  source_kind   TEXT NOT NULL DEFAULT ''   -- file / directory / drop
);
CREATE INDEX idx_assets_taken ON assets(taken_at DESC);
CREATE INDEX idx_assets_group ON assets(group_id);

CREATE TABLE asset_groups (
  id         TEXT PRIMARY KEY,
  kind       TEXT NOT NULL,                -- live / burst / motion
  cover_id   TEXT NOT NULL,
  created_at INTEGER NOT NULL
);

-- P2：用户手动相簿与标签
CREATE TABLE albums (id TEXT PRIMARY KEY, name TEXT NOT NULL, created_at INTEGER NOT NULL);
CREATE TABLE album_items (album_id TEXT NOT NULL, asset_id TEXT NOT NULL,
                          PRIMARY KEY (album_id, asset_id));
```

---

## 3. 「连续动图」怎么识别

| 来源 | 文件形态 | P0 处理 | P1 处理 |
| --- | --- | --- | --- |
| iPhone Live Photo | `IMG_1234.HEIC` + `IMG_1234.MOV` 同名成对 | 合成一条 `live` 资产，封面用静帧；点「播放动效」用系统播放器打开 MOV | 网格里长按播放、静音循环 |
| 安卓动态照片 | 单个 JPG，尾部内嵌 MP4（Motion Photo） | 当普通图片显示，原样保留，不丢数据 | 解析 MP4 段拆成 `motion` 组 |
| 连拍 burst | `IMG_1234`、`IMG_1235`… 或 `…_BURST01` 等前缀 | 按「同前缀 + 拍摄时间 ≤ 2 秒 + 最多 50 张」自动成组，封面取第一张，角标「连拍 N 张」 | 组内横向翻页、选封面、批量导出 |
| GIF / 短循环视频 | `.gif` / `.mp4` | 归为「动图」筛选，网格里循环播放 GIF | 短视频静音循环预览 |

分组规则要写成**纯函数**（输入文件名 + 时间列表，输出组），便于单测；不要和导入 IO 混在一个函数里。

---

## 4. 导入与交互

**入口**（相册页顶部工具条）：
- 「导入文件」→ `file_picker.pickFiles(allowMultiple: true, type: FileType.custom, allowedExtensions: [...])`
- 「导入文件夹」→ `pickDirectory()`，递归扫描手机 DCIM 拷贝出来的目录
- 拖拽 → 相册页挂 `DropTarget`，复用 `desktop_drop`（项目已有依赖）
- 可选 P2：设置里指定「自动导入目录」，启动时扫描新增文件

**格式白名单**：`jpg/jpeg/png/gif/webp/bmp/heic/heif/mp4/mov/m4v/avi/mkv`。其他扩展名跳过并在结果提示里列出，不静默丢弃。

**限制**：默认单文件 ≤ 200 MB，可在设置页调整；超限给出明确提示「超过 200 MB，未导入」，不要直接截断。**视频 ≤ 60 秒的时长限制 P0 不做**：没有时长探测能力（`duration_ms` 先写 0），强行限制只能靠文件名/大小误判，时长校验随 P1 视频能力一起接入。

**三态**（按 `doc/ui-conventions.md` §4.3 / §4.5）：加载中转圈、「还没有照片或视频」空态（带「导入文件」动作）、读取失败显示错误 + 重试；失败同时写 `AppLogger`，tag 固定 `Album`。

**浏览**：
- 顶部筛选 chips：全部 / 图片 / 视频 / 动图 / 连拍；排序按拍摄时间倒序；支持按文件名和备注搜索
- 网格 `GridView.builder`，缩略图 `Image.file` + `cacheWidth`，避免大图直接进内存
- 图片详情复用 `ImageViewerDialog`（已有缩放/平移/外部打开）
- 视频详情 P0 显示信息与「用系统应用打开」按钮，走 `ShellService.openPath`
- 删除、移出相簿等破坏性操作统一 `showAppConfirm`，提示能否恢复

---

### 4.1 从「打开的图片」右键加入相册（本次补充）

**场景**：用户在应用内用「打开文件」打开本机任意位置的一张图片（工作区标签或内置图片查看器），不离开当前页面就能把它收进相册，不用先切到相册页再重新选一次文件。

**结论：支持。** 右键「加入相册」与相册页「导入文件」共用同一条落盘链路：

```
右键「加入相册」→ AlbumLibraryService.importPaths([path])
→ 算 SHA-256 → 复制到 album/originals/<年>/<月>/ → 写 album.db
```

两者完全等价，只是入口不同；**复制而非移动/引用**，源文件保持原样。

**入口（均已实施）**：

1. **工作区标签右键菜单**：`lib/widgets/workspace_view.dart` 的 `_showTabMenu` 已有「保存 / 复制路径」等项，当 `tab.path` 的扩展名属于图片白名单时追加「加入相册」。给 `WorkspaceView` 增加 `onAddToAlbum: (String path)` 回调，由 `home_shell.dart` 注入并调用相册服务；widget 层不直接依赖相册单例。已加入相册的图片通过 `isPathInAlbum` 回调判定后不再显示该项。
2. **图片内容区右键菜单**：`lib/widgets/file_viewer_panel.dart` 给图片区域挂 `onSecondaryTapDown`，弹出「复制文件路径 / 加入相册」；由 `home_shell.dart` 只在图片标签上传入回调。已加入相册时只剩「复制文件路径」。工作区里的 `FileViewerPanel` 是 `showHeader: false`（见 `home_shell.dart:655`），图片态没有头部按钮，因此右键是主入口。内置 `ImageViewerDialog` 暂未加按钮，详情态的加入入口随 P1 查看器一起补。

**交互与边界**：

- **去重**：同一文件重复加入只提示「已在相册中」，不重复复制（按 SHA-256 命中已有记录）。
- **自引用**：源文件已经在 `album/originals/` 里时，菜单项直接隐藏（与「已加入」一致），避免自己复制自己。
- **失败可见**：读取失败 / 无权限 / 文件已不存在，提示具体原因并写 `AppLogger`（tag `Album`），不静默丢弃。
- **大小限制**：沿用 §4 的单文件 ≤ 200 MB，超限提示「超过 200 MB，未导入」。
- **无需解锁**：相册默认不要求解锁保险箱（§1.1），右键加入不会弹解锁框；加密上传仍归备份流程。
- **刷新**：加入成功后走 `app_feedback` 轻提示；相册页正在显示时由服务监听即时刷新网格，否则下次进入时刷新。
- **元数据**：`assets` 表建议加两列 `source_path`（原始路径，用于溯源与「已加入」判定）、`source_kind`（file / directory / drop）。P0 建表时一起加，比 P2 再迁移便宜。

## 5. 依赖与构建风险

- **P0 不新增任何 pub 依赖**，现有依赖足够：`file_picker`、`desktop_drop`、`path`、`sqflite_common_ffi`、`url_launcher`、`crypto`（SHA-256）。
- **EXIF 与预生成缩略图 P0 不做**：项目当前没有 `image` / `exif` 依赖，硬上会同时引入解码与构建风险。P0 用「导入前源文件 mtime」作 `taken_at`、网格用 `cacheWidth` 降采样渲染，功能完整；P1 再单独评估加 `image`（缩略图 + JPEG EXIF）或 `exif`，先在独立小工程验证 Windows 能编过。
- **`duration_ms` P0 恒为 0**：不解析视频头，只按扩展名区分图片/视频；时长展示、排序和 60 秒限制都随 P1 视频能力补。
- **HEIC 在 Windows 上 Flutter 不保证原生解码**：P0 原样保存 + 占位图 + 外部打开（依赖系统 HEIF 扩展），不因此引入解码库；P1 再评估 `libheif` 绑定或转换插件。
- **`album.db` 是明文库**：SQLCipher 构建可以打开无密钥的普通 SQLite 库，但本库本身不加密（隐私靠「默认不进保险箱」的取舍）；P1 若要隐私开关再加密码。
- P1 内置视频播放优先考虑 `media_kit_video`（项目已在用 `media_kit_libs_windows_audio` / `macos_audio`，只需补 video libs）；引入前先确认 hooks/原生头文件在目标机器可用，避免把现有构建搞坏。
- 本机既有环境问题：`flutter test` 因缺 Windows SDK 头文件与 `reg.exe` 被安全策略拦截而无法启动；本次若开工，验收以 `dart format` + `flutter analyze` 为主，测试代码照写、待完整环境补跑。

---

## 6. 备份、恢复与清理集成（最易漏）

`lib/services/backup/backup_scanner.dart` 目前显式枚举以下来源：日记、日记附件、日记元数据库、音乐、网址收藏、`do_builder.db`、保险箱托管文件夹。**相册目录不在其中**，必须同步改：

1. `BackupItemKind` 增加 `albumMedia` / `albumDatabase`；`BackupItem.needsSqliteSnapshot` 把 `albumDatabase` 纳入（`album.db` 上传前要生成一致性快照）。
2. **加密键**：新增 `const String albumDateKey = 'album'`（照 `musicDateKey = 'music'`），`albumMedia` 与 `albumDatabase` 的 `dateKey` 都必须赋它。否则 `backup_service.dart:1120` 会退化成空键，恢复后仍能解但语义混乱，且与已上传记录对不上。
3. `backup_support.dart` 的 `contentHashes` 要把 `albumDatabase` 与 `BackupItemKind.metadata` 一样跳过（快照哈希对不上明文），其余相册媒体正常参与重命名判定。
4. `BackupSummary` 增加相册文件数与字节数，并计入 `totalCount` / `totalBytes`；`backup_scanner.dart` 递归扫 `album/originals/`（P0 无 `thumbs/`）、把 `album/album.db` 按数据库文件单独列一条。
5. `restore_service.dart` 增加 `albumFiles`：用 `provider.listTree('${remoteRoot}/album')` 拉取，去 `.dbb` 后缀写回 `album/`；`album.db` 的恢复与其他数据库一致。备份明细/恢复 UI 同步认识 `albumMedia` / `albumDatabase`。
6. `cleaner_service.dart` 不得把 `album/` 当缓存清理（当前它是系统缓存白名单，保持不加相册路径即可，但改动清理分类时要守住）。
7. 备份页显示「相册」分类计数与体积，让用户知道这部分占多少空间。
8. `lib/data/app_paths.dart` 增加 `albumDirectory` / `albumOriginalsDirectory` / `albumDatabaseFile` getter，扫描与页面都用它，避免各处拼路径。

---

## 7. 分阶段交付

| 阶段 | 内容 | 主要文件 |
| --- | --- | --- |
| P0 骨架 | 导航分区、空页面、导入文件/文件夹、打开图片右键加入、去重复制、网格、图片预览、视频外部打开、删除 | `nav_sections.dart`、`home_shell.dart`、`workspace_view.dart`、`file_viewer_panel.dart`、新 `screens/album_page.dart`、新 `services/album_library_service.dart`、新 `data/album_database.dart`、`app_paths.dart` |
| P0 备份 | 扫描/明细/恢复/清理白名单接入 | `backup_scanner.dart`、`backup_models.dart`、`restore_service.dart`、备份页 |
| P1 动图 | Live Photo / 连拍 / 动态照片识别与播放、内置视频预览、HEIC 缩略图 | `album_library_service.dart`、新 `widgets/album_viewer_dialog.dart`、可能的 `pubspec.yaml` 依赖 |
| P2 整理 | 手动相簿、标签、收藏、人物/地点聚类、自动导入目录、容量管理 | 数据库迁移、`screens/album_page.dart`、设置页 |

**测试清单**：`nav_sections_test.dart` 补标题/解锁断言；识别与分组纯函数单测（同名 HEIC+MOV、连拍时间窗、扩展名白名单、SHA-256 去重、`taken_at` 取源文件 mtime）；备份扫描测试确认 `album/` 被计入且每条相册项 `dateKey == albumDateKey`、`album.db` 可快照；相册页三态 widget test；工作区标签右键菜单测试：图片标签显示「加入相册」、非图片标签不显示、重复加入提示已在相册且不产生第二条记录。

---

## 8. 产品取舍（下面按推荐值执行，如需调整再改）

1. **相册是否需要解锁保险箱才能看？** 推荐：默认不解锁，随备份加密；要隐私时再开开关。
2. **短视频上限多少？** 推荐：P0 只限 200 MB；60 秒时长限制随 P1 时长检测一起做。
3. **相册是否计入备份配额？** 推荐：计入，可在备份设置里单独关闭；照片只存本地不备份风险太高。
4. **要不要 P1 就做自动播放动效？** 推荐：P1 做，P0 先保证「存得进、找得到、看得开」。

## 9. 技术缺口补充（本次评审已定）

1. **依赖**：P0 不加 `image` / `exif` / 视频库。`taken_at` 记「复制前源文件 mtime」，网格用 `cacheWidth` 降采样；预生成缩略图、EXIF、时长检测全部 P1，见 §5。
2. **时长**：P0 `duration_ms = 0`，不解析视频头，不做 60 秒限制；见 §4 / §5。
3. **备份**：新增固定 `albumDateKey = 'album'`，`albumMedia` / `albumDatabase` 都带该键；`albumDatabase` 进 `needsSqliteSnapshot`，`contentHashes` 跳过；`restore_service` 用 `listTree('.../album')` 恢复，见 §6。
4. **P0 交付边界**：只有 `album/originals/` + `album/album.db`，不建 `thumbs/`；备份只扫这两处，避免扫描空目录或预留路径。

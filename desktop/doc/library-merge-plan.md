# 资料库合并实施计划（相册 + 云盘 → 单一「资料库」）

> 状态：**已实施（2026-12-10）**；后续模型升级见 [library-folders-plan.md](./library-folders-plan.md)。
>
> 目标：把 `AlbumPage` 与 `DrivePage` 合并为单一 `LibraryPage`，侧栏只保留一个
> `NavSectionId.library`（标题「资料库」），页内用空间切换「相册 / 云盘」。
> **纯 UI 合并**：`LibraryService`、`library/library.db`、备份格式、数据模型均不改。
> 该阶段已完成；后续「日记云盘文件夹树」在保持 additive schema 的前提下引入文件夹类型与嵌套。

## 0. 背景

相册与云盘本来就是同一套本地对象库的两个互斥空间：

- 物理文件只存 `library/objects/<sha...>` 一份，元数据在 `library/library.db`；
- `LibraryItem.space` 互斥：图片/视频只能进 `album`，其余文件只能进 `drive`；
- `LibraryService` 已按 `LibrarySpace` 参数化（`allItems(space:)`、
  `groupsForSpace(space)`、`importPaths(restrictToSpace:)`）。

但 `screens/album_page.dart`（约 981 行）与 `screens/drive_page.dart`（约 930 行）
有 700+ 行是逐行重复：加载、导入、打开/定位/删除、分组 CRUD、选择、筛选栏、
页头骨架几乎完全一致，真正的差异只有筛选枚举、导入扩展名、网格 vs 列表、文案。

## 1. 范围与非目标

**做**

- 页面合并为 `LibraryPage`，内部空间切换；
- 筛选抽成纯逻辑模型 `LibraryFilter`；
- 网格 / 列表 / 选择条拆成独立 widget；
- 导航收敛为单一 `NavSectionId.library`；
- 测试与文档更新。

**不做**

- 数据层 / DB / 迁移 / 备份格式变更；
- 修改 `LibrarySpace` 互斥语义；
- 嵌套文件夹、缩略图、EXIF、视频内置播放等新能力。

## 2. 导航与标识变更

`lib/core/nav_sections.dart`

- `NavSectionId` 删除 `album`、`drive`，新增 `library`。
- `kNavSections` 中用一条「资料库」替换原来的相册、云盘两条：
  - `group: NavSectionGroup.data`；
  - `requiresUnlock = false`；
  - 图标采用中性的资料库图标（`Icons.perm_media_outlined` / `perm_media_rounded`）。
- 分区总数 12 → 11；Ctrl+1~9 由 `home_shell.dart` 按 `kNavSections` 顺序自动派生，
  代码无需改动，但快捷键顺序会前移。

`lib/screens/home_shell.dart`

- 删除 `album_page.dart` / `drive_page.dart` 的 import，改为 `library_page.dart`；
- `_buildSectionPage` 的 `album` / `drive` 两个分支替换为：

  ```dart
  NavSectionId.library => LibraryPage(
    dataDirectory: _deps.dataDirectory,
    isActive: active,
    onChanged: _markBackupDirty,
  ),
  ```

不受影响：日记「加入相册」`_addPathToAlbum` / `_isPathInAlbum` 直接调用
`LibraryService`，与导航 id 无关。

## 3. 文件改动清单

| 操作 | 文件 | 说明 |
| --- | --- | --- |
| 新增 | `lib/models/library_filter.dart` | 筛选枚举 + `forSpace` + `matches`（纯逻辑，可单测） |
| 新增 | `lib/screens/library_page.dart` | 唯一编排页：空间切换、加载、导入、分组、选择 |
| 新增 | `lib/widgets/library_album_grid.dart` | 相册网格视图（缩略图 / 勾选 / 菜单） |
| 新增 | `lib/widgets/library_drive_list.dart` | 云盘列表视图（类型图标 / 大小时间 / 分组副标题） |
| 新增 | `lib/widgets/library_selection_bar.dart` | 共用选择条 |
| 修改 | `lib/core/nav_sections.dart` | 合并导航项 |
| 修改 | `lib/screens/home_shell.dart` | 分区映射改单一 `library` |
| 删除 | `lib/screens/album_page.dart`、`lib/screens/drive_page.dart` | 逻辑并入 `LibraryPage` |
| 修改 | `test/library_pages_test.dart` | 改用 `LibraryPage`，覆盖空间切换 |
| 新增 | `test/library_filter_test.dart` | 筛选纯逻辑单测 |
| 修改 | `test/nav_sections_test.dart` | id / 标题 / 分组断言 |
| 修改 | `doc/architecture.md` | 页面清单更新为 `screens/library_page.dart` |

## 4. `LibraryPage` 结构

构造：

```dart
class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    required this.dataDirectory,
    this.initialSpace = LibrarySpace.album,
    this.isActive = true,
    this.onChanged,
  });
}
```

状态字段：`_space`、`_service`、`_items`、`_groups`、`_memberships`、`_selectedIds`、
`_selectedGroupId`、`_loading`、`_importing`、`_selectionMode`、`_error`、`_query`、
`_filter`（类型改为 `LibraryFilter`）。

方法合并（从两个页面取其一，参数化 `_space`）：

- `_load()`：`allItems(space: _space)`、`groupsForSpace(_space)`、`groupMemberships()`；
- `_switchSpace(space)`：切换空间并复位 `_selectedGroupId=全部`、`_selectedIds`、
  `_selectionMode`、`_filter`、搜索词，然后重新加载；
- `_importFiles` / `_importFolder` / `_runImport`：`restrictToSpace: _space`，
  提示文案用 `_space.label`；
- `_openItem`：统一为 `item.isImage ? ImageViewerDialog : ShellService.openPath`；
- 分组 CRUD、选择、`_visibleItems`、`_showMessage`：原样合并；
- 生命周期沿用原模式：`initState` 仅在 `isActive` 时加载；`didUpdateWidget`
  处理数据目录变更与 `isActive` 翻转；`dispose` 移除监听。

构建结构：

```
Column
  PageHeader(title: '资料库', subtitle: 按空间切换, trailing: 搜索 + 导入)
  空间切换行：SegmentedButton<LibrarySpace> + 批量选择/取消 + 共 N 个
  筛选行：当前空间的 LibraryFilter chips
  Expanded(Row[ LibraryGroupRail , 分隔线 , 主体视图 ])
```

主体视图：

- `_space == LibrarySpace.album` → `LibraryAlbumGrid`
- `_space == LibrarySpace.drive` → `LibraryDriveList`

两个视图只接收展示数据和回调（`pathOf`、`groupsOf`、`onOpen`、`onReveal`、
`onDelete`、`onToggleSelection`、`onLongPressItem`），符合
`doc/architecture.md` 的「widgets 只接收展示数据和回调」约定。

## 5. 筛选模型

```dart
enum LibraryFilter { all, image, video, document, audio, archive, other }

// label: 全部 / 图片 / 视频 / 文档 / 音频 / 压缩包 / 其他
// bool matches(LibraryItem item)
// static List<LibraryFilter> forSpace(LibrarySpace space):
//   album: all, image, video
//   drive: all, document, audio, archive, other
```

替代原来的 `_AlbumFilter` / `_DriveFilter`，只有一处定义。

## 6. 空间差异对照

| 维度 | 相册（album） | 云盘（drive） |
| --- | --- | --- |
| 导入选择器 | 限定图片/视频扩展名 | `FileType.any` |
| `restrictToSpace` | `album` | `drive` |
| 主体视图 | 网格（约 200px 卡片） | 列表（类型图标 + 大小 + 时间 + 分组） |
| 空状态标题 | 还没有照片或视频 | 还没有文件 |
| 导入按钮图标 | `add_photo_alternate_outlined` | `upload_file_rounded` |
| 日志 tag | 统一 `Library` | 统一 `Library` |

## 7. 分阶段任务与验收

**P1 纯逻辑与视图抽取**

1. 新增 `models/library_filter.dart` 与 `test/library_filter_test.dart`；
2. 从两个页面原样搬出网格、列表、选择条组件（先不改行为）。

验收：`flutter analyze` 通过；现有页面测试仍绿。

**P2 合并为 `LibraryPage`**

1. 新增 `library_page.dart`，合并逻辑，主体按空间二选一；
2. 删除 `album_page.dart` / `drive_page.dart`；
3. `home_shell` 改单一入口。

验收：两空间导入、分组、删除、选择行为与合并前一致；analyze/test 全绿。

**P3 导航与测试收敛**

1. `nav_sections.dart` 改单一 `library`；
2. 更新 `nav_sections_test.dart` 与 `library_pages_test.dart`；
3. 更新 `doc/architecture.md`。

验收：侧栏只剩「资料库」；Ctrl+1~9 顺序正确；空间切换测试通过。

**P4 门禁**

1. 执行 `./tool/check.ps1`（format + analyze + test）；
2. 全绿后收尾。

## 8. 测试计划

- `test/library_filter_test.dart`：各空间可选筛选集；`matches` 对图片/视频/文档等类型判定。
- `test/library_pages_test.dart`：
  - 相册空间显示图片与「日记附件」系统分组；
  - 云盘空间显示非图片文件与「日记附件」系统分组；
  - 点击「云盘」空间后切换为列表，空状态为「还没有文件」。
- `test/library_service_test.dart`：不动。
- `test/nav_sections_test.dart`：id 唯一且覆盖全量；`library` 标题「资料库」且归
  `data` 组；锁定集合仍为 vault/backup/cloud；角标仍只挂 tasks/backup；分身端顺序不变。

## 9. 风险与回滚

- 主要风险：空间切换时状态复位遗漏。统一在 `_switchSpace` 中重置
  筛选 / 选中 / 分组选中 / 搜索词，并由测试覆盖。
- `IndexedStack` 懒加载：沿用 `isActive` 模式，确保合并后首次进入会加载。
- 回滚：数据层始终未改；如需回退，恢复两个导航项与两个页面即可，无数据迁移成本。

## 10. 后续（不在本期）

音乐、备份若继续并入「模块」，可在本页基础上扩展为内部子页；备份仍需保持独立
解锁与角标语义，不随本次合并一起改。

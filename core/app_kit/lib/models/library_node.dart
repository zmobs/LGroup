import 'library_group.dart';

/// 资料库左栏的节点 id。
///
/// 三个派生节点都不是 `groups` 表里的行，统一放在左栏顶部的视图组：
/// `本库全部` 是当前类型的范围视图，`日记引用` 是扫描日记得到的只读视图，
/// `默认文件夹` 是 `items.folder_id` 为空（或指向已删除文件夹）的虚拟根节点。
const String libraryAllViewId = '__bucket_all__';
const String libraryDiaryViewId = '__diary_references__';
const String libraryDefaultFolderId = '__default_folder__';

/// 左栏节点的种类。
///
/// 前三种是派生视图（全部 / 日记引用 / 默认文件夹），画在顶部视图组；
/// [folder] 是用户创建的实体文件夹，画在分隔线下方，可以重命名、删除和作为移动目标。
enum LibraryNodeKind { bucketAll, diaryView, defaultFolder, folder }

/// 资料库左栏的一行。
class LibraryNode {
  const LibraryNode({
    required this.kind,
    required this.id,
    required this.name,
    this.subtitle = '',
    this.count = 0,
    this.depth = 0,
    this.group,
  });

  final LibraryNodeKind kind;
  final String id;
  final String name;
  final String subtitle;
  final int count;

  /// 缩进层级：三个视图节点为 0，根级实体文件夹也为 0，子文件夹递增。
  final int depth;

  /// 实体文件夹的原始数据；派生节点为空。
  final LibraryGroup? group;

  /// 三个派生视图都在左栏顶部的视图组里（全部 / 日记引用 / 默认文件夹）。
  bool get isView =>
      kind == LibraryNodeKind.bucketAll ||
      kind == LibraryNodeKind.diaryView ||
      kind == LibraryNodeKind.defaultFolder;

  bool get isDefaultFolder => kind == LibraryNodeKind.defaultFolder;

  bool get isRealFolder => kind == LibraryNodeKind.folder;

  /// 只读节点：不能重命名、删除，也不能接收文件。
  bool get isReadOnly => kind == LibraryNodeKind.diaryView;
}

/// 资料库页当前选中的范围。
///
/// 用密封类而不是 `_folderId + _diaryView` 两个散状态，从类型上排除
/// 「日记引用 + 某个文件夹」这种非法组合。
sealed class LibrarySelection {
  const LibrarySelection();

  /// 对应 [LibraryNode.id]，用于左栏高亮。
  String get nodeId;
}

final class LibraryBucketAllSelection extends LibrarySelection {
  const LibraryBucketAllSelection();

  @override
  String get nodeId => libraryAllViewId;
}

final class LibraryDiarySelection extends LibrarySelection {
  const LibraryDiarySelection();

  @override
  String get nodeId => libraryDiaryViewId;
}

final class LibraryDefaultFolderSelection extends LibrarySelection {
  const LibraryDefaultFolderSelection();

  @override
  String get nodeId => libraryDefaultFolderId;
}

final class LibraryFolderSelection extends LibrarySelection {
  const LibraryFolderSelection(this.folderId);

  final String folderId;

  @override
  String get nodeId => folderId;
}

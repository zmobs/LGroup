import '../../models/library_bucket.dart';
import '../../models/library_group.dart';
import '../../models/library_item.dart';
import '../../models/library_node.dart';

/// 左栏文件夹树展开后的一行。
class LibraryFolderEntry {
  const LibraryFolderEntry({
    required this.group,
    required this.depth,
    required this.path,
  });

  final LibraryGroup group;

  /// 根级文件夹为 0（顶格），子文件夹递增。
  final int depth;

  /// 从根级文件夹开始的展示路径，例如 `项目 / 2026`。
  final String path;
}

/// 资料库左栏的纯函数：文件夹树、计数、默认文件夹判定。
///
/// 页面只负责把结果画出来；[LibraryNode] 的组装也在这里，方便单独测试排序、
/// 孤儿文件夹（父 id 不存在）和成环父子数据。
class LibraryNodeTree {
  const LibraryNodeTree._();

  static const String defaultFolderLabel = '默认文件夹';

  /// 把文件夹摊平成带层级和路径的行。
  ///
  /// 根级文件夹顶格（depth 0），不再挂到默认文件夹下面；父 id 不存在的孤儿
  /// 文件夹按根级处理；数据成环时环上的文件夹也会各出现一次，不会无限递归。
  static List<LibraryFolderEntry> orderedFolders(List<LibraryGroup> folders) {
    final byId = <String, LibraryGroup>{
      for (final folder in folders) folder.id: folder,
    };
    final children = _childrenByParent(folders, byId);
    final result = <LibraryFolderEntry>[];
    final visited = <String>{};

    void visit(String? parentId, int depth, List<String> ancestors) {
      for (final folder in children[parentId] ?? const <LibraryGroup>[]) {
        if (!visited.add(folder.id)) {
          continue;
        }
        final names = <String>[...ancestors, folder.name];
        result.add(
          LibraryFolderEntry(
            group: folder,
            depth: depth,
            path: names.join(' / '),
          ),
        );
        visit(folder.id, depth + 1, names);
      }
    }

    visit(null, 0, const <String>[]);
    // 成环的文件夹从根走不到，按根级补一遍；visited 保证不会重复。
    for (final folder in folders) {
      if (!visited.contains(folder.id)) {
        visit(folder.id, 0, const <String>[]);
      }
    }
    return result;
  }

  /// 文件夹自身加所有后代 id，用于「点文件夹看整棵子树」。
  static Set<String> subtreeIds(List<LibraryGroup> folders, String folderId) {
    final byId = <String, LibraryGroup>{
      for (final folder in folders) folder.id: folder,
    };
    final children = _childrenByParent(folders, byId);
    final result = <String>{folderId};
    final queue = <String>[folderId];
    while (queue.isNotEmpty) {
      for (final child
          in children[queue.removeAt(0)] ?? const <LibraryGroup>[]) {
        if (result.add(child.id)) {
          queue.add(child.id);
        }
      }
    }
    return result;
  }

  /// `folder_id` 为空或指向已删除文件夹的条目都算默认文件夹。
  static bool isInDefaultFolder(LibraryItem item, Set<String> knownFolderIds) {
    final folderId = item.folderId;
    return folderId == null || !knownFolderIds.contains(folderId);
  }

  /// 默认文件夹在当前类型下的条目数；[bucket] 为 null 表示混合（不过滤类型）。
  static int defaultFolderCount(
    List<LibraryGroup> folders,
    Iterable<LibraryItem> items,
    LibraryBucket? bucket,
  ) {
    final known = <String>{for (final folder in folders) folder.id};
    var total = 0;
    for (final item in items) {
      if ((bucket == null || item.bucket == bucket) &&
          isInDefaultFolder(item, known)) {
        total++;
      }
    }
    return total;
  }

  /// 每个文件夹在当前类型下的可见条目数（含子文件夹）；null 表示混合。
  static Map<String, int> folderCounts(
    List<LibraryGroup> folders,
    Iterable<LibraryItem> items,
    LibraryBucket? bucket,
  ) {
    final byId = <String, LibraryGroup>{
      for (final folder in folders) folder.id: folder,
    };
    final direct = <String, int>{};
    for (final item in items) {
      if (bucket != null && item.bucket != bucket) {
        continue;
      }
      final folderId = item.folderId;
      if (folderId != null && byId.containsKey(folderId)) {
        direct[folderId] = (direct[folderId] ?? 0) + 1;
      }
    }

    final children = _childrenByParent(folders, byId);
    final memo = <String, int>{};
    final visiting = <String>{};
    int countFor(String id) {
      final cached = memo[id];
      if (cached != null) {
        return cached;
      }
      // 成环数据也不能卡死：环上只算本层。
      if (!visiting.add(id)) {
        return direct[id] ?? 0;
      }
      var total = direct[id] ?? 0;
      for (final child in children[id] ?? const <LibraryGroup>[]) {
        total += countFor(child.id);
      }
      visiting.remove(id);
      memo[id] = total;
      return total;
    }

    return {for (final folder in folders) folder.id: countFor(folder.id)};
  }

  /// 拼装左栏节点：三个视图节点（默认文件夹 / 日记引用 / 全部）+ 实体文件夹树。
  ///
  /// 「默认文件夹」（未分类）是最常用的入口，放在视图组首位；「全部」只是跨文件夹
  /// 的全量视图，排在视图组末尾，不抢默认焦点。
  /// [typeLabel] 是当前类型的展示文案（如「混合」「相册」），用于视图副标题。
  static List<LibraryNode> build({
    required List<LibraryGroup> folders,
    required int bucketAllCount,
    required int diaryCount,
    required int defaultFolderCount,
    required Map<String, int> folderCounts,
    String typeLabel = '全部类型',
  }) {
    return <LibraryNode>[
      LibraryNode(
        kind: LibraryNodeKind.defaultFolder,
        id: libraryDefaultFolderId,
        name: defaultFolderLabel,
        subtitle: '未放进文件夹的文件',
        count: defaultFolderCount,
      ),
      LibraryNode(
        kind: LibraryNodeKind.diaryView,
        id: libraryDiaryViewId,
        name: '日记引用',
        subtitle: '$typeLabel · 按最近引用日期',
        count: diaryCount,
      ),
      LibraryNode(
        kind: LibraryNodeKind.bucketAll,
        id: libraryAllViewId,
        name: '全部',
        subtitle: '$typeLabel · 跨文件夹',
        count: bucketAllCount,
      ),
      for (final entry in orderedFolders(folders))
        LibraryNode(
          kind: LibraryNodeKind.folder,
          id: entry.group.id,
          name: entry.group.name,
          count: folderCounts[entry.group.id] ?? 0,
          depth: entry.depth,
          group: entry.group,
        ),
    ];
  }

  static Map<String?, List<LibraryGroup>> _childrenByParent(
    List<LibraryGroup> folders,
    Map<String, LibraryGroup> byId,
  ) {
    final children = <String?, List<LibraryGroup>>{};
    for (final folder in folders) {
      final parentId = folder.parentId;
      // 父 id 指向已删除的文件夹时按根级处理，避免整个子树消失。
      final scope = parentId != null && byId.containsKey(parentId)
          ? parentId
          : null;
      children.putIfAbsent(scope, () => <LibraryGroup>[]).add(folder);
    }
    for (final list in children.values) {
      list.sort((a, b) {
        final byOrder = a.sortOrder.compareTo(b.sortOrder);
        if (byOrder != 0) {
          return byOrder;
        }
        final byCreated = a.createdAt.compareTo(b.createdAt);
        return byCreated != 0 ? byCreated : a.name.compareTo(b.name);
      });
    }
    return children;
  }
}

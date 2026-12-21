import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import 'formatters.dart';

/// 工作区标签的类型。
enum WorkspaceTabKind {
  /// 日记标签：某一天的日记，与文件标签平级出现在顶部标签栏。
  diary,

  /// 外部文件标签：文本或图片文件。
  file,
}

/// 把标签拖到分组边缘时，新分组相对原分组的位置。
enum WorkspaceSplitDirection { left, right, up, down }

extension WorkspaceSplitDirectionX on WorkspaceSplitDirection {
  /// 水平拆分（左右）还是垂直拆分（上下）。
  Axis get axis =>
      this == WorkspaceSplitDirection.left ||
          this == WorkspaceSplitDirection.right
      ? Axis.horizontal
      : Axis.vertical;

  /// 新分组是否排在原分组之前。
  bool get isBefore =>
      this == WorkspaceSplitDirection.left ||
      this == WorkspaceSplitDirection.up;
}

/// 工作区里的一个标签页。
class WorkspaceTab {
  const WorkspaceTab({
    required this.id,
    required this.kind,
    required this.title,
    this.path,
    this.dateKey,
  });

  final String id;
  final WorkspaceTabKind kind;
  final String title;

  /// 文件标签对应的磁盘路径，日记标签为 null。
  final String? path;

  /// 日记标签对应的日期键（YYYY-MM-DD），文件标签为 null。
  final String? dateKey;

  bool get isDiary => kind == WorkspaceTabKind.diary;

  /// 顶部标签的显示文案：日记标签统一用「日记：YYYY-MM-DD」。
  String get displayTitle => isDiary && dateKey != null ? '日记：$dateKey' : title;

  @override
  String toString() => 'WorkspaceTab($id, $title)';
}

/// 工作区节点基类：要么是一个分组（带标签栏），要么是两个子节点的拆分。
sealed class WorkspaceNode {
  const WorkspaceNode();
}

/// 一个分组：一条标签栏 + 一块内容区。
class WorkspaceGroupNode extends WorkspaceNode {
  WorkspaceGroupNode({
    required this.id,
    List<WorkspaceTab> tabs = const [],
    String? activeTabId,
  }) : tabs = List<WorkspaceTab>.of(tabs),
       activeTabId = activeTabId ?? (tabs.isEmpty ? '' : tabs.first.id);

  final String id;
  final List<WorkspaceTab> tabs;
  String activeTabId;

  WorkspaceTab? get activeTab {
    for (final tab in tabs) {
      if (tab.id == activeTabId) {
        return tab;
      }
    }
    return tabs.isEmpty ? null : tabs.first;
  }

  bool contains(String tabId) => tabs.any((tab) => tab.id == tabId);

  int indexOf(String tabId) => tabs.indexWhere((tab) => tab.id == tabId);
}

/// 两个子节点的拆分：横向（左右）或纵向（上下）。
class WorkspaceSplitNode extends WorkspaceNode {
  WorkspaceSplitNode({
    required this.id,
    required this.axis,
    required this.first,
    required this.second,
  });

  final String id;
  final Axis axis;
  final WorkspaceNode first;
  final WorkspaceNode second;
}

/// 在节点树里查找指定分组。
WorkspaceGroupNode? findWorkspaceGroup(WorkspaceNode node, String groupId) {
  if (node is WorkspaceGroupNode) {
    return node.id == groupId ? node : null;
  }
  if (node is WorkspaceSplitNode) {
    return findWorkspaceGroup(node.first, groupId) ??
        findWorkspaceGroup(node.second, groupId);
  }
  return null;
}

/// 节点树里的第一个分组，用于兜底。
WorkspaceGroupNode? findFirstWorkspaceGroup(WorkspaceNode node) {
  if (node is WorkspaceGroupNode) {
    return node;
  }
  if (node is WorkspaceSplitNode) {
    return findFirstWorkspaceGroup(node.first) ??
        findFirstWorkspaceGroup(node.second);
  }
  return null;
}

/// 用新节点替换指定分组，返回新的节点树。
///
/// 找不到目标分组时原样返回，因此调用方可以安全地链式调用。
WorkspaceNode replaceWorkspaceGroup(
  WorkspaceNode node,
  String groupId,
  WorkspaceNode Function(WorkspaceGroupNode group) replace,
) {
  if (node is WorkspaceGroupNode) {
    return node.id == groupId ? replace(node) : node;
  }
  if (node is WorkspaceSplitNode) {
    final first = replaceWorkspaceGroup(node.first, groupId, replace);
    final second = replaceWorkspaceGroup(node.second, groupId, replace);
    if (identical(first, node.first) && identical(second, node.second)) {
      return node;
    }
    return WorkspaceSplitNode(
      id: node.id,
      axis: node.axis,
      first: first,
      second: second,
    );
  }
  return node;
}

/// 清理掉空分组：空分组会与它的兄弟分组合并。
WorkspaceNode pruneEmptyWorkspaceGroups(WorkspaceNode node) {
  if (node is WorkspaceGroupNode) {
    return node;
  }
  if (node is! WorkspaceSplitNode) {
    return node;
  }
  final first = pruneEmptyWorkspaceGroups(node.first);
  final second = pruneEmptyWorkspaceGroups(node.second);
  if (first is WorkspaceGroupNode && first.tabs.isEmpty) {
    return second;
  }
  if (second is WorkspaceGroupNode && second.tabs.isEmpty) {
    return first;
  }
  return WorkspaceSplitNode(
    id: node.id,
    axis: node.axis,
    first: first,
    second: second,
  );
}

/// 工作区控制器：管理标签树、标签激活状态与未保存标记。
///
/// 日记是默认存在的第一个标签；外部文件通过 [openFile] 加入标签树，
/// 标签可以被拖到分组边缘拆成两栏，也可以拖到另一个分组里合并。
class WorkspaceController extends ChangeNotifier {
  WorkspaceController({WorkspaceTab? diaryTab, DateTime? initialDate}) {
    final todayKey = formatDateKey(dateOnly(initialDate ?? DateTime.now()));
    final group = WorkspaceGroupNode(
      id: _newId('group'),
      tabs: [
        diaryTab ??
            WorkspaceTab(
              id: diaryTabIdFor(todayKey),
              kind: WorkspaceTabKind.diary,
              title: '日记：$todayKey',
              dateKey: todayKey,
            ),
      ],
    );
    _root = group;
    _activeGroupId = group.id;
  }

  /// 默认打开的最大日记标签数，超过后关掉最早打开的一个。
  static const int maxDiaryTabs = 12;

  /// 某个日期对应的日记标签 id。
  static String diaryTabIdFor(String dateKey) => 'diary:$dateKey';

  late WorkspaceNode _root;
  String? _activeGroupId;
  String? _openedPath;
  final Set<String> _dirtyTabIds = <String>{};
  int _idSeed = 0;

  /// 当前标签树根节点。
  WorkspaceNode get root => _root;

  /// 当前活动的分组，最后一次交互过的分组。
  WorkspaceGroupNode? get activeGroup {
    final id = _activeGroupId;
    final group = id == null ? null : findWorkspaceGroup(_root, id);
    return group ?? findFirstWorkspaceGroup(_root);
  }

  /// 节点树里的所有分组，按从左到右（从上到下）的顺序。
  List<WorkspaceGroupNode> get groups {
    final result = <WorkspaceGroupNode>[];
    void walk(WorkspaceNode node) {
      if (node is WorkspaceGroupNode) {
        result.add(node);
        return;
      }
      if (node is WorkspaceSplitNode) {
        walk(node.first);
        walk(node.second);
      }
    }

    walk(_root);
    return result;
  }

  /// 按路径查找已打开的标签。
  ({String groupId, WorkspaceTab tab})? findTabByPath(String path) {
    final normalized = p.normalize(p.absolute(path));
    for (final group in groups) {
      for (final tab in group.tabs) {
        if (tab.path != null && p.equals(tab.path!, normalized)) {
          return (groupId: group.id, tab: tab);
        }
      }
    }
    return null;
  }

  /// 取出并清空最近一次新打开的文件路径。
  ///
  /// 界面据此切回日记分区，让新开的标签立刻可见。
  bool consumeOpenedPath() {
    if (_openedPath == null) {
      return false;
    }
    _openedPath = null;
    return true;
  }

  /// 按日期键查找已打开的日记标签。
  ({String groupId, WorkspaceTab tab})? findDiaryTabByDate(String dateKey) {
    final targetId = diaryTabIdFor(dateKey);
    for (final group in groups) {
      for (final tab in group.tabs) {
        if (tab.isDiary && tab.id == targetId) {
          return (groupId: group.id, tab: tab);
        }
      }
    }
    return null;
  }

  /// 打开某一天的日记标签；已打开则切换过去。
  ///
  /// 日记标签与文件标签平级放在顶部标签栏，这里复用标签树的分组逻辑。
  void openDiary(String dateKey) {
    final existing = findDiaryTabByDate(dateKey);
    if (existing != null) {
      focusTab(existing.groupId, existing.tab.id);
      return;
    }

    // 日记标签最多开 maxDiaryTabs 个，超出时关掉最早打开的一个。
    // 只统计日记标签，避免误关用户正在看的文件。淘汰放在取目标分组之前，
    // 免得接近上限时分组引用被 closeTab 的重排改动。
    final diaryIds = <({String groupId, String tabId})>[];
    for (final g in groups) {
      for (final tab in g.tabs) {
        if (tab.isDiary) {
          diaryIds.add((groupId: g.id, tabId: tab.id));
        }
      }
    }
    if (diaryIds.length >= maxDiaryTabs && diaryIds.isNotEmpty) {
      closeTab(diaryIds.first.groupId, diaryIds.first.tabId);
    }

    final group = activeGroup ?? findFirstWorkspaceGroup(_root);
    if (group == null) {
      return;
    }

    final tab = WorkspaceTab(
      id: diaryTabIdFor(dateKey),
      kind: WorkspaceTabKind.diary,
      title: '日记：$dateKey',
      dateKey: dateKey,
    );
    group.tabs.add(tab);
    group.activeTabId = tab.id;
    _activeGroupId = group.id;
    notifyListeners();
  }

  /// 工作区里当前打开的日记标签数量。
  int get diaryTabCount {
    var count = 0;
    for (final group in groups) {
      for (final tab in group.tabs) {
        if (tab.isDiary) {
          count++;
        }
      }
    }
    return count;
  }

  /// 标签是否允许关闭：最后一个日记标签不允许关，保证首页始终有日记。
  bool canCloseTab(String tabId) {
    final tab = _findTab(tabId);
    if (tab == null) {
      return false;
    }
    if (!tab.isDiary) {
      return true;
    }
    return diaryTabCount > 1;
  }

  WorkspaceTab? _findTab(String tabId) {
    for (final group in groups) {
      for (final tab in group.tabs) {
        if (tab.id == tabId) {
          return tab;
        }
      }
    }
    return null;
  }

  /// 打开一个文件标签；已经打开过时只切换过去。
  void openFile(String path, {String? title}) {
    final normalized = p.normalize(p.absolute(path));
    final existing = findTabByPath(normalized);
    if (existing != null) {
      _openedPath = normalized;
      focusTab(existing.groupId, existing.tab.id);
      return;
    }

    final group = activeGroup;
    if (group == null) {
      return;
    }
    final tab = WorkspaceTab(
      id: _newId('tab'),
      kind: WorkspaceTabKind.file,
      title: title ?? p.basename(normalized),
      path: normalized,
    );
    group.tabs.add(tab);
    group.activeTabId = tab.id;
    _activeGroupId = group.id;
    _openedPath = normalized;
    notifyListeners();
  }

  /// 激活指定分组里的标签。
  void focusTab(String groupId, String tabId) {
    final group = findWorkspaceGroup(_root, groupId);
    if (group == null || !group.contains(tabId)) {
      return;
    }
    group.activeTabId = tabId;
    _activeGroupId = group.id;
    notifyListeners();
  }

  /// 关闭标签；分组被清空后自动与兄弟分组合并。
  ///
  /// 最后一个日记标签不可关闭，避免工作区失去日记入口。
  void closeTab(String groupId, String tabId) {
    if (!canCloseTab(tabId)) {
      return;
    }
    final group = findWorkspaceGroup(_root, groupId);
    if (group == null) {
      return;
    }
    final index = group.indexOf(tabId);
    if (index < 0) {
      return;
    }
    group.tabs.removeAt(index);
    _dirtyTabIds.remove(tabId);
    if (group.activeTabId == tabId) {
      if (group.tabs.isEmpty) {
        group.activeTabId = '';
      } else {
        final next = index < group.tabs.length ? index : group.tabs.length - 1;
        group.activeTabId = group.tabs[next].id;
      }
    }
    _root = pruneEmptyWorkspaceGroups(_root);
    if (_activeGroupId != null &&
        findWorkspaceGroup(_root, _activeGroupId!) == null) {
      _activeGroupId = findFirstWorkspaceGroup(_root)?.id;
    }
    notifyListeners();
  }

  /// 把标签移动到另一个分组（拖到分组中间时使用）。
  void moveTab({
    required String tabId,
    required String fromGroupId,
    required String toGroupId,
  }) {
    if (fromGroupId == toGroupId) {
      focusTab(fromGroupId, tabId);
      return;
    }
    final from = findWorkspaceGroup(_root, fromGroupId);
    final to = findWorkspaceGroup(_root, toGroupId);
    if (from == null || to == null) {
      return;
    }
    final index = from.indexOf(tabId);
    if (index < 0) {
      return;
    }
    final tab = from.tabs.removeAt(index);
    if (from.activeTabId == tabId) {
      from.activeTabId = from.tabs.isEmpty
          ? ''
          : from
                .tabs[index < from.tabs.length ? index : from.tabs.length - 1]
                .id;
    }
    to.tabs.add(tab);
    to.activeTabId = tab.id;
    _activeGroupId = to.id;
    // 源分组被搬空后与兄弟合并，避免留下空白面板。
    _root = pruneEmptyWorkspaceGroups(_root);
    notifyListeners();
  }

  /// 把标签从原分组拆出来，在目标分组的方向上开一个新分组。
  ///
  /// 标签会落进新分组并成为它的当前标签，原分组保留其余标签。
  void splitTab({
    required String groupId,
    required String tabId,
    required WorkspaceSplitDirection direction,
  }) {
    final group = findWorkspaceGroup(_root, groupId);
    if (group == null) {
      return;
    }
    final index = group.indexOf(tabId);
    if (index < 0) {
      return;
    }
    final tab = group.tabs.removeAt(index);
    if (group.activeTabId == tabId) {
      group.activeTabId = group.tabs.isEmpty
          ? ''
          : group
                .tabs[index < group.tabs.length ? index : group.tabs.length - 1]
                .id;
    }

    final newGroup = WorkspaceGroupNode(
      id: _newId('group'),
      tabs: [tab],
      activeTabId: tab.id,
    );
    final replacement = direction.isBefore
        ? WorkspaceSplitNode(
            id: _newId('split'),
            axis: direction.axis,
            first: newGroup,
            second: group,
          )
        : WorkspaceSplitNode(
            id: _newId('split'),
            axis: direction.axis,
            first: group,
            second: newGroup,
          );
    _root = replaceWorkspaceGroup(_root, groupId, (_) => replacement);
    _activeGroupId = newGroup.id;
    notifyListeners();
  }

  /// 标记标签是否有未保存的修改。
  void setDirty(String tabId, bool dirty) {
    final changed = dirty
        ? _dirtyTabIds.add(tabId)
        : _dirtyTabIds.remove(tabId);
    if (changed) {
      notifyListeners();
    }
  }

  /// 标签是否有未保存的修改。
  bool isDirty(String tabId) => _dirtyTabIds.contains(tabId);

  String _newId(String prefix) => '$prefix-${_idSeed++}';
}

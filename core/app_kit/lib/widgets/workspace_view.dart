import 'dart:async';

import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../core/file_icons.dart';
import '../core/formatters.dart';
import '../core/workspace_layout.dart';
import 'pane_chrome.dart';

/// 拖拽标签时携带的数据。
class WorkspaceTabDragData {
  const WorkspaceTabDragData({required this.tabId, required this.fromGroupId});

  final String tabId;
  final String fromGroupId;
}

/// 工作区视图：把标签栏与分屏树画出来。
///
/// 每个分组是一条标签栏加一块内容区；把标签拖到分组内容的左右上下边缘，
/// 会在该方向上拆出新的分组，形成两栏界面；拖到分组中间则并入该分组。
class WorkspaceView extends StatefulWidget {
  const WorkspaceView({
    super.key,
    required this.controller,
    required this.builder,
    this.onTabClose,
    this.onCopyPath,
    this.onSaveTab,
    this.onAddToLibrary,
    this.isPathInLibrary,
    this.emptyBuilder,
    this.today,
  });

  final WorkspaceController controller;

  /// 按标签构造内容区。
  final Widget Function(WorkspaceTab tab) builder;

  /// 关闭标签前的拦截，返回 false 表示取消关闭。
  final Future<bool> Function(WorkspaceTab tab)? onTabClose;

  /// 标签右键菜单里的「复制路径」。
  final ValueChanged<WorkspaceTab>? onCopyPath;

  /// 标签右键菜单里的「保存」。
  final ValueChanged<WorkspaceTab>? onSaveTab;

  /// 文件标签右键菜单里的「加入资料库」。
  final ValueChanged<String>? onAddToLibrary;

  /// 判断文件是否已经在资料库里，用于隐藏「加入资料库」；为空时按未加入处理。
  final Future<bool> Function(String path)? isPathInLibrary;

  /// 没有任何标签时的占位内容。
  final WidgetBuilder? emptyBuilder;

  /// 判断"当天日记"所用的日期；不传时取系统当天，可注入以便测试与跨零点对齐。
  final DateTime? today;

  @override
  State<WorkspaceView> createState() => _WorkspaceViewState();
}

class _WorkspaceViewState extends State<WorkspaceView> {
  String? _hoverGroupId;
  WorkspaceSplitDirection? _hoverDirection;
  final Map<String, GlobalKey> _bodyKeys = <String, GlobalKey>{};

  /// 边缘触发拆分的比例。
  static const double _edgeRatio = 0.26;

  WorkspaceController get _controller => widget.controller;

  GlobalKey _bodyKeyFor(String groupId) =>
      _bodyKeys.putIfAbsent(groupId, () => GlobalKey());

  void _clearHover() {
    if (_hoverGroupId == null && _hoverDirection == null) {
      return;
    }
    setState(() {
      _hoverGroupId = null;
      _hoverDirection = null;
    });
  }

  WorkspaceSplitDirection? _resolveDirection(Offset local, Size size) {
    if (local.dx <= size.width * _edgeRatio) {
      return WorkspaceSplitDirection.left;
    }
    if (local.dx >= size.width * (1 - _edgeRatio)) {
      return WorkspaceSplitDirection.right;
    }
    if (local.dy <= size.height * _edgeRatio) {
      return WorkspaceSplitDirection.up;
    }
    if (local.dy >= size.height * (1 - _edgeRatio)) {
      return WorkspaceSplitDirection.down;
    }
    return null;
  }

  WorkspaceSplitDirection? _directionFor(String groupId, Offset globalOffset) {
    final box = _bodyKeyFor(groupId).currentContext?.findRenderObject();
    if (box is! RenderBox) {
      return null;
    }
    final local = box.globalToLocal(globalOffset);
    return _resolveDirection(local, box.size);
  }

  void _handleDragMove(String groupId, DragTargetDetails details) {
    final direction = _directionFor(groupId, details.offset);
    if (_hoverGroupId == groupId && _hoverDirection == direction) {
      return;
    }
    setState(() {
      _hoverGroupId = groupId;
      _hoverDirection = direction;
    });
  }

  void _handleDropOnBar(WorkspaceGroupNode group, WorkspaceTabDragData data) {
    _clearHover();
    _controller.moveTab(
      tabId: data.tabId,
      fromGroupId: data.fromGroupId,
      toGroupId: group.id,
    );
  }

  void _handleDropOnBody(
    WorkspaceGroupNode group,
    WorkspaceTabDragData data,
    WorkspaceSplitDirection? direction,
  ) {
    _clearHover();
    if (direction == null) {
      _controller.moveTab(
        tabId: data.tabId,
        fromGroupId: data.fromGroupId,
        toGroupId: group.id,
      );
      return;
    }
    _controller.splitTab(
      groupId: group.id,
      tabId: data.tabId,
      direction: direction,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        return _buildNode(_controller.root);
      },
    );
  }

  Widget _buildNode(WorkspaceNode node) {
    if (node is WorkspaceGroupNode) {
      return _buildGroup(node);
    }
    if (node is WorkspaceSplitNode) {
      final children = [_buildNode(node.first), _buildNode(node.second)];
      if (node.axis == Axis.horizontal) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: children.first),
            const _SplitDivider(axis: Axis.vertical),
            Expanded(child: children.last),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: children.first),
          const _SplitDivider(axis: Axis.horizontal),
          Expanded(child: children.last),
        ],
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildGroup(WorkspaceGroupNode group) {
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildTabBar(group),
            Expanded(child: _buildBody(group, scheme)),
          ],
        ),
        if (_hoverGroupId == group.id && _hoverDirection != null)
          Positioned.fill(child: _buildDropHint(_hoverDirection!, scheme)),
      ],
    );
  }

  Widget _buildTabBar(WorkspaceGroupNode group) {
    final scheme = Theme.of(context).colorScheme;
    return DragTarget<WorkspaceTabDragData>(
      onWillAcceptWithDetails: (details) => true,
      onMove: (_) => _clearHover(),
      onLeave: (_) => _clearHover(),
      onAcceptWithDetails: (details) => _handleDropOnBar(group, details.data),
      builder: (context, candidate, rejected) {
        return Container(
          height: 36,
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            border: Border(
              bottom: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.4),
              ),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final tab in group.tabs) ...[
                        _buildTab(group, tab),
                        const SizedBox(width: AppSpacing.xs),
                      ],
                    ],
                  ),
                ),
              ),
              const PaneHostActionButtons(),
            ],
          ),
        );
      },
    );
  }

  Widget _buildTab(WorkspaceGroupNode group, WorkspaceTab tab) {
    final scheme = Theme.of(context).colorScheme;
    final selected = group.activeTabId == tab.id;
    final dirty = _controller.isDirty(tab.id);
    final todayKey = formatDateKey(dateOnly(widget.today ?? DateTime.now()));
    // 当天日记只在未选中时给一层柔和提示；选中态仍收敛到统一的实心强调。
    final isTodayDiary = !selected && tab.isDiary && tab.dateKey == todayKey;
    final isFile = !tab.isDiary;

    final backgroundColor = selected
        ? scheme.surface
        : isTodayDiary
        ? scheme.primaryContainer.withValues(alpha: 0.45)
        : isFile
        ? scheme.surface.withValues(alpha: 0.55)
        : Colors.transparent;
    final iconColor = selected || isTodayDiary
        ? scheme.primary
        : scheme.onSurfaceVariant;

    final content = Material(
      color: backgroundColor,
      child: InkWell(
        onTap: () => _controller.focusTab(group.id, tab.id),
        child: Container(
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: selected ? scheme.primary : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                tab.isDiary
                    ? Icons.auto_stories_outlined
                    : attachmentIconFor(tab.path ?? tab.title),
                size: 15,
                color: iconColor,
              ),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 190),
                child: Text(
                  tab.displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: selected || isTodayDiary
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: selected
                        ? scheme.onSurface
                        : isTodayDiary
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (dirty) ...[
                const SizedBox(width: 5),
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: scheme.tertiary,
                    shape: BoxShape.circle,
                  ),
                ),
              ],
              if (_controller.canCloseTab(tab.id))
                InkWell(
                  onTap: () => unawaited(_requestClose(tab)),
                  borderRadius: BorderRadius.circular(3),
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.xs),
                    child: Icon(
                      Icons.close_rounded,
                      size: 13,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    return GestureDetector(
      onSecondaryTapDown: (details) =>
          _showTabMenu(group, tab, details.globalPosition),
      child: tab.isDiary
          // 日记标签固定在首页，不参与拖拽，避免页面状态在分屏之间搬家。
          ? content
          : Draggable<WorkspaceTabDragData>(
              data: WorkspaceTabDragData(tabId: tab.id, fromGroupId: group.id),
              dragAnchorStrategy: pointerDragAnchorStrategy,
              feedback: Material(
                color: Colors.transparent,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.surface,
                    borderRadius: BorderRadius.circular(AppRadii.sm),
                    border: Border.all(
                      color: scheme.primary.withValues(alpha: 0.6),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: scheme.shadow.withValues(alpha: 0.18),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Text(
                    tab.title,
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ),
              childWhenDragging: Opacity(opacity: 0.35, child: content),
              child: content,
            ),
    );
  }

  Future<void> _requestClose(WorkspaceTab tab) async {
    final onTabClose = widget.onTabClose;
    if (onTabClose != null) {
      final allow = await onTabClose(tab);
      if (!allow) {
        return;
      }
    }
    _closeTab(tab);
  }

  void _closeTab(WorkspaceTab tab) {
    for (final group in _controller.groups) {
      if (group.contains(tab.id)) {
        _controller.closeTab(group.id, tab.id);
        return;
      }
    }
  }

  Future<bool> _isPathInLibrary(String path) async {
    final check = widget.isPathInLibrary;
    if (check == null) {
      return false;
    }
    return await check(path);
  }

  Future<void> _showTabMenu(
    WorkspaceGroupNode group,
    WorkspaceTab tab,
    Offset position,
  ) async {
    final overlay = Overlay.of(context).context.findRenderObject();
    if (overlay is! RenderBox) {
      return;
    }
    // 已在资料库里的文件不再重复给出「加入资料库」。
    final filePath = tab.path;
    final showAddToLibrary =
        filePath != null &&
        widget.onAddToLibrary != null &&
        !await _isPathInLibrary(filePath);
    if (!mounted) {
      return;
    }
    final items = <PopupMenuEntry<String>>[
      if (_controller.canCloseTab(tab.id))
        const PopupMenuItem<String>(
          value: 'close',
          child: Row(
            children: [
              Icon(Icons.close_rounded, size: 16),
              SizedBox(width: 8),
              Text('关闭标签'),
            ],
          ),
        ),
      // splitTab 是把已有标签移动到新分组，不会复制出同一天的第二个编辑页，
      // 因此日记标签也可以分屏，把不同日期的日记并排查看。
      // 分组里只有一个标签时拆出去会留下空面板，此时不提供入口。
      if (group.tabs.length > 1) ...[
        const PopupMenuItem<String>(
          value: 'split-right',
          child: Row(
            children: [
              Icon(Icons.vertical_split_rounded, size: 16),
              SizedBox(width: 8),
              Text('在右侧分屏打开'),
            ],
          ),
        ),
        const PopupMenuItem<String>(
          value: 'split-down',
          child: Row(
            children: [
              Icon(Icons.horizontal_split_rounded, size: 16),
              SizedBox(width: 8),
              Text('在下侧分屏打开'),
            ],
          ),
        ),
      ],
      if (tab.path != null && widget.onSaveTab != null)
        const PopupMenuItem<String>(
          value: 'save',
          child: Row(
            children: [
              Icon(Icons.save_outlined, size: 16),
              SizedBox(width: 8),
              Text('保存'),
            ],
          ),
        ),
      if (tab.path != null && widget.onCopyPath != null)
        const PopupMenuItem<String>(
          value: 'copy',
          child: Row(
            children: [
              Icon(Icons.content_copy_rounded, size: 16),
              SizedBox(width: 8),
              Text('复制路径'),
            ],
          ),
        ),
      if (showAddToLibrary)
        const PopupMenuItem<String>(
          value: 'library',
          child: Row(
            children: [
              Icon(Icons.library_add_outlined, size: 16),
              SizedBox(width: 8),
              Text('加入资料库'),
            ],
          ),
        ),
    ];
    if (items.isEmpty) {
      return;
    }
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        position & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: items,
    );
    if (!mounted || action == null) {
      return;
    }
    switch (action) {
      case 'close':
        await _requestClose(tab);
        break;
      case 'split-right':
        _controller.splitTab(
          groupId: group.id,
          tabId: tab.id,
          direction: WorkspaceSplitDirection.right,
        );
        break;
      case 'split-down':
        _controller.splitTab(
          groupId: group.id,
          tabId: tab.id,
          direction: WorkspaceSplitDirection.down,
        );
        break;
      case 'copy':
        widget.onCopyPath?.call(tab);
        break;
      case 'save':
        widget.onSaveTab?.call(tab);
        break;
      case 'library':
        final path = tab.path;
        if (path != null) {
          widget.onAddToLibrary?.call(path);
        }
        break;
      default:
        break;
    }
  }

  Widget _buildBody(WorkspaceGroupNode group, ColorScheme scheme) {
    if (group.tabs.isEmpty) {
      final emptyBuilder = widget.emptyBuilder;
      if (emptyBuilder != null) {
        return emptyBuilder(context);
      }
      return const SizedBox.shrink();
    }
    final index = group.tabs.indexWhere((tab) => tab.id == group.activeTabId);
    return Container(
      key: _bodyKeyFor(group.id),
      child: DragTarget<WorkspaceTabDragData>(
        onWillAcceptWithDetails: (details) => true,
        onMove: (details) => _handleDragMove(group.id, details),
        onLeave: (_) => _clearHover(),
        onAcceptWithDetails: (details) {
          final direction = _directionFor(group.id, details.offset);
          _handleDropOnBody(group, details.data, direction);
        },
        builder: (context, candidate, rejected) {
          return IndexedStack(
            index: index < 0 ? 0 : index,
            children: [for (final tab in group.tabs) widget.builder(tab)],
          );
        },
      ),
    );
  }

  Widget _buildDropHint(WorkspaceSplitDirection direction, ColorScheme scheme) {
    final horizontal = direction.axis == Axis.horizontal;
    final before = direction.isBefore;
    return IgnorePointer(
      child: Align(
        alignment: before
            ? (horizontal ? Alignment.centerLeft : Alignment.topCenter)
            : (horizontal ? Alignment.centerRight : Alignment.bottomCenter),
        child: Container(
          width: horizontal ? 4 : double.infinity,
          height: horizontal ? double.infinity : 4,
          color: scheme.primary.withValues(alpha: 0.55),
        ),
      ),
    );
  }
}

class _SplitDivider extends StatelessWidget {
  const _SplitDivider({required this.axis});

  final Axis axis;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = scheme.outlineVariant.withValues(alpha: 0.4);
    if (axis == Axis.vertical) {
      return Container(width: 1, color: color);
    }
    return Container(height: 1, color: color);
  }
}

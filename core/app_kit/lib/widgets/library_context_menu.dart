import 'package:flutter/material.dart';

/// 资料库条目的右键动作。
enum LibraryItemAction {
  open,
  reveal,
  copyPath,
  moveToFolder,
  moveToDefaultFolder,
  delete,
}

/// 在鼠标位置弹出资料库条目的右键菜单。
///
/// [allowDelete] 为 false 时（日记引用视图）不显示删除；[canDelete] 为 false
/// 时删除置灰并注明原因，避免点完才提示「被日记引用」。
Future<LibraryItemAction?> showLibraryItemContextMenu(
  BuildContext context, {
  required Offset globalPosition,
  required bool hasFolder,
  required bool allowDelete,
  required bool canDelete,
}) {
  final overlay = Overlay.of(context).context.findRenderObject();
  if (overlay is! RenderBox) {
    return Future<LibraryItemAction?>.value();
  }
  return showMenu<LibraryItemAction>(
    context: context,
    position: RelativeRect.fromRect(
      globalPosition & const Size(1, 1),
      Offset.zero & overlay.size,
    ),
    items: [
      const PopupMenuItem(value: LibraryItemAction.open, child: Text('打开')),
      const PopupMenuItem(
        value: LibraryItemAction.reveal,
        child: Text('打开所在位置'),
      ),
      const PopupMenuItem(
        value: LibraryItemAction.copyPath,
        child: Text('复制路径'),
      ),
      const PopupMenuDivider(),
      const PopupMenuItem(
        value: LibraryItemAction.moveToFolder,
        child: Text('移动到文件夹…'),
      ),
      if (hasFolder)
        const PopupMenuItem(
          value: LibraryItemAction.moveToDefaultFolder,
          child: Text('移回默认文件夹'),
        ),
      if (allowDelete) ...[
        const PopupMenuDivider(),
        PopupMenuItem(
          value: LibraryItemAction.delete,
          enabled: canDelete,
          child: Text(canDelete ? '删除' : '删除（被日记引用）'),
        ),
      ],
    ],
  );
}

import 'package:flutter/material.dart';

typedef EditorContextMenuHandler = Future<void> Function(
  BuildContext context,
  String selectedText,
);

/// 菜单项依赖的场景。
///
/// 编辑器右键菜单按"当前文本块是否有选区"过滤菜单项：
/// - [selectionOnly]：操作的对象就是选中的文字（如把选区当路径打开），
///   无选区时显示只会让用户点了没反应；
/// - [noSelectionOnly]：操作会消费或替换选区（如插入块），有选区时显示
///   容易误触；
/// - [always]：两种场景都可用。
enum EditorContextMenuVisibility { selectionOnly, noSelectionOnly, always }

class EditorContextMenuEntry {
  const EditorContextMenuEntry({
    required this.id,
    required this.label,
    required this.onSelected,
    this.visibility = EditorContextMenuVisibility.always,
  });

  final String id;
  final String label;
  final EditorContextMenuHandler onSelected;
  final EditorContextMenuVisibility visibility;
}

/// 开放的编辑器右键菜单注册表。
///
/// 工具可调用 [register] 注册自己的菜单项；日记编辑器会自动展示所有已注册项，
/// 并在触发时把当前选中的文本作为参数传给处理函数。菜单项通过 [visibility]
/// 声明自己依赖选区与否，编辑器按场景过滤，而不是把所有项一股脑展示。
class EditorContextMenuRegistry {
  static final List<EditorContextMenuEntry> _entries =
      <EditorContextMenuEntry>[];

  static void register(EditorContextMenuEntry entry) {
    _entries.removeWhere((existing) => existing.id == entry.id);
    _entries.add(entry);
  }

  static void unregister(String id) {
    _entries.removeWhere((entry) => entry.id == id);
  }

  static List<EditorContextMenuEntry> get entries =>
      List<EditorContextMenuEntry>.unmodifiable(_entries);
}

import 'library_item.dart';

/// 日记正文里的一条资料库引用及其解析后的条目。
class DiaryLibraryReference {
  const DiaryLibraryReference({
    required this.itemId,
    required this.label,
    required this.target,
    this.item,
  });

  final String itemId;
  final String label;
  final String target;

  /// 条目可能已被删除或备份不完整，此时为 null。
  final LibraryItem? item;

  bool get exists => item != null;

  String get displayName => label.isEmpty ? (item?.fileName ?? itemId) : label;

  int get sizeBytes => item?.sizeBytes ?? 0;
}

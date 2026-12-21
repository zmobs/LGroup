/// 资料库拖拽载荷：一次拖动所携带的条目 id 集合。
///
/// 纯 Dart 数据，不依赖 Flutter——拖拽源（文件列表 / 相册网格 / 日记引用）
/// 与落点（左侧文件夹树）共用同一形状，便于单测。若拖动的是已多选条目，
/// [ids] 会包含整批选中项，与右键「移动到文件夹」的规则一致。
final class LibraryDragPayload {
  const LibraryDragPayload(this.ids);

  /// 被拖动的条目 id。
  final Set<String> ids;

  int get count => ids.length;
}

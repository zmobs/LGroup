import 'dart:ui';

/// 标签目录（`tag_catalog`）里的一条记录。
///
/// 标签只打在日记页上（页文件头部的 `tags`），正文里不再有文本范围标注。
class DiaryTagCatalogItem {
  const DiaryTagCatalogItem({
    required this.id,
    required this.name,
    required this.color,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final Color color;
  final DateTime createdAt;
  final DateTime updatedAt;

  DiaryTagCatalogItem copyWith({
    String? id,
    String? name,
    Color? color,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return DiaryTagCatalogItem(
      id: id ?? this.id,
      name: name ?? this.name,
      color: color ?? this.color,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object?> toMap() => {
    'id': id,
    'name': name,
    'color': color.toARGB32(),
    'created_at': createdAt.millisecondsSinceEpoch,
    'updated_at': updatedAt.millisecondsSinceEpoch,
  };

  factory DiaryTagCatalogItem.fromMap(
    Map<String, Object?> map,
  ) => DiaryTagCatalogItem(
    id: map['id'] as String,
    name: map['name'] as String,
    color: Color(map['color'] as int),
    createdAt: DateTime.fromMillisecondsSinceEpoch(map['created_at'] as int),
    updatedAt: DateTime.fromMillisecondsSinceEpoch(map['updated_at'] as int),
  );
}

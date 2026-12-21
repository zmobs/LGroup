/// 资料库里的一个文件夹节点。
///
/// 文件夹只做组织，不属于任何分类桶：同一棵树在四个桶页签下共享，
/// 一个条目最多归属一个文件夹（`items.folder_id`）。
class LibraryGroup {
  const LibraryGroup({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.updatedAt,
    this.note = '',
    this.coverItemId,
    this.sortOrder = 0,
    this.parentId,
  });

  final String id;
  final String name;
  final String note;
  final String? coverItemId;
  final int sortOrder;

  /// 父文件夹 id；空表示根目录。
  final String? parentId;
  final int createdAt;
  final int updatedAt;

  LibraryGroup copyWith({
    String? name,
    String? note,
    String? coverItemId,
    bool clearCover = false,
    int? sortOrder,
    int? updatedAt,
    String? parentId,
  }) {
    return LibraryGroup(
      id: id,
      name: name ?? this.name,
      note: note ?? this.note,
      coverItemId: clearCover ? null : (coverItemId ?? this.coverItemId),
      sortOrder: sortOrder ?? this.sortOrder,
      parentId: parentId ?? this.parentId,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  factory LibraryGroup.fromMap(Map<String, Object?> map) {
    return LibraryGroup(
      id: map['id']! as String,
      name: map['name']! as String,
      note: map['note'] as String? ?? '',
      coverItemId: map['cover_item_id'] as String?,
      sortOrder: map['sort_order'] as int? ?? 0,
      parentId: map['parent_id'] as String?,
      createdAt: map['created_at'] as int? ?? 0,
      updatedAt: map['updated_at'] as int? ?? 0,
    );
  }

  Map<String, Object?> toMap() {
    return <String, Object?>{
      'id': id,
      'name': name,
      'note': note,
      'cover_item_id': coverItemId,
      'sort_order': sortOrder,
      'parent_id': parentId,
      'created_at': createdAt,
      'updated_at': updatedAt,
    };
  }
}

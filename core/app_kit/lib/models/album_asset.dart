/// 相册里的一条资产记录。
///
/// 文件本身保存在 `album/originals/<年>/<月>/`，这里只记相对路径与元数据；
/// [sourcePath] 保留导入来源，用于溯源和「这个文件是否已经在相册里」的判定。
class AlbumAsset {
  const AlbumAsset({
    required this.id,
    required this.kind,
    required this.sha256,
    required this.fileName,
    required this.relativePath,
    required this.sizeBytes,
    required this.takenAt,
    required this.importedAt,
    this.mime = '',
    this.width = 0,
    this.height = 0,
    this.durationMs = 0,
    this.groupId,
    this.isCover = false,
    this.favorite = false,
    this.note = '',
    this.sourcePath = '',
    this.sourceKind = '',
  });

  final String id;

  /// `image` / `video`；Live Photo、连拍等类型留给 P1。
  final String kind;
  final String sha256;
  final String fileName;

  /// 相对 `album/` 的 POSIX 路径，例如 `originals/2026/12/ab12cd34ef56.jpg`。
  final String relativePath;
  final String mime;
  final int width;
  final int height;
  final int sizeBytes;
  final int durationMs;

  /// 拍摄时间（毫秒时间戳）；P0 取导入前源文件的修改时间。
  final int takenAt;
  final int importedAt;
  final String? groupId;
  final bool isCover;
  final bool favorite;
  final String note;
  final String sourcePath;
  final String sourceKind;

  bool get isVideo => kind == 'video';

  bool get isGif => fileName.toLowerCase().endsWith('.gif');

  DateTime get takenTime => DateTime.fromMillisecondsSinceEpoch(takenAt);

  AlbumAsset copyWith({bool? favorite, String? note}) {
    return AlbumAsset(
      id: id,
      kind: kind,
      sha256: sha256,
      fileName: fileName,
      relativePath: relativePath,
      sizeBytes: sizeBytes,
      takenAt: takenAt,
      importedAt: importedAt,
      mime: mime,
      width: width,
      height: height,
      durationMs: durationMs,
      groupId: groupId,
      isCover: isCover,
      favorite: favorite ?? this.favorite,
      note: note ?? this.note,
      sourcePath: sourcePath,
      sourceKind: sourceKind,
    );
  }

  factory AlbumAsset.fromMap(Map<String, Object?> map) {
    return AlbumAsset(
      id: map['id']! as String,
      kind: map['kind']! as String,
      sha256: map['sha256']! as String,
      fileName: map['file_name']! as String,
      relativePath: map['relative_path']! as String,
      mime: map['mime'] as String? ?? '',
      width: map['width'] as int? ?? 0,
      height: map['height'] as int? ?? 0,
      sizeBytes: map['size_bytes'] as int? ?? 0,
      durationMs: map['duration_ms'] as int? ?? 0,
      takenAt: map['taken_at'] as int? ?? 0,
      importedAt: map['imported_at'] as int? ?? 0,
      groupId: map['group_id'] as String?,
      isCover: (map['is_cover'] as int? ?? 0) != 0,
      favorite: (map['favorite'] as int? ?? 0) != 0,
      note: map['note'] as String? ?? '',
      sourcePath: map['source_path'] as String? ?? '',
      sourceKind: map['source_kind'] as String? ?? '',
    );
  }

  Map<String, Object?> toMap() {
    return <String, Object?>{
      'id': id,
      'kind': kind,
      'sha256': sha256,
      'file_name': fileName,
      'relative_path': relativePath,
      'mime': mime,
      'width': width,
      'height': height,
      'size_bytes': sizeBytes,
      'duration_ms': durationMs,
      'taken_at': takenAt,
      'imported_at': importedAt,
      'group_id': groupId,
      'is_cover': isCover ? 1 : 0,
      'favorite': favorite ? 1 : 0,
      'note': note,
      'source_path': sourcePath,
      'source_kind': sourceKind,
    };
  }
}

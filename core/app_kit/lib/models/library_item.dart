import 'package:path/path.dart' as p;

import 'library_bucket.dart';

/// 文件在资料库里的粗分类（只用于图标与能力判断，不再决定归属）。
enum LibraryMediaKind {
  image('image'),
  video('video'),
  audio('audio'),
  document('document'),
  archive('archive'),
  other('other');

  const LibraryMediaKind(this.databaseValue);

  final String databaseValue;

  bool get isMedia => this == image || this == video;

  static LibraryMediaKind? tryParse(String value) {
    for (final kind in values) {
      if (kind.databaseValue == value) {
        return kind;
      }
    }
    return null;
  }

  static LibraryMediaKind fromDatabase(String value) {
    return tryParse(value) ??
        (throw ArgumentError.value(value, 'value', '未知的资料库文件类型'));
  }
}

/// 条目可见性：私有条目只属于导入它的插件，放在该插件的沙盒目录里；
/// 共享条目属于用户资料库，对声明了 library.shared 的插件只读可见。
enum LibraryItemVisibility {
  private('private'),
  shared('shared');

  const LibraryItemVisibility(this.databaseValue);

  final String databaseValue;

  static LibraryItemVisibility fromDatabase(String? value) =>
      value == 'private' ? private : shared;
}

/// 资料库中的一条文件元数据。
///
/// 物理文件只存一份；[relativePath] 相对 `library/`，不存绝对路径，换数据目录后仍有效。
/// 私有条目的 [relativePath] 落在 `plugins/<pluginDir>/objects/...` 沙盒内，
/// 共享条目落在 `objects/...`；[bucket] 由后缀规则决定，随规则变化整体搬移，
/// 不存在单文件例外。
class LibraryItem {
  const LibraryItem({
    required this.id,
    required this.bucket,
    required this.extension,
    required this.mediaKind,
    required this.sha256,
    required this.fileName,
    required this.relativePath,
    required this.sizeBytes,
    required this.importedAt,
    this.mime = '',
    this.width = 0,
    this.height = 0,
    this.durationMs = 0,
    this.takenAt = 0,
    this.sourcePath = '',
    this.sourceKind = '',
    this.note = '',
    this.favorite = false,
    this.folderId,
    this.ownerPlugin = '',
    this.visibility = LibraryItemVisibility.shared,
  });

  final String id;
  final LibraryBucket bucket;

  /// 小写、不带点，例如 `jpg`。
  final String extension;

  /// 单归属文件夹 id；空表示在默认文件夹里。
  final String? folderId;
  final LibraryMediaKind mediaKind;
  final String sha256;
  final String fileName;

  /// 相对 `library/` 的 POSIX 路径，例如 `objects/ab/cd/<sha>.jpg`。
  final String relativePath;
  final String mime;
  final int sizeBytes;
  final int width;
  final int height;
  final int durationMs;

  /// 拍摄/文件时间（毫秒时间戳）；P0 取导入前源文件修改时间。
  final int takenAt;
  final int importedAt;
  final String sourcePath;
  final String sourceKind;
  final String note;
  final bool favorite;

  /// 私有条目的所属插件 id；共享条目保留创建插件用于归属展示，空串表示用户/宿主来源。
  final String ownerPlugin;
  final LibraryItemVisibility visibility;

  bool get isPrivate => visibility == LibraryItemVisibility.private;

  bool get isShared => visibility == LibraryItemVisibility.shared;

  bool ownedByPlugin(String pluginId) =>
      pluginId.trim().isNotEmpty && ownerPlugin == pluginId.trim();

  bool get isImage => mediaKind == LibraryMediaKind.image;

  bool get isVideo => mediaKind == LibraryMediaKind.video;

  bool get isMedia => mediaKind.isMedia;

  bool get isGif => extension == 'gif';

  String get displayName => fileName;

  DateTime get importedTime => DateTime.fromMillisecondsSinceEpoch(importedAt);

  DateTime get takenTime =>
      DateTime.fromMillisecondsSinceEpoch(takenAt == 0 ? importedAt : takenAt);

  LibraryItem copyWith({
    String? fileName,
    String? note,
    bool? favorite,
    String? folderId,
    bool clearFolder = false,
    String? ownerPlugin,
    LibraryItemVisibility? visibility,
    String? relativePath,
  }) {
    return LibraryItem(
      id: id,
      bucket: bucket,
      extension: extension,
      mediaKind: mediaKind,
      sha256: sha256,
      fileName: fileName ?? this.fileName,
      relativePath: relativePath ?? this.relativePath,
      sizeBytes: sizeBytes,
      importedAt: importedAt,
      mime: mime,
      width: width,
      height: height,
      durationMs: durationMs,
      takenAt: takenAt,
      sourcePath: sourcePath,
      sourceKind: sourceKind,
      note: note ?? this.note,
      favorite: favorite ?? this.favorite,
      folderId: clearFolder ? null : (folderId ?? this.folderId),
      ownerPlugin: ownerPlugin ?? this.ownerPlugin,
      visibility: visibility ?? this.visibility,
    );
  }

  factory LibraryItem.fromMap(Map<String, Object?> map) {
    final fileName = map['file_name']! as String;
    return LibraryItem(
      id: map['id']! as String,
      bucket: LibraryBucket.fromDatabase(map['bucket']! as String),
      extension: (map['extension'] as String?)?.isNotEmpty == true
          ? map['extension']! as String
          : p.extension(fileName).replaceFirst('.', '').toLowerCase(),
      mediaKind: LibraryMediaKind.fromDatabase(map['media_kind']! as String),
      sha256: map['sha256']! as String,
      fileName: fileName,
      relativePath: map['relative_path']! as String,
      mime: map['mime'] as String? ?? '',
      sizeBytes: map['size_bytes'] as int? ?? 0,
      width: map['width'] as int? ?? 0,
      height: map['height'] as int? ?? 0,
      durationMs: map['duration_ms'] as int? ?? 0,
      takenAt: map['taken_at'] as int? ?? 0,
      importedAt: map['imported_at'] as int? ?? 0,
      sourcePath: map['source_path'] as String? ?? '',
      sourceKind: map['source_kind'] as String? ?? '',
      note: map['note'] as String? ?? '',
      favorite: (map['favorite'] as int? ?? 0) != 0,
      folderId: map['folder_id'] as String?,
      ownerPlugin: map['owner_plugin'] as String? ?? '',
      visibility: LibraryItemVisibility.fromDatabase(
        map['visibility'] as String?,
      ),
    );
  }

  Map<String, Object?> toMap() {
    return <String, Object?>{
      'id': id,
      'bucket': bucket.databaseValue,
      'extension': extension,
      'media_kind': mediaKind.databaseValue,
      'sha256': sha256,
      'file_name': fileName,
      'relative_path': relativePath,
      'mime': mime,
      'size_bytes': sizeBytes,
      'width': width,
      'height': height,
      'duration_ms': durationMs,
      'taken_at': takenAt,
      'imported_at': importedAt,
      'source_path': sourcePath,
      'source_kind': sourceKind,
      'note': note,
      'favorite': favorite ? 1 : 0,
      'folder_id': folderId,
      'owner_plugin': ownerPlugin,
      'visibility': visibility.databaseValue,
    };
  }
}

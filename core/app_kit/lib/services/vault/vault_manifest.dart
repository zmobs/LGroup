/// 单个逻辑文件的当前版本与上一版对象。
class VaultFileRecord {
  const VaultFileRecord({
    required this.path,
    required this.object,
    required this.size,
    required this.hash,
    this.previousObject,
  });

  /// 相对工作目录的 POSIX 路径。
  final String path;

  /// 当前密文对象名。
  final String object;

  /// 上一版密文对象名，用于「恢复上一版」。
  final String? previousObject;

  final int size;

  /// 明文的 SHA-256。
  final String hash;

  VaultFileRecord copyWith({
    String? path,
    String? object,
    String? previousObject,
    bool clearPrevious = false,
    int? size,
    String? hash,
  }) {
    return VaultFileRecord(
      path: path ?? this.path,
      object: object ?? this.object,
      previousObject: clearPrevious
          ? null
          : (previousObject ?? this.previousObject),
      size: size ?? this.size,
      hash: hash ?? this.hash,
    );
  }

  Map<String, Object?> toJson() {
    return {
      'path': path,
      'object': object,
      if (previousObject != null) 'previousObject': previousObject,
      'size': size,
      'hash': hash,
    };
  }

  static VaultFileRecord? fromJson(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = value.cast<String, Object?>();
    final path = map['path'];
    final object = map['object'];
    final hash = map['hash'];
    if (path is! String || object is! String || hash is! String) {
      return null;
    }
    if (!_isSafeRelativePath(path) || !_isSafeObjectName(object)) {
      return null;
    }
    final previous = map['previousObject'];
    if (previous is String && !_isSafeObjectName(previous)) {
      return null;
    }
    return VaultFileRecord(
      path: path,
      object: object,
      previousObject: previous is String ? previous : null,
      size: map['size'] is int ? map['size'] as int : 0,
      hash: hash,
    );
  }

  static final RegExp _objectName = RegExp(r'^[A-Za-z0-9._-]{1,128}$');

  static bool _isSafeObjectName(String value) => _objectName.hasMatch(value);

  static bool _isSafeRelativePath(String value) {
    if (value.isEmpty || value.startsWith('/') || value.contains('\\')) {
      return false;
    }
    for (final segment in value.split('/')) {
      if (segment.isEmpty || segment == '.' || segment == '..') {
        return false;
      }
    }
    return true;
  }
}

/// 解密后的文件夹清单。
class VaultManifest {
  VaultManifest({
    this.version = 0,
    this.name = '',
    this.slug = '',
    Map<String, VaultFileRecord>? files,
  }) : files = files ?? <String, VaultFileRecord>{};

  int version;

  /// 显示名，给人看的别名。它与实际目录没有必然关系，随时可以改。
  String name;

  /// 稳定路径标识，决定 `by-name/<slug>` 这条交给外部软件的路径。
  ///
  /// 导入时定下后不再变化：改名只改 [name]，不会让 agent 手里的路径失效。
  /// 旧版本没有这个字段时为空，挂载时按当时的名称补一个并写回。
  String slug;

  final Map<String, VaultFileRecord> files;

  Map<String, Object?> toJson() {
    return {
      'version': version,
      'name': name,
      'slug': slug,
      'files': {
        for (final entry in files.entries) entry.key: entry.value.toJson(),
      },
    };
  }

  static VaultManifest fromJson(Map<String, dynamic> json) {
    final manifest = VaultManifest(
      version: json['version'] is int ? json['version'] as int : 0,
      name: json['name'] is String ? json['name'] as String : '',
      slug: json['slug'] is String ? json['slug'] as String : '',
    );
    final rawFiles = json['files'];
    if (rawFiles is Map) {
      for (final entry in rawFiles.entries) {
        final record = VaultFileRecord.fromJson(entry.value);
        if (record != null) {
          manifest.files[record.path] = record;
        }
      }
    }
    return manifest;
  }
}

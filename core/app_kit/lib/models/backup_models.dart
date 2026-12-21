const Object _unset = Object();

/// 一个本地目录备份位置。
class LocalBackupTarget {
  const LocalBackupTarget({
    required this.id,
    required this.path,
    this.enabled = true,
    this.lastSyncAt,
    this.lastError,
  });

  final String id;
  final String path;
  final bool enabled;
  final DateTime? lastSyncAt;
  final String? lastError;

  LocalBackupTarget copyWith({
    String? path,
    bool? enabled,
    Object? lastSyncAt = _unset,
    Object? lastError = _unset,
  }) {
    return LocalBackupTarget(
      id: id,
      path: path ?? this.path,
      enabled: enabled ?? this.enabled,
      lastSyncAt: identical(lastSyncAt, _unset)
          ? this.lastSyncAt
          : lastSyncAt as DateTime?,
      lastError: identical(lastError, _unset)
          ? this.lastError
          : lastError as String?,
    );
  }

  Map<String, Object?> toJson() {
    return {
      'id': id,
      'path': path,
      'enabled': enabled,
      'lastSyncAt': lastSyncAt?.millisecondsSinceEpoch,
      'lastError': lastError,
    };
  }

  static LocalBackupTarget? fromJson(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = value.cast<String, Object?>();
    final id = (map['id'] as String? ?? '').trim();
    final path = (map['path'] as String? ?? '').trim();
    if (id.isEmpty || path.isEmpty) {
      return null;
    }
    return LocalBackupTarget(
      id: id,
      path: path,
      enabled: map['enabled'] as bool? ?? true,
      lastSyncAt: BackupConfig._dateFromJson(map['lastSyncAt']),
      lastError: map['lastError'] as String?,
    );
  }
}

class BackupConfig {
  const BackupConfig({
    this.baiduEnabled = false,
    this.localTargets = const [],
    this.appKey = '',
    this.appSecret = '',
    this.appName = '',
    this.accessToken,
    this.refreshToken,
    this.expiresAt,
    this.userName,
    this.lastSyncAt,
    this.lastError,
  });

  /// 是否启用百度网盘备份。
  final bool baiduEnabled;

  /// 本地目录备份位置，可以同时启用多个。
  final List<LocalBackupTarget> localTargets;

  final String appKey;
  final String appSecret;
  final String appName;
  final String? accessToken;
  final String? refreshToken;
  final DateTime? expiresAt;
  final String? userName;
  final DateTime? lastSyncAt;
  final String? lastError;

  bool get hasBaiduCredentials =>
      appKey.trim().isNotEmpty &&
      appSecret.trim().isNotEmpty &&
      appName.trim().isNotEmpty;

  bool get isBaiduConnected =>
      accessToken?.isNotEmpty == true && refreshToken?.isNotEmpty == true;

  bool get hasEnabledDestination =>
      baiduEnabled ||
      localTargets.any(
        (target) => target.enabled && target.path.trim().isNotEmpty,
      );

  factory BackupConfig.fromJson(Map<String, Object?> json) {
    final nestedBaidu = json['baidu'];
    final baidu = nestedBaidu is Map
        ? nestedBaidu.cast<String, Object?>()
        : json;
    final nested = nestedBaidu is Map;

    final appKey = baidu['appKey'] as String? ?? '';
    final appSecret = baidu['appSecret'] as String? ?? '';
    final appName = baidu['appName'] as String? ?? '';
    final accessToken = baidu['accessToken'] as String?;
    final refreshToken = baidu['refreshToken'] as String?;

    final targets = <LocalBackupTarget>[];
    final rawTargets = json['localTargets'];
    if (rawTargets is List) {
      for (final raw in rawTargets) {
        final target = LocalBackupTarget.fromJson(raw);
        if (target != null) {
          targets.add(target);
        }
      }
    }

    // 旧版配置没有 enabled 字段，只要之前填写过应用信息就视为已启用。
    final legacyEnabled =
        appKey.trim().isNotEmpty &&
        appSecret.trim().isNotEmpty &&
        appName.trim().isNotEmpty;
    final legacyProvider = (json['provider'] as String? ?? 'baidu')
        .trim()
        .toLowerCase();
    final legacyLocalPath = (json['localPath'] as String? ?? '').trim();

    // 兼容只支持一个本地目录的旧版配置。
    if (targets.isEmpty &&
        legacyProvider == 'local' &&
        legacyLocalPath.isNotEmpty) {
      targets.add(
        LocalBackupTarget(
          id: 'local-migrated',
          path: legacyLocalPath,
          lastSyncAt: _dateFromJson(baidu['lastSyncAt']),
          lastError: baidu['lastError'] as String?,
        ),
      );
    }

    return BackupConfig(
      baiduEnabled: nested
          ? baidu['enabled'] as bool? ?? false
          : legacyProvider != 'local' && legacyEnabled,
      localTargets: targets,
      appKey: appKey,
      appSecret: appSecret,
      appName: appName,
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresAt: _dateFromJson(baidu['expiresAt']),
      userName: baidu['userName'] as String?,
      lastSyncAt: legacyProvider == 'local'
          ? null
          : _dateFromJson(baidu['lastSyncAt']),
      lastError: legacyProvider == 'local'
          ? null
          : baidu['lastError'] as String?,
    );
  }

  Map<String, Object?> toJson() {
    return {
      'version': 2,
      'baidu': {
        'enabled': baiduEnabled,
        'appKey': appKey,
        'appSecret': appSecret,
        'appName': appName,
        'accessToken': accessToken,
        'refreshToken': refreshToken,
        'expiresAt': expiresAt?.millisecondsSinceEpoch,
        'userName': userName,
        'lastSyncAt': lastSyncAt?.millisecondsSinceEpoch,
        'lastError': lastError,
      },
      'localTargets': [for (final target in localTargets) target.toJson()],
    };
  }

  BackupConfig copyWith({
    bool? baiduEnabled,
    List<LocalBackupTarget>? localTargets,
    String? appKey,
    String? appSecret,
    String? appName,
    Object? accessToken = _unset,
    Object? refreshToken = _unset,
    Object? expiresAt = _unset,
    Object? userName = _unset,
    Object? lastSyncAt = _unset,
    Object? lastError = _unset,
  }) {
    return BackupConfig(
      baiduEnabled: baiduEnabled ?? this.baiduEnabled,
      localTargets: localTargets ?? this.localTargets,
      appKey: appKey ?? this.appKey,
      appSecret: appSecret ?? this.appSecret,
      appName: appName ?? this.appName,
      accessToken: identical(accessToken, _unset)
          ? this.accessToken
          : accessToken as String?,
      refreshToken: identical(refreshToken, _unset)
          ? this.refreshToken
          : refreshToken as String?,
      expiresAt: identical(expiresAt, _unset)
          ? this.expiresAt
          : expiresAt as DateTime?,
      userName: identical(userName, _unset)
          ? this.userName
          : userName as String?,
      lastSyncAt: identical(lastSyncAt, _unset)
          ? this.lastSyncAt
          : lastSyncAt as DateTime?,
      lastError: identical(lastError, _unset)
          ? this.lastError
          : lastError as String?,
    );
  }

  static DateTime? _dateFromJson(Object? value) {
    if (value is int) {
      return DateTime.fromMillisecondsSinceEpoch(value);
    }
    return null;
  }
}

class BaiduTokens {
  const BaiduTokens({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
    this.userName,
  });

  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;
  final String? userName;
}

enum BackupItemKind {
  diary,
  attachment,
  database,
  metadata,
  musicAudio,
  musicDatabase,
  albumMedia,
  albumDatabase,
  libraryFile,
  libraryDatabase,
  webBookmarks,
  vaultFolder,
  appInstaller,
}

/// 一个需要同步到云端的本地文件。
class BackupItem {
  const BackupItem({
    required this.key,
    required this.localPath,
    required this.remoteRelative,
    required this.size,
    required this.modifiedAt,
    required this.kind,
    this.dateKey,
  });

  /// 相对数据目录的路径，同时用作同步状态的键。
  final String key;

  final String localPath;

  /// 相对云端 DoBuilder 目录的路径。
  final String remoteRelative;

  final int size;
  final DateTime modifiedAt;
  final BackupItemKind kind;

  /// 日记与附件按日期派生加密密钥。
  final String? dateKey;

  bool get isDatabase => kind == BackupItemKind.database;

  /// 托管文件夹的密文对象已经是加密格式，备份时原样上传。
  bool get isPreEncrypted => kind == BackupItemKind.vaultFolder;

  /// 需要先用 SQLite 生成一致性快照再上传的内部数据库。
  bool get needsSqliteSnapshot =>
      kind == BackupItemKind.metadata ||
      kind == BackupItemKind.musicDatabase ||
      kind == BackupItemKind.albumDatabase ||
      kind == BackupItemKind.libraryDatabase;

  int get modifiedMs => modifiedAt.millisecondsSinceEpoch;
}

/// 备份内容概览，用于备份页展示。
class BackupSummary {
  const BackupSummary({
    this.diaryCount = 0,
    this.diaryBytes = 0,
    this.attachmentCount = 0,
    this.attachmentBytes = 0,
    this.metadataCount = 0,
    this.metadataBytes = 0,
    this.musicCount = 0,
    this.musicBytes = 0,
    this.albumCount = 0,
    this.albumBytes = 0,
    this.libraryCount = 0,
    this.libraryBytes = 0,
    this.hasWebBookmarks = false,
    this.webBookmarksBytes = 0,
    this.vaultFolderCount = 0,
    this.vaultFolderBytes = 0,
    this.installerCount = 0,
    this.installerBytes = 0,
    this.hasDatabase = false,
    this.databaseBytes = 0,
  });

  final int diaryCount;
  final int diaryBytes;
  final int attachmentCount;
  final int attachmentBytes;

  /// 日记元数据库（标签/话题/提醒），是内部文件，不在明细里单独展示。
  final int metadataCount;
  final int metadataBytes;

  /// 音乐曲库：只统计音频文件数量，字节数包含曲库数据库 music.db。
  final int musicCount;
  final int musicBytes;

  /// 相册：只统计媒体文件数量，字节数包含相册元数据库 album.db。
  final int albumCount;
  final int albumBytes;

  /// 资料库文件与 library.db；相册/云盘共用的统一对象库。
  final int libraryCount;
  final int libraryBytes;

  /// 网址收藏文件，作为独立的一项展示与统计。
  final bool hasWebBookmarks;
  final int webBookmarksBytes;

  /// 托管文件夹的密文文件数（registry / manifest / objects）。
  final int vaultFolderCount;
  final int vaultFolderBytes;

  /// 第三方应用安装包与 `apps/config.json` 的数量与体积。
  final int installerCount;
  final int installerBytes;

  final bool hasDatabase;
  final int databaseBytes;

  int get totalCount =>
      diaryCount +
      attachmentCount +
      metadataCount +
      musicCount +
      albumCount +
      libraryCount +
      (hasWebBookmarks ? 1 : 0) +
      vaultFolderCount +
      installerCount +
      (hasDatabase ? 1 : 0);

  int get totalBytes =>
      diaryBytes +
      attachmentBytes +
      metadataBytes +
      musicBytes +
      albumBytes +
      libraryBytes +
      webBookmarksBytes +
      vaultFolderBytes +
      installerBytes +
      databaseBytes;
}

/// 单个文件在云端的最新状态。
class BackupFileEntry {
  const BackupFileEntry({
    required this.key,
    required this.hash,
    required this.remotePath,
    required this.size,
    required this.modifiedMs,
    required this.uploadedAt,
  });

  final String key;
  final String hash;
  final String remotePath;
  final int size;
  final int modifiedMs;
  final DateTime uploadedAt;

  BackupFileEntry copyWith({String? hash, int? size, int? modifiedMs}) {
    return BackupFileEntry(
      key: key,
      hash: hash ?? this.hash,
      remotePath: remotePath,
      size: size ?? this.size,
      modifiedMs: modifiedMs ?? this.modifiedMs,
      uploadedAt: uploadedAt,
    );
  }

  Map<String, Object?> toJson() {
    return {
      'hash': hash,
      'remote': remotePath,
      'size': size,
      'modified': modifiedMs,
      'uploadedAt': uploadedAt.millisecondsSinceEpoch,
    };
  }

  static BackupFileEntry? fromJson(String key, Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = value.cast<String, Object?>();
    final remote = map['remote'] as String?;
    if (remote == null || remote.isEmpty) {
      return null;
    }
    return BackupFileEntry(
      key: key,
      hash: map['hash'] as String? ?? '',
      remotePath: remote,
      size: _asInt(map['size']),
      modifiedMs: _asInt(map['modified']),
      uploadedAt: DateTime.fromMillisecondsSinceEpoch(
        _asInt(map['uploadedAt']),
      ),
    );
  }
}

/// 单个备份位置的同步状态。
class BackupDestinationState {
  BackupDestinationState({this.lastSyncAt, Map<String, BackupFileEntry>? files})
    : files = files ?? <String, BackupFileEntry>{};

  DateTime? lastSyncAt;
  final Map<String, BackupFileEntry> files;

  Map<String, Object?> toJson() {
    return {
      'lastSyncAt': lastSyncAt?.millisecondsSinceEpoch,
      'files': {
        for (final entry in files.entries) entry.key: entry.value.toJson(),
      },
    };
  }

  factory BackupDestinationState.fromJson(Object? value) {
    final state = BackupDestinationState();
    if (value is! Map) {
      return state;
    }
    final map = value.cast<String, Object?>();
    final lastSync = map['lastSyncAt'];
    if (lastSync is int) {
      state.lastSyncAt = DateTime.fromMillisecondsSinceEpoch(lastSync);
    }
    final rawFiles = map['files'];
    if (rawFiles is Map) {
      for (final item in rawFiles.entries) {
        final entry = BackupFileEntry.fromJson('${item.key}', item.value);
        if (entry != null) {
          state.files[entry.key] = entry;
        }
      }
    }
    return state;
  }
}

/// 本地记录的同步状态，保存在数据目录的 backup_state.json。
class BackupState {
  BackupState({this.salt, Map<String, BackupDestinationState>? destinations})
    : destinations = destinations ?? <String, BackupDestinationState>{};

  /// 日记加密使用的安装级盐值（Base64）。
  ///
  /// 只用于派生密钥，不是机密；每个密文文件头里也会保存一份，
  /// 所以丢失这个文件仍然可以解密云端文件。
  String? salt;

  /// 备份位置 ID -> 该位置已同步的文件。
  final Map<String, BackupDestinationState> destinations;

  BackupDestinationState destination(String id) {
    return destinations.putIfAbsent(id, BackupDestinationState.new);
  }

  Map<String, BackupFileEntry> filesFor(String id) => destination(id).files;

  Map<String, Object?> toJson() {
    return {
      'version': 2,
      'salt': salt,
      'destinations': {
        for (final entry in destinations.entries)
          entry.key: entry.value.toJson(),
      },
    };
  }

  factory BackupState.fromJson(Map<String, Object?> json) {
    final state = BackupState();
    final salt = json['salt'];
    if (salt is String && salt.isNotEmpty) {
      state.salt = salt;
    }

    final rawDestinations = json['destinations'];
    if (rawDestinations is Map) {
      for (final item in rawDestinations.entries) {
        state.destinations['${item.key}'] = BackupDestinationState.fromJson(
          item.value,
        );
      }
      return state;
    }

    // 旧版只有一份同步状态，对应当时的百度网盘备份。
    final legacy = BackupDestinationState.fromJson(json);
    if (legacy.files.isNotEmpty || legacy.lastSyncAt != null) {
      state.destinations['baidu'] = legacy;
    }
    return state;
  }
}

/// 云端或本地目录回收站中的一个文件。
class BackupTrashEntry {
  const BackupTrashEntry({
    required this.remotePath,
    required this.relativePath,
    required this.name,
    required this.size,
    required this.deletedAt,
    required this.batch,
    required this.isDatabase,
    required this.destinationId,
    required this.destinationName,
  });

  final String remotePath;

  /// 删除前相对备份根目录的路径。
  final String relativePath;

  final String name;
  final int size;
  final DateTime deletedAt;
  final String batch;
  final bool isDatabase;

  /// 这条记录来自哪个备份位置。
  final String destinationId;
  final String destinationName;
}

enum BackupPhase { unconfigured, disconnected, idle, syncing, success, error }

enum BackupDestinationKind { baidu, local }

/// 单个备份位置的展示状态。
class BackupDestinationSnapshot {
  const BackupDestinationSnapshot({
    required this.id,
    required this.kind,
    required this.name,
    required this.enabled,
    required this.configured,
    required this.connected,
    required this.phase,
    this.path,
    this.lastSyncAt,
    this.error,
    this.userName,
    this.pending = 0,
    this.uploaded = 0,
    this.pendingUploads = 0,
    this.message,
  });

  final String id;
  final BackupDestinationKind kind;
  final String name;
  final bool enabled;
  final bool configured;
  final bool connected;
  final BackupPhase phase;

  /// 本地备份目录；百度网盘位置为 null。
  final String? path;

  final DateTime? lastSyncAt;
  final String? error;
  final String? userName;

  /// 本地文件相对这个备份位置的待备份数量。
  final int pending;

  /// 本次同步已经上传/写入的文件数。
  final int uploaded;

  /// 本次同步剩余的文件数。
  final int pendingUploads;
  final String? message;

  bool get canSync =>
      enabled && configured && connected && phase != BackupPhase.syncing;
}

class BackupSnapshot {
  const BackupSnapshot({
    required this.phase,
    required this.connected,
    this.lastSyncAt,
    this.error,
    this.userName,
    this.uploaded = 0,
    this.pending = 0,
    this.message,
  });

  final BackupPhase phase;
  final bool connected;
  final DateTime? lastSyncAt;
  final String? error;
  final String? userName;

  /// 本次同步已经上传的文件数。
  final int uploaded;

  /// 本次同步待上传的文件数。
  final int pending;
  final String? message;
}

/// 百度网盘容量信息（字节）。
class BaiduDriveQuota {
  const BaiduDriveQuota({
    required this.total,
    required this.used,
    required this.free,
    this.expireSoon = false,
  });

  final int total;
  final int used;
  final int free;

  /// 官方字段：7 天内是否有容量到期。
  final bool expireSoon;

  /// 已用占比，限制在 0~1；容量未知时返回 0。
  double get usedFraction {
    if (total <= 0) {
      return 0;
    }
    return (used / total).clamp(0.0, 1.0);
  }
}

class BackupException implements Exception {
  const BackupException(this.message);

  final String message;

  @override
  String toString() => message;
}

int _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value) ?? 0;
  }
  return 0;
}

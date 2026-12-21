import 'app_definition.dart';

/// 账号清单里的一条选择：选了哪个应用、锁哪个版本、策略与账号级设置。
///
/// 这里只放“能跨设备复用”的设置。指向本机路径的 `workingDirectory` /
/// sessionId 属于本机级配置，放在 [InstallState.localOptions]，不进账号同步。
class UserAppEntry {
  const UserAppEntry({
    required this.appId,
    required this.version,
    this.policy = UpdatePolicy.pinned,
    this.overrides = const <String, dynamic>{},
  });

  final String appId;

  /// 空串表示跟随 [UpdatePolicy.trackStable] 解析最新可用版本。
  final String version;
  final UpdatePolicy policy;

  /// 账号级设置覆盖，值必须是可 JSON 化的跨平台数据。
  final Map<String, dynamic> overrides;

  String get key => '$appId@$version';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'appId': appId,
    'version': version,
    'policy': policy.wireName,
    'overrides': overrides,
  };

  static UserAppEntry? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(raw);
    final id = map['appId'];
    final version = map['version'];
    if (id is! String || id.trim().isEmpty) {
      return null;
    }
    final overrides = map['overrides'];
    return UserAppEntry(
      appId: id.trim(),
      version: version is String ? version.trim() : '',
      policy: UpdatePolicy.tryParse(map['policy']),
      overrides: overrides is Map
          ? Map<String, dynamic>.from(overrides)
          : const <String, dynamic>{},
    );
  }
}

/// 跟随账号走的应用清单。
class UserManifest {
  const UserManifest({
    this.revision = 1,
    this.entries = const <UserAppEntry>[],
    this.personalDefinitions = const <AppDefinition>[],
    this.lock = const <String, List<String>>{},
  });

  /// 乐观并发版本号；写入时必须带上服务端看到的 revision。
  final int revision;
  final List<UserAppEntry> entries;

  /// fork / 自建的私有定义；只跟随账号，不发布到公共库。
  final List<AppDefinition> personalDefinitions;

  /// 依赖闭包快照：`appId` → 锁定的精确版本列表（同一 id 可多版本并存）。
  final Map<String, List<String>> lock;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'revision': revision,
    'entries': [for (final entry in entries) entry.toJson()],
    'personalDefinitions': [
      for (final definition in personalDefinitions) definition.toJson(),
    ],
    'lock': lock,
  };

  static UserManifest tryParse(Object? raw) {
    if (raw is! Map) {
      return const UserManifest();
    }
    final map = Map<String, dynamic>.from(raw);
    final revision = map['revision'];
    final entries = map['entries'];
    final definitions = map['personalDefinitions'];
    final lock = map['lock'];
    return UserManifest(
      revision: revision is int && revision > 0 ? revision : 1,
      entries: entries is List
          ? [
              for (final item in entries)
                if (UserAppEntry.tryParse(item) case final entry?) entry,
            ]
          : const <UserAppEntry>[],
      personalDefinitions: definitions is List
          ? [
              for (final item in definitions)
                if (AppDefinition.tryParse(item) case final definition?)
                  definition,
            ]
          : const <AppDefinition>[],
      lock: lock is Map
          ? <String, List<String>>{
              for (final entry in lock.entries)
                if (entry.key is String && entry.value is List)
                  entry.key as String: List<String>.unmodifiable(
                    (entry.value as List).whereType<String>(),
                  ),
            }
          : const <String, List<String>>{},
    );
  }
}

/// 设备上的安装结果，只存本机，不同步。
class InstallState {
  const InstallState({
    required this.appId,
    required this.version,
    required this.installDir,
    this.sha256 = '',
    this.installedAt,
    this.localOptions = const <String, dynamic>{},
  });

  final String appId;
  final String version;
  final String installDir;
  final String sha256;
  final DateTime? installedAt;

  /// 工作目录、会话 id 等指向本机路径的设置，换新电脑后需要用户重设。
  final Map<String, dynamic> localOptions;

  String get key => '$appId@$version';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'appId': appId,
    'version': version,
    'installDir': installDir,
    'sha256': sha256,
    'installedAt': installedAt?.toIso8601String(),
    'localOptions': localOptions,
  };

  static InstallState? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(raw);
    final id = map['appId'];
    final version = map['version'];
    final dir = map['installDir'];
    if (id is! String ||
        id.trim().isEmpty ||
        version is! String ||
        dir is! String ||
        dir.trim().isEmpty) {
      return null;
    }
    final sha = map['sha256'];
    final installedAt = map['installedAt'];
    final localOptions = map['localOptions'];
    return InstallState(
      appId: id.trim(),
      version: version.trim(),
      installDir: dir,
      sha256: sha is String ? sha : '',
      installedAt: installedAt is String
          ? DateTime.tryParse(installedAt)
          : null,
      localOptions: localOptions is Map
          ? Map<String, dynamic>.from(localOptions)
          : const <String, dynamic>{},
    );
  }
}

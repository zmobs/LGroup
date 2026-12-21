/// 账号清单的纯函数工具：冲突 diff、选择合并、本机字段剥离、lock 合并。
///
/// 这里不碰网络与磁盘，便于离线单测；服务端拒绝本机字段，客户端也先自己剥一遍，
/// 两层都守，避免 workingDirectory / sessionId 被同步到新电脑后指向不存在的路径。
library;

import 'app_definition.dart';
import 'app_version.dart';
import 'user_manifest.dart';

/// 指向本机路径或本机会话的字段，只允许出现在 InstallState.localOptions。
const Set<String> kLocalOnlySettingKeys = <String>{
  'workingDirectory',
  'workingDir',
  'installDir',
  'installPath',
  'sessionId',
  'localOptions',
};

/// 按 appId 归类的清单差异；空对象表示两端一致。
class ManifestDiff {
  const ManifestDiff({
    this.added = const <String>[],
    this.removed = const <String>[],
    this.changed = const <String>[],
    this.personalChanged = const <String>[],
  });

  final List<String> added;
  final List<String> removed;
  final List<String> changed;
  final List<String> personalChanged;

  bool get isEmpty =>
      added.isEmpty &&
      removed.isEmpty &&
      changed.isEmpty &&
      personalChanged.isEmpty;

  String get summary {
    if (isEmpty) {
      return '两端一致';
    }
    final parts = <String>[
      if (added.isNotEmpty) '新增 ${added.join(', ')}',
      if (removed.isNotEmpty) '移除 ${removed.join(', ')}',
      if (changed.isNotEmpty) '变更 ${changed.join(', ')}',
      if (personalChanged.isNotEmpty) '个人定义变更 ${personalChanged.join(', ')}',
    ];
    return parts.join('；');
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'added': added,
    'removed': removed,
    'changed': changed,
    'personalChanged': personalChanged,
  };
}

Map<String, UserAppEntry> _entriesByAppId(Iterable<UserAppEntry> entries) =>
    <String, UserAppEntry>{for (final entry in entries) entry.appId: entry};

Map<String, AppDefinition> _definitionsByKey(
  Iterable<AppDefinition> definitions,
) => <String, AppDefinition>{
  for (final definition in definitions) definition.key: definition,
};

bool _sameEntry(UserAppEntry a, UserAppEntry b) =>
    a.appId == b.appId &&
    a.version == b.version &&
    a.policy == b.policy &&
    _sameJson(a.overrides, b.overrides);

bool _sameJson(Object? a, Object? b) {
  if (identical(a, b)) {
    return true;
  }
  return _normalize(a).toString() == _normalize(b).toString();
}

Object _normalize(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((key) => key.toString()).toList()..sort();
    return <String, Object>{
      for (final key in keys) key: _normalize(value[key]),
    };
  }
  if (value is List) {
    return <Object>[for (final item in value) _normalize(item)];
  }
  return value ?? 'null';
}

/// 计算本地与服务端清单的差异，全部以 appId 为单位，便于 UI 逐项选择。
ManifestDiff diffManifests(UserManifest local, UserManifest remote) {
  final localEntries = _entriesByAppId(local.entries);
  final remoteEntries = _entriesByAppId(remote.entries);
  final added = <String>[];
  final removed = <String>[];
  final changed = <String>[];

  for (final entry in remoteEntries.values) {
    final mine = localEntries[entry.appId];
    if (mine == null) {
      added.add(entry.appId);
    } else if (!_sameEntry(mine, entry)) {
      changed.add(entry.appId);
    }
  }
  for (final entry in localEntries.values) {
    if (!remoteEntries.containsKey(entry.appId)) {
      removed.add(entry.appId);
    }
  }

  final localDefs = _definitionsByKey(local.personalDefinitions);
  final remoteDefs = _definitionsByKey(remote.personalDefinitions);
  final personalChanged = <String>[
    for (final entry in remoteDefs.entries)
      if (!localDefs.containsKey(entry.key) ||
          !_sameJson(entry.value.toJson(), localDefs[entry.key]!.toJson()))
        entry.key,
    for (final key in localDefs.keys)
      if (!remoteDefs.containsKey(key)) key,
  ];

  return ManifestDiff(
    added: List<String>.unmodifiable(added),
    removed: List<String>.unmodifiable(removed),
    changed: List<String>.unmodifiable(changed),
    personalChanged: List<String>.unmodifiable(personalChanged),
  );
}

/// 用户逐项选择保留本地后生成可写回的清单；revision 用服务端的，避免再次冲突。
UserManifest mergeManifestConflict({
  required UserManifest local,
  required UserManifest remote,
  required Set<String> keepLocalApps,
}) {
  final localEntries = _entriesByAppId(local.entries);
  final entries = <UserAppEntry>[
    for (final entry in remote.entries)
      keepLocalApps.contains(entry.appId)
          ? (localEntries[entry.appId] ?? entry)
          : entry,
    for (final entry in local.entries)
      if (keepLocalApps.contains(entry.appId) &&
          !remote.entries.any((other) => other.appId == entry.appId))
        entry,
  ];

  final localDefs = _definitionsByKey(local.personalDefinitions);
  final personal = <AppDefinition>[
    for (final definition in remote.personalDefinitions)
      keepLocalApps.contains(definition.id)
          ? (localDefs[definition.key] ?? definition)
          : definition,
    for (final definition in local.personalDefinitions)
      if (keepLocalApps.contains(definition.id) &&
          !remote.personalDefinitions.any(
            (other) => other.key == definition.key,
          ))
        definition,
  ];

  final lock = <String, List<String>>{...remote.lock};
  for (final appId in keepLocalApps) {
    final versions = local.lock[appId];
    if (versions != null && versions.isNotEmpty) {
      lock[appId] = List<String>.unmodifiable(versions);
    }
  }

  return UserManifest(
    revision: remote.revision,
    entries: List<UserAppEntry>.unmodifiable(entries),
    personalDefinitions: List<AppDefinition>.unmodifiable(personal),
    lock: Map<String, List<String>>.unmodifiable(lock),
  );
}

/// 递归剥掉本机字段；返回新 Map，不改入参。
Map<String, dynamic> stripLocalSettings(Map<String, dynamic> settings) {
  final result = <String, dynamic>{};
  for (final entry in settings.entries) {
    if (kLocalOnlySettingKeys.contains(entry.key)) {
      continue;
    }
    final value = entry.value;
    if (value is Map) {
      result[entry.key] = stripLocalSettings(Map<String, dynamic>.from(value));
    } else if (value is List) {
      result[entry.key] = <dynamic>[
        for (final item in value)
          if (item is Map)
            stripLocalSettings(Map<String, dynamic>.from(item))
          else
            item,
      ];
    } else {
      result[entry.key] = value;
    }
  }
  return result;
}

/// 写入前统一过滤；服务端也会拒绝，这里是第一道闸。
UserManifest stripLocalFromManifest(UserManifest manifest) {
  return UserManifest(
    revision: manifest.revision,
    entries: <UserAppEntry>[
      for (final entry in manifest.entries)
        UserAppEntry(
          appId: entry.appId,
          version: entry.version,
          policy: entry.policy,
          overrides: stripLocalSettings(entry.overrides),
        ),
    ],
    personalDefinitions: <AppDefinition>[
      for (final definition in manifest.personalDefinitions)
        AppDefinition(
          id: definition.id,
          version: definition.version,
          name: definition.name,
          description: definition.description,
          source: definition.source,
          upstream: definition.upstream,
          dependencies: definition.dependencies,
          artifacts: definition.artifacts,
          launch: definition.launch,
          runtimeDefaults: stripLocalSettings(definition.runtimeDefaults),
          license: definition.license,
          licenseUrl: definition.licenseUrl,
        ),
    ],
    lock: manifest.lock,
  );
}

/// 把安装计划算出的精确版本并入账号 lock；同 id 多版本按版本号排序保留。
Map<String, List<String>> mergeLocks(
  Map<String, List<String>> existing,
  Map<String, List<String>> incoming,
) {
  final merged = <String, List<String>>{
    for (final entry in existing.entries)
      entry.key: List<String>.from(entry.value),
  };
  for (final entry in incoming.entries) {
    final versions = merged.putIfAbsent(entry.key, () => <String>[]);
    for (final version in entry.value) {
      if (!versions.contains(version)) {
        versions.add(version);
      }
    }
  }
  return Map<String, List<String>>.unmodifiable(
    merged.map(
      (key, value) => MapEntry(
        key,
        List<String>.unmodifiable(value.toList()..sort(AppVersion.compare)),
      ),
    ),
  );
}

import 'project_capability.dart';

/// 未分组工程使用的分组名（空串）。
const String kUngroupedProjects = '';

/// 一条最近工程记录。
///
/// 工程能力来自工程根 `.dobuilder/capabilities.json`，由仓储层按需读取，
/// 不持久化到本记录；这里只保存用户的分组与各能力的本机执行状态。
class ProjectRecord {
  const ProjectRecord({
    required this.path,
    required this.name,
    required this.lastOpenedAt,
    this.group = kUngroupedProjects,
    this.alias = '',
    this.capabilityStates = const {},
  });

  final String path;
  final String name;
  final DateTime lastOpenedAt;

  /// 分组名；空串表示未分组。
  final String group;

  /// 用户自定义别名；空串表示未设置。
  ///
  /// 别名只影响展示，不影响磁盘上的目录，也不参与路径匹配。
  final String alias;

  /// 能力 id → 上次成功执行状态（源码指纹与时间）。
  final Map<String, CapabilityState> capabilityStates;

  bool get isGrouped => group.trim().isNotEmpty;

  /// 是否设置了别名。
  bool get hasAlias => alias.trim().isNotEmpty;

  /// 展示用名称：设置了别名就用别名，否则用目录名。
  String get displayName => hasAlias ? alias.trim() : name;

  CapabilityState? capabilityState(String capabilityId) =>
      capabilityStates[capabilityId];

  /// 读取构建能力的执行状态，并兼容重构前按「能力 id」直接存储的旧指纹。
  ///
  /// [stateKey] 是规范化后的 `build.<env>`；[legacyKey] 是旧版直接用的能力 id
  /// （v1 多为构建能力自身 id，如 `pack`）。优先返回 [stateKey] 命中的基线，
  /// 缺失时回退 [legacyKey]，让迁移前的成功记录继续生效，避免全部被判为待构建。
  CapabilityState? buildState({required String stateKey, String? legacyKey}) {
    final primary = capabilityStates[stateKey];
    if (primary != null) {
      return primary;
    }
    if (legacyKey != null && legacyKey != stateKey) {
      return capabilityStates[legacyKey];
    }
    return null;
  }

  ProjectRecord withGroup(String value) => copyWith(group: value.trim());

  /// 设置别名；传入空白等价于清除别名。
  ProjectRecord withAlias(String value) => copyWith(alias: value.trim());

  ProjectRecord withCapabilityState(
    String capabilityId,
    CapabilityState state,
  ) {
    final next = Map<String, CapabilityState>.from(capabilityStates);
    next[capabilityId] = state;
    return copyWith(capabilityStates: next);
  }

  factory ProjectRecord.fromJson(Map<String, Object?> json) {
    final path = json['path'] as String? ?? '';
    final name = json['name'] as String? ?? '';
    final openedAt = json['lastOpenedAt'];
    final rawGroup = json['group'];
    final rawAlias = json['alias'];
    final rawStates = json['capabilityStates'];
    final states = <String, CapabilityState>{};
    if (rawStates is Map) {
      rawStates.forEach((key, value) {
        final id = '$key'.trim();
        if (id.isEmpty) {
          return;
        }
        states[id] = CapabilityState.fromJson(value);
      });
    }
    return ProjectRecord(
      path: path,
      name: name.trim().isEmpty ? path : name,
      lastOpenedAt: openedAt is int
          ? DateTime.fromMillisecondsSinceEpoch(openedAt)
          : DateTime.fromMillisecondsSinceEpoch(0),
      group: rawGroup is String ? rawGroup.trim() : kUngroupedProjects,
      alias: rawAlias is String ? rawAlias.trim() : '',
      capabilityStates: states,
    );
  }

  Map<String, Object?> toJson() => {
    'path': path,
    'name': name,
    'lastOpenedAt': lastOpenedAt.millisecondsSinceEpoch,
    if (group.trim().isNotEmpty) 'group': group,
    if (alias.trim().isNotEmpty) 'alias': alias.trim(),
    if (capabilityStates.isNotEmpty)
      'capabilityStates': {
        for (final entry in capabilityStates.entries)
          entry.key: entry.value.toJson(),
      },
  };

  ProjectRecord copyWith({
    String? path,
    String? name,
    DateTime? lastOpenedAt,
    String? group,
    String? alias,
    Map<String, CapabilityState>? capabilityStates,
  }) {
    return ProjectRecord(
      path: path ?? this.path,
      name: name ?? this.name,
      lastOpenedAt: lastOpenedAt ?? this.lastOpenedAt,
      group: group ?? this.group,
      alias: alias ?? this.alias,
      capabilityStates: capabilityStates ?? this.capabilityStates,
    );
  }
}

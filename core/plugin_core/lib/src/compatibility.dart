import 'validation.dart';

/// 插件声明自己支持的终端角色。
///
/// 与主力端的 `TerminalRole` 一一对应；插件核心包不 import Flutter，
/// 所以这里保留一份同构枚举，由宿主在加载时做映射。
enum PluginRole {
  primary('primary'),
  satellite('satellite');

  const PluginRole(this.id);

  final String id;

  static PluginRole? fromId(String value) {
    for (final role in values) {
      if (role.id == value) {
        return role;
      }
    }
    return null;
  }
}

/// 插件的终端兼容性：角色与平台两个维度，空集合表示不限。
final class PluginCompatibility {
  const PluginCompatibility({
    this.roles = const <PluginRole>{},
    this.platforms = const <String>{},
  });

  final Set<PluginRole> roles;

  /// 平台 id 由宿主平台目录决定（如 `windows` / `macos` / `linux`）；
  /// 这里只校验格式，不写死具体取值。
  final Set<String> platforms;

  bool get isUnrestricted => roles.isEmpty && platforms.isEmpty;

  /// [role] / [platformId] 为 null 表示调用方没有对应上下文：
  /// 插件声明了限制时按「不支持」处理，避免把受限插件放到未知环境。
  bool supports({required PluginRole? role, required String? platformId}) {
    if (roles.isNotEmpty) {
      if (role == null || !roles.contains(role)) {
        return false;
      }
    }
    if (platforms.isNotEmpty) {
      final id = platformId?.trim() ?? '';
      if (id.isEmpty || !platforms.contains(id)) {
        return false;
      }
    }
    return true;
  }

  Map<String, Object?> toJson() {
    final roleList = roles.toList()..sort((a, b) => a.index.compareTo(b.index));
    return <String, Object?>{
      'roles': <String>[for (final role in roleList) role.id],
      'platforms': platforms.toList()..sort(),
    };
  }

  /// 解析失败时返回空兼容性（不限）并记录问题；调用方可用 issue 决定禁用。
  static PluginCompatibility parse(
    Object? json, {
    required String path,
    required List<PluginIssue> issues,
  }) {
    if (json == null) {
      return const PluginCompatibility();
    }
    final map = asJsonMap(json);
    if (map == null) {
      issues.add(PluginIssue(path, '兼容性必须是对象'));
      return const PluginCompatibility();
    }
    final roles = <PluginRole>{};
    final rawRoles = map['roles'];
    if (rawRoles != null) {
      final list = asJsonList(rawRoles);
      if (list == null) {
        issues.add(PluginIssue('$path.roles', 'roles 必须是数组'));
      } else {
        for (var index = 0; index < list.length; index++) {
          final raw = list[index];
          if (raw is! String) {
            issues.add(PluginIssue('$path.roles[$index]', '角色必须是字符串'));
            continue;
          }
          final role = PluginRole.fromId(raw);
          if (role == null) {
            issues.add(
              PluginIssue(
                '$path.roles[$index]',
                '未知角色「$raw」，只允许 primary / satellite',
              ),
            );
            continue;
          }
          if (!roles.add(role)) {
            issues.add(
              PluginIssue(
                '$path.roles[$index]',
                '角色「$raw」重复',
                severity: PluginIssueSeverity.warning,
              ),
            );
          }
        }
      }
    }

    final platforms = <String>{};
    final rawPlatforms = map['platforms'];
    if (rawPlatforms != null) {
      final list = asJsonList(rawPlatforms);
      if (list == null) {
        issues.add(PluginIssue('$path.platforms', 'platforms 必须是数组'));
      } else {
        for (var index = 0; index < list.length; index++) {
          final raw = list[index];
          if (raw is! String) {
            issues.add(PluginIssue('$path.platforms[$index]', '平台 id 必须是字符串'));
            continue;
          }
          final id = raw.trim();
          if (!isValidPlatformId(id)) {
            issues.add(
              PluginIssue(
                '$path.platforms[$index]',
                '平台 id「$raw」不合法（小写字母/数字/下划线）',
              ),
            );
            continue;
          }
          if (!platforms.add(id)) {
            issues.add(
              PluginIssue(
                '$path.platforms[$index]',
                '平台「$id」重复',
                severity: PluginIssueSeverity.warning,
              ),
            );
          }
        }
      }
    }

    return PluginCompatibility(roles: roles, platforms: platforms);
  }
}

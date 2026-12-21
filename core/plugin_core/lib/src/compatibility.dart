import 'validation.dart';

/// 宿主实际承载插件的桌面主终端平台白名单。
///
/// 与 `app_kit` 的 `kPluginHostDesktopPlatformIds`、服务端
/// `primaryKindForPlatform` 同口径，但不沿用后者「未知平台兜底 desktop」：
/// 只认这三个显式取值，避免意外放行未知平台。
const Set<String> kPluginHostDesktopPlatformIds = <String>{
  'windows',
  'macos',
  'linux',
};

/// 插件声明自己支持的终端角色。
///
/// 与主力端的 `TerminalRole` 一一对应；插件核心包不 import Flutter，
/// 所以这里保留一份同构枚举，由宿主在加载时做映射。
///
/// [PluginRole.satellite] 仅保留字段以便读取旧清单；宿主已不在分身侧承载
/// 插件，新发布清单不得再声明它（见 `validatePluginPackage` 的发布校验）。
enum PluginRole {
  primary('primary'),
  satellite('satellite');

  const PluginRole(this.id);

  final String id;

  /// 已废弃、不再承载插件的角色；仅用于兼容读取旧清单。
  bool get isDeprecated => this == PluginRole.satellite;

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

  /// 宿主只在桌面主终端承载插件：角色必须是 [PluginRole.primary]，
  /// 且平台属于 [kPluginHostDesktopPlatformIds]。
  ///
  /// 声明为空仍表示「在宿主允许的平台上不额外限制」：[roles] 为空时不因角色
  /// 拒绝已确认的 primary，[platforms] 为空时不因平台拒绝已确认的桌面平台。
  /// 调用方拿不到上下文（null）时按「不支持」处理，避免把受限插件放到未知环境。
  bool supports({required PluginRole? role, required String? platformId}) {
    if (role != PluginRole.primary) {
      return false;
    }
    if (roles.isNotEmpty && !roles.contains(PluginRole.primary)) {
      return false;
    }
    final id = platformId?.trim() ?? '';
    if (!kPluginHostDesktopPlatformIds.contains(id)) {
      return false;
    }
    if (platforms.isNotEmpty && !platforms.contains(id)) {
      return false;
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
          if (role.isDeprecated) {
            issues.add(
              PluginIssue(
                '$path.roles[$index]',
                '角色「$raw」已废弃：插件只在桌面主终端承载，新发布不得声明；'
                    '旧清单按兼容读取',
                severity: PluginIssueSeverity.warning,
              ),
            );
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
          if (!kPluginHostDesktopPlatformIds.contains(id)) {
            issues.add(
              PluginIssue(
                '$path.platforms[$index]',
                '平台「$id」不是桌面主终端平台，新发布不得声明；'
                    '旧清单按兼容读取',
                severity: PluginIssueSeverity.warning,
              ),
            );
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

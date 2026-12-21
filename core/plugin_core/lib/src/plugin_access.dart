/// 插件调用宿主动作时的身份、信任级别与访问策略。
///
/// 这里只做纯 Dart 判定，不读安装态、不弹确认框；宿主在装配
/// [PluginPrincipal] 时把「内置 / 市场 / 本地安装」等来源翻译成 [PluginTrust]，
/// 注册表再用 [evaluatePluginActionAccess] 统一决定一次动作调用是否放行。
library;

/// 插件包的信任级别，按「越靠后越可信」排序。
///
/// - [local]：从文件夹安装，或开发期直接构造的调用方；
/// - [market]：市场通道安装；保留命名空间只有这一条路径能写入；
/// - [builtin]：随应用一起分发的内置包。
enum PluginTrust { local, market, builtin }

/// 动作从哪个入口被调用；同一动作可以只允许其中一部分入口。
enum PluginExposure { ui, script, remote }

/// 一次动作调用的调用方身份。
final class PluginPrincipal {
  const PluginPrincipal({
    required this.pluginId,
    required this.trust,
    this.publisherId = '',
    this.capabilities = const <String>{},
  });

  final String pluginId;
  final PluginTrust trust;

  /// 发布者命名空间，如 `com.dobuilder`；为空时按 [pluginId] 推导。
  final String publisherId;

  /// 安装时授予的能力范围；当前与 `manifest.permissions` 对齐。
  final Set<String> capabilities;

  String get resolvedPublisherId =>
      publisherId.isNotEmpty ? publisherId : pluginPublisherIdOf(pluginId);

  bool get isOfficial =>
      trust == PluginTrust.builtin || trust == PluginTrust.market;

  /// 调用方是否落在某个发布者命名空间下。
  bool belongsToPublisher(String publisher) {
    final target = publisher.trim().toLowerCase();
    if (target.isEmpty) {
      return false;
    }
    if (resolvedPublisherId == target) {
      return true;
    }
    return pluginId.toLowerCase().startsWith('$target.');
  }

  PluginPrincipal copyWith({
    String? pluginId,
    PluginTrust? trust,
    String? publisherId,
    Set<String>? capabilities,
  }) {
    return PluginPrincipal(
      pluginId: pluginId ?? this.pluginId,
      trust: trust ?? this.trust,
      publisherId: publisherId ?? this.publisherId,
      capabilities: capabilities ?? this.capabilities,
    );
  }
}

/// 从插件 id 推导发布者命名空间：取前两段（`com.dobuilder.startup` →
/// `com.dobuilder`）。不是安全边界，真正的信任来自安装来源与签名。
String pluginPublisherIdOf(String pluginId) {
  final segments = pluginId
      .trim()
      .toLowerCase()
      .split('.')
      .where((segment) => segment.isNotEmpty)
      .toList(growable: false);
  if (segments.length >= 2) {
    return '${segments[0]}.${segments[1]}';
  }
  return segments.isEmpty ? '' : segments.first;
}

/// 一条宿主动作的调用方策略。
///
/// 与 `manifest.permissions` 的分工：
/// - `permissions` 表示动作需要插件声明的数据/系统能力；
/// - `access` 表示谁、从哪个入口、在什么信任级别下可以调用。
final class PluginActionAccess {
  const PluginActionAccess({
    this.publishers = const <String>{},
    this.pluginIds = const <String>{},
    this.minTrust = PluginTrust.local,
    this.exposures = const <PluginExposure>{
      PluginExposure.ui,
      PluginExposure.script,
      PluginExposure.remote,
    },
    this.capabilities = const <String>{},
    this.requiresConfirmation = false,
  });

  /// 允许的发布者命名空间，如 `com.dobuilder`；空集合表示不限制发布者。
  final Set<String> publishers;

  /// 允许的精确插件 id（单插件通道）；空集合表示不限制 id。
  final Set<String> pluginIds;

  final PluginTrust minTrust;
  final Set<PluginExposure> exposures;

  /// 额外要求的能力范围；空集合表示只按 `permissions` 判定。
  final Set<String> capabilities;

  /// 调用前是否需要用户二次确认；由页面/宿主决定如何呈现。
  final bool requiresConfirmation;

  bool allowsTrust(PluginTrust trust) => trust.index >= minTrust.index;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      if (publishers.isNotEmpty) 'publishers': publishers.toList()..sort(),
      if (pluginIds.isNotEmpty) 'pluginIds': pluginIds.toList()..sort(),
      if (minTrust != PluginTrust.local) 'minTrust': minTrust.name,
      if (!exposures.contains(PluginExposure.ui) ||
          !exposures.contains(PluginExposure.script) ||
          !exposures.contains(PluginExposure.remote))
        'exposures': <String>[
          for (final exposure in PluginExposure.values)
            if (exposures.contains(exposure)) exposure.name,
        ],
      if (capabilities.isNotEmpty)
        'capabilities': capabilities.toList()..sort(),
      if (requiresConfirmation) 'requiresConfirmation': true,
    };
  }
}

/// 官方插件可调用的系统动作；保留命名空间 + 市场/内置来源才放行。
const PluginActionAccess kOfficialPluginActionAccess = PluginActionAccess(
  publishers: <String>{'com.dobuilder'},
  minTrust: PluginTrust.market,
);

/// 一次访问判定的结果。
final class PluginActionAccessDecision {
  const PluginActionAccessDecision.allow({this.requiresConfirmation = false})
    : allowed = true,
      code = '',
      message = '';

  const PluginActionAccessDecision.deny(this.code, this.message)
    : allowed = false,
      requiresConfirmation = false;

  final bool allowed;
  final String code;
  final String message;
  final bool requiresConfirmation;
}

/// 统一判定一次动作调用：发布者 / 插件 id / 信任级别 / 入口 / 权限 / 能力。
PluginActionAccessDecision evaluatePluginActionAccess({
  required PluginActionAccess access,
  required PluginPrincipal principal,
  required PluginExposure exposure,
  Set<String> requiredPermissions = const <String>{},
  Set<String> declaredPermissions = const <String>{},
  String actionId = '',
}) {
  final actionLabel = actionId.isEmpty ? '该动作' : '动作「$actionId」';

  if (access.pluginIds.isNotEmpty &&
      !access.pluginIds.contains(principal.pluginId)) {
    return PluginActionAccessDecision.deny(
      'forbidden',
      '$actionLabel只允许指定插件调用',
    );
  }

  if (access.publishers.isNotEmpty &&
      !access.publishers.any(principal.belongsToPublisher)) {
    return PluginActionAccessDecision.deny(
      'forbidden',
      '$actionLabel只允许官方插件调用',
    );
  }

  if (!access.allowsTrust(principal.trust)) {
    return PluginActionAccessDecision.deny(
      'trust_too_low',
      '$actionLabel需要更可信的安装来源（官方市场或内置）',
    );
  }

  if (!access.exposures.contains(exposure)) {
    return PluginActionAccessDecision.deny(
      'exposure_forbidden',
      '$actionLabel不允许从当前入口调用',
    );
  }

  final missingPermissions = requiredPermissions
      .where((permission) => !declaredPermissions.contains(permission))
      .toList(growable: false);
  if (missingPermissions.isNotEmpty) {
    final sorted = missingPermissions..sort();
    return PluginActionAccessDecision.deny(
      'permission_missing',
      '插件未在 permissions 声明「${sorted.join('、')}」权限，不能执行$actionLabel',
    );
  }

  final missingCapabilities = access.capabilities
      .where((capability) => !principal.capabilities.contains(capability))
      .toList(growable: false);
  if (missingCapabilities.isNotEmpty) {
    final sorted = missingCapabilities..sort();
    return PluginActionAccessDecision.deny(
      'capability_missing',
      '插件未获得能力「${sorted.join('、')}」，不能执行$actionLabel',
    );
  }

  return PluginActionAccessDecision.allow(
    requiresConfirmation: access.requiresConfirmation,
  );
}

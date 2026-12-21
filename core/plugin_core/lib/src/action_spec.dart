import 'compatibility.dart';

/// 插件动作的共享契约（Flutter 主力端与无头 daemon 共用）。
///
/// 两端各自有执行体（Flutter 走插件页服务，daemon 走本机命令），但「这条动作
/// 是什么、参数长什么样、哪些角色 / 平台能跑」必须只有一份，否则能力表会漂移。
/// 见 `doc/capability-module-plan.md` §4。
final class PluginActionDescriptor {
  const PluginActionDescriptor({
    required this.pluginId,
    required this.actionId,
    required this.label,
    required this.description,
    required this.parameters,
    this.compatibility = const PluginCompatibility(),
    this.write = false,
  });

  /// 插件 id，与插件清单里的 id 一致。
  final String pluginId;

  /// 动作 id，同一插件内唯一。
  final String actionId;

  /// 界面与工具说明里显示的名称。
  final String label;

  /// 一句话说明动作做了什么、返回什么。
  final String description;

  /// JSON Schema 形式的参数定义。
  final Map<String, dynamic> parameters;

  /// 动作允许在哪些终端角色 / 平台执行。
  final PluginCompatibility compatibility;

  /// 是否会改动本机状态。写动作默认不进脚本，也不进只读暴露面。
  final bool write;

  /// `pluginId.actionId`，日志与错误信息里用。
  String get id => '$pluginId.$actionId';

  /// canonical 能力 id：`plugin.network.public_ip`。
  String get canonicalId => 'plugin.$pluginId.$actionId';

  /// 当前角色 / 平台能否执行。
  bool supports({required PluginRole? role, required String? platformId}) =>
      compatibility.supports(role: role, platformId: platformId);

  /// 供能力目录、文档与两端一致性校验使用。
  Map<String, Object?> toJson() => <String, Object?>{
    'pluginId': pluginId,
    'actionId': actionId,
    'label': label,
    'description': description,
    'parameters': parameters,
    'compatibility': compatibility.toJson(),
    'write': write,
  };
}

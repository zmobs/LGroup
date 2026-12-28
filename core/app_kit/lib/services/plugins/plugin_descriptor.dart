import 'package:lgroup_platform_core/platform_core.dart';

/// 一条插件动作的声明：只描述契约（输入输出、兼容性），不含执行体。
///
/// 执行体由宿主按 `插件 id + 动作 id` 绑定，见 `services/plugins/plugin_actions.dart`。
class PluginActionDeclaration {
  const PluginActionDeclaration({
    required this.actionId,
    required this.label,
    required this.description,
    this.parameters = const <String, dynamic>{'type': 'object'},
    this.compatibility = const TerminalCompatibility(),
  });

  final String actionId;
  final String label;
  final String description;

  /// JSON Schema 形式的参数定义。
  final Map<String, dynamic> parameters;
  final TerminalCompatibility compatibility;

  String qualifiedId(String pluginId) => '$pluginId.$actionId';
}

/// 一个内置插件的纯数据描述。
///
/// 这是「插件 = 内置能力」的唯一数据源：标题、说明、终端兼容性、动作契约与
/// 大盘贡献都在这里；界面入口（图标、页面、对话框）留在 `AppPlugin` 的 UI 面。
/// 主终端与分身共用同一份清单，差异只由 [compatibility] 决定。
class PluginDescriptor {
  const PluginDescriptor({
    required this.id,
    required this.title,
    required this.description,
    this.compatibility = const TerminalCompatibility(),
    this.dashboardContributionId,
    this.actions = const <PluginActionDeclaration>[],
  });

  final String id;
  final String title;
  final String description;
  final TerminalCompatibility compatibility;

  /// 可选的数据大盘贡献 id；由组合层解析为面板。
  final String? dashboardContributionId;

  /// 能在无界面环境下执行的动作；空表示只提供界面能力。
  final List<PluginActionDeclaration> actions;

  bool get hasActions => actions.isNotEmpty;

  bool supports(TerminalRole role, String? platformId) =>
      compatibility.supports(role, platformId);
}

/// 已迁出内置目录、但动作仍由宿主提供的声明。
///
/// 插件页面与面板随插件包分发，机器人可调用的后台动作仍留在宿主 Dart；
/// 例如本机 IP 页面迁入 bundle 后，`network.public_ip` 不随卸载消失。
class PluginHostActionDeclaration {
  const PluginHostActionDeclaration({
    required this.pluginId,
    required this.action,
  });

  final String pluginId;
  final PluginActionDeclaration action;

  String get qualifiedId => action.qualifiedId(pluginId);
}

/// 内置插件目录：主终端插件页、分身动作清单与大盘贡献都从这里取。
///
/// 只放「能力」；应用自身元信息（版本、关于）与纯诊断界面不属于插件。
///
/// [all] 已清空：内置页面插件通道已删除，插件页面一律来自数据目录里的插件包。
class PluginCatalog {
  PluginCatalog._();

  /// 已无内置页面插件；保留空列表以兼容仍按它枚举的调用方与测试。
  static const List<PluginDescriptor> all = <PluginDescriptor>[];

  static const List<PluginHostActionDeclaration> hostActions =
      <PluginHostActionDeclaration>[
        PluginHostActionDeclaration(
          pluginId: 'network',
          action: PluginActionDeclaration(
            actionId: 'public_ip',
            label: '查看本机 IP',
            description: '读取这台设备的公网出口 IP（含归属地与运营商）以及局域网地址。只读，不扫描端口。',
          ),
        ),
      ];

  static PluginDescriptor? byId(String id) {
    for (final plugin in all) {
      if (plugin.id == id) {
        return plugin;
      }
    }
    return null;
  }

  static PluginDescriptor requireById(String id) {
    final plugin = byId(id);
    if (plugin == null) {
      throw StateError('插件目录里没有 $id');
    }
    return plugin;
  }

  /// 全部动作声明，供动作注册表构建与一致性测试使用。
  static Iterable<PluginActionDeclaration> get actionDeclarations sync* {
    for (final plugin in all) {
      yield* plugin.actions;
    }
  }
}

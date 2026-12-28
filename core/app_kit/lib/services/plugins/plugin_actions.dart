import 'dart:convert';

import 'package:lgroup_plugin_core/plugin_core.dart';

import '../../core/app_logger.dart';

import 'package:lgroup_platform_core/platform_core.dart';

import '../network_info_service.dart';
import 'plugin_descriptor.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

/// 插件动作的执行体：按 `插件 id.动作 id` 由宿主绑定。
typedef PluginActionExecutor = Future<String> Function(
  Map<String, dynamic> args,
);

/// 一条可以在无界面环境下执行的插件动作。
///
/// 插件页里的插件大多依赖界面（打开页面、拖拽、预览），分身端没有窗口，
/// 因此这里只登记「有明确输入输出、能在后台跑完」的只读动作。新增动作必须
/// 显式加进 [PluginActionRegistry]，模型不能凭空构造插件调用。
class PluginActionSpec {
  const PluginActionSpec({
    required this.pluginId,
    required this.actionId,
    required this.label,
    required this.description,
    required this.parameters,
    required this.execute,
    this.compatibility = const TerminalCompatibility(),
  });

  /// 插件 id，与内置目录或宿主动作声明里的插件 id 一致。
  final String pluginId;

  /// 动作 id，同一插件内唯一。
  final String actionId;

  /// 界面与工具说明里显示的名称。
  final String label;

  /// 一句话说明动作做了什么、返回什么。
  final String description;

  /// JSON Schema 形式的参数定义。
  final Map<String, dynamic> parameters;

  /// 真正执行；返回 JSON 字符串（失败时带 `ok:false` 与 `reason`）。
  final Future<String> Function(Map<String, dynamic> args) execute;

  /// 动作允许在哪些终端角色 / 平台执行。
  final TerminalCompatibility compatibility;

  /// `pluginId.actionId`，日志与错误信息里用。
  String get id => '$pluginId.$actionId';

  /// 共享契约视图：与 daemon 侧同一份 `plugin_core` 描述，
  /// 能力目录、文档与两端一致性校验都用它。
  PluginActionDescriptor get descriptor => PluginActionDescriptor(
    pluginId: pluginId,
    actionId: actionId,
    label: label,
    description: description,
    parameters: parameters,
    compatibility: PluginCompatibility(
      roles: <PluginRole>{
        for (final role in compatibility.roles)
          if (PluginRole.fromId(role.id) case final PluginRole parsed) parsed,
      },
      platforms: compatibility.platforms,
    ),
  );

  bool supports(TerminalRole role, String? platformId) =>
      compatibility.supports(role, platformId);
}

/// 分身端可调用的插件动作白名单。
///
/// 动作的元数据（名称、说明、参数、兼容性）来自 [PluginCatalog]；这里只负责
/// 绑定执行体，避免说明与实现各写一份。只放只读动作：写类动作需要预授权与
/// 审计，等 P3 再开。
class PluginActionRegistry {
  PluginActionRegistry({
    NetworkInfoService? network,
    List<PluginActionSpec>? actions,
    Map<String, PluginActionExecutor>? executors,
    PluginHostEligibility? eligibility,
  }) : _network = network ?? NetworkInfoService(),
       // ignore: prefer_initializing_formals
       _eligibility = eligibility {
    _actions = actions ?? _buildFromCatalog(executors ?? _defaultExecutors());
  }

  final NetworkInfoService _network;
  final PluginHostEligibility? _eligibility;
  late final List<PluginActionSpec> _actions;

  PluginHostEligibility get hostEligibility =>
      _eligibility ?? PluginHostEligibility.current;

  Map<String, PluginActionExecutor> _defaultExecutors() {
    return <String, PluginActionExecutor>{'network.public_ip': _publicIp};
  }

  List<PluginActionSpec> _buildFromCatalog(
    Map<String, PluginActionExecutor> executors,
  ) {
    final specs = <PluginActionSpec>[];
    void add(String pluginId, PluginActionDeclaration action) {
      final qualified = action.qualifiedId(pluginId);
      final execute = executors[qualified];
      if (execute == null) {
        throw StateError('插件动作 $qualified 缺少执行体');
      }
      specs.add(
        PluginActionSpec(
          pluginId: pluginId,
          actionId: action.actionId,
          label: action.label,
          description: action.description,
          parameters: action.parameters,
          execute: execute,
          compatibility: action.compatibility,
        ),
      );
    }

    for (final plugin in PluginCatalog.all) {
      for (final action in plugin.actions) {
        add(plugin.id, action);
      }
    }
    for (final host in PluginCatalog.hostActions) {
      add(host.pluginId, host.action);
    }
    return specs;
  }

  List<PluginActionSpec> get actions =>
      List<PluginActionSpec>.unmodifiable(_actions);

  /// 当前终端可用的动作，顺序与注册顺序一致。
  ///
  /// 非宿主直接返回空清单：分身 / 移动主终端既不展示也不上报插件动作。
  List<PluginActionSpec> actionsFor(TerminalRole role, String? platformId) {
    if (!hostEligibility.allowed) {
      return const <PluginActionSpec>[];
    }
    return <PluginActionSpec>[
      for (final action in _actions)
        if (action.supports(role, platformId)) action,
    ];
  }

  /// 按插件 id + 动作 id 查找；找不到返回 null，调用方据此拒绝。
  PluginActionSpec? find(String pluginId, String actionId) {
    for (final action in _actions) {
      if (action.pluginId == pluginId && action.actionId == actionId) {
        return action;
      }
    }
    return null;
  }

  /// 查找并校验当前终端是否可执行；不可用与不存在同样返回 null。
  PluginActionSpec? findAvailable(
    String pluginId,
    String actionId,
    TerminalRole role,
    String? platformId,
  ) {
    if (!hostEligibility.allowed) {
      return null;
    }
    final action = find(pluginId, actionId);
    return action != null && action.supports(role, platformId) ? action : null;
  }

  /// 给模型看的动作清单，由注册表生成，避免手写说明与实现漂移。
  ///
  /// 传了 [role] 时只列当前终端能执行的动作用于生成工具说明，避免模型
  /// 看到本机根本跑不了的动作。
  String describe({TerminalRole? role, String? platformId}) {
    final available = role == null ? _actions : actionsFor(role, platformId);
    final lines = <String>['可调用的插件动作（plugin / action）：'];
    for (final action in available) {
      lines.add(
        '- ${action.pluginId} / ${action.actionId}（${action.label}）：'
        '${action.description}',
      );
    }
    return lines.join('\n');
  }

  Future<String> _publicIp(Map<String, dynamic> args) async {
    final addresses = <Map<String, String>>[];
    try {
      for (final item in await _network.loadLocalAddresses()) {
        addresses.add(<String, String>{
          'interface': item.interfaceName,
          'address': item.address,
          'type': item.typeLabel,
        });
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Plugin',
        '读取本机网卡地址失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    try {
      final info = await _network.fetchPublicIp();
      return jsonEncode(<String, dynamic>{
        'ok': true,
        'publicIp': info.ip,
        if (info.location != null && info.location!.isNotEmpty)
          'location': info.location,
        if (info.isp != null && info.isp!.isNotEmpty) 'isp': info.isp,
        'source': info.source,
        'localAddresses': addresses,
      });
    } on NetworkInfoException catch (error) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'unreachable',
        'message': error.message,
        'localAddresses': addresses,
      });
    }
  }
}

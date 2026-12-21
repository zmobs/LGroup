import 'app_definition.dart';
import 'app_invoke_spec.dart';
import 'app_registry.dart';
import 'managed_app.dart';

/// 机器人可见的应用白名单。
///
/// 调用规格（argv 模板、参数 Schema、会话资格）仍然只有代码维护的
/// [ManagedApp] / [AppInvokeSpec] 一份真源；这里决定「哪些已订阅应用可以
/// 进入机器人能力面」：
///
/// - 传入的 [apps] 已由应用中心按账号订阅过滤；
/// - 只要某个 app id 存在 `personal` 定义，就整条排除——个人定义私有、
///   仅 owner 本机可用，不允许借机器人能力面暴露给远端请求者。
class BotAppCatalog {
  BotAppCatalog({required Iterable<ManagedApp> apps, AppRegistry? registry})
    : _apps = List<ManagedApp>.unmodifiable(
        _visibleApps(apps, registry ?? AppRegistry()),
      );

  final List<ManagedApp> _apps;

  static List<ManagedApp> _visibleApps(
    Iterable<ManagedApp> legacyApps,
    AppRegistry registry,
  ) {
    final shadowedIds = <String>{
      for (final definition in registry.definitions)
        if (definition.source == AppSource.personal) definition.id,
    };
    return <ManagedApp>[
      for (final app in legacyApps)
        if (!shadowedIds.contains(app.id)) app,
    ];
  }

  /// 机器人可见的应用，顺序与传入列表一致。
  List<ManagedApp> get apps => _apps;

  /// 可见应用声明的全部调用动作。
  List<AppInvokeSpec> get specs => <AppInvokeSpec>[
    for (final app in _apps) ...app.invokes,
  ];

  /// 当前白名单声明的终端平台并集。
  Set<String> get supportedPlatforms => <String>{
    for (final app in _apps) ...app.supportedPlatforms,
  };

  ManagedApp? findApp(String appId) {
    final id = appId.trim();
    if (id.isEmpty) {
      return null;
    }
    for (final app in _apps) {
      if (app.id == id) {
        return app;
      }
    }
    return null;
  }

  AppInvokeSpec? findSpec(String specId) {
    final id = specId.trim();
    if (id.isEmpty) {
      return null;
    }
    for (final app in _apps) {
      final spec = app.invokeSpec(id);
      if (spec != null) {
        return spec;
      }
    }
    return null;
  }

  /// 从给定的候选集里剔掉被个人定义遮蔽的应用（用于 `app.open`）。
  List<ManagedApp> filterVisible(Iterable<ManagedApp> candidates) =>
      <ManagedApp>[
        for (final app in candidates)
          if (findApp(app.id) != null) app,
      ];
}

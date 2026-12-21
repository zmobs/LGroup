import 'app_definition.dart';
import 'app_version.dart';

/// 合并 builtin + 管理员公共定义 + 个人定义的动态注册表。
///
/// 同一 `appId@version` 在不同来源重复时，后来者覆盖先到者
/// （personal > adminPublic > builtin），方便本机 fork 覆盖公共定义；
/// 同一来源内重复则直接拒绝，避免两份同名定义悄悄打架。
class AppRegistry {
  AppRegistry({
    Iterable<AppDefinition>? builtin,
    Iterable<AppDefinition>? adminPublic,
    Iterable<AppDefinition>? personal,
  }) {
    final merged = <String, AppDefinition>{};
    final seenBySource = <AppSource, Set<String>>{};

    void addAll(Iterable<AppDefinition>? definitions, AppSource source) {
      for (final definition in definitions ?? const <AppDefinition>[]) {
        if (definition.source != source) {
          throw ArgumentError(
            '${definition.key} 声明来源 ${definition.source.wireName}，'
            '却被注册到 ${source.wireName}',
          );
        }
        final seen = seenBySource.putIfAbsent(source, () => <String>{});
        if (!seen.add(definition.key)) {
          throw ArgumentError('来源 ${source.wireName} 下重复注册 ${definition.key}');
        }
        merged[definition.key] = definition;
      }
    }

    addAll(builtin, AppSource.builtin);
    addAll(adminPublic, AppSource.adminPublic);
    addAll(personal, AppSource.personal);
    _byKey = Map<String, AppDefinition>.unmodifiable(merged);
  }

  late final Map<String, AppDefinition> _byKey;

  /// 全部定义，顺序为 builtin → adminPublic → personal（同来源按注册顺序）。
  List<AppDefinition> get definitions =>
      List<AppDefinition>.unmodifiable(_byKey.values);

  /// 可进入机器人能力面的定义：内置 + 管理员公共，个人定义一律排除。
  List<AppDefinition> get botVisibleDefinitions => <AppDefinition>[
    for (final definition in _byKey.values)
      if (definition.source.botVisible) definition,
  ];

  AppDefinition? find(String appId, String version) =>
      _byKey['${appId.trim()}@${version.trim()}'];

  AppDefinition? findKey(String key) => _byKey[key.trim()];

  List<AppDefinition> versionsOf(String appId) {
    final id = appId.trim();
    final result = <AppDefinition>[
      for (final definition in _byKey.values)
        if (definition.id == id) definition,
    ];
    result.sort((a, b) => AppVersion.compare(a.version, b.version));
    return List<AppDefinition>.unmodifiable(result);
  }

  /// 该应用的最新可用版本；给定平台 / 架构时只考虑有对应产物的定义。
  AppDefinition? latest(String appId, {String? platform, String? arch}) {
    final versions = versionsOf(appId);
    for (var i = versions.length - 1; i >= 0; i--) {
      final definition = versions[i];
      if (platform == null ||
          arch == null ||
          definition.artifactFor(platform, arch) != null) {
        return definition;
      }
    }
    return null;
  }
}

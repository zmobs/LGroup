import 'dart:io';

import 'package:path/path.dart' as p;

import 'app_center_exception.dart';
import 'app_definition.dart';
import 'app_registry.dart';

/// 依赖环境注入器：把应用定义里的占位符替换成实际安装目录。
///
/// 安全约束：
/// - 占位符只能引用应用自己声明过的依赖（`{deps.<appId>.home}`），
///   未声明的应用一律拒绝解析，模型与远程请求者也无法指定别的目录。
/// - `{self.home}` 永远是当前应用自己的安装目录。
/// - `{PATH}` / `{PATH_SEP}` 只从进程环境读取，不接受外部覆盖。
class AppEnvironmentResolver {
  const AppEnvironmentResolver(this._registry, this._storeRoot);

  final AppRegistry _registry;
  final String _storeRoot;

  static final RegExp _placeholder = RegExp(
    r'\{(self\.home|deps\.([A-Za-z0-9_-]+)\.home|PATH|PATH_SEP)\}',
  );

  /// 当前应用安装目录；与 [PortableAppInstaller.installDirOf] 同一套约定。
  String installDirOf(String appId, String version) =>
      p.join(_storeRoot, appId, version);

  /// 解析一个应用的完整环境变量。
  ///
  /// [base] 非空时完全替代进程环境（调用方掌控执行环境，便于单测与隔离执行）；
  /// 未传才继承当前进程环境。注入结果以 [definition.launch.environment]
  /// 为准覆盖同名键，未声明的键保持 base / 进程原值。
  Map<String, String> resolve(
    AppDefinition definition, {
    Map<String, String>? base,
    String? pathSeparator,
  }) {
    final result = <String, String>{...base ?? Platform.environment};
    final declaredDeps = <String, AppDefinition>{};
    _collectDependencies(definition, declaredDeps, <String>{});

    final selfHome = installDirOf(definition.id, definition.version);
    final separator = pathSeparator ?? (Platform.isWindows ? ';' : ':');

    for (final entry in definition.launch.environment.entries) {
      final name = entry.key;
      final value = entry.value.replaceAllMapped(_placeholder, (match) {
        final token = match.group(1);
        if (token == 'self.home') {
          return selfHome;
        }
        if (token == 'PATH') {
          return result['PATH'] ?? result['Path'] ?? '';
        }
        if (token == 'PATH_SEP') {
          return separator;
        }
        final dependencyId = match.group(2);
        if (dependencyId != null) {
          return _dependencyHome(dependencyId, declaredDeps);
        }
        return match.group(0)!;
      });
      result[name] = value;
    }
    return result;
  }

  void _collectDependencies(
    AppDefinition definition,
    Map<String, AppDefinition> out,
    Set<String> visited,
  ) {
    for (final dependency in definition.dependencies) {
      if (!visited.add(dependency.key)) {
        continue;
      }
      final target = _registry.find(dependency.appId, dependency.version);
      if (target == null) {
        throw PortableAppInstallException(
          '${definition.key} 依赖的 ${dependency.key} 未在注册表中找到',
        );
      }
      out[dependency.appId] = target;
      _collectDependencies(target, out, visited);
    }
  }

  String _dependencyHome(
    String appId,
    Map<String, AppDefinition> declaredDeps,
  ) {
    final dependency = declaredDeps[appId];
    if (dependency == null) {
      throw PortableAppInstallException('应用定义未声明依赖 $appId，不能注入它的目录');
    }
    return installDirOf(dependency.id, dependency.version);
  }
}

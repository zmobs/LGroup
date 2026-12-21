import 'app_definition.dart';
import 'app_registry.dart';
import 'app_version.dart';
import 'install_plan.dart';
import 'user_manifest.dart';

/// 把账号清单解析成可预览的安装计划。
///
/// 依赖是“应用 → 应用”的精确版本引用，不做能力抽象；同一 `appId` 的不同版本
/// 可以同时出现在闭包里，安装目录按 `(appId, version)` 分开，互不覆盖。
class DependencyResolver {
  const DependencyResolver(this._registry);

  final AppRegistry _registry;

  InstallPlan resolve(
    Iterable<UserAppEntry> entries, {
    required String platform,
    required String arch,
    Iterable<InstallState> installed = const <InstallState>[],
  }) {
    final resolved = <String, AppDefinition>{};
    final reasons = <String, String>{};
    final blocked = <String, String>{};
    final missing = <String>[];
    final stack = <String>[];

    void visit(AppDefinition definition, String reason) {
      // 同一个 (appId, version) 可能被多个应用依赖，只解析一次。
      final key = definition.key;
      if (blocked.containsKey(key) || resolved.containsKey(key)) {
        return;
      }
      final cycleAt = stack.indexOf(key);
      if (cycleAt >= 0) {
        final cycle = <String>[...stack.sublist(cycleAt), key].join(' -> ');
        blocked.putIfAbsent(key, () => '循环依赖：$cycle');
        return;
      }
      if (definition.artifactFor(platform, arch) == null) {
        blocked.putIfAbsent(key, () => '$key 没有适配 $platform/$arch 的产物');
        return;
      }

      stack.add(key);
      final children = <String>[];
      for (final dependency in definition.dependencies) {
        final dependencyDefinition = _registry.find(
          dependency.appId,
          dependency.version,
        );
        // 无论找不找得到都记进 children，缺失才能向上传播成 blocked。
        children.add(dependency.key);
        if (dependencyDefinition == null) {
          if (!missing.contains(dependency.key)) {
            missing.add(dependency.key);
          }
          continue;
        }
        visit(
          dependencyDefinition,
          '$key 需要 ${dependency.key}（${dependency.artifactRole}）',
        );
      }
      stack.removeLast();

      final unavailable = children.where(blocked.containsKey).toList();
      if (unavailable.isNotEmpty) {
        blocked.putIfAbsent(key, () => '$key 的依赖不可用：${unavailable.join(', ')}');
        return;
      }
      final absent = children.where(missing.contains).toList();
      if (absent.isNotEmpty) {
        blocked.putIfAbsent(key, () => '$key 的依赖未找到：${absent.join(', ')}');
        return;
      }

      // 依赖先于使用方写入，Map 的插入顺序就是拓扑顺序。
      resolved[key] = definition;
      reasons.putIfAbsent(key, () => reason);
    }

    for (final entry in entries) {
      AppDefinition? definition;
      if (entry.version.isEmpty || entry.policy == UpdatePolicy.trackStable) {
        definition = _registry.latest(
          entry.appId,
          platform: platform,
          arch: arch,
        );
      } else {
        definition = _registry.find(entry.appId, entry.version);
      }
      if (definition == null) {
        final key = entry.version.isEmpty ? entry.appId : entry.key;
        if (!missing.contains(key)) {
          missing.add(key);
        }
        continue;
      }
      visit(definition, '账号清单选择');
    }

    final installedByKey = <String, InstallState>{
      for (final state in installed) state.key: state,
    };
    final installedIds = installed.map((state) => state.appId).toSet();
    final ordered = <AppDefinition>[];
    final toInstall = <AppDefinition>[];
    final toUpgrade = <AppDefinition>[];
    final toKeep = <AppDefinition>[];
    for (final definition in resolved.values) {
      ordered.add(definition);
      if (installedByKey.containsKey(definition.key)) {
        toKeep.add(definition);
      } else if (installedIds.contains(definition.id)) {
        // 同一应用已装了别的版本：内容寻址目录可以并存，但界面上按“升级”呈现。
        toUpgrade.add(definition);
      } else {
        toInstall.add(definition);
      }
    }

    final blockedDefinitions = <AppDefinition>[
      for (final key in blocked.keys)
        if (_registry.findKey(key) case final definition?) definition,
    ];

    final lock = <String, List<String>>{};
    for (final definition in resolved.values) {
      lock.putIfAbsent(definition.id, () => <String>[]).add(definition.version);
    }
    for (final versions in lock.values) {
      versions.sort(AppVersion.compare);
    }

    return InstallPlan(
      ordered: List<AppDefinition>.unmodifiable(ordered),
      reasons: Map<String, String>.unmodifiable(reasons),
      toInstall: List<AppDefinition>.unmodifiable(toInstall),
      toUpgrade: List<AppDefinition>.unmodifiable(toUpgrade),
      toKeep: List<AppDefinition>.unmodifiable(toKeep),
      blocked: List<AppDefinition>.unmodifiable(blockedDefinitions),
      blockedReasons: Map<String, String>.unmodifiable(blocked),
      missing: List<String>.unmodifiable(missing),
      lock: Map<String, List<String>>.unmodifiable(
        lock.map(
          (key, value) => MapEntry(key, List<String>.unmodifiable(value)),
        ),
      ),
    );
  }
}

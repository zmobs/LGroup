import 'package:dobuilder_app_core/app_core.dart';
import 'package:test/test.dart';

import 'support/catalog_fixture.dart';

final List<AppDefinition> builtinDefinitions = loadSnapshotDefinitions()
    .where((definition) => definition.source == AppSource.builtin)
    .toList(growable: false);

const AppArtifact _winArtifact = AppArtifact(
  platform: AppArtifactTargets.windows,
  arch: AppArtifactTargets.x64,
  sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  size: 100,
  format: ArtifactFormat.zip,
  unpackRoot: '',
  executable: 'bin/app.exe',
);

const AppArtifact _macArtifact = AppArtifact(
  platform: AppArtifactTargets.macos,
  arch: AppArtifactTargets.x64,
  sha256: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
  size: 120,
  format: ArtifactFormat.tarGz,
  unpackRoot: '',
  executable: 'bin/app',
);

AppDefinition def(
  String id,
  String version, {
  AppSource source = AppSource.builtin,
  List<AppDependency> dependencies = const <AppDependency>[],
  List<AppArtifact>? artifacts,
  String name = '',
}) => AppDefinition(
  id: id,
  version: version,
  name: name.isEmpty ? id : name,
  description: '',
  source: source,
  dependencies: dependencies,
  artifacts: artifacts ?? const <AppArtifact>[_winArtifact],
);

AppDependency dep(String id, String version) =>
    AppDependency(appId: id, version: version);

InstallPlan resolve(
  AppRegistry registry,
  Iterable<UserAppEntry> entries, {
  String platform = AppArtifactTargets.windows,
  String arch = AppArtifactTargets.x64,
  Iterable<InstallState> installed = const <InstallState>[],
}) =>
    DependencyResolver(registry)
        .resolve(entries, platform: platform, arch: arch, installed: installed);

void main() {
  group('AppRegistry', () {
    test('同一来源重复 id@version 直接拒绝', () {
      expect(
        () =>
            AppRegistry(builtin: <AppDefinition>[def('a', '1'), def('a', '1')]),
        throwsArgumentError,
      );
    });

    test('跨来源同键由高优先级来源覆盖，个人定义不进机器人能力面', () {
      final registry = AppRegistry(
        builtin: <AppDefinition>[def('a', '1', name: '内置')],
        adminPublic: <AppDefinition>[
          def('b', '2', source: AppSource.adminPublic),
        ],
        personal: <AppDefinition>[
          def('a', '1', source: AppSource.personal, name: '我的'),
          def('c', '3', source: AppSource.personal),
        ],
      );
      expect(registry.find('a', '1')!.name, '我的');
      final botIds = registry.botVisibleDefinitions
          .map((item) => item.key)
          .toSet();
      expect(botIds, contains('b@2'));
      expect(botIds, isNot(contains('c@3')));
      expect(botIds, isNot(contains('a@1')));
    });

    test('latest 按数字版本排序并过滤不支持的平台', () {
      final registry = AppRegistry(
        builtin: <AppDefinition>[
          def('a', '1.9'),
          def('a', '1.10'),
          def('m', '1.0', artifacts: const <AppArtifact>[_macArtifact]),
        ],
      );
      expect(registry.latest('a')!.version, '1.10');
      expect(
        registry
            .latest(
              'm',
              platform: AppArtifactTargets.macos,
              arch: AppArtifactTargets.x64,
            )!
            .version,
        '1.0',
      );
      expect(
        registry.latest(
          'm',
          platform: AppArtifactTargets.windows,
          arch: AppArtifactTargets.x64,
        ),
        isNull,
      );
    });
  });

  group('DependencyResolver', () {
    test('依赖先于使用方，并写入原因与 lock', () {
      final registry = AppRegistry(
        builtin: <AppDefinition>[
          def('jdk21', '21.0.13.1'),
          def(
            'jadx',
            '1.5.7',
            dependencies: <AppDependency>[dep('jdk21', '21.0.13.1')],
          ),
        ],
      );
      final plan = resolve(registry, <UserAppEntry>[
        const UserAppEntry(appId: 'jadx', version: '1.5.7'),
      ]);
      expect(plan.ok, isTrue);
      expect(plan.ordered.map((item) => item.key).toList(), <String>[
        'jdk21@21.0.13.1',
        'jadx@1.5.7',
      ]);
      expect(plan.reasons['jdk21@21.0.13.1'], contains('jadx@1.5.7'));
      expect(plan.reasons['jadx@1.5.7'], '账号清单选择');
      expect(plan.lock['jdk21'], <String>['21.0.13.1']);
      expect(plan.toInstall, hasLength(2));
      expect(plan.bytesFor('windows', 'x64'), 200);
    });

    test('循环依赖被阻断并给出链路', () {
      final registry = AppRegistry(
        builtin: <AppDefinition>[
          def('a', '1', dependencies: <AppDependency>[dep('b', '1')]),
          def('b', '1', dependencies: <AppDependency>[dep('a', '1')]),
        ],
      );
      final plan = resolve(registry, <UserAppEntry>[
        const UserAppEntry(appId: 'a', version: '1'),
      ]);
      expect(plan.ok, isFalse);
      expect(plan.blocked, hasLength(2));
      expect(
        plan.blockedReasons.values.any((reason) => reason.contains('循环依赖')),
        isTrue,
      );
      expect(plan.ordered, isEmpty);
    });

    test('缺失依赖同时进入 missing 与 blocked', () {
      final registry = AppRegistry(
        builtin: <AppDefinition>[
          def('a', '1', dependencies: <AppDependency>[dep('ghost', '9')]),
        ],
      );
      final plan = resolve(registry, <UserAppEntry>[
        const UserAppEntry(appId: 'a', version: '1'),
      ]);
      expect(plan.missing, contains('ghost@9'));
      expect(plan.blocked.single.key, 'a@1');
      expect(plan.blockedReasons['a@1'], contains('未找到'));
    });

    test('重复依赖去重，只解析一次', () {
      final registry = AppRegistry(
        builtin: <AppDefinition>[
          def('base', '1'),
          def(
            'app',
            '1',
            dependencies: <AppDependency>[dep('base', '1'), dep('base', '1')],
          ),
        ],
      );
      final plan = resolve(registry, <UserAppEntry>[
        const UserAppEntry(appId: 'app', version: '1'),
      ]);
      expect(plan.ordered, hasLength(2));
    });

    test('精确版本允许同 id 多版本并存', () {
      final registry = AppRegistry(
        builtin: <AppDefinition>[
          def('base', '1'),
          def('base', '2'),
          def('a', '1', dependencies: <AppDependency>[dep('base', '1')]),
          def('b', '1', dependencies: <AppDependency>[dep('base', '2')]),
        ],
      );
      final plan = resolve(registry, <UserAppEntry>[
        const UserAppEntry(appId: 'a', version: '1'),
        const UserAppEntry(appId: 'b', version: '1'),
      ]);
      expect(plan.ok, isTrue);
      expect(plan.ordered, hasLength(4));
      expect(plan.lock['base'], <String>['1', '2']);
    });

    test('平台不匹配阻断，且不把不适配的应用放进计划', () {
      final registry = AppRegistry(
        builtin: <AppDefinition>[
          def('macOnly', '1', artifacts: const <AppArtifact>[_macArtifact]),
        ],
      );
      final plan = resolve(registry, <UserAppEntry>[
        const UserAppEntry(appId: 'macOnly', version: '1'),
      ]);
      expect(plan.ok, isFalse);
      expect(plan.blockedReasons['macOnly@1'], contains('windows/x64'));
      expect(plan.toInstall, isEmpty);
    });

    test('本机已装的进入 keep，版本不同进入 upgrade', () {
      final registry = AppRegistry(
        builtin: <AppDefinition>[def('a', '2'), def('b', '2')],
      );
      final plan = resolve(
        registry,
        <UserAppEntry>[
          const UserAppEntry(appId: 'a', version: '2'),
          const UserAppEntry(appId: 'b', version: '2'),
        ],
        installed: <InstallState>[
          const InstallState(appId: 'a', version: '2', installDir: 'apps/a/2'),
          const InstallState(appId: 'b', version: '1', installDir: 'apps/b/1'),
        ],
      );
      expect(plan.toKeep.map((item) => item.key).toList(), <String>['a@2']);
      expect(plan.toUpgrade.map((item) => item.key).toList(), <String>['b@2']);
    });

    test('trackStable 解析最新可用版本', () {
      final registry = AppRegistry(
        builtin: <AppDefinition>[def('a', '1.0'), def('a', '1.2')],
      );
      final plan = resolve(registry, <UserAppEntry>[
        const UserAppEntry(
          appId: 'a',
          version: '',
          policy: UpdatePolicy.trackStable,
        ),
      ]);
      expect(plan.ordered.single.version, '1.2');
    });
  });

  group('内置公开应用', () {
    test('jdk21 与 jadx 已登记，依赖为精确版本', () {
      final registry = AppRegistry(builtin: builtinDefinitions);
      expect(registry.find('jdk21', '21.0.13.1'), isNotNull);
      final jadx = registry.find('jadx', '1.5.7');
      expect(jadx, isNotNull);
      expect(jadx!.dependencies, hasLength(1));
      expect(jadx.dependencies.single.key, 'jdk21@21.0.13.1');
      expect(jadx.launch.environment['JAVA_HOME'], '{deps.jdk21.home}');
    });

    test('所有产物都有 sha256、下载源与入口，且带许可证', () {
      final portable = builtinDefinitions
          .where((definition) => definition.artifacts.isNotEmpty)
          .toList(growable: false);
      expect(portable, isNotEmpty);
      for (final definition in portable) {
        expect(definition.source, AppSource.builtin);
        expect(definition.license, isNotEmpty);
        expect(definition.artifacts, isNotEmpty);
        for (final artifact in definition.artifacts) {
          expect(
            artifact.sha256,
            matches(RegExp(r'^[0-9a-f]{64}$')),
            reason: '${definition.key}/${artifact.platform}',
          );
          expect(artifact.urls, isNotEmpty);
          expect(artifact.executable, isNotEmpty);
        }
      }
    });

    test('jadx 的安装计划会带上 jdk21，且 macOS arm64 也可解析', () {
      final registry = AppRegistry(builtin: builtinDefinitions);
      final plan = resolve(
        registry,
        <UserAppEntry>[const UserAppEntry(appId: 'jadx', version: '1.5.7')],
        platform: AppArtifactTargets.macos,
        arch: AppArtifactTargets.arm64,
      );
      expect(plan.ok, isTrue);
      expect(plan.ordered.map((item) => item.key).toList(), <String>[
        'jdk21@21.0.13.1',
        'jadx@1.5.7',
      ]);
    });
  });

  group('序列化与版本排序', () {
    test('AppDefinition JSON 往返保留依赖与产物', () {
      final original = builtinDefinitions.last;
      final parsed = AppDefinition.tryParse(original.toJson());
      expect(parsed, isNotNull);
      expect(parsed!.key, original.key);
      expect(parsed.dependencies.length, original.dependencies.length);
      expect(parsed.artifacts.length, original.artifacts.length);
      expect(parsed.launch.environment, original.launch.environment);
    });

    test('UserManifest JSON 往返保留 revision 与 lock', () {
      final manifest = UserManifest(
        revision: 7,
        entries: const <UserAppEntry>[
          UserAppEntry(appId: 'jadx', version: '1.5.7'),
        ],
        lock: const <String, List<String>>{
          'jdk21': <String>['21.0.13.1'],
        },
      );
      final parsed = UserManifest.tryParse(manifest.toJson());
      expect(parsed.revision, 7);
      expect(parsed.entries.single.appId, 'jadx');
      expect(parsed.lock['jdk21'], <String>['21.0.13.1']);
    });

    test('版本排序按数字段而不是字符串', () {
      expect(AppVersion.compare('1.9', '1.10'), lessThan(0));
      expect(AppVersion.compare('21.0.13.1', '21.0.13.1+2'), lessThan(0));
      expect(AppVersion.compare('1.5.7', '1.5.7'), 0);
    });
  });
}

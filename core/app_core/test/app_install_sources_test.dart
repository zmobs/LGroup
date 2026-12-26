import 'package:lgroup_app_core/app_core.dart';
import 'package:test/test.dart';

import 'support/catalog_fixture.dart';

AppDefinition _definition({
  List<AppPackageRef> installChannels = const <AppPackageRef>[],
  List<AppArtifact> artifacts = const <AppArtifact>[],
  List<AppInstallSource> installSources = const <AppInstallSource>[],
}) {
  return AppDefinition(
    id: 'deskflow',
    version: '1.0.0',
    name: 'Deskflow',
    description: '',
    source: AppSource.builtin,
    instructions: '## 安装',
    installChannels: installChannels,
    artifacts: artifacts,
    installSources: installSources,
    license: 'GPL-2.0',
  );
}

AppPackageRef _wingetWindows() => const AppPackageRef(
  channel: 'winget',
  packageId: 'Deskflow.Deskflow',
  platforms: <String>['windows'],
);

AppArtifact _zipWindows() => const AppArtifact(
  platform: 'windows',
  arch: 'x64',
  sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  size: 1024,
  format: ArtifactFormat.zip,
  unpackRoot: '',
  executable: 'deskflow.exe',
);

AppArtifact _dmgMacos(String arch) => AppArtifact(
  platform: 'macos',
  arch: arch,
  sha256: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
  size: 2048,
  format: ArtifactFormat.dmg,
  unpackRoot: '',
  executable: 'Deskflow.app',
  url: 'https://example.com/deskflow-$arch.dmg',
);

void main() {
  test('旧定义按声明顺序投影成安装来源：渠道在前、产物在后', () {
    final definition = _definition(
      installChannels: <AppPackageRef>[_wingetWindows()],
      artifacts: <AppArtifact>[_zipWindows()],
    );

    final sources = definition.resolvedInstallSources;
    expect(sources.map((AppInstallSource source) => source.kind), <Object>[
      AppInstallSourceKind.packageManager,
      AppInstallSourceKind.archive,
    ]);
    expect(definition.installSourcesFor('windows').length, 2);
    expect(definition.installSourcesFor('macos'), isEmpty);
    // 便携产物仍走 artifactFor。
    expect(definition.artifactFor('windows', 'x64'), isNotNull);
  });

  test('新 schema：包管理器按平台过滤，dmg 按平台 + 架构过滤', () {
    final definition = _definition(
      installSources: <AppInstallSource>[
        const AppInstallSource(
          kind: AppInstallSourceKind.packageManager,
          manager: 'brew',
          packageId: 'deskflow',
          platforms: <String>['macos'],
        ),
        AppInstallSource.archive(_dmgMacos('x64')),
        AppInstallSource.archive(_dmgMacos('arm64')),
      ],
    );

    final intel = definition.installSourcesFor('macos', arch: 'x64');
    expect(intel.length, 2, reason: 'brew 不限架构 + x64 的 dmg');
    expect(intel.last.artifact?.url, endsWith('x64.dmg'));

    final arm = definition.installSourcesFor('macos', arch: 'arm64');
    expect(arm.last.artifact?.url, endsWith('arm64.dmg'));

    // 架构未知时不排除，避免旧调用点误判。
    expect(definition.installSourcesFor('macos').length, 3);
    expect(definition.installSourcesFor('windows'), isEmpty);
  });

  test('dmg / pkg 不是便携产物：artifactFor 不返回它们', () {
    final definition = _definition(
      installSources: <AppInstallSource>[
        AppInstallSource.archive(_dmgMacos('x64')),
      ],
    );

    expect(definition.artifactFor('macos', 'x64'), isNull);
    expect(definition.hasInstallSourceFor('macos', arch: 'x64'), isTrue);
  });

  test('定义里写 script 来源会被丢弃：命令只能来自代码契约', () {
    final parsed = AppDefinition.tryParse(<String, dynamic>{
      'id': 'deskflow',
      'version': '1.0.0',
      'name': 'Deskflow',
      'source': 'builtin',
      'installSources': <Map<String, dynamic>>[
        <String, dynamic>{'kind': 'script', 'channel': 'deskflow-official'},
        <String, dynamic>{
          'kind': 'package-manager',
          'manager': 'brew',
          'packageId': 'deskflow',
          'platforms': <String>['macos'],
        },
      ],
    });

    expect(parsed, isNotNull);
    expect(parsed!.installSources.length, 1);
    expect(
      parsed.installSources.single.kind,
      AppInstallSourceKind.packageManager,
    );
  });

  test('actions 按来源类型声明：dmg 不能卸载，便携包可以', () {
    final dmg = AppInstallSource.archive(_dmgMacos('x64'));
    expect(dmg.supportsAction(AppInstallAction.install), isTrue);
    expect(dmg.supportsAction(AppInstallAction.update), isTrue);
    expect(dmg.supportsAction(AppInstallAction.uninstall), isFalse);

    final zip = AppInstallSource.archive(_zipWindows());
    expect(zip.supportsAction(AppInstallAction.uninstall), isTrue);

    final brew = AppInstallSource.package(_wingetWindows());
    expect(brew.actions, hasLength(3));
    expect(brew.displayLabel, 'winget 安装');
  });

  test('installSources 往返：定义保留新字段，旧定义不写该键', () {
    final definition = _definition(
      installSources: <AppInstallSource>[
        const AppInstallSource(
          kind: AppInstallSourceKind.packageManager,
          manager: 'brew',
          packageId: 'deskflow',
          platforms: <String>['macos'],
        ),
        AppInstallSource.archive(_dmgMacos('x64')),
      ],
    );

    final json = definition.toJson();
    expect(json['installSources'], isA<List<dynamic>>());
    final parsed = AppDefinition.tryParse(json);
    expect(parsed, isNotNull);
    expect(parsed!.resolvedInstallSources.length, 2);
    expect(parsed.resolvedInstallSources.first.packageId, 'deskflow');
    expect(
      parsed.resolvedInstallSources.last.artifact?.format,
      ArtifactFormat.dmg,
    );

    final legacy = _definition(
      installChannels: <AppPackageRef>[_wingetWindows()],
    );
    expect(legacy.toJson().containsKey('installSources'), isFalse);
    expect(legacy.resolvedInstallSources.single.manager, 'winget');
  });

  test('AppPackageRef 的渠道白名单与 kPackageManagers 同源', () {
    expect(kPackageManagers, AppPackageCommands.channels);
    expect(
      AppPackageRef.tryParse(<String, dynamic>{
        'channel': ' choco ',
        'packageId': 'deskflow',
      }),
      isNull,
    );
  });

  test('内置快照：Deskflow 在 mac 上只有两条官方 dmg（Intel / Apple 芯片），无失效 brew', () {
    final definitions = loadSnapshotDefinitions();
    final deskflow = definitions
        .where((AppDefinition definition) => definition.id == 'deskflow')
        .toList();
    expect(deskflow, isNotEmpty, reason: '快照里必须有 deskflow 定义');
    final definition = deskflow.single;

    final intel = definition.installSourcesFor('macos', arch: 'x64');
    expect(
      intel.map((AppInstallSource s) => s.kind),
      isNot(contains(AppInstallSourceKind.packageManager)),
    );
    final intelDmg = intel.where(
      (AppInstallSource s) => s.artifact?.isPortable == false,
    );
    expect(intelDmg, hasLength(1));
    expect(intelDmg.single.artifact?.arch, AppArtifactTargets.x64);
    expect(intelDmg.single.artifact?.format, ArtifactFormat.dmg);
    expect(intelDmg.single.artifact?.sha256, hasLength(64));
    expect(intelDmg.single.artifact?.url, endsWith('macos-x86_64.dmg'));

    final appleSilicon = definition
        .installSourcesFor('macos', arch: AppArtifactTargets.arm64)
        .where((AppInstallSource s) => s.artifact?.isPortable == false)
        .toList();
    expect(appleSilicon, hasLength(1));
    expect(appleSilicon.single.artifact?.url, endsWith('macos-arm64.dmg'));

    // dmg 不进便携路径，但要能被「下载安装」列出来。
    expect(definition.artifactFor('macos', 'x64'), isNull);
    final downloadable = SystemAppInstaller().downloadableSources(
      definition,
      platform: 'macos',
      arch: 'x64',
    );
    expect(downloadable, hasLength(1));

    // Windows 仍然只有 winget，没有 dmg。
    expect(
      definition
          .installSourcesFor('windows', arch: 'x64')
          .where((AppInstallSource s) => s.artifact?.isPortable == false),
      isEmpty,
    );
  });
}

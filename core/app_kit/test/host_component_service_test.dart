import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:lgroup_app_core/app_core.dart';
import 'package:lgroup_app_kit/services/components/host_component_service.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

List<int> _zipBytes(Map<String, String> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  return ZipEncoder().encode(archive);
}

String _sha(List<int> bytes) => sha256.convert(bytes).toString();

AppArtifact _artifact(String sha, {String executable = 'bin/ffmpeg.exe'}) {
  return AppArtifact(
    platform: AppArtifactTargets.windows,
    arch: AppArtifactTargets.x64,
    source: ArtifactSource.external,
    url: 'https://example.test/ffmpeg.zip',
    sha256: sha,
    size: 62 * 1024 * 1024,
    format: ArtifactFormat.zip,
    unpackRoot: '',
    executable: executable,
  );
}

AppDefinition _definition(
  String id,
  String version,
  List<AppArtifact> artifacts, {
  List<String> surfaces = const <String>['component'],
  List<AppDependency> dependencies = const <AppDependency>[],
}) {
  return AppDefinition.tryParse(<String, dynamic>{
    'id': id,
    'version': version,
    'name': id,
    'description': '',
    'source': 'adminPublic',
    'launchable': false,
    'surfaces': surfaces,
    'dependencies': <Map<String, dynamic>>[
      for (final dependency in dependencies)
        <String, dynamic>{
          'appId': dependency.appId,
          'version': dependency.version,
        },
    ],
    'artifacts': <Map<String, dynamic>>[
      for (final artifact in artifacts) artifact.toJson(),
    ],
  })!;
}

void main() {
  late Directory root;
  late PortableAppInstaller installer;

  setUp(() {
    root = Directory.systemTemp.createTempSync('dobuilder-component-test-');
  });

  tearDown(() {
    if (root.existsSync()) {
      root.deleteSync(recursive: true);
    }
  });

  HostComponentService serviceWith(List<int> bytes) {
    installer = PortableAppInstaller(
      storeRoot: p.join(root.path, 'store'),
      cacheRoot: p.join(root.path, 'cache'),
      fetcher: (_, {onProgress}) async => bytes,
    );
    return HostComponentService(
      installer: installer,
      platform: AppArtifactTargets.windows,
      arch: AppArtifactTargets.x64,
    );
  }

  test('组件定义被识别，未安装时给出体积与状态', () {
    final bytes = _zipBytes(<String, String>{'bin/ffmpeg.exe': 'fake'});
    final definition = _definition('ffmpeg', '7.1.0', <AppArtifact>[
      _artifact(_sha(bytes)),
    ]);
    final service = serviceWith(bytes);

    expect(definition.isComponent, isTrue);
    expect(
      HostComponentService.componentsOf(<AppDefinition>[definition]),
      <AppDefinition>[definition],
    );

    final status = service.status(definition);
    expect(status.supported, isTrue);
    expect(status.installed, isFalse);
    expect(status.executable, isNull);
    expect(status.sizeBytes, 62 * 1024 * 1024);
    expect(status.statusLabel, '未安装');
  });

  test('安装后可定位入口，卸载后回到未安装', () async {
    final bytes = _zipBytes(<String, String>{
      'bin/ffmpeg.exe': 'fake-ffmpeg',
      'LICENSE': 'LGPL-2.1-or-later',
    });
    final definition = _definition('ffmpeg', '7.1.0', <AppArtifact>[
      _artifact(_sha(bytes)),
    ]);
    final service = serviceWith(bytes);

    await service.install(definition);
    final installed = service.status(definition);
    expect(installed.installed, isTrue);
    expect(installed.executable?.readAsStringSync(), 'fake-ffmpeg');
    expect(installed.installDir, isNotNull);

    final removed = await service.uninstall(definition);
    expect(removed, isTrue);
    expect(service.status(definition).installed, isFalse);
  });

  test('入口文件缺失时视为安装不完整', () async {
    final bytes = _zipBytes(<String, String>{'README.md': 'no binary'});
    final definition = _definition('ffmpeg', '7.1.0', <AppArtifact>[
      _artifact(_sha(bytes)),
    ]);
    final service = serviceWith(bytes);

    await service.install(definition);
    final status = service.status(definition);
    expect(status.state, isNotNull);
    expect(status.installed, isFalse);
    expect(status.statusLabel, '安装不完整');
  });

  test('仍有定义声明依赖时默认拒绝卸载，force 后放行', () async {
    final bytes = _zipBytes(<String, String>{'bin/ffmpeg.exe': 'fake'});
    final definition = _definition('ffmpeg', '7.1.0', <AppArtifact>[
      _artifact(_sha(bytes)),
    ]);
    final service = serviceWith(bytes);
    await service.install(definition);

    final dependent = _definition(
      'media_tools',
      '1.0.0',
      const <AppArtifact>[],
      surfaces: const <String>['gui'],
      dependencies: <AppDependency>[
        const AppDependency(appId: 'ffmpeg', version: '7.1.0'),
      ],
    );

    await expectLater(
      service.uninstall(definition, others: <AppDefinition>[dependent]),
      throwsA(isA<PortableAppInstallException>()),
    );
    expect(service.status(definition).installed, isTrue);

    expect(
      await service.uninstall(
        definition,
        others: <AppDefinition>[dependent],
        force: true,
      ),
      isTrue,
    );
  });

  test('没有当前平台产物时不可安装；非组件定义拒绝安装', () async {
    final bytes = _zipBytes(<String, String>{'bin/ffmpeg.exe': 'fake'});
    final definition = _definition('ffmpeg', '7.1.0', <AppArtifact>[
      _artifact(_sha(bytes)),
    ]);
    final service = HostComponentService(
      installer: PortableAppInstaller(
        storeRoot: p.join(root.path, 'store'),
        cacheRoot: p.join(root.path, 'cache'),
      ),
      platform: AppArtifactTargets.macos,
      arch: AppArtifactTargets.arm64,
    );
    expect(service.status(definition).supported, isFalse);
    await expectLater(
      service.install(definition),
      throwsA(isA<PortableAppInstallException>()),
    );

    final app = _definition(
      'note',
      '1.0.0',
      <AppArtifact>[_artifact(_sha(bytes))],
      surfaces: const <String>['gui'],
    );
    expect(app.isComponent, isFalse);
    expect(
      () => serviceWith(bytes).install(app),
      throwsA(isA<PortableAppInstallException>()),
    );
  });
}

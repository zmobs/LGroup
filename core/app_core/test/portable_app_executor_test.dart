import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:dobuilder_app_core/app_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

List<int> _zipWithExecutable() {
  final archive = Archive()..addFile(ArchiveFile.string('bin/app.exe', 'fake'));
  return ZipEncoder().encode(archive);
}

AppDefinition _definition(String sha) => AppDefinition(
  id: 'jdk21',
  version: '21.0.13.1',
  name: 'JDK 21',
  description: '',
  source: AppSource.builtin,
  launchable: true,
  artifacts: <AppArtifact>[
    AppArtifact(
      platform: AppArtifactTargets.windows,
      arch: AppArtifactTargets.x64,
      source: ArtifactSource.external,
      url: 'https://example.test/jdk.zip',
      sha256: sha,
      size: 1,
      format: ArtifactFormat.zip,
      unpackRoot: '',
      executable: 'bin/app.exe',
    ),
  ],
  launch: const AppLaunch(
    environment: <String, String>{'JAVA_HOME': '{self.home}'},
  ),
);

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('dobuilder-portable-exec-');
  });

  tearDown(() {
    if (root.existsSync()) {
      root.deleteSync(recursive: true);
    }
  });

  PortableAppInstaller installerFor(List<int> zip) {
    final bytes = zip;
    return PortableAppInstaller(
      storeRoot: p.join(root.path, 'store'),
      cacheRoot: p.join(root.path, 'cache'),
      fetcher: (_, {onProgress}) async => bytes,
    );
  }

  test('launch 定位安装后的入口并注入定义里的环境变量', () async {
    final zip = _zipWithExecutable();
    final definition = _definition(sha256.convert(zip).toString());
    final installer = installerFor(zip);
    await installer.install(definition);

    String? seenExecutable;
    Map<String, String>? seenEnvironment;
    final executor = PortableAppExecutor(
      environmentResolver: AppEnvironmentResolver(
        AppRegistry(builtin: <AppDefinition>[definition]),
        installer.storeRoot,
      ),
      installer: installer,
      openRunner: (executable, arguments, {environment}) async {
        seenExecutable = executable;
        seenEnvironment = environment;
      },
    );

    final result = await executor.launch(definition);

    expect(result.ok, isTrue);
    expect(seenExecutable, isNotNull);
    expect(p.basename(seenExecutable!), 'app.exe');
    expect(
      seenEnvironment?['JAVA_HOME'],
      installer.installDirOf(definition.id, definition.version),
    );
  });

  test('未安装与未开放启动时返回规范失败', () async {
    final zip = _zipWithExecutable();
    final definition = _definition(sha256.convert(zip).toString());
    final installer = installerFor(zip);
    final executor = PortableAppExecutor(
      environmentResolver: AppEnvironmentResolver(
        AppRegistry(builtin: <AppDefinition>[definition]),
        installer.storeRoot,
      ),
      installer: installer,
      openRunner: (executable, arguments, {environment}) async {},
    );

    final notInstalled = await executor.launch(definition);
    expect(notInstalled.ok, isFalse);
    expect(notInstalled.message, contains('未安装'));

    final notLaunchable = AppDefinition(
      id: definition.id,
      version: definition.version,
      name: definition.name,
      description: '',
      source: AppSource.builtin,
      artifacts: definition.artifacts,
    );
    final blocked = await executor.launch(notLaunchable);
    expect(blocked.ok, isFalse);
    expect(blocked.message, contains('没有开放启动动作'));
  });
}

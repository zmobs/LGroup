import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_core/app_core.dart';
import 'package:dobuilder_app_kit/services/apps/app_catalog_store.dart';
import 'package:dobuilder_app_kit/services/apps/app_launch_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

AppDefinition _definition({bool launchable = true}) => AppDefinition(
  id: 'demo',
  version: '1.0.0',
  name: 'Demo',
  description: '',
  source: AppSource.builtin,
  launchable: launchable,
  artifacts: <AppArtifact>[
    const AppArtifact(
      platform: AppArtifactTargets.any,
      arch: AppArtifactTargets.any,
      sha256: '',
      size: 0,
      format: ArtifactFormat.zip,
      unpackRoot: '',
      executable: 'bin/app.exe',
    ),
  ],
);

void main() {
  late Directory dataDirectory;
  late AppCatalogStore store;

  setUp(() {
    dataDirectory = Directory.systemTemp.createTempSync(
      'dobuilder_app_launch_',
    );
    store = AppCatalogStore(
      dataDirectory: dataDirectory,
      loadSnapshot: () async => '{"apps":[]}',
    );
  });

  tearDown(() {
    store.dispose();
    if (dataDirectory.existsSync()) {
      dataDirectory.deleteSync(recursive: true);
    }
  });

  void markInstalled(AppDefinition definition) {
    final installDir = p.join(
      dataDirectory.path,
      'apps',
      'store',
      definition.id,
      definition.version,
    );
    Directory(p.join(installDir, 'bin')).createSync(recursive: true);
    File(p.join(installDir, 'bin', 'app.exe')).writeAsStringSync('fake');
    File(p.join(installDir, '.dobuilder-install.json')).writeAsStringSync(
      jsonEncode(
        InstallState(
          appId: definition.id,
          version: definition.version,
          installDir: installDir,
        ).toJson(),
      ),
    );
  }

  test('便携已安装的应用走便携执行器', () async {
    final definition = _definition();
    markInstalled(definition);

    String? opened;
    final service = AppLaunchService(
      store: store,
      portableExecutor: store.buildPortableExecutor(
        openRunner: (executable, arguments, {environment}) async {
          opened = executable;
        },
      ),
    );

    final result = await service.open(definition);

    expect(result.ok, isTrue);
    expect(opened, isNotNull);
    expect(p.basename(opened!), 'app.exe');
  });

  test('未开放启动的应用直接返回失败', () async {
    final service = AppLaunchService(store: store);

    final result = await service.open(_definition(launchable: false));

    expect(result.ok, isFalse);
    expect(result.message, contains('没有开放启动动作'));
  });

  test('便携未安装时给出未安装提示', () async {
    final service = AppLaunchService(store: store);

    final result = await service.open(_definition());

    expect(result.ok, isFalse);
    expect(result.message, contains('未安装'));
  });
}

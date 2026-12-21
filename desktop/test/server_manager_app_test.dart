import 'package:dobuilder_app_core/app_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_catalog_fixture.dart';

void main() {
  test('linux_64 平台键可用于检测与调用，但不进入应用页安装标签', () {
    expect(AppPlatforms.wireIdFor(AppPlatforms.linux64), 'linux');
    expect(AppPlatforms.label(AppPlatforms.linux64), contains('Linux'));
    expect(AppPlatforms.shortLabel(AppPlatforms.linux64), 'Linux');
    expect(AppPlatforms.all, isNot(contains(AppPlatforms.linux64)));
  });

  test('server_manager 注册为 Linux 应用并暴露固定 invokes', () {
    final app = AppCatalog.findApp(testCatalog(), 'server_manager');
    expect(app, isNotNull);
    expect(app!.pathCommand, 'server-manager');
    expect(app.launchable, isFalse);
    expect(app.managedInstall, isFalse);
    expect(
      app.platforms[AppPlatforms.linux64]?.detectPaths,
      contains('/usr/local/bin/server-manager'),
    );

    final ids = app.invokes.map((spec) => spec.id).toList();
    expect(ids, contains('server_manager.env'));
    expect(ids, contains('server_manager.apps_list'));
    expect(ids, contains('server_manager.apps_deploy'));
    expect(ids.toSet().length, ids.length);

    final deploy = app.invokeSpec('server_manager.apps_deploy')!;
    expect(deploy.write, isTrue);
    expect(deploy.scriptable, isFalse);
    expect(deploy.argvTemplate, contains('--version'));

    final env = app.invokeSpec('server_manager.env')!;
    expect(env.write, isFalse);
    expect(env.argvTemplate, <String>['env', '--json']);
  });
}

import 'package:lgroup_app_core/app_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_catalog_fixture.dart';

void main() {
  test('linux_64 平台键可用于检测与调用，但不进入应用页安装标签', () {
    expect(AppPlatforms.wireIdFor(AppPlatforms.linux64), 'linux');
    expect(AppPlatforms.label(AppPlatforms.linux64), contains('Linux'));
    expect(AppPlatforms.shortLabel(AppPlatforms.linux64), 'Linux');
    expect(AppPlatforms.all, isNot(contains(AppPlatforms.linux64)));
  });

  test('server_manager 已迁出应用页：不再作为可安装/启动的应用注册', () {
    // 服务器管理现在是一级「服务」分区（ServicesPage + ServicesController），
    // 通过 SSH 在桌面主终端操作，不再出现在应用页。
    final app = AppCatalog.findApp(testCatalog(), 'server_manager');
    expect(app, isNull);
  });
}

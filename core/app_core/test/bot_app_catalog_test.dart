import 'package:dobuilder_app_core/app_core.dart';
import 'package:test/test.dart';

import 'support/catalog_fixture.dart';

AppDefinition _def(String id, AppSource source) => AppDefinition(
  id: id,
  version: '1',
  name: id,
  description: '',
  source: source,
);

void main() {
  final apps = catalogFixture();
  group('BotAppCatalog', () {
    test('默认注册表保留已订阅应用的全部调用规格', () {
      final catalog = BotAppCatalog(apps: apps);
      expect(catalog.apps.map((app) => app.id), apps.map((app) => app.id));
      expect(catalog.specs.map((spec) => spec.id), contains('workbuddy.run'));
      expect(catalog.findApp('workbuddy'), isNotNull);
      expect(catalog.findSpec('workbuddy.run'), isNotNull);
      expect(catalog.supportedPlatforms, contains('windows'));
    });

    test('个人定义遮蔽的 app id 整条排除，内置与公共定义不缩小白名单', () {
      final registry = AppRegistry(
        builtin: <AppDefinition>[_def('jdk21', AppSource.builtin)],
        adminPublic: <AppDefinition>[_def('jadx', AppSource.adminPublic)],
        personal: <AppDefinition>[_def('workbuddy', AppSource.personal)],
      );
      final catalog = BotAppCatalog(apps: apps, registry: registry);

      final visibleIds = catalog.apps.map((app) => app.id).toSet();
      expect(visibleIds, isNot(contains('workbuddy')));
      expect(visibleIds, contains('opencode'));
      expect(catalog.findApp('workbuddy'), isNull);
      expect(catalog.findSpec('workbuddy.run'), isNull);
      expect(
        catalog.specs.map((spec) => spec.id),
        isNot(contains('workbuddy.run')),
      );
      expect(catalog.specs.map((spec) => spec.id), contains('opencode.run'));
      expect(
        catalog.filterVisible(apps).map((app) => app.id),
        isNot(contains('workbuddy')),
      );
    });

    test('个人定义即使带新 app id 也不会凭空获得调用动作', () {
      final registry = AppRegistry(
        personal: <AppDefinition>[_def('private_tool', AppSource.personal)],
      );
      final catalog = BotAppCatalog(apps: apps, registry: registry);
      expect(catalog.findApp('private_tool'), isNull);
      expect(
        catalog.specs.map((spec) => spec.id),
        isNot(contains('private_tool.run')),
      );
    });
  });
}

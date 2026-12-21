import 'package:dobuilder_app_kit/core/nav_sections.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_flow_harness.dart';
import '../support/sidebar_navigation.dart';
import '../support/plugin_source.dart';

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  late MemoryDiaryRepository diaryRepository;

  setUpAll(initAppFlowTestDatabase);

  setUp(() {
    diaryRepository = MemoryDiaryRepository();
  });

  testWidgets('plugin grid shows the cleaner', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);
    await pumpApp(
      tester,
      database,
      diaryRepository,
      // 清理插件已迁到官方市场包，默认不随包分发；这里按已安装状态验证卡片。
      installPlugins: const <String>['$pluginSourceRoot/com.dobuilder.cleaner'],
    );

    await tapSidebarSection(tester, NavSectionId.plugins);

    expect(find.text('C 盘清理'), findsOneWidget);
    expect(find.text('打开'), findsWidgets);
    expect(find.text('大模型问答'), findsNothing);
    // OpenCode 工具已迁入随包分发插件市场，默认不安装，插件页不再常驻卡片。
    expect(find.text('OpenCode 工具'), findsNothing);
    expect(find.text('OpenCode 额度'), findsNothing);
    // 运行日志、关于与大模型请求已收进设置页，不再作为插件卡片。
    expect(find.text('运行日志'), findsNothing);
    expect(find.text('关于'), findsNothing);
    expect(find.text('大模型请求'), findsNothing);
  });
}

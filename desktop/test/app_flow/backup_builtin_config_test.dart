import 'package:dobuilder_app_kit/core/nav_sections.dart';
import 'package:dobuilder_app_kit/services/backup/backup_provider_config.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_flow_harness.dart';
import '../support/sidebar_navigation.dart';

void main() {
  late MemoryDiaryRepository diaryRepository;

  setUpAll(initAppFlowTestDatabase);

  setUp(() {
    diaryRepository = MemoryDiaryRepository();
  });

  testWidgets('backup page uses the bundled provider config', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);
    await pumpApp(
      tester,
      database,
      diaryRepository,
      builtInConfig: const BackupProviderConfig(
        type: 'baidu',
        appKey: 'app-key',
        appSecret: 'app-secret',
        appName: 'BuiltInApp',
      ),
    );

    await tapSidebarSection(tester, NavSectionId.backup);

    expect(find.text('应用信息'), findsOneWidget);
    expect(find.text('AppKey'), findsNothing);
    expect(find.text('连接百度网盘'), findsOneWidget);

    await tester.ensureVisible(find.text('应用信息'));
    await pumpFrames(tester);
    await tester.tap(find.text('应用信息'));
    await pumpFrames(tester);

    expect(find.text('BuiltInApp'), findsWidgets);
    expect(find.text('远端目录'), findsOneWidget);
  });
}

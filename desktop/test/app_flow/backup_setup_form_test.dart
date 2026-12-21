import 'package:dobuilder_app_kit/core/nav_sections.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_flow_harness.dart';
import '../support/sidebar_navigation.dart';

void main() {
  late MemoryDiaryRepository diaryRepository;

  setUpAll(initAppFlowTestDatabase);

  setUp(() {
    diaryRepository = MemoryDiaryRepository();
  });

  testWidgets('backup page shows the Baidu setup form', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);
    await pumpApp(tester, database, diaryRepository);

    await tapSidebarSection(tester, NavSectionId.backup);

    expect(find.text('备份内容'), findsOneWidget);
    expect(find.text('备份位置'), findsOneWidget);
    expect(find.text('收起应用信息'), findsOneWidget);
    expect(find.text('AppKey'), findsOneWidget);
    expect(find.text('连接百度网盘'), findsOneWidget);
  });
}

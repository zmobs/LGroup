import 'package:dobuilder_app_kit/core/nav_sections.dart';
import 'package:do_builder/screens/apps_page.dart';
import 'package:do_builder/screens/projects_page.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_flow_harness.dart';
import '../support/sidebar_navigation.dart';

void main() {
  late MemoryDiaryRepository diaryRepository;

  setUpAll(initAppFlowTestDatabase);

  setUp(() {
    diaryRepository = MemoryDiaryRepository();
  });

  testWidgets('未访问的分区不挂载，首次点击后才创建页面', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);
    await pumpApp(tester, database, diaryRepository);

    // 启动时只挂日记页：工程页会起 Git 扫描，应用页会探测本机安装。
    expect(find.byType(ProjectsPage), findsNothing);
    expect(find.byType(AppsPage), findsNothing);

    await tapSidebarSection(tester, NavSectionId.projects);
    expect(find.byType(ProjectsPage), findsOneWidget);
    // 其它未访问分区仍然不挂载。
    expect(find.byType(AppsPage), findsNothing);

    await tapSidebarSection(tester, NavSectionId.apps);
    expect(find.byType(AppsPage), findsOneWidget);
    // 已访问的页面保持挂载（返回工程页时状态不丢）；切走后它在 IndexedStack
    // 里是 offstage，默认 finder 会跳过，所以这里显式包含 offstage。
    expect(find.byType(ProjectsPage, skipOffstage: false), findsOneWidget);
  });
}

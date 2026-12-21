import 'package:dobuilder_app_kit/core/nav_sections.dart';
import 'package:dobuilder_app_kit/data/password_repository.dart';
import 'package:dobuilder_app_kit/models/password_entry.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_flow_harness.dart';
import '../support/sidebar_navigation.dart';

void main() {
  late MemoryDiaryRepository diaryRepository;

  setUpAll(initAppFlowTestDatabase);

  setUp(() {
    diaryRepository = MemoryDiaryRepository();
  });

  testWidgets('groups password accounts under the same service name', (
    tester,
  ) async {
    final database = await openAppDatabase();
    addTearDown(database.close);
    final repository = PasswordRepository(database);
    final now = DateTime(2026, 1, 1, 9, 30);
    await repository.insert(
      PasswordEntry(
        title: 'GitHub',
        username: 'octocat',
        password: 'one',
        notes: '',
        createdAt: now,
        updatedAt: now,
      ),
    );
    await repository.insert(
      PasswordEntry(
        title: 'GitHub',
        username: 'work-account',
        password: 'two',
        notes: '',
        createdAt: now,
        updatedAt: now.add(const Duration(minutes: 1)),
      ),
    );
    await repository.insert(
      PasswordEntry(
        title: 'Google',
        username: 'me@example.com',
        password: 'three',
        notes: '',
        createdAt: now,
        updatedAt: now,
      ),
    );

    await pumpApp(tester, database, diaryRepository);
    await tapSidebarSection(tester, NavSectionId.vault);

    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Google'), findsOneWidget);
    // 混合列表里每行都带类型标签，账号数跟在标签后面。
    expect(find.textContaining('2 个账号'), findsOneWidget);
    expect(find.textContaining('1 个账号'), findsOneWidget);

    // 分组默认收起，展开后才列出组内账号。
    expect(find.text('octocat'), findsNothing);
    await tester.tap(find.text('GitHub'));
    await pumpFrames(tester);
    expect(find.text('octocat'), findsOneWidget);
    expect(find.text('work-account'), findsOneWidget);
  });
}

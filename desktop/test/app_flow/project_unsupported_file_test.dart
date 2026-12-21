import 'dart:io';

import 'package:dobuilder_app_kit/core/nav_sections.dart';
import 'package:dobuilder_app_kit/data/project_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../support/app_flow_harness.dart';
import '../support/sidebar_navigation.dart';

void main() {
  late MemoryDiaryRepository diaryRepository;

  setUpAll(initAppFlowTestDatabase);

  setUp(() {
    diaryRepository = MemoryDiaryRepository();
  });

  testWidgets('opening a binary file only reports the unsupported format', (
    tester,
  ) async {
    final database = await openAppDatabase();
    addTearDown(database.close);

    late Directory projectDirectory;
    late ProjectRepository projectRepository;
    await tester.runAsync(() async {
      projectDirectory = await Directory.systemTemp.createTemp(
        'do_builder_unsupported_',
      );
      await File(p.join(projectDirectory.path, 'archive.zip'))
          .writeAsBytes([0x50, 0x4B, 0x03, 0x04, 0, 0]);
      projectRepository = ProjectRepository(
        Directory(p.join(projectDirectory.path, 'data')),
      );
      await projectRepository.touch(projectDirectory.path);
    });
    addTearDown(() async {
      if (await projectDirectory.exists()) {
        await projectDirectory.delete(recursive: true);
      }
    });

    await pumpApp(
      tester,
      database,
      diaryRepository,
      projectRepository: projectRepository,
    );

    await tapSidebarSection(tester, NavSectionId.projects);
    await pumpUntil(tester, find.text(p.basename(projectDirectory.path)));
    await tester.tap(find.text(p.basename(projectDirectory.path)));
    await pumpUntil(tester, find.byTooltip('返回工程列表'));
    await pumpUntil(tester, find.text('archive.zip'));

    await tester.tap(find.text('archive.zip'));
    // 探测文件头是真实 IO，需要在 runAsync 中让假异步时钟推进。
    await pumpUntil(tester, find.text('该格式暂不支持打开：archive.zip'));

    expect(find.text('该格式暂不支持打开：archive.zip'), findsOneWidget);
    expect(find.text('该文件无法打开'), findsNothing);
    expect(find.text('问大模型'), findsNothing);
  });
}

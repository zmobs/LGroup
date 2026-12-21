import 'dart:io';

import 'package:dobuilder_app_kit/core/nav_sections.dart';
import 'package:dobuilder_app_kit/data/project_repository.dart';
import 'package:dobuilder_app_kit/widgets/code_editor.dart';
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

  testWidgets('offers to open an unknown text file as text', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);

    late Directory projectDirectory;
    late ProjectRepository projectRepository;
    await tester.runAsync(() async {
      projectDirectory = await Directory.systemTemp.createTemp(
        'do_builder_unknown_text_',
      );
      await File(p.join(projectDirectory.path, 'manual.pub'))
          .writeAsString('name: demo\nversion: 1.0\n');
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
    await pumpUntil(tester, find.text('manual.pub'));

    await tester.tap(find.text('manual.pub'));
    await pumpUntil(tester, find.text('无法识别的文件类型'));
    expect(find.text('以文本打开'), findsOneWidget);
    expect(find.textContaining('默认以文本打开此类文件'), findsOneWidget);

    await tester.tap(find.text('以文本打开'));
    await pumpUntil(tester, find.byType(CodeEditor));
    expect(find.text('无法识别的文件类型'), findsNothing);
    final editor = tester.widget<CodeEditor>(find.byType(CodeEditor).first);
    expect(editor.controller.text, contains('name: demo'));
  });
}

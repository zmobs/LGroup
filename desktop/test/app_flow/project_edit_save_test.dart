import 'dart:io';

import 'package:dobuilder_app_kit/core/nav_sections.dart';
import 'package:dobuilder_app_kit/data/project_repository.dart';
import 'package:flutter/material.dart';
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

  testWidgets('opens a recent project and saves an edited text file', (
    tester,
  ) async {
    final database = await openAppDatabase();
    addTearDown(database.close);

    late Directory projectDirectory;
    late File notes;
    late ProjectRepository projectRepository;
    await tester.runAsync(() async {
      projectDirectory = await Directory.systemTemp.createTemp(
        'do_builder_project_flow_',
      );
      notes = File(p.join(projectDirectory.path, 'notes.md'));
      await notes.writeAsString('# Notes');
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
    await pumpUntil(tester, find.text('notes.md'));

    await tester.tap(find.text('notes.md'));
    await pumpUntil(tester, find.byType(TextField));

    final editor = tester.widget<TextField>(find.byType(TextField).first);
    expect(editor.controller?.text, '# Notes');

    await tester.enterText(find.byType(TextField).first, '# Updated');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '保存'));

    var saved = '';
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
      saved = await tester.runAsync(notes.readAsString) ?? '';
      if (saved == '# Updated') {
        break;
      }
    }
    expect(saved, '# Updated');
  });
}

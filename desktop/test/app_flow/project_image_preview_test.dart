import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/core/nav_sections.dart';
import 'package:dobuilder_app_kit/data/project_repository.dart';
import 'package:flutter/widgets.dart';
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

  testWidgets('previews images inside a project', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);

    late Directory projectDirectory;
    late ProjectRepository projectRepository;
    await tester.runAsync(() async {
      projectDirectory = await Directory.systemTemp.createTemp(
        'do_builder_image_',
      );
      await File(p.join(projectDirectory.path, 'pixel.png')).writeAsBytes(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
          '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
        ),
      );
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
    await pumpUntil(tester, find.text('pixel.png'));

    await tester.tap(find.text('pixel.png'));
    await pumpUntil(tester, find.byType(Image));

    expect(find.byType(Image), findsOneWidget);
    expect(find.textContaining('图片 ·'), findsOneWidget);
  });
}

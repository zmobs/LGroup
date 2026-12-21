import 'dart:io';

import 'package:do_builder/screens/backup_page.dart';
import 'package:dobuilder_app_kit/services/backup/backup_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  testWidgets('lists the diary entries included in the backup', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late Directory directory;
    late BackupService service;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_backup_page_',
      );
      await File(p.join(directory.path, 'diary', '2026-10-28.md'))
          .create(recursive: true);
      await File(p.join(directory.path, 'diary', '2026-10-29.md'))
          .writeAsString('# 今天\n\n内容');
      service = BackupService(
        dataDirectory: directory,
        masterPassword: 'test-password',
      );
      await service.initialize();
      await service.refreshPending();
    });
    addTearDown(() async {
      service.dispose();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: BackupPage(service: service)),
      ),
    );
    await tester.pump();

    expect(find.textContaining('共 2 个文件'), findsOneWidget);
    expect(find.text('备份未启用'), findsOneWidget);
    expect(find.text('查看 2 篇日记明细'), findsOneWidget);

    await tester.tap(find.text('查看 2 篇日记明细'));
    await tester.pumpAndSettle();

    expect(find.text('日记明细（2 篇）'), findsOneWidget);
    expect(find.textContaining('2026 年 10 月 29 日'), findsOneWidget);
    expect(find.textContaining('2026 年 10 月 28 日'), findsOneWidget);
    expect(find.textContaining('空文件'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
  });

  testWidgets('lists local directories as backup destinations', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late Directory directory;
    late Directory localRoot;
    late BackupService service;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_backup_page_local_',
      );
      localRoot = await Directory.systemTemp.createTemp(
        'do_builder_backup_target_',
      );
      await File(p.join(directory.path, 'diary', '2026-10-29.md'))
          .create(recursive: true);
      service = BackupService(
        dataDirectory: directory,
        masterPassword: 'test-password',
      );
      await service.initialize();
      await service.addLocalTarget(localRoot.path);
      await service.refreshPending();
    });
    addTearDown(() async {
      service.dispose();
      for (final item in [directory, localRoot]) {
        if (await item.exists()) {
          await item.delete(recursive: true);
        }
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: BackupPage(service: service)),
      ),
    );
    await tester.pump();

    expect(find.textContaining('共 1 个文件'), findsOneWidget);
    expect(find.text('备份未启用'), findsNothing);
    expect(find.text('已添加 1 个本地目录'), findsOneWidget);
    expect(find.text('添加本地目录'), findsOneWidget);
    expect(find.textContaining('本地目录 ·'), findsWidgets);
    expect(find.textContaining(localRoot.path), findsWidgets);
  });

  testWidgets('backup page can switch to the trash view', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late Directory directory;
    late BackupService service;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_backup_trash_',
      );
      service = BackupService(
        dataDirectory: directory,
        masterPassword: 'test-password',
      );
      await service.initialize();
    });
    addTearDown(() async {
      service.dispose();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: BackupPage(service: service)),
      ),
    );
    await tester.pump();

    // 默认是备份视图，页头提供进入回收站的按钮入口。
    expect(find.text('回收站'), findsOneWidget);

    await tester.tap(find.text('回收站'));
    await tester.pump();
    await tester.pump();

    // 切到回收站：入口变「返回备份」，未启用目的地时给出引导文案。
    expect(find.text('返回备份'), findsOneWidget);
    expect(find.textContaining('请先在「备份」中启用'), findsOneWidget);

    await tester.tap(find.text('返回备份'));
    await tester.pump();
    expect(find.text('回收站'), findsOneWidget);
  });
}

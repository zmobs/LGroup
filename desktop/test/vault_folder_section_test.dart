import 'dart:io';

import 'package:lgroup_app_kit/data/app_paths.dart';
import 'package:lgroup_app_kit/services/vault/vault_folder_service.dart';
import 'package:lgroup_app_kit/widgets/vault_folder_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  testWidgets('默认加密、手动进入明文后显示倒计时并收口', (tester) async {
    late Directory root;
    late Directory source;
    late VaultFolderService service;
    late String folderId;
    late String workspaceFile;

    // testWidgets 跑在受控异步环境里，真实文件 IO 必须放在测试体外完成。
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('dobuilder_vault_ui_');
      source = await Directory.systemTemp.createTemp(
        'dobuilder_vault_ui_source_',
      );
      await File(p.join(source.path, 'config.yaml')).writeAsString('version-1');
      service = VaultFolderService(
        paths: AppPaths(dataDirectory: root),
        masterPassword: 'master-password',
        pollInterval: const Duration(days: 1),
      );
      final folder = await service.importDirectory(
        source.path,
        name: 'servers',
      );
      folderId = folder.id;
    });

    addTearDown(() async {
      await service.shutdown();
      service.dispose();
      for (final directory in [root, source]) {
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: VaultFolderSection(service: service),
          ),
        ),
      ),
    );

    // 默认是加密态：只给出「进入明文」入口，不提供打开目录 / 复制路径。
    expect(find.textContaining('进入明文（'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '打开目录'), findsNothing);
    expect(find.widgetWithText(TextButton, '复制路径'), findsNothing);
    expect(service.isMountedFolder(folderId), isFalse);

    // 手动进入明文后：倒计时、别名路径与常用操作出现。
    await tester.runAsync(() async {
      await service.mountFolder(folderId);
      workspaceFile = p.join(service.pathFor(folderId), 'config.yaml');
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('明文剩余'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '续期'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '打开目录'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '复制路径'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '立即加密'), findsOneWidget);
    expect(find.textContaining('进入明文（'), findsNothing);

    // 低频的恢复与破坏性的移除不再是常驻按钮。
    expect(find.widgetWithText(TextButton, '恢复上一版'), findsNothing);
    expect(find.widgetWithText(TextButton, '移除'), findsNothing);

    // 还没有上一版时，菜单里只有重命名与移除入口。
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    expect(find.text('重命名…'), findsOneWidget);
    expect(find.text('移除文件夹凭据…'), findsOneWidget);
    expect(find.text('恢复上一版…'), findsNothing);

    // 重命名弹窗带出当前名称；取消不改动。
    await tester.tap(find.text('重命名…'));
    await tester.pumpAndSettle();
    expect(find.text('重命名文件夹凭据'), findsOneWidget);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, 'servers');
    expect(
      field.controller!.selection,
      const TextSelection(baseOffset: 0, extentOffset: 7),
      reason: '打开弹窗时全选旧名称，直接输入即可替换',
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(service.folders.single.name, 'servers');
    // 移除是破坏性操作：必须先经过确认框，默认不能直接执行。
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除文件夹凭据…'));
    await tester.pumpAndSettle();
    expect(find.text('移除文件夹凭据？'), findsOneWidget);
    expect(find.textContaining('本地无法撤销'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(service.folders.map((folder) => folder.id), contains(folderId));

    // 产生上一版之后，恢复入口才出现在菜单里。
    await tester.runAsync(() async {
      await File(workspaceFile).writeAsString('version-2');
      await service.flushAll();
    });
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    expect(find.text('恢复上一版…'), findsOneWidget);

    // 恢复是可回退的单步操作：先弹出选择框，列出可恢复的文件。
    await tester.tap(find.text('恢复上一版…'));
    await tester.pumpAndSettle();
    expect(find.text('恢复上一版'), findsOneWidget);
    expect(find.text('config.yaml'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    // 立即加密后回到加密态：倒计时与工作目录操作消失，重新给出「进入明文」。
    await tester.runAsync(() => service.lockFolder(folderId));
    await tester.pumpAndSettle();
    expect(service.isMountedFolder(folderId), isFalse);
    expect(find.textContaining('明文剩余'), findsNothing);
    expect(find.widgetWithText(TextButton, '立即加密'), findsNothing);
    expect(find.textContaining('进入明文（'), findsOneWidget);
  });
}

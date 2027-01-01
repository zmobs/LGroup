import 'dart:io';

import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/data/app_database.dart';
import 'package:lgroup_app_kit/data/app_paths.dart';
import 'package:lgroup_app_kit/data/password_repository.dart';
import 'package:lgroup_app_kit/models/password_entry.dart';
import 'package:lgroup/screens/assets_page.dart';
import 'package:lgroup_app_kit/services/vault/vault_folder_service.dart';
import 'package:lgroup_app_kit/widgets/vault_folder_tile.dart';
import 'package:lgroup_app_kit/widgets/vault_mixed_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 保险箱页的页面级测试。
///
/// 用真实的密码仓库与真实的托管文件夹服务跑，验证混合列表、类型筛选、
/// 跨类搜索与「改名不动路径」在真实数据下都成立。
void main() {
  late Directory root;
  late Directory source;
  late Database database;
  late PasswordRepository repository;
  late VaultFolderService folderService;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('do_builder_assets_page_');
    source = await Directory.systemTemp.createTemp('do_builder_assets_src_');
    await File(p.join(source.path, 'config.yaml')).writeAsString('version-1');
    database = await databaseFactory.openDatabase(inMemoryDatabasePath);
    await AppDatabase.createSchema(database);
    repository = PasswordRepository(database);
    folderService = VaultFolderService(
      paths: AppPaths(dataDirectory: root),
      masterPassword: 'master-password',
      pollInterval: const Duration(days: 1),
    );
  });

  tearDown(() async {
    await folderService.shutdown();
    folderService.dispose();
    await database.close();
    for (final directory in [root, source]) {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    }
  });

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: AssetsPage(
            repository: repository,
            vaultFolderService: folderService,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('文件夹与密码凭据出现在同一个列表里', (tester) async {
    await tester.runAsync(() async {
      await folderService.importDirectory(source.path, name: '生产服务器');
      await repository.insert(
        PasswordEntry(
          title: 'GitHub',
          username: 'octocat',
          password: 'secret',
          notes: '',
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 2),
        ),
      );
    });
    await pumpPage(tester);

    // 两种依据在同一个滚动列表里，各自带类型标签。
    expect(find.text('生产服务器'), findsOneWidget);
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.textContaining('文件夹凭据'), findsWidgets);
    expect(find.textContaining('密码凭据'), findsWidgets);
  });

  testWidgets('类型筛选器可以只看其中一种', (tester) async {
    await tester.runAsync(() async {
      await folderService.importDirectory(source.path, name: '生产服务器');
      await repository.insert(
        PasswordEntry(
          title: 'GitHub',
          username: 'octocat',
          password: 'secret',
          notes: '',
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 2),
        ),
      );
    });
    await pumpPage(tester);

    await tester.tap(find.widgetWithText(ChoiceChip, '文件夹凭据'));
    await tester.pumpAndSettle();
    expect(find.text('生产服务器'), findsOneWidget);
    expect(find.text('GitHub'), findsNothing);

    await tester.tap(find.widgetWithText(ChoiceChip, '密码凭据'));
    await tester.pumpAndSettle();
    expect(find.text('生产服务器'), findsNothing);
    expect(find.text('GitHub'), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, '全部'));
    await tester.pumpAndSettle();
    expect(find.text('生产服务器'), findsOneWidget);
    expect(find.text('GitHub'), findsOneWidget);
  });

  testWidgets('搜索框同时作用于两类依据', (tester) async {
    await tester.runAsync(() async {
      await folderService.importDirectory(source.path, name: '生产服务器');
      await repository.insert(
        PasswordEntry(
          title: 'GitHub',
          username: 'octocat',
          password: 'secret',
          notes: '',
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 2),
        ),
      );
    });
    await pumpPage(tester);

    // 按文件夹显示名搜。
    await tester.enterText(find.byType(TextField).first, '生产');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('生产服务器'), findsOneWidget);
    expect(find.text('GitHub'), findsNothing);

    // 按密码的服务名搜。
    await tester.enterText(find.byType(TextField).first, 'Git');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('生产服务器'), findsNothing);
  });

  testWidgets('服务层改名后页面跟着刷新，且稳定路径不变', (tester) async {
    late String folderId;
    late String aliasBefore;
    await tester.runAsync(() async {
      final folder = await folderService.importDirectory(
        source.path,
        name: 'servers',
      );
      folderId = folder.id;
      await folderService.mountFolder(folder.id);
      aliasBefore = folderService.aliasPathFor(folder.id)!;
    });
    await pumpPage(tester);
    expect(find.text('servers'), findsOneWidget);

    // 改名要写密文 manifest，是真实 IO：必须在 runAsync 里等它落盘。
    await tester.runAsync(() async {
      await folderService.renameFolder(folderId, '生产服务器');
    });
    await tester.pumpAndSettle();

    // 页面监听了服务层的变更通知：显示名变了，列表要跟着变。
    expect(find.text('生产服务器'), findsOneWidget);
    expect(find.text('servers'), findsNothing);
    // 路径仍是导入时定下的那个：agent 手里的旧路径继续有效。
    expect(folderService.aliasPathFor(folderId), aliasBefore);
    expect(p.basename(aliasBefore), 'servers');
  });

  testWidgets('新建入口菜单里两种依据都在', (tester) async {
    await pumpPage(tester);

    await tester.tap(find.text('新建凭据'));
    await tester.pumpAndSettle();
    expect(find.text('新建密码凭据'), findsOneWidget);
    expect(find.text('导入文件夹凭据'), findsOneWidget);
  });

  testWidgets('空列表给出空态与新建入口', (tester) async {
    await pumpPage(tester);

    expect(find.text('还没有任何凭据'), findsOneWidget);
    expect(find.text('新建账号'), findsOneWidget);
    expect(find.byType(ChoiceChip), findsNWidgets(3));
    expect(
      find.byType(TextField).first,
      findsOneWidget,
      reason: '顶部只有一个搜索框，两类依据共用',
    );
  });

  testWidgets('新建分组入口可创建空分组并持久保存', (tester) async {
    await pumpPage(tester);

    await tester.tap(find.text('新建分组'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '工作');
    await tester.tap(find.text('创建'));
    await tester.pumpAndSettle();

    // 数据库写入是真实 IO，等它落地后再检查列表与仓库。
    for (var i = 0; i < 10 && find.text('工作').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(find.text('工作'), findsOneWidget);
    expect(find.text('空分组'), findsOneWidget);
    expect(await repository.groupNames(), ['工作']);
  });

  testWidgets('文件夹凭据保持通栏，密码凭据一行两张', (tester) async {
    await tester.runAsync(() async {
      await folderService.importDirectory(source.path, name: '生产服务器');
      for (final title in ['GitHub', 'Google']) {
        await repository.insert(
          PasswordEntry(
            title: title,
            username: 'octocat',
            password: 'secret',
            notes: '',
            createdAt: DateTime(2026, 1, 1),
            updatedAt: DateTime(2026, 1, 2),
          ),
        );
      }
    });
    await pumpPage(tester);

    final contentWidth = tester.getSize(find.byType(VaultMixedList)).width;
    expect(
      tester.getRect(find.byType(VaultFolderTile)).width,
      closeTo(contentWidth, 2),
    );

    final github = tester.getRect(
      find.byKey(const ValueKey('vault-service-card--GitHub')),
    );
    final google = tester.getRect(
      find.byKey(const ValueKey('vault-service-card--Google')),
    );
    expect(github.top, closeTo(google.top, 1));
    expect(github.width, closeTo((contentWidth - 12) / 2, 2));
  });
}

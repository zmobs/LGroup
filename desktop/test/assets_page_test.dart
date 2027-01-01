import 'dart:io';

import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/data/app_database.dart';
import 'package:lgroup_app_kit/data/app_paths.dart';
import 'package:lgroup_app_kit/data/password_repository.dart';
import 'package:lgroup_app_kit/models/password_entry.dart';
import 'package:lgroup/screens/assets_page.dart';
import 'package:lgroup_app_kit/services/vault/vault_folder_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 保险箱页的页面级测试。
///
/// 用真实的密码仓库与真实的托管文件夹服务跑，验证：文件夹凭据作为账号上的
/// 挂载选项展示（不再是独立行）、搜索只走账号字段、改名与倒计时随服务刷新。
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

  testWidgets('挂载文件夹的账号凭据显示在同一列表里', (tester) async {
    late String folderId;
    await tester.runAsync(() async {
      final folder = await folderService.importDirectory(
        source.path,
        name: '生产服务器',
      );
      folderId = folder.id;
      await repository.insert(
        PasswordEntry(
          title: 'GitHub',
          username: 'octocat',
          password: 'secret',
          notes: '',
          options: [PasswordOption.folder(folderId)],
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 2),
        ),
      );
    });
    await pumpPage(tester);

    // 卡片标题在收起态就能看出挂载了文件夹凭据。
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.textContaining('密码凭据'), findsOneWidget);
    expect(find.textContaining('含文件夹凭据'), findsOneWidget);

    // 展开账号后看到文件夹名称与加密态。
    await tester.tap(find.text('GitHub'));
    await tester.pumpAndSettle();
    expect(find.text('octocat'), findsOneWidget);
    expect(find.text('生产服务器'), findsOneWidget);
    expect(find.text('已加密'), findsOneWidget);
  });

  testWidgets('搜索只走账号凭据字段，不单独搜文件夹名', (tester) async {
    await tester.runAsync(() async {
      final folder = await folderService.importDirectory(
        source.path,
        name: '生产服务器',
      );
      await repository.insert(
        PasswordEntry(
          title: 'GitHub',
          username: 'octocat',
          password: 'secret',
          notes: '',
          options: [PasswordOption.folder(folder.id)],
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 2),
        ),
      );
    });
    await pumpPage(tester);

    // 文件夹名不在账号字段里，按文件夹名搜不到（文件夹不单独被搜索）。
    await tester.enterText(find.byType(TextField).first, '生产');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('GitHub'), findsNothing);
    expect(find.text('没有匹配的结果'), findsOneWidget);

    // 按账号凭据字段搜才命中。
    await tester.enterText(find.byType(TextField).first, 'Git');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('GitHub'), findsOneWidget);
  });

  testWidgets('文件夹改名后页面跟着刷新，且稳定路径不变', (tester) async {
    late String folderId;
    late String aliasBefore;
    await tester.runAsync(() async {
      final folder = await folderService.importDirectory(
        source.path,
        name: 'servers',
      );
      folderId = folder.id;
      await repository.insert(
        PasswordEntry(
          title: 'Linux',
          username: 'root',
          password: '',
          notes: '',
          options: [PasswordOption.folder(folderId)],
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 2),
        ),
      );
      await folderService.mountFolder(folderId);
      aliasBefore = folderService.aliasPathFor(folderId)!;
    });
    await pumpPage(tester);
    expect(find.text('Linux'), findsOneWidget);

    await tester.tap(find.text('Linux'));
    await tester.pumpAndSettle();
    expect(find.text('servers'), findsOneWidget);

    // 改名要写密文 manifest，是真实 IO：必须在 runAsync 里等它落盘。
    await tester.runAsync(() async {
      await folderService.renameFolder(folderId, '生产服务器');
    });
    await tester.pumpAndSettle();

    // 页面监听了服务层的变更通知：文件夹显示名变了，账号行要跟着变。
    expect(find.text('生产服务器'), findsOneWidget);
    expect(find.text('servers'), findsNothing);
    // 路径仍是导入时定下的那个：agent 手里的旧路径继续有效。
    expect(folderService.aliasPathFor(folderId), aliasBefore);
    expect(p.basename(aliasBefore), 'servers');
  });

  testWidgets('挂载文件夹的账号卡片显示明文倒计时', (tester) async {
    await tester.runAsync(() async {
      final folder = await folderService.importDirectory(
        source.path,
        name: '生产服务器',
      );
      await folderService.mountFolder(folder.id);
      await repository.insert(
        PasswordEntry(
          title: 'GitHub',
          username: 'octocat',
          password: 'secret',
          notes: '',
          options: [PasswordOption.folder(folder.id)],
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 2),
        ),
      );
    });
    await pumpPage(tester);

    // 收起态卡片标题上就有倒计时。
    expect(find.textContaining('明文剩余'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '续期'), findsNothing);
    await tester.tap(find.text('GitHub'));
    await tester.pumpAndSettle();
    expect(find.textContaining('明文剩余'), findsNWidgets(2));
    expect(find.widgetWithText(TextButton, '续期'), findsOneWidget);
  });

  testWidgets('新建入口直接进入新建账号页，没有独立文件夹入口', (tester) async {
    await pumpPage(tester);

    await tester.tap(find.text('新建凭据'));
    await tester.pumpAndSettle();
    expect(find.text('新建密码'), findsOneWidget);
    // 文件夹凭据作为账号的自定义选项，在详情页里添加。
    expect(find.text('添加文件夹'), findsOneWidget);
    expect(find.textContaining('导入文件夹凭据'), findsNothing);
  });

  testWidgets('空列表给出空态与新建入口', (tester) async {
    await pumpPage(tester);

    expect(find.text('还没有任何凭据'), findsOneWidget);
    expect(find.text('新建账号'), findsOneWidget);
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.byType(TextField).first, findsOneWidget, reason: '顶部只有一个搜索框');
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
}

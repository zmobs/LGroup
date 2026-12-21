/// 整机 `HomeShell` 流程测试的公共脚手架。
///
/// 这些用例原先都写在 `test/app_flow_test.dart` 里，同一个 isolate 内从第 2 个
/// 用例起，`pumpApp` 的 `runAsync` + `pump` 交替轮询就再也不被恢复（CPU 空闲、
/// 帧其实已经画完），详见 `doc/optimization-backlog.md` §5.1.1。
///
/// 现在拆成「一个文件一个用例」：`flutter test` 会为每个测试文件起独立 isolate，
/// 用例之间不再共享进程级状态，本机与 CI 都能稳定通过。注意这是止血，不是根因
/// 修复——把多个用例重新塞回同一个文件前，先回去看那段调查。
///
/// 新增同类用例时的写法：新建一个 `test/app_flow/*_test.dart`，`main` 里写
/// `setUpAll(initAppFlowTestDatabase)`、`setUp` 建 [MemoryDiaryRepository]，
/// 然后在用例里 `await pumpApp(tester, database, diaryRepository)`。
library;

import 'dart:io';

import 'package:dobuilder_app_kit/composition/app_scope.dart';
import 'package:dobuilder_app_kit/core/theme.dart';
import 'package:dobuilder_app_kit/data/app_config.dart';
import 'package:dobuilder_app_kit/data/app_database.dart';
import 'package:dobuilder_app_kit/data/diary_pages.dart';
import 'package:dobuilder_app_kit/data/diary_repository.dart';
import 'package:dobuilder_app_kit/data/password_repository.dart';
import 'package:dobuilder_app_kit/data/project_repository.dart';
import 'package:do_builder/screens/home_shell.dart';
import 'package:dobuilder_app_kit/services/backup/backup_provider_config.dart';
import 'package:dobuilder_app_kit/services/backup/backup_service.dart';
import 'package:dobuilder_app_kit/services/git_status_service.dart';
import 'package:dobuilder_app_kit/services/library_service.dart';
import 'package:dobuilder_app_kit/services/music_library_service.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'temp_dir.dart';

/// 初始化 sqflite（`setUpAll` 里调用）。
void initAppFlowTestDatabase() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
}

/// 内存日记仓库：日记页只碰内存，不碰真实数据目录。
class MemoryDiaryRepository extends DiaryRepository {
  MemoryDiaryRepository() : super(Directory.systemTemp);

  final Map<String, String> entries = {};

  @override
  Future<String> contentFor(String dateKey) async => entries[dateKey] ?? '';

  @override
  Future<void> save(String dateKey, String content) async {
    _store(dateKey, content);
  }

  /// 日记页按页模型保存；测试同样只记内存，避免写真实数据目录。
  @override
  Future<void> saveDay(String dateKey, DiaryDay day) async {
    _store(dateKey, DiaryPages.join(day.pages));
  }

  void _store(String dateKey, String content) {
    if (content.trim().isEmpty) {
      entries.remove(dateKey);
    } else {
      entries[dateKey] = content;
    }
  }

  @override
  Future<Set<String>> entryDates() async => entries.keys.toSet();

  @override
  Future<void> migrateFromDatabase(Database db) async {}

  @override
  Future<int> migrateToDirectoryLayout() async => 0;
}

/// 不真正执行 git 的 runner，避免测试机上有 git 时行为漂移。
class DisabledGitRunner implements GitProcessRunner {
  const DisabledGitRunner();

  @override
  Future<GitProcessResult> run(
    List<String> arguments, {
    String? workingDirectory,
    Duration timeout = const Duration(seconds: 10),
    Map<String, String>? environment,
    void Function(String chunk)? onOutput,
  }) async {
    return const GitProcessResult(exitCode: 1, stdout: '', stderr: 'disabled');
  }
}

Future<Database> openAppDatabase() async {
  final database = await databaseFactory.openDatabase(inMemoryDatabasePath);
  await AppDatabase.createSchema(database);
  return database;
}

/// 固定推进若干帧。
///
/// `HomeShell` 用 `IndexedStack` 保活全部分区，首页仪表盘上的座右铭 / 额度 /
/// 时段卡片带常驻定时器：只要开发机配置了这些插件，`pumpAndSettle` 在任何分区
/// 都等不到静止（CI 的干净配置反而不受影响）。与
/// `test/support/sidebar_navigation.dart` 里的 `_pumpFrames` 保持同一口径。
Future<void> pumpFrames(WidgetTester tester, {int frames = 12}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// 按提示文案定位输入框。
Finder fieldByHint(String hint) => find.widgetWithText(TextField, hint);

/// 按前缀图标定位输入框（用于提示文案相同的字段）。
Finder fieldByIcon(IconData icon) =>
    find.ancestor(of: find.byIcon(icon), matching: find.byType(TextField));

Future<void> pumpApp(
  WidgetTester tester,
  Database database,
  DiaryRepository diaryRepository, {
  ProjectRepository? projectRepository,
  BackupProviderConfig? builtInConfig,

  /// 启动前先安装到测试数据目录的官方插件包路径（官方包默认不再随包分发）。
  List<String> installPlugins = const <String>[],
}) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final passwordRepository = PasswordRepository(database);
  final resolvedProjectRepository =
      projectRepository ?? ProjectRepository(Directory.systemTemp);
  // 真实文件 IO 必须在 runAsync 中执行，否则会被测试的假异步时钟挂起。
  late final Directory dataDirectory;
  await tester.runAsync(() async {
    dataDirectory = await Directory.systemTemp.createTemp('do_builder_flow_');
  });
  // 配置也指到临时目录：否则会读到开发机上的真实 config.json，已经配好的
  // 云端地址会让聊天页在测试里真的去申领终端（CI 干净环境不会、本机会）。
  final previousConfig = AppConfig.instance;
  AppConfig.instance = AppConfig(rootDirectory: dataDirectory);
  addTearDown(() {
    AppConfig.instance = previousConfig;
  });
  addTearDown(() async {
    // 音乐页启动时会打开 music_data/music.db；Windows 上文件被占用就删不掉
    // 临时目录，所以先显式关闭曲库连接。
    await MusicLibraryService.sharedFor(dataDirectory).database.close();
    await LibraryService.sharedFor(dataDirectory).close();
    await deleteTempDirectory(dataDirectory);
  });
  final backupService = BackupService(
    dataDirectory: dataDirectory,
    masterPassword: 'test-password',
    database: database,
    builtInConfig: builtInConfig,
  );
  addTearDown(backupService.dispose);
  await tester.runAsync(backupService.initialize);

  if (installPlugins.isNotEmpty) {
    await tester.runAsync(() async {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: dataDirectory);
      for (final path in installPlugins) {
        await catalog.installFromDirectory(path, allowReservedIds: true);
      }
    });
  }

  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: AppScope(
        dependencies: AppDependencies(
          diaryRepository: diaryRepository,
          passwordRepository: passwordRepository,
          projectRepository: resolvedProjectRepository,
          backupService: backupService,
          dataDirectory: dataDirectory,
          gitStatusService: GitStatusService(runner: const DisabledGitRunner()),
        ),
        child: const HomeShell(),
      ),
    ),
  );

  for (var i = 0; i < 20; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump();
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      break;
    }
  }
  // 首页仪表盘的座右铭 / 额度 / 时段卡片带常驻定时器（开发机配置了这些插件时
  // 每秒都会安排新帧），且 HomeShell 用 IndexedStack 保活所有分区，整页
  // pumpAndSettle 永远不会返回。启动阶段只要把入场动画推完即可。
  await pumpFrames(tester);
}

Future<void> pumpUntil(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 40; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump();
    if (finder.evaluate().isNotEmpty) {
      return;
    }
  }
  await pumpFrames(tester);
}

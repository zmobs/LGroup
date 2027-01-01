import 'dart:io';

import 'package:lgroup_app_kit/composition/app_scope.dart';
import 'package:lgroup_app_kit/core/nav_sections.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/data/app_database.dart';
import 'package:lgroup_app_kit/data/diary_repository.dart';
import 'package:lgroup_app_kit/data/password_repository.dart';
import 'package:lgroup_app_kit/data/project_repository.dart';
import 'package:lgroup/screens/home_shell.dart';
import 'package:lgroup_app_kit/services/album_library_service.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:lgroup_app_kit/services/quick_tools_service.dart';
import 'package:lgroup_app_kit/widgets/app_sidebar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';
import 'support/plugin_source.dart';

class _MemoryDiaryRepository extends DiaryRepository {
  _MemoryDiaryRepository() : super(Directory.systemTemp);

  @override
  Future<String> contentFor(String dateKey) async => '';

  @override
  Future<void> save(String dateKey, String content) async {}

  @override
  Future<Set<String>> entryDates() async => const {};

  @override
  Future<void> migrateFromDatabase(Database db) async {}

  @override
  Future<int> migrateToDirectoryLayout() async => 0;
}

/// IndexedStack 的非当前页仍能被查找器命中，所以用侧边栏字重判断当前分区。
/// 侧栏是平铺的，所有分区始终可见：选中项字重 w700，其余 w500。
FontWeight? _navFontWeight(WidgetTester tester, String label) {
  final finder = find.descendant(
    of: find.byType(AppSidebar),
    matching: find.text(label),
  );
  if (finder.evaluate().isEmpty) {
    return null;
  }
  return tester.widget<Text>(finder.first).style?.fontWeight;
}

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  testWidgets('quick tools open the matching sidebar sections', (tester) async {
    final database = await databaseFactory.openDatabase(inMemoryDatabasePath);
    addTearDown(database.close);
    await AppDatabase.createSchema(database);

    final dataDirectory = Directory.systemTemp.createTempSync(
      'dobuilder_nav_data_',
    );
    addTearDown(() async {
      // 相册页与资料库会打开各自的数据库，Windows 上先关闭才能删除临时目录。
      await AlbumLibraryService.sharedFor(dataDirectory).close();
      await LibraryService.sharedFor(dataDirectory).close();
      await deleteTempDirectory(dataDirectory);
    });
    await tester.runAsync(
      () => PluginCatalogService.instance.load(dataDirectory: dataDirectory),
    );

    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: AppScope(
          dependencies: AppDependencies(
            diaryRepository: _MemoryDiaryRepository(),
            projectRepository: ProjectRepository(Directory.systemTemp),
            passwordRepository: PasswordRepository(database),
            dataDirectory: dataDirectory,
          ),
          child: const HomeShell(),
        ),
      ),
    );
    // 首帧有应用列表/面板的异步加载，先等加载指示消失再 settle。
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
        break;
      }
    }
    // 主壳上有持续动画（进度指示等），pumpAndSettle 等不到静止会超时，
    // 这里按固定帧数推进，和 vault_unlock_test 的做法保持一致。
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    // 二维码、网址收藏都是随包分发插件：默认未安装时快捷入口不显示。
    expect(find.byTooltip('二维码'), findsNothing);
    expect(find.byTooltip('网址收藏'), findsNothing);

    // 文件浏览已从侧栏移到顶部快捷入口：快捷栏有固定入口，侧栏不再有该项。
    // 独立的「打开文件」快捷入口已合并掉，文件打开统一走文件浏览。
    expect(find.byTooltip('文件浏览'), findsOneWidget);
    // 截图快捷入口默认显示在顶部快捷栏。
    expect(find.byTooltip('截图'), findsOneWidget);
    expect(find.byTooltip('打开文件'), findsNothing);
    expect(_navFontWeight(tester, '文件浏览'), isNull);

    await tester.runAsync(
      () => PluginCatalogService.instance.installFromDirectory(
        '$pluginSourceRoot/${QuickToolsService.qrCodePluginId}',
        allowReservedIds: true,
      ),
    );
    for (var i = 0; i < 10 && find.byTooltip('二维码').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byTooltip('二维码'), findsOneWidget);

    await tester.tap(find.byTooltip('二维码'));
    for (var i = 0; i < 10 && find.text('二维码生成').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('二维码生成'), findsOneWidget);
    // 跳转后侧栏选中插件，且侧栏已不再有内置音乐分区。
    expect(_navFontWeight(tester, '插件'), FontWeight.w700);
    expect(_navFontWeight(tester, '音乐'), isNull);

    // 网址收藏同样随插件安装态显隐，点击后在插件页打开。
    await tester.runAsync(
      () => PluginCatalogService.instance.installFromDirectory(
        '$pluginSourceRoot/${QuickToolsService.bookmarksPluginId}',
        allowReservedIds: true,
      ),
    );
    for (var i = 0; i < 10 && find.byTooltip('网址收藏').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byTooltip('网址收藏'), findsOneWidget);
    await tester.tap(find.byTooltip('网址收藏'));
    for (var i = 0; i < 10 && find.text('新增网址').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('新增网址'), findsOneWidget);
    expect(_navFontWeight(tester, '插件'), FontWeight.w700);

    // 音乐已彻底插件化：默认未安装不显示，安装后快捷入口出现并在插件页打开。
    expect(find.byTooltip('音乐'), findsNothing);
    await tester.runAsync(
      () => PluginCatalogService.instance.installFromDirectory(
        '$pluginSourceRoot/com.dobuilder.music',
        allowReservedIds: true,
      ),
    );
    for (var i = 0; i < 10 && find.byTooltip('音乐').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byTooltip('音乐'), findsOneWidget);
    await tester.tap(find.byTooltip('音乐'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(_navFontWeight(tester, '插件'), FontWeight.w700);
    await tester.runAsync(
      () => PluginCatalogService.instance.uninstall('com.dobuilder.music'),
    );

    // Ctrl+N 按侧栏顺序切换分区，不依赖手写的数字映射。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(_navFontWeight(tester, '日记'), FontWeight.w700);

    // Ctrl+N 按侧栏顺序切换分区：数字从 kNavSections 推导，不写死，
    // 导航项增删或重排后这里不用手改（资料库当前是第 5 个入口）。
    final libraryIndex = kNavSections.indexWhere(
      (section) => section.id == NavSectionId.library,
    );
    expect(libraryIndex, inInclusiveRange(0, 8));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(
      LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + libraryIndex),
    );
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(_navFontWeight(tester, '资料库'), FontWeight.w700);

    // 应用卡片的 Git 指纹采样带 10 秒超时，假时钟推进 + 真实事件循环冲洗，
    // 避免这些与跳转无关的定时器在测试收尾时报错。
    await tester.pump(const Duration(seconds: 11));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();

    await tester.runAsync(
      () => PluginCatalogService.instance.uninstall(
        QuickToolsService.qrCodePluginId,
      ),
    );
    await tester.pump();
    expect(find.byTooltip('二维码'), findsNothing);

    await tester.runAsync(
      () => PluginCatalogService.instance.uninstall(
        QuickToolsService.bookmarksPluginId,
      ),
    );
    await tester.pump();
    expect(find.byTooltip('网址收藏'), findsNothing);
  });
}

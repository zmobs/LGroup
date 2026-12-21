import 'dart:io';

import 'package:dobuilder_app_kit/composition/app_scope.dart';
import 'package:dobuilder_app_kit/core/nav_sections.dart';
import 'package:dobuilder_app_kit/core/theme.dart';
import 'package:dobuilder_app_kit/widgets/app_sidebar.dart';
import 'package:dobuilder_app_kit/data/diary_repository.dart';
import 'package:dobuilder_app_kit/data/project_repository.dart';
import 'package:do_builder/screens/home_shell.dart';
import 'package:do_builder/screens/vault_unlock_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/sidebar_navigation.dart';

class _MemoryDiaryRepository extends DiaryRepository {
  _MemoryDiaryRepository() : super(Directory.systemTemp);

  final Map<String, String> entries = {};

  @override
  Future<String> contentFor(String dateKey) async => entries[dateKey] ?? '';

  @override
  Future<void> save(String dateKey, String content) async {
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

Future<void> _pumpHomeShell(
  WidgetTester tester, {
  required Future<bool> Function() onRequestUnlock,
}) async {
  tester.view.physicalSize = const Size(1440, 900);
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
          dataDirectory: Directory.systemTemp,
          onRequestUnlock: onRequestUnlock,
        ),
        child: const HomeShell(),
      ),
    ),
  );
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  testWidgets('starts locked without proactively asking for a password', (
    tester,
  ) async {
    var requests = 0;
    await _pumpHomeShell(
      tester,
      onRequestUnlock: () async {
        requests++;
        return false;
      },
    );

    // 冷启动不主动弹密码框：主区落在个人数据组的解锁落地页，
    // 侧栏该组折叠锁住，既看不到日记内容也看不到任何数据组入口。
    expect(requests, 0);
    expect(find.text('个人数据已锁定'), findsOneWidget);
    expect(find.text('新建密码'), findsNothing);
    expect(find.byKey(const ValueKey('locked-group-个人数据')), findsOneWidget);
  });

  testWidgets(
    'locked sidebar group hides data sections and tapping it asks for unlock',
    (tester) async {
      var requests = 0;
      await _pumpHomeShell(
        tester,
        onRequestUnlock: () async {
          requests++;
          return false;
        },
      );

      // 数据组折叠：侧栏看不到五个入口，只有一个锁定组头。
      for (final title in <String>['日记', '保险箱', '音乐', '资料库', '备份']) {
        expect(
          find.descendant(
            of: find.byType(AppSidebar),
            matching: find.text(title),
          ),
          findsNothing,
          reason: '$title 应随组折叠隐藏',
        );
      }
      expect(find.text('工程'), findsOneWidget);

      // 点锁定组头触发一次解锁请求；取消后仍停在落地页。
      await tester.tap(find.byKey(const ValueKey('locked-group-个人数据')));
      await _pumpFrames(tester);
      expect(requests, 1);
      expect(find.text('个人数据已锁定'), findsOneWidget);
    },
  );

  testWidgets('other groups stay reachable while personal data is locked', (
    tester,
  ) async {
    await _pumpHomeShell(tester, onRequestUnlock: () async => false);

    // 个人数据锁定时只折叠数据组，其它分组的入口照常可见、可进入。
    // （数据组的五个入口在锁定时不渲染，由上一条测试守护。）
    expect(find.text('工程'), findsOneWidget);
    await tapSidebarSection(tester, NavSectionId.projects);
    await _pumpFrames(tester);
    // 切到非数据组后落地页消失，主区显示工程页而非解锁占位。
    expect(find.text('个人数据已锁定'), findsNothing);
  });

  testWidgets('tapping the locked group asks for unlock once', (tester) async {
    var requests = 0;
    await _pumpHomeShell(
      tester,
      onRequestUnlock: () async {
        requests++;
        return false;
      },
    );

    await tester.tap(find.byKey(const ValueKey('locked-group-个人数据')));
    await _pumpFrames(tester);

    expect(requests, 1);
    // 取消解锁后仍停在落地页，不弹密码框、不泄漏内容。
    expect(find.text('新建密码'), findsNothing);
    expect(find.text('个人数据已锁定'), findsOneWidget);
  });

  testWidgets(
    'locked landing hides data sections and has no separate recycle entry',
    (tester) async {
      await _pumpHomeShell(tester, onRequestUnlock: () async => true);

      final sidebar = find.byType(AppSidebar);
      expect(
        find.descendant(of: sidebar, matching: find.text('备份')),
        findsNothing,
      );
      expect(
        find.descendant(of: sidebar, matching: find.text('回收站')),
        findsNothing,
      );
      expect(find.text('个人数据已锁定'), findsOneWidget);
    },
  );

  testWidgets('unlock dialog validates a new master password', (tester) async {
    String? submitted;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => showDialog<bool>(
                    context: context,
                    builder: (_) => VaultUnlockDialog(
                      setup: true,
                      onSubmit: (password) async {
                        submitted = password;
                        return null;
                      },
                    ),
                  ),
                  child: const Text('打开'),
                ),
              ),
            );
          },
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, '设置并解锁'));
    await tester.pumpAndSettle();
    expect(find.text('请输入主密码'), findsOneWidget);

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '123456');
    await tester.enterText(fields.at(1), '654321');
    await tester.tap(find.widgetWithText(FilledButton, '设置并解锁'));
    await tester.pumpAndSettle();
    expect(find.text('两次输入的主密码不一致'), findsOneWidget);

    await tester.enterText(fields.at(1), '123456');
    await tester.tap(find.widgetWithText(FilledButton, '设置并解锁'));
    await tester.pumpAndSettle();

    expect(submitted, '123456');
    expect(find.text('设置主密码'), findsNothing);
  });

  testWidgets('setup dialog can switch to restoring an existing backup', (
    tester,
  ) async {
    var restoreRequested = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => showDialog<bool>(
                    context: context,
                    builder: (_) => VaultUnlockDialog(
                      setup: true,
                      onSubmit: (_) async => null,
                      onRestoreRequested: () => restoreRequested = true,
                    ),
                  ),
                  child: const Text('打开'),
                ),
              ),
            );
          },
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('已有备份？从备份恢复'));
    await tester.pumpAndSettle();

    expect(restoreRequested, isTrue);
    expect(find.text('设置主密码'), findsNothing);
  });

  testWidgets('unlock dialog shows the error returned by the callback', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => showDialog<bool>(
                    context: context,
                    builder: (_) => VaultUnlockDialog(
                      setup: false,
                      onSubmit: (_) async => '主密码错误或数据库无法打开',
                    ),
                  ),
                  child: const Text('打开'),
                ),
              ),
            );
          },
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'wrong');
    await tester.tap(find.widgetWithText(FilledButton, '解锁'));
    await tester.pumpAndSettle();

    expect(find.text('主密码错误或数据库无法打开'), findsOneWidget);
    expect(find.text('解锁保险箱'), findsOneWidget);
  });
}

import 'dart:io';

import 'package:lgroup_app_kit/core/app_info.dart';
import 'package:lgroup_app_kit/core/nav_sections.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup/screens/settings_page.dart';
import 'package:lgroup/screens/terminal_platforms_page.dart';
import 'package:lgroup_app_kit/services/startup_service.dart';
import 'package:lgroup_app_kit/widgets/app_sidebar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeStartupService extends StartupService {
  _FakeStartupService();

  bool enabled = false;
  bool fail = false;

  @override
  Future<bool> isEnabled() async => enabled;

  @override
  Future<bool> setEnabled(bool value) async {
    if (fail) {
      return false;
    }
    enabled = value;
    return true;
  }
}

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp(
      'dobuilder_settings_',
    );
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  testWidgets('opens settings from the sidebar bottom button', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var opened = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: AppSidebar(
            selectedId: NavSectionId.diary,
            onSelected: (_) {},
            onOpenSettings: () => opened = true,
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();

    expect(opened, isTrue);
  });

  testWidgets('changes the theme from the settings page', (tester) async {
    ThemeMode? selected;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SettingsPage(
          themeMode: ThemeMode.system,
          dataDirectory: dataDirectory,
          onThemeModeChanged: (mode) => selected = mode,
          startupService: _FakeStartupService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('暗色'));
    await tester.pumpAndSettle();

    expect(selected, ThemeMode.dark);
  });

  testWidgets('toggles launch at startup from the settings page', (
    tester,
  ) async {
    final startup = _FakeStartupService();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SettingsPage(
          themeMode: ThemeMode.system,
          dataDirectory: dataDirectory,
          startupService: startup,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('启动与后台'));
    await tester.pumpAndSettle();

    expect(startup.enabled, isFalse);
    await tester.tap(
      find.descendant(
        of: find.widgetWithText(SwitchListTile, '开机自启动'),
        matching: find.byType(Switch),
      ),
    );
    await tester.pumpAndSettle();

    expect(startup.enabled, isTrue);
  });

  testWidgets('opens dashboard management from the settings page', (
    tester,
  ) async {
    var opened = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SettingsPage(
          themeMode: ThemeMode.system,
          dataDirectory: dataDirectory,
          startupService: _FakeStartupService(),
          onOpenDashboardManager: () => opened = true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('数据大盘'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('管理数据大盘面板'));
    await tester.pumpAndSettle();

    expect(opened, isTrue);
  });

  testWidgets('opens quick tools management from the settings page', (
    tester,
  ) async {
    var opened = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SettingsPage(
          themeMode: ThemeMode.system,
          dataDirectory: dataDirectory,
          startupService: _FakeStartupService(),
          onOpenQuickToolsManager: () => opened = true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('快捷入口'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('管理入口'));
    await tester.pumpAndSettle();

    expect(opened, isTrue);
  });

  testWidgets('opens quick tool runs from the settings page', (tester) async {
    var opened = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SettingsPage(
          themeMode: ThemeMode.system,
          dataDirectory: dataDirectory,
          startupService: _FakeStartupService(),
          onOpenQuickToolRuns: () => opened = true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('快捷入口'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('运行记录'));
    await tester.pumpAndSettle();

    expect(opened, isTrue);
  });

  testWidgets('设置导航不再包含智能代理与云端服务', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SettingsPage(
          themeMode: ThemeMode.system,
          dataDirectory: dataDirectory,
          startupService: _FakeStartupService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 「智能代理」只保留侧栏 BrainPage 一个入口，避免与设置分区重复。
    expect(find.text('智能代理'), findsNothing);
    // Worker 地址写死在客户端，设置里不再提供「云端服务」配置分区。
    expect(find.text('云端服务'), findsNothing);
    expect(find.text('Worker 地址'), findsNothing);
    expect(find.text('外观'), findsWidgets);
  });

  testWidgets('关于分区展示版本信息并提供运行日志入口', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SettingsPage(
          themeMode: ThemeMode.system,
          dataDirectory: dataDirectory,
          startupService: _FakeStartupService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('关于'));
    await tester.pumpAndSettle();

    expect(find.text(AppInfo.versionLabel), findsOneWidget);
    expect(find.text('运行日志'), findsOneWidget);
    expect(find.text('查看最近的运行日志，或打开日志目录'), findsOneWidget);
  });

  testWidgets('shows the read-only terminal platform page', (tester) async {
    // 终端模块已改造为「分身」页：页头 + 主终端席位（桌面 / 移动）+ 分身网格。
    // 放大会话窗口才能一屏渲染完，避免 ListView 懒加载把下面的卡片跳过。
    tester.view.physicalSize = const Size(1000, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: TerminalPlatformsPage(dataDirectory: dataDirectory),
      ),
    );
    // 页面每 20 秒轮询一次在线实例，pumpAndSettle 会一直有新帧而超时；
    // 这里只推两帧让首屏（含凭据读取）落定。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // 未登录时仍渲染页头、两个主终端槽位与分身网格的说明。
    expect(find.text('分身'), findsOneWidget);
    expect(find.textContaining('账号下的分身实例'), findsOneWidget);
    expect(find.text('主终端席位'), findsOneWidget);
    expect(find.text('桌面主终端'), findsOneWidget);
    expect(find.text('移动主终端'), findsOneWidget);
    expect(find.text('分身网格'), findsOneWidget);
    // 未登录时「新增分身」仍在，只是不可点。
    expect(find.text('新增分身'), findsOneWidget);
  });
}

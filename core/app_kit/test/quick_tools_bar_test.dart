import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/nav_sections.dart';
import 'package:lgroup_app_kit/widgets/status_light.dart';
import 'package:lgroup_app_kit/models/quick_tool.dart';
import 'package:lgroup_app_kit/widgets/quick_tools_bar.dart';

void main() {
  testWidgets('顶部栏右侧把计数组与状态组按固定两组渲染', (tester) async {
    var reminderClicks = 0;
    var taskClicks = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QuickToolsBar(
            tools: const [],
            runningCount: 0,
            onToolTap: (_) {},
            onOpenRuns: () {},
            countIndicators: [
              TopBarCountIndicator(
                id: 'reminders',
                icon: Icons.notifications_none_rounded,
                label: '提醒',
                count: 2,
                highlight: true,
                tooltip: '2 条提醒待确认，点击查看',
                onClick: () => reminderClicks++,
              ),
              TopBarCountIndicator(
                id: 'tasks',
                icon: Icons.task_alt_outlined,
                label: '任务中心',
                count: 1,
                busy: true,
                tooltip: '1 个任务运行中，点击查看',
                onClick: () => taskClicks++,
              ),
            ],
            statusIndicators: const <TopBarStatusIndicator>[
              TopBarStatusIndicator(
                id: 'llm',
                label: 'LLM',
                status: TopBarStatus.ok,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('提醒'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('任务中心'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('LLM'), findsOneWidget);
    expect(find.byKey(const ValueKey('top-bar-group-divider')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('top-bar-reminders')));
    await tester.tap(find.byKey(const ValueKey('top-bar-tasks')));
    await tester.pump();
    expect(reminderClicks, 1);
    expect(taskClicks, 1);
  });

  testWidgets('固定入口单独成组排在最前，与普通入口用分隔线隔开', (tester) async {
    const pinned = QuickTool(
      id: 'builtin_dual_screen',
      iconKey: 'split',
      label: '双屏',
      kind: QuickToolKind.dualScreen,
      builtIn: true,
      pinned: true,
    );
    const regular = QuickTool(
      id: 'builtin_files_browser',
      iconKey: 'folder',
      label: '文件浏览',
      kind: QuickToolKind.section,
      sectionId: 'files',
      builtIn: true,
    );

    // 即使列表顺序把普通项放前面，渲染时固定项也必须排最前。
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QuickToolsBar(
            tools: const <QuickTool>[regular, pinned],
            runningCount: 0,
            onToolTap: (_) {},
            onOpenRuns: () {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey('quick-tools-pinned-divider')),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(find.byTooltip('双屏')).dx,
      lessThan(tester.getTopLeft(find.byTooltip('文件浏览')).dx),
    );
  });

  testWidgets('只有普通入口时不画固定分组分隔线', (tester) async {
    const regular = QuickTool(
      id: 'builtin_files_browser',
      iconKey: 'folder',
      label: '文件浏览',
      kind: QuickToolKind.section,
      sectionId: 'files',
      builtIn: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QuickToolsBar(
            tools: const <QuickTool>[regular],
            runningCount: 0,
            onToolTap: (_) {},
            onOpenRuns: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('quick-tools-pinned-divider')),
      findsNothing,
    );
  });

  testWidgets('不可用的快捷入口置灰、不可点击并提示原因', (tester) async {
    var taps = 0;
    const disabled = QuickTool(
      id: 'builtin_js_console',
      iconKey: 'terminal',
      label: 'JS 控制台',
      kind: QuickToolKind.plugin,
      builtIn: true,
      pluginId: 'com.dobuilder.js_console',
      available: false,
      unavailableReason: '本机未安装，请在插件市场安装后使用',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QuickToolsBar(
            tools: const <QuickTool>[disabled],
            runningCount: 0,
            onToolTap: (_) => taps++,
            onOpenRuns: () {},
          ),
        ),
      ),
    );
    await tester.pump();

    final tooltip = find.byTooltip('JS 控制台（不可用：本机未安装，请在插件市场安装后使用）');
    expect(tooltip, findsOneWidget);
    final semantics = tester.widget<Semantics>(
      find.byKey(const ValueKey('quick-tool-semantics-builtin_js_console')),
    );
    expect(semantics.properties.enabled, isFalse);
    expect(
      tester
          .widget<Opacity>(
            find.descendant(of: tooltip, matching: find.byType(Opacity)).first,
          )
          .opacity,
      lessThan(1),
    );

    await tester.tap(tooltip);
    await tester.pump();
    expect(taps, 0);
  });

  testWidgets('指向当前分区的快捷入口高亮为选中态', (tester) async {
    const sectionTool = QuickTool(
      id: 'builtin_files_browser',
      iconKey: 'folder',
      label: '文件浏览',
      kind: QuickToolKind.section,
      sectionId: 'files',
      builtIn: true,
      pinned: true,
    );
    const semanticsKey = ValueKey('quick-tool-semantics-builtin_files_browser');
    Widget build(NavSectionId? active) => MaterialApp(
      home: Scaffold(
        body: QuickToolsBar(
          tools: const <QuickTool>[sectionTool],
          runningCount: 0,
          onToolTap: (_) {},
          onOpenRuns: () {},
          activeSectionId: active,
        ),
      ),
    );

    await tester.pumpWidget(build(NavSectionId.files));
    await tester.pump();
    expect(
      tester.widget<Semantics>(find.byKey(semanticsKey)).properties.selected,
      isTrue,
    );

    await tester.pumpWidget(build(NavSectionId.diary));
    await tester.pump();
    expect(
      tester.widget<Semantics>(find.byKey(semanticsKey)).properties.selected,
      isFalse,
    );
  });
}

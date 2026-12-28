import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/widgets/dual_pane_frame.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';
import 'package:lgroup_app_kit/widgets/pane_chrome.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';

import 'support/golden_harness.dart';

const GoldenViewport kGoldenLeftMedium = GoldenViewport(
  'left_medium',
  Size(700, 900),
);

/// 与终端平台页一致的统一页头与动作列表（窄栏曾把标题挤成逐字竖排）。
Widget _terminalHeader({required bool showPreset, bool mockActions = false}) {
  return Padding(
    padding: AppSpacing.pagePadding,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        PageHeader(
          title: '分身',
          subtitle: '账号下的分身实例：选择实现、分配平台、下发安装',
          actions: <PageHeaderAction>[
            if (showPreset)
              PageHeaderAction(
                label: '预置常用分身',
                icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                onPressed: mockActions ? () {} : null,
              ),
            PageHeaderAction(
              label: '重新探测',
              icon: const Icon(Icons.refresh_rounded, size: 16),
              onPressed: () {},
            ),
            PageHeaderAction(
              label: '能力手册',
              icon: const Icon(Icons.menu_book_outlined, size: 16),
              onPressed: () {},
            ),
            PageHeaderAction(
              label: '新增分身',
              icon: const Icon(Icons.add_rounded, size: 16),
              primary: true,
              onPressed: () {},
            ),
          ],
        ),
      ],
    ),
  );
}

Widget _libraryHeader() {
  return Padding(
    padding: AppSpacing.pagePadding,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        PageHeader(
          title: '资料库',
          subtitle: '按类型混合或分库查看；左栏三个视图聚合，文件夹单归属；日记引用跟随当前类型。',
          search: const SizedBox(
            height: 34,
            child: TextField(
              readOnly: true,
              decoration: InputDecoration(
                hintText: '搜索文件名或备注',
                prefixIcon: Icon(Icons.search_rounded, size: 17),
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
          actions: <PageHeaderAction>[
            PageHeaderAction(
              label: '文件类型规则',
              icon: const Icon(Icons.tune_rounded, size: 18),
              showLabel: false,
              onPressed: () {},
            ),
            PageHeaderAction(
              label: '截图',
              icon: const Icon(Icons.photo_camera_outlined, size: 17),
              onPressed: () {},
            ),
            PageHeaderAction(
              label: '导入文件夹',
              icon: const Icon(Icons.folder_open_rounded, size: 17),
              onPressed: () {},
            ),
            PageHeaderAction(
              label: '导入文件',
              icon: const Icon(Icons.library_add_outlined, size: 17),
              primary: true,
              onPressed: () {},
            ),
          ],
        ),
      ],
    ),
  );
}

Widget _paneHostScope({required Widget child}) {
  return PaneShellScope(
    actions: PaneHostActions(
      unpinTooltip: '关闭',
      onUnpin: () {},
      onExitDual: () {},
    ),
    child: child,
  );
}

void main() {
  if (!goldenPlatformSupported()) {
    test(
      'UI golden 仅在 Windows 维护',
      () {},
      skip: '字体与渲染差异较大，golden 只在 Windows 生成与校验',
    );
    return;
  }

  testWidgets('副屏右栏：统一页头极窄档只保留主操作与更多菜单', (tester) async {
    await pumpGoldenSurface(
      tester,
      viewport: kGoldenSideNarrow,
      child: _paneHostScope(
        child: PaneViewport(
          paneRole: PaneRole.side,
          child: Align(
            alignment: Alignment.topLeft,
            child: _terminalHeader(showPreset: false),
          ),
        ),
      ),
    );
    expect(find.text('新增分身'), findsOneWidget);
    expect(find.byIcon(Icons.more_horiz_rounded), findsOneWidget);
    expect(find.text('重新探测'), findsNothing);
    await expectGolden(tester, 'terminal_header_side_narrow.png');
  });

  testWidgets('副屏右栏：动作较多时收进更多菜单不溢出', (tester) async {
    await pumpGoldenSurface(
      tester,
      viewport: kGoldenSideNarrow,
      child: _paneHostScope(
        child: PaneViewport(
          paneRole: PaneRole.side,
          child: Align(
            alignment: Alignment.topLeft,
            child: _terminalHeader(showPreset: true),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    await expectGolden(tester, 'terminal_header_side_narrow_overflow.png');
  });

  testWidgets('双屏左屏 medium 档：标题独占一行，动作换行全部可见', (tester) async {
    await pumpGoldenSurface(
      tester,
      viewport: kGoldenLeftMedium,
      child: _paneHostScope(
        child: PaneViewport(
          paneRole: PaneRole.main,
          child: Align(
            alignment: Alignment.topLeft,
            child: _terminalHeader(showPreset: true, mockActions: true),
          ),
        ),
      ),
    );
    expect(find.text('重新探测'), findsOneWidget);
    expect(find.text('能力手册'), findsOneWidget);
    expect(find.text('新增分身'), findsOneWidget);
    await expectGolden(tester, 'terminal_header_left_medium.png');
  });

  testWidgets('主屏常规：统一页头标题与动作同行', (tester) async {
    await pumpGoldenSurface(
      tester,
      viewport: kGoldenMainMedium,
      child: Align(
        alignment: Alignment.topLeft,
        child: _terminalHeader(showPreset: false),
      ),
    );
    expect(find.text('重新探测'), findsOneWidget);
    expect(find.text('能力手册'), findsOneWidget);
    await expectGolden(tester, 'terminal_header_main_medium.png');
  });

  testWidgets('双屏容器：右侧固定 420 窄栏布局', (tester) async {
    await pumpGoldenSurface(
      tester,
      viewport: kGoldenMainWide,
      child: DualPaneFrame(
        left: const ColoredBox(
          color: Color(0xFFF7F8FA),
          child: Center(child: Text('左侧屏内容')),
        ),
        right: _paneHostScope(
          child: PaneViewport(
            paneRole: PaneRole.side,
            child: Align(
              alignment: Alignment.topLeft,
              child: _terminalHeader(showPreset: false),
            ),
          ),
        ),
      ),
    );
    await expectGolden(tester, 'dual_pane_terminal_header.png');
  });

  testWidgets('资料库副屏：标题不竖排，搜索与主操作可见', (tester) async {
    await pumpGoldenSurface(
      tester,
      viewport: kGoldenSideNarrow,
      child: _paneHostScope(
        child: PaneViewport(
          paneRole: PaneRole.side,
          child: Align(alignment: Alignment.topLeft, child: _libraryHeader()),
        ),
      ),
    );
    expect(find.text('资料库'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('导入文件'), findsOneWidget);
    expect(find.byIcon(Icons.more_horiz_rounded), findsOneWidget);
    await expectGolden(tester, 'library_header_side_narrow.png');
  });

  testWidgets('资料库双屏左屏 medium：标题独占一行，搜索与动作换行', (tester) async {
    await pumpGoldenSurface(
      tester,
      viewport: kGoldenLeftMedium,
      child: _paneHostScope(
        child: PaneViewport(
          paneRole: PaneRole.main,
          child: Align(alignment: Alignment.topLeft, child: _libraryHeader()),
        ),
      ),
    );
    expect(find.text('截图'), findsOneWidget);
    expect(find.text('导入文件夹'), findsOneWidget);
    await expectGolden(tester, 'library_header_left_medium.png');
  });

  testWidgets('资料库主屏宽屏：搜索与动作同行', (tester) async {
    await pumpGoldenSurface(
      tester,
      viewport: kGoldenMainMedium,
      child: Align(alignment: Alignment.topLeft, child: _libraryHeader()),
    );
    await expectGolden(tester, 'library_header_main_wide.png');
  });

  testWidgets('极窄档点更多菜单可触达被收起的动作', (tester) async {
    var presetTapped = false;
    await pumpGoldenSurface(
      tester,
      viewport: kGoldenSideNarrow,
      child: PaneViewport(
        paneRole: PaneRole.side,
        child: Padding(
          padding: AppSpacing.pagePadding,
          child: PageHeader(
            title: '分身',
            actions: <PageHeaderAction>[
              PageHeaderAction(
                label: '预置常用分身',
                onPressed: () => presetTapped = true,
              ),
              PageHeaderAction(label: '新增分身', primary: true, onPressed: () {}),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    expect(find.text('预置常用分身'), findsOneWidget);
    await tester.tap(find.text('预置常用分身'));
    await tester.pumpAndSettle();
    expect(presetTapped, isTrue);
  });

  testWidgets('统一页头在全部测试宽度下无布局异常', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final width in kPaneTestWidths) {
      tester.view.physicalSize = Size(width, 720);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PaneViewport(
              paneRole: width < 480 ? PaneRole.side : PaneRole.main,
              child: SingleChildScrollView(
                child: _terminalHeader(showPreset: true, mockActions: true),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull, reason: '宽度 $width 下统一页头出现布局异常');
    }
  });
}

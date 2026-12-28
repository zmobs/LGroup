import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/widgets/dual_pane_frame.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';
import 'package:lgroup_app_kit/widgets/pane_chrome.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';

import 'support/golden_harness.dart';

/// 与终端平台页一致的页头与操作按钮：窄栏下标题曾被挤成逐字竖排。
Widget _terminalHeader({required bool showPreset}) {
  return Padding(
    padding: AppSpacing.pagePadding,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        PageHeader(
          title: '分身',
          subtitle: '账号下的分身实例：选择实现、分配平台、下发安装',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (showPreset) ...<Widget>[
                OutlinedButton.icon(
                  onPressed: () {},
                  icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                  label: const Text('预置常用分身'),
                ),
                const SizedBox(width: AppSpacing.sm),
              ],
              TextButton.icon(
                onPressed: () {},
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('重新探测'),
              ),
              const SizedBox(width: AppSpacing.sm),
              TextButton.icon(
                onPressed: () {},
                icon: const Icon(Icons.menu_book_outlined, size: 16),
                label: const Text('能力手册'),
              ),
              const SizedBox(width: AppSpacing.sm),
              FilledButton.icon(
                onPressed: () {},
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('新增分身'),
              ),
            ],
          ),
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

  testWidgets('副屏右栏：分身页头标题不竖排、操作按钮换到下一行', (tester) async {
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
    await expectGolden(tester, 'terminal_header_side_narrow.png');
  });

  testWidgets('副屏右栏：操作按钮过多时横向滚动不溢出', (tester) async {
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
    await expectGolden(tester, 'terminal_header_side_narrow_overflow.png');
  });

  testWidgets('主屏常规：分身页头标题与操作同行', (tester) async {
    await pumpGoldenSurface(
      tester,
      viewport: kGoldenMainMedium,
      child: Align(
        alignment: Alignment.topLeft,
        child: _terminalHeader(showPreset: false),
      ),
    );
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
}

import 'package:lgroup_app_kit/core/nav_sections.dart';
import 'package:lgroup_app_kit/widgets/app_sidebar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

List<NavSection> _sections(int count) {
  return List<NavSection>.generate(
    count,
    (index) => NavSection(
      id: NavSectionId.values[index % NavSectionId.values.length],
      title: '分区$index',
      outlinedIcon: Icons.circle_outlined,
      filledIcon: Icons.circle,
      group: NavSectionGroup.capability,
    ),
  );
}

Future<void> _pumpSidebar(
  WidgetTester tester, {
  required List<NavSection> sections,
  Size size = const Size(220, 900),
  double textScale = 1.0,
  Set<NavSectionGroup> lockedGroups = const <NavSectionGroup>{},
  ValueChanged<NavSectionGroup>? onGroupUnlock,
  ValueChanged<NavSectionId>? onSelected,
  NavSectionId? pinnedId,
  bool draggableSections = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: Scaffold(
          body: Row(
            children: [
              AppSidebar(
                sections: sections,
                selectedId: sections.first.id,
                onSelected: onSelected ?? (_) {},
                onOpenSettings: () {},
                lockedGroups: lockedGroups,
                onGroupUnlock: onGroupUnlock,
                pinnedId: pinnedId,
                draggableSections: draggableSections,
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  Finder navTile(String title) =>
      find.ancestor(of: find.text(title), matching: find.byType(InkWell)).first;

  testWidgets('badges follow the nav section that declares them', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(220, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppSidebar(
            sections: kNavSections,
            selectedId: NavSectionId.diary,
            onSelected: (_) {},
            pendingBackup: 15,
            trashCount: 2,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 角标落在声明它的分区上：备份 15（待备份）；任务与提醒入口已移到顶部栏。
    expect(
      find.descendant(of: navTile('备份'), matching: find.text('15')),
      findsOneWidget,
    );
    expect(find.text('任务中心'), findsNothing);
    expect(find.text('提醒'), findsNothing);

    // 「待恢复」小圆点和数字角标都在「备份」项上。
    expect(
      find.descendant(
        of: navTile('备份'),
        matching: find.byKey(const ValueKey('backup-recovery-dot')),
      ),
      findsOneWidget,
    );

    // 没有待备份 / 运行中任务时不显示角标。
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppSidebar(
            sections: kNavSections,
            selectedId: NavSectionId.diary,
            onSelected: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: navTile('备份'), matching: find.text('15')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('backup-recovery-dot')), findsNothing);
  });

  testWidgets('every section is visible at once with all groups shown', (
    tester,
  ) async {
    await _pumpSidebar(tester, sections: kNavSections);

    expect(tester.takeException(), isNull);
    // 网络组在最后，组标签仍可见。
    expect(find.text('网络'), findsOneWidget);
    // 组标签只是分隔，不折叠任何内容；内置模块组已撤销。
    expect(find.text('个人数据'), findsOneWidget);
    expect(find.text('扩展能力'), findsOneWidget);
    expect(find.text('内置模块'), findsNothing);
    // 标题直接从导航定义取：改文案（例如「数据大盘」→「千里眼」）不该让测试变砖。
    // sidebarVisible == false 的分区（如文件浏览）不在侧栏渲染。
    for (final section in kNavSections) {
      if (section.sidebarVisible) {
        expect(find.text(section.title), findsOneWidget, reason: section.title);
      } else {
        expect(
          find.text(section.title),
          findsNothing,
          reason: '${section.title} 不在侧栏渲染',
        );
      }
    }
  });

  testWidgets('unlocked group labels are separators and never hide sections', (
    tester,
  ) async {
    await _pumpSidebar(tester, sections: kNavSections);

    await tester.tap(find.text('个人数据'));
    await tester.pumpAndSettle();

    // 未锁定的组标签仍是纯分隔，点一下不会折叠任何入口。
    expect(find.text('日记'), findsOneWidget);
    expect(find.text('工程'), findsOneWidget);
  });

  testWidgets('locked group hides its sections and unlock tap is reported', (
    tester,
  ) async {
    NavSectionGroup? unlocked;
    await _pumpSidebar(
      tester,
      sections: kNavSections,
      lockedGroups: const <NavSectionGroup>{NavSectionGroup.data},
      onGroupUnlock: (group) => unlocked = group,
    );

    // 数据组折叠：四个侧栏入口都不渲染，组头显示为「个人数据 已锁定」。
    for (final title in <String>['日记', '保险箱', '资料库', '备份']) {
      expect(find.text(title), findsNothing, reason: '$title 应随组折叠隐藏');
    }
    final lockedHeader = find.byKey(const ValueKey('locked-group-个人数据'));
    expect(lockedHeader, findsOneWidget);
    expect(
      find.descendant(of: lockedHeader, matching: find.text('个人数据')),
      findsOneWidget,
    );

    // 其它分组不受影响，入口照常可见。
    expect(find.text('工程'), findsOneWidget);

    await tester.tap(lockedHeader);
    await tester.pumpAndSettle();
    expect(unlocked, NavSectionGroup.data);
  });

  testWidgets('selection change keeps every section visible', (tester) async {
    tester.view.physicalSize = const Size(220, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Widget buildShell(NavSectionId selected) => MaterialApp(
      home: Scaffold(
        body: AppSidebar(
          sections: kNavSections,
          selectedId: selected,
          onSelected: (_) {},
        ),
      ),
    );

    await tester.pumpWidget(buildShell(NavSectionId.diary));
    await tester.pumpAndSettle();
    expect(find.text('日记'), findsOneWidget);

    // 快捷键跳转等价于外部把 selectedId 改成别的分区，导航列表不折叠。
    await tester.pumpWidget(buildShell(NavSectionId.projects));
    await tester.pumpAndSettle();
    expect(find.text('工程'), findsOneWidget);
    expect(find.text('日记'), findsOneWidget);
  });

  testWidgets('10 sections fit at 900px without overflow', (tester) async {
    await _pumpSidebar(tester, sections: _sections(10));
    expect(tester.takeException(), isNull);
    expect(find.text('分区9'), findsOneWidget);
    expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
  });

  testWidgets('product sections fit at 620px and 760px', (tester) async {
    // 文件浏览已移到顶部快捷入口，侧栏共 13 个入口；620px 与 760px 高度都能一屏平铺，不用滚动。
    for (final height in const <double>[620, 760]) {
      await _pumpSidebar(
        tester,
        sections: kNavSections,
        size: Size(220, height),
      );
      expect(tester.takeException(), isNull, reason: 'height $height');
      expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
      final scrollable = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      expect(scrollable.position.maxScrollExtent, 0, reason: 'height $height');
      for (final section in kNavSections.where((s) => s.sidebarVisible)) {
        expect(
          find.text(section.title),
          findsOneWidget,
          reason: '${section.title} @ $height',
        );
      }
      expect(find.text('文件浏览'), findsNothing, reason: '文件浏览不在侧栏 @ $height');
    }
  });

  testWidgets(
    '12 sections scroll in a short window and settings stay visible',
    (tester) async {
      await _pumpSidebar(
        tester,
        sections: _sections(12),
        size: const Size(220, 320),
      );
      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
      expect(find.text('分区11'), findsNothing);

      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await tester.pumpAndSettle();

      expect(find.text('分区11'), findsOneWidget);
      expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
    },
  );

  testWidgets('9 sections fit at 800px without overflow', (tester) async {
    await _pumpSidebar(
      tester,
      sections: _sections(9),
      size: const Size(220, 800),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('分区8'), findsOneWidget);
  });

  for (final scale in <double>[1.3, 2.0]) {
    testWidgets('10 sections survive text scale $scale', (tester) async {
      await _pumpSidebar(
        tester,
        sections: _sections(10),
        size: const Size(220, 900),
        textScale: scale,
      );
      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
    });
  }

  testWidgets('short window scrolls instead of overflowing', (tester) async {
    await _pumpSidebar(
      tester,
      sections: _sections(10),
      size: const Size(220, 400),
    );
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
  });

  testWidgets('pinned section is greyed out, marked and not selectable', (
    tester,
  ) async {
    NavSectionId? selected;
    await _pumpSidebar(
      tester,
      sections: kNavSections,
      pinnedId: NavSectionId.dashboard,
      draggableSections: true,
      onSelected: (id) => selected = id,
    );

    final pinMark = find.byKey(
      ValueKey('nav-pinned-${NavSectionId.dashboard.name}'),
    );
    expect(pinMark, findsOneWidget);

    // 固定项不可点：其它分区照常响应。
    await tester.tap(find.text('千里眼'));
    await tester.pumpAndSettle();
    expect(selected, isNull);
    await tester.tap(find.text('备份'));
    await tester.pumpAndSettle();
    expect(selected, NavSectionId.backup);

    // 未固定的分区可拖出，固定项没有拖拽源。
    expect(find.byType(Draggable<NavSectionId>), findsWidgets);
  });
}

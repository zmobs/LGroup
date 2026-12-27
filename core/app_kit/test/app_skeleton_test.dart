import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/widgets/app_skeleton.dart';

void main() {
  testWidgets('列表骨架按行数渲染占位块', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: AppSkeletonList(rows: 3))),
    );

    expect(find.byType(AppSkeleton), findsNWidgets(9));
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.label == '加载中',
      ),
      findsOneWidget,
    );

    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('系统开启减少动画时骨架屏仍然渲染', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: const Scaffold(
          body: AppSkeletonPulse(child: AppSkeleton(width: 80)),
        ),
      ),
    );

    expect(find.byType(AppSkeleton), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('卡片骨架带页脚时多渲染一行文字块', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(width: 200, child: AppSkeletonCard(showFooter: false)),
        ),
      ),
    );

    expect(find.byType(AppSkeleton), findsNWidgets(2));
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('卡片网格骨架按传入 gridDelegate 铺满宽容器，不靠左堆叠', (tester) async {
    const delegate = SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: 2,
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      mainAxisExtent: 186,
    );
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 600,
            child: AppSkeletonGrid(count: 4, gridDelegate: delegate),
          ),
        ),
      ),
    );

    final grid = tester.widget<GridView>(find.byType(GridView));
    expect(grid.gridDelegate, delegate);
    final cards = find.byType(AppSkeletonCard);
    expect(cards, findsNWidgets(4));

    final first = tester.getRect(cards.at(0));
    final second = tester.getRect(cards.at(1));
    expect(first.left, closeTo(0, 1));
    expect(second.right, closeTo(800, 1));
    expect(first.width, closeTo((800 - 12) / 2, 1));
    expect(second.top, closeTo(first.top, 1));
    expect(first.height, closeTo(186, 1));

    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

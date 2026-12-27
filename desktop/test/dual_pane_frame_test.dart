import 'package:lgroup_app_kit/widgets/dual_pane_frame.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    home: Scaffold(body: SizedBox(width: 900, height: 600, child: child)),
  );
}

void main() {
  testWidgets('right pane is hidden while right is null', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const DualPaneFrame(
          left: ColoredBox(
            color: Colors.red,
            child: Center(child: Text('左栏内容')),
          ),
        ),
      ),
    );

    expect(find.text('左栏内容'), findsOneWidget);
    expect(find.byKey(const ValueKey('dual-pane-frame')), findsNothing);
    expect(find.byKey(const ValueKey('dual-pane-divider')), findsNothing);
  });

  testWidgets('left and right panes render side by side', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const DualPaneFrame(
          left: ColoredBox(
            color: Colors.red,
            child: Center(child: Text('左栏内容')),
          ),
          right: ColoredBox(
            color: Colors.blue,
            child: Center(child: Text('右栏内容')),
          ),
        ),
      ),
    );

    expect(find.text('左栏内容'), findsOneWidget);
    expect(find.text('右栏内容'), findsOneWidget);
    expect(find.byKey(const ValueKey('dual-pane-frame')), findsOneWidget);
    expect(find.byKey(const ValueKey('dual-pane-divider')), findsOneWidget);

    // 右栏是固定基准窄栏（默认 420），左栏吸收剩余宽度。
    final rightSlot = find.byKey(const ValueKey('dual-pane-right-slot'));
    expect(tester.getSize(rightSlot).width, 420);
    final frameWidth = tester
        .getSize(find.byKey(const ValueKey('dual-pane-frame')))
        .width;
    expect(
      tester.getSize(find.text('左栏内容')).width,
      lessThanOrEqualTo(frameWidth - 420),
    );
  });

  testWidgets(
    'dragging the divider resizes the fixed right rail within 360-460',
    (tester) async {
      await tester.pumpWidget(
        _wrap(
          const DualPaneFrame(
            left: ColoredBox(
              color: Colors.red,
              child: Center(child: Text('左栏内容')),
            ),
            right: ColoredBox(
              color: Colors.blue,
              child: Center(child: Text('右栏内容')),
            ),
          ),
        ),
      );

      final divider = find.byKey(const ValueKey('dual-pane-divider'));
      final rightSlot = find.byKey(const ValueKey('dual-pane-right-slot'));
      final startX = tester.getCenter(divider).dx;
      await tester.drag(divider, const Offset(300, 0));
      await tester.pumpAndSettle();
      expect(tester.getCenter(divider).dx, isNot(startX));
      // 向右拖把右栏压到下限 360（对齐插件最小视窗）即停。
      expect(tester.getSize(rightSlot).width, 360);

      // 向左拖超过上限停在 460（保证右栏始终 compact / xs）。
      await tester.drag(divider, const Offset(-2000, 0));
      await tester.pumpAndSettle();
      expect(tester.getSize(rightSlot).width, 460);
    },
  );
}

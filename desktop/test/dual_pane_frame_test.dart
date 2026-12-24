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

    // 左右各占约一半宽度。
    final leftWidth = tester.getSize(find.text('左栏内容')).width;
    final rightWidth = tester.getSize(find.text('右栏内容')).width;
    expect(leftWidth, rightWidth);
  });

  testWidgets(
    'dragging the divider changes the split ratio but stays clamped',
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
      final startX = tester.getCenter(divider).dx;
      await tester.drag(divider, const Offset(300, 0));
      await tester.pumpAndSettle();
      expect(tester.getCenter(divider).dx, isNot(startX));

      // 继续拖超过上限也不会越过 70%。
      await tester.drag(divider, const Offset(2000, 0));
      await tester.pumpAndSettle();
      final dividerX = tester.getCenter(divider).dx;
      final frameWidth = tester
          .getSize(find.byKey(const ValueKey('dual-pane-frame')))
          .width;
      expect(dividerX / frameWidth, lessThanOrEqualTo(0.72));
    },
  );
}

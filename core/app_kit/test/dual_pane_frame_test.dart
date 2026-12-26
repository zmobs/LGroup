import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/widgets/dual_pane_frame.dart';

void main() {
  testWidgets('默认左宽右窄（约 62/38）', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 1000,
            height: 400,
            child: DualPaneFrame(
              left: const SizedBox.expand(key: ValueKey('left')),
              right: const SizedBox.expand(key: ValueKey('right')),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final leftWidth = tester.getSize(find.byKey(const ValueKey('left'))).width;
    final rightWidth = tester
        .getSize(find.byKey(const ValueKey('right')))
        .width;
    expect(leftWidth, greaterThan(rightWidth));
    // 扣除 6px 分隔条后约 617 / 377。
    expect(leftWidth / (leftWidth + rightWidth), closeTo(0.62, 0.02));
  });
}

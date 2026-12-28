import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/widgets/dual_pane_frame.dart';

void main() {
  testWidgets('右栏固定 420，左栏吸收剩余宽度', (tester) async {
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
    // 测试视口宽 800：扣除 6px 分隔条后右栏固定 420，左栏为 374。
    expect(rightWidth, closeTo(420, 0.5));
    expect(leftWidth, closeTo(374, 0.5));
  });
}

import 'package:dobuilder_app_kit/core/app_colors.dart';
import 'package:dobuilder_app_kit/core/status_light.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('显示标签并在可点击时触发回调', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      wrap(
        StatusLight(
          label: 'LLM',
          dotColor: AppColors.success,
          tooltip: '大模型已配置，点击前往设置',
          onClick: () => taps++,
        ),
      ),
    );
    expect(find.text('LLM'), findsOneWidget);
    await tester.tap(find.text('LLM'));
    expect(taps, 1);
  });

  testWidgets('busy 时圆点位置换成加载指示器', (tester) async {
    await tester.pumpWidget(
      wrap(StatusLight(label: '云端', dotColor: AppColors.warning, busy: true)),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('未提供 onClick 时为只读、不可点', (tester) async {
    await tester.pumpWidget(
      wrap(StatusLight(label: '保险箱', dotColor: AppColors.warning)),
    );
    expect(find.byType(InkWell), findsNothing);
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/widgets/app_form_dialog.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';

void main() {
  testWidgets('表单弹窗固定动作顺序：附加动作 → 取消 → 主按钮', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => AppFormDialog(
                  title: '设置别名',
                  width: 400,
                  confirmLabel: '保存',
                  onConfirm: () => Navigator.of(context).pop(),
                  leadingActions: [
                    TextButton(onPressed: () {}, child: const Text('清除别名')),
                  ],
                  child: const Text('表单内容'),
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(find.text('设置别名'), findsOneWidget);
    expect(find.text('表单内容'), findsOneWidget);
    final leading = tester.getTopLeft(find.text('清除别名'));
    final cancel = tester.getTopLeft(find.text('取消'));
    final confirm = tester.getTopLeft(find.text('保存'));
    expect(leading.dx, lessThan(cancel.dx));
    expect(cancel.dx, lessThan(confirm.dx));
  });

  testWidgets('忙碌时主按钮禁用并显示统一转圈', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppFormDialog(
            title: '保存中',
            confirmLabel: '保存',
            busy: true,
            onConfirm: () {},
            child: const Text('内容'),
          ),
        ),
      ),
    );

    final confirm = find.widgetWithText(FilledButton, '保存');
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    expect(find.byType(AppLoadingIndicator), findsOneWidget);
  });
}

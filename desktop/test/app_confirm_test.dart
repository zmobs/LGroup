import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late ColorScheme scheme;

  Future<void> pumpAsk(
    WidgetTester tester, {
    required bool destructive,
    required void Function(bool result) onResult,
  }) async {
    scheme = buildAppTheme(Brightness.light).colorScheme;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  final result = await showAppConfirm(
                    context,
                    title: '删除这条记录？',
                    message: '删掉后无法恢复。',
                    actionLabel: '删除',
                    destructive: destructive,
                  );
                  onResult(result);
                },
                child: const Text('询问'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('询问'));
    await tester.pumpAndSettle();
  }

  testWidgets('确认框按约定显示标题、正文与两个按钮', (tester) async {
    await pumpAsk(tester, destructive: false, onResult: (_) {});

    expect(find.text('删除这条记录？'), findsOneWidget);
    expect(find.text('删掉后无法恢复。'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '取消'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '删除'), findsOneWidget);
  });

  testWidgets('点取消返回 false', (tester) async {
    bool? result;
    await pumpAsk(
      tester,
      destructive: false,
      onResult: (value) => result = value,
    );

    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();

    expect(result, isFalse);
  });

  testWidgets('点确认键返回 true', (tester) async {
    bool? result;
    await pumpAsk(
      tester,
      destructive: false,
      onResult: (value) => result = value,
    );

    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();

    expect(result, isTrue);
  });

  testWidgets('破坏性确认键用错误色', (tester) async {
    await pumpAsk(tester, destructive: true, onResult: (_) {});
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '删除'),
    );
    expect(
      button.style?.backgroundColor?.resolve(<WidgetState>{}),
      scheme.error,
    );
  });

  testWidgets('普通确认键不覆盖按钮底色', (tester) async {
    await pumpAsk(tester, destructive: false, onResult: (_) {});
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '删除'),
    );
    expect(button.style?.backgroundColor, isNull);
  });

  testWidgets('未保存草稿确认使用统一文案与破坏性确认键', (tester) async {
    bool? result;
    scheme = buildAppTheme(Brightness.light).colorScheme;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  result = await confirmDiscardChanges(context);
                },
                child: const Text('离开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('离开'));
    await tester.pumpAndSettle();

    expect(find.text('放弃未保存的修改？'), findsOneWidget);
    expect(find.text('当前修改还没有保存，离开后会丢失。'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '取消'), findsOneWidget);
    final confirm = find.widgetWithText(FilledButton, '放弃修改');
    expect(confirm, findsOneWidget);
    final button = tester.widget<FilledButton>(confirm);
    expect(
      button.style?.backgroundColor?.resolve(<WidgetState>{}),
      scheme.error,
    );

    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });
}

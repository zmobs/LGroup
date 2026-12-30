import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 提示条（SnackBar）行为的回归测试。
///
/// 背景：Flutter 3.47 起，`SnackBar` 带 `action` 时会把 `persist` 默认成 true
/// （`snack_bar.dart`：`persist = persist ?? action != null`），
/// 于是超时计时器触发后直接 return，提示条**永远不会自动消失**。
/// "打包调试 已完成" 正是带"查看日志"按钮的提示，所以会一直挂在屏幕上。
void main() {
  /// 推进到超时并让退场动画播完。
  Future<void> settleAfterTimeout(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
  }

  Future<void> pumpApp(
    WidgetTester tester, {
    required void Function(BuildContext context) onShow,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        scaffoldMessengerKey: appScaffoldMessengerKey,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => onShow(context),
              child: const Text('go'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('普通提示会自动消失', (tester) async {
    await pumpApp(tester, onShow: (context) => context.showAppMessage('已复制路径'));
    expect(find.text('已复制路径'), findsOneWidget);

    await settleAfterTimeout(tester);
    expect(find.text('已复制路径'), findsNothing);
  });

  testWidgets('提示显示期间标记可见，关闭后恢复', (tester) async {
    appSnackBarVisible.value = false;
    await pumpApp(tester, onShow: (context) => context.showAppMessage('已保存'));
    expect(appSnackBarVisible.value, isTrue);

    await settleAfterTimeout(tester);
    expect(appSnackBarVisible.value, isFalse);
  });

  testWidgets('错误提示会自动消失', (tester) async {
    await pumpApp(
      tester,
      onShow: (context) => context.showAppError('保存失败：磁盘已满'),
    );
    expect(find.text('保存失败：磁盘已满'), findsOneWidget);

    await settleAfterTimeout(tester);
    expect(find.text('保存失败：磁盘已满'), findsNothing);
  });

  testWidgets('带操作按钮的提示也会自动消失（本次修复的回归点）', (tester) async {
    await pumpApp(
      tester,
      onShow: (context) => context.showAppActionMessage(
        '打包调试 已完成',
        actionLabel: '查看日志',
        onAction: () {},
      ),
    );
    expect(find.text('打包调试 已完成'), findsOneWidget);
    expect(find.text('查看日志'), findsOneWidget);

    await settleAfterTimeout(tester);
    expect(find.text('打包调试 已完成'), findsNothing);
    expect(find.text('查看日志'), findsNothing);
  });

  testWidgets('带操作按钮的提示可以手动点击', (tester) async {
    var tapped = false;
    await pumpApp(
      tester,
      onShow: (context) => context.showAppActionMessage(
        '打包调试 已完成',
        actionLabel: '查看日志',
        onAction: () => tapped = true,
      ),
    );

    await tester.tap(find.text('查看日志'));
    await tester.pump();
    expect(tapped, isTrue);
  });

  testWidgets('新提示替换旧提示，不会堆成一列', (tester) async {
    appSnackBarVisible.value = false;
    await tester.pumpWidget(
      MaterialApp(
        scaffoldMessengerKey: appScaffoldMessengerKey,
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                TextButton(
                  onPressed: () => context.showAppMessage('第一条'),
                  child: const Text('first'),
                ),
                TextButton(
                  onPressed: () => context.showAppMessage('第二条'),
                  child: const Text('second'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('first'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('第一条'), findsOneWidget);

    await tester.tap(find.text('second'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(find.text('第一条'), findsNothing);
    expect(find.text('第二条'), findsOneWidget);
    // 替换过程中底部消息槽始终由普通提示占用，提醒横幅不会插进来。
    expect(appSnackBarVisible.value, isTrue);

    await settleAfterTimeout(tester);
    expect(find.text('第二条'), findsNothing);
    expect(appSnackBarVisible.value, isFalse);
  });

  testWidgets('没有 ScaffoldMessenger 时不抛异常', (tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox.shrink(),
      ),
    );

    // 没有 MaterialApp，也就没有 ScaffoldMessenger：提示应当被安全丢弃。
    final context = tester.element(find.byType(SizedBox));
    expect(() => context.showAppMessage('无处显示'), returnsNormally);
  });
}

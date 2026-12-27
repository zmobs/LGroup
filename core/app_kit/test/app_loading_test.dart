import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';

void main() {
  testWidgets('Loading 指示器带统一语义与默认样式', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: AppLoadingIndicator())),
    );

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.label == '加载中',
      ),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('延迟 Loading 在阈值前不显示，超过后显示', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AppDelayedLoading(loading: true, child: Text('加载中')),
        ),
      ),
    );

    expect(find.text('加载中'), findsNothing);
    await tester.pump(const Duration(milliseconds: 149));
    expect(find.text('加载中'), findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.text('加载中'), findsOneWidget);
  });

  testWidgets('线性进度条 value 为空时为不确定进度', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: AppLinearProgress())),
    );
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      isNull,
    );
    await tester.pumpWidget(const SizedBox.shrink());

    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: AppLinearProgress(value: 0.42))),
    );
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.42,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('忙碌按钮防重、延迟转圈、显示 busyLabel 并至少停留最短时长', (tester) async {
    var calls = 0;
    final completer = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppBusyButton(
            label: '保存',
            busyLabel: '保存中…',
            variant: AppButtonVariant.primary,
            onPressed: () {
              calls += 1;
              return completer.future;
            },
          ),
        ),
      ),
    );

    await tester.tap(find.text('保存'));
    await tester.pump();
    expect(calls, 1);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.tap(find.byType(FilledButton), warnIfMissed: false);
    await tester.pump();
    expect(calls, 1);

    expect(find.byType(AppLoadingIndicator), findsNothing);
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byType(AppLoadingIndicator), findsOneWidget);
    expect(find.text('保存中…'), findsOneWidget);

    completer.complete();
    await tester.pump();
    expect(find.byType(AppLoadingIndicator), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.byType(AppLoadingIndicator), findsNothing);
    expect(find.text('保存'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
  });

  testWidgets('区块遮罩在延迟后显示并保留原内容', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AppLoadingOverlay(
            loading: true,
            label: '同步中',
            child: Text('原内容'),
          ),
        ),
      ),
    );

    expect(find.text('原内容'), findsOneWidget);
    expect(find.byType(AppLoadingIndicator), findsNothing);
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byType(AppLoadingIndicator), findsOneWidget);
    expect(find.text('同步中'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

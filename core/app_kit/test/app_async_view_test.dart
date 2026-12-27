import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/widgets/app_async_view.dart';
import 'package:lgroup_app_kit/widgets/empty_state.dart';

void main() {
  testWidgets('加载中优先显示指示器', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AppAsyncView(
            loading: true,
            error: '旧错误',
            isEmpty: true,
            child: Text('内容'),
          ),
        ),
      ),
    );

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('旧错误'), findsNothing);
    expect(find.text('内容'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('失败显示错误条与重试，不冒充空态', (tester) async {
    var retried = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppAsyncView(
            loading: false,
            error: '读取失败：网络不可用',
            isEmpty: true,
            onRetry: () => retried += 1,
            child: const Text('内容'),
          ),
        ),
      ),
    );

    expect(find.byType(AppErrorBanner), findsOneWidget);
    expect(find.text('读取失败：网络不可用'), findsOneWidget);
    expect(find.byType(EmptyState), findsNothing);
    await tester.tap(find.text('重试'));
    expect(retried, 1);
  });

  testWidgets('空态使用统一 EmptyState，可传入自定义空态', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AppAsyncView(loading: false, isEmpty: true, child: Text('内容')),
        ),
      ),
    );
    expect(find.byType(EmptyState), findsOneWidget);
    expect(find.text('内容'), findsNothing);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AppAsyncView(
            loading: false,
            isEmpty: true,
            empty: Text('自定义空态'),
            child: Text('内容'),
          ),
        ),
      ),
    );
    expect(find.text('自定义空态'), findsOneWidget);
  });

  testWidgets('有数据时渲染内容，加载占位可替换为骨架屏', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AppAsyncView(loading: false, isEmpty: false, child: Text('内容')),
        ),
      ),
    );
    expect(find.text('内容'), findsOneWidget);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AppAsyncView(
            loading: true,
            loadingPlaceholder: Text('骨架占位'),
            child: Text('内容'),
          ),
        ),
      ),
    );
    expect(find.text('骨架占位'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}

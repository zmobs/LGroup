import 'package:lgroup_app_kit/widgets/status_light.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('状态组指示器显示标签并在可点击时触发回调', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      wrap(
        StatusIndicator(
          indicator: TopBarStatusIndicator(
            id: 'llm',
            label: 'LLM',
            status: TopBarStatus.ok,
            tooltip: '大模型已配置，点击前往设置',
            onClick: () => taps++,
          ),
        ),
      ),
    );
    expect(find.text('LLM'), findsOneWidget);
    await tester.tap(find.text('LLM'));
    expect(taps, 1);
  });

  testWidgets('busy 时圆点位置换成加载指示器', (tester) async {
    await tester.pumpWidget(
      wrap(
        const StatusIndicator(
          indicator: TopBarStatusIndicator(
            id: 'cloud',
            label: '云端',
            status: TopBarStatus.warn,
            busy: true,
          ),
        ),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('未提供 onClick 时为只读、不可点', (tester) async {
    await tester.pumpWidget(
      wrap(
        const StatusIndicator(
          indicator: TopBarStatusIndicator(
            id: 'vault',
            label: '保险箱',
            status: TopBarStatus.warn,
          ),
        ),
      ),
    );
    expect(find.byType(InkWell), findsNothing);
  });

  testWidgets('计数组指示器显示数量徽标与加载圈', (tester) async {
    await tester.pumpWidget(
      wrap(
        const CountIndicator(
          indicator: TopBarCountIndicator(
            id: 'tasks',
            icon: Icons.task_alt_outlined,
            label: '任务中心',
            count: 3,
            busy: true,
          ),
        ),
      ),
    );
    expect(find.text('任务中心'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });
}

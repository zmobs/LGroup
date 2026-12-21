import 'package:dobuilder_app_kit/core/theme.dart';
import 'package:dobuilder_app_kit/widgets/agent_capability_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('列出能力：只读直接调用，写操作先确认再带 confirmed', (tester) async {
    tester.view.physicalSize = const Size(1400, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final calls = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showAgentCapabilityDialog(
                  context,
                  load: () async => const <Map<String, dynamic>>[
                    <String, dynamic>{
                      'id': 'device.info',
                      'description': '只读',
                      'write': false,
                    },
                    <String, dynamic>{
                      'id': 'system.power',
                      'description': '写操作',
                      'write': true,
                    },
                  ],
                  invoke:
                      (
                        String id, {
                        Map<String, dynamic> args = const <String, dynamic>{},
                        bool confirmed = false,
                      }) async {
                        calls.add('$id:$confirmed');
                        return <String, dynamic>{'ok': true};
                      },
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('device.info'), findsOneWidget);
    expect(find.text('system.power'), findsOneWidget);

    // 只读：调用 → 参数下一步 → 结果，不再弹确认。
    await tester.tap(find.widgetWithText(TextButton, '调用').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    expect(calls, <String>['device.info:false']);
    expect(find.textContaining('调用结果'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '关闭').last);
    await tester.pumpAndSettle();

    // 写操作：调用 → 参数 → 二次确认 → 带 confirmed 执行。
    await tester.tap(find.widgetWithText(TextButton, '调用').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    expect(find.textContaining('这是写操作'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '调用'));
    await tester.pumpAndSettle();
    expect(calls, <String>['device.info:false', 'system.power:true']);
  });
}

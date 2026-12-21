import 'package:dobuilder_app_kit/widgets/capability_doc_dialog.dart';
import 'package:dobuilder_capability_core/capability_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

List<Map<String, dynamic>> _catalog() => <Map<String, dynamic>>[
  <String, dynamic>{
    'spec': CapabilitySpec(
      id: 'os.info',
      namespace: CapabilityNamespace.os,
      trust: CapabilityTrust.system,
      title: '主机信息',
      summary: '读取主机名与平台。只读。',
      description: '读取主机名与平台。',
      parameters: const <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
      },
      errors: const <String>[CapabilityErrorCodes.failed],
      exposures: const <CapabilityExposure>{
        CapabilityExposure.cli,
        CapabilityExposure.script,
      },
      scriptPath: const <String>['os', 'info'],
    ).toJson(),
    'availability': <String, dynamic>{'available': true, 'reason': 'ok'},
  },
];

String _currentText(WidgetTester tester) =>
    tester.widget<SelectableText>(find.byType(SelectableText)).data ?? '';

void main() {
  testWidgets('能力文档弹窗按格式渲染并可切换', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                showCapabilityDocDialog(context, catalog: _catalog()),
            child: const Text('打开'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(find.text('能力文档'), findsOneWidget);
    expect(_currentText(tester), contains('### os.info'));
    expect(_currentText(tester), contains('脚本入口：`app.os.info`'));

    await tester.tap(find.text('LLM tools'));
    await tester.pumpAndSettle();
    expect(_currentText(tester), contains('"name": "os_info"'));

    await tester.tap(find.text('使用规则'));
    await tester.pumpAndSettle();
    expect(_currentText(tester), contains('# DoBuilder 能力使用规则'));

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('能力文档'), findsNothing);
  });
}

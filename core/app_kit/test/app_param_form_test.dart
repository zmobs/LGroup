import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lgroup_app_core/app_core.dart';
import 'package:lgroup_app_kit/widgets/apps/app_param_form.dart';

AppInvokeSpec _spec(String id) {
  for (final contract in kAppRuntimeContracts) {
    for (final spec in contract.invokes) {
      if (spec.id == id) {
        return spec;
      }
    }
  }
  throw StateError('missing spec $id');
}

Future<void> _pumpForm(
  WidgetTester tester, {
  required AppParamSchema schema,
  required Map<String, dynamic> initial,
  required ValueChanged<Map<String, dynamic>> onChanged,
}) async {
  var draft = Map<String, dynamic>.from(initial);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => SingleChildScrollView(
            child: AppParamForm(
              schema: schema,
              value: draft,
              onChanged: (next) {
                setState(() => draft = next);
                onChanged(next);
              },
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('开关参数：默认关闭，打开后只输出与默认值的差异', (tester) async {
    final schema = AppParamSchema.fromParameters(
      _spec('opencode.run').parameters,
    );
    var latest = <String, dynamic>{};
    await _pumpForm(
      tester,
      schema: schema,
      initial: const <String, dynamic>{},
      onChanged: (next) => latest = next,
    );
    expect(find.text('自动批准权限'), findsOneWidget);
    expect(find.text('高风险选项：保存或派发前需要再次确认'), findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('app-param-auto')));
    await tester.pumpAndSettle();
    expect(latest, <String, dynamic>{'auto': true});
    expect(find.text('高风险选项：保存或派发前需要再次确认'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('app-param-auto')));
    await tester.pumpAndSettle();
    expect(latest, isEmpty);
  });

  testWidgets('多选参数：按枚举展示 chips，增删都写回 invokeArgs', (tester) async {
    final schema = AppParamSchema.fromParameters(
      _spec('qodercn.run').parameters,
    );
    var latest = <String, dynamic>{};
    await _pumpForm(
      tester,
      schema: schema,
      initial: const <String, dynamic>{},
      onChanged: (next) => latest = next,
    );
    expect(find.byType(FilterChip), findsNWidgets(4));

    await tester.tap(find.widgetWithText(FilterChip, 'Read'));
    await tester.pumpAndSettle();
    expect(latest, <String, dynamic>{
      'allowedTools': <String>['Grep', 'WebSearch'],
    });
  });

  testWidgets('高级参数默认折叠，展开后渲染数字输入与文本输入', (tester) async {
    final schema = AppParamSchema.fromParameters(
      _spec('qodercn.run').parameters,
    );
    await _pumpForm(
      tester,
      schema: schema,
      initial: const <String, dynamic>{},
      onChanged: (_) {},
    );
    expect(
      find.byKey(const ValueKey<String>('app-param-maxOutputTokens')),
      findsNothing,
    );
    await tester.tap(find.text('高级选项'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('app-param-maxOutputTokens')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('app-param-appendSystemPrompt')),
      findsOneWidget,
    );
  });

  testWidgets('参数 chips：默认参数不显示，非默认参数展示可读标签', (tester) async {
    final schema = AppParamSchema.fromParameters(
      _spec('qodercn.run').parameters,
    );
    var edited = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppParamChips(
            schema: schema,
            value: const <String, dynamic>{
              'permissionMode': 'accept_edits',
              'allowedTools': <String>['Read', 'Grep', 'WebSearch'],
            },
            onEdit: () => edited = true,
          ),
        ),
      ),
    );
    expect(find.text('权限模式：接受编辑'), findsOneWidget);
    expect(find.textContaining('允许的工具'), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('app-param-edit')));
    expect(edited, isTrue);
  });

  testWidgets('参数编辑弹窗：高风险参数保存前必须二次确认', (tester) async {
    final spec = _spec('opencode.run');
    final schema = AppParamSchema.fromParameters(spec.parameters);
    Map<String, dynamic>? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  saved = await showAppParamEditorDialog(
                    context,
                    title: '运行参数',
                    schema: schema,
                    initialValue: const <String, dynamic>{},
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('app-param-auto')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('app-param-save')));
    await tester.pumpAndSettle();

    expect(find.text('确认启用高风险参数'), findsOneWidget);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('app-param-save')),
      findsOneWidget,
    );
    expect(saved, isNull);

    await tester.tap(find.byKey(const ValueKey<String>('app-param-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认启用'));
    await tester.pumpAndSettle();
    expect(saved, <String, dynamic>{'auto': true});
  });
}

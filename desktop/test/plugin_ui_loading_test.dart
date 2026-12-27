import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';
import 'package:lgroup_app_kit/widgets/app_skeleton.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_page_host.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';

class _ControlledDispatcher implements PluginActionDispatcher {
  _ControlledDispatcher(this.completer);

  final Completer<PluginActionResult> completer;
  int calls = 0;

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) {
    calls += 1;
    return completer.future;
  }
}

PluginUiDocument _document(Map<String, Object?> root) {
  final result = parsePluginUiDocument(<String, Object?>{
    'schemaVersion': 1,
    'root': root,
  });
  expect(result.value, isNotNull, reason: result.issues.join('\n'));
  return result.value!;
}

Future<void> _pumpHost(
  WidgetTester tester, {
  required PluginUiDocument document,
  required PluginActionDispatcher dispatcher,
  Map<String, Object?> initialState = const <String, Object?>{},
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: PluginPageHost(
          pluginId: 'test',
          document: document,
          dispatcher: dispatcher,
          initialState: initialState,
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('按钮动作执行期间显示统一转圈与 busyLabel，结束后恢复', (tester) async {
    final completer = Completer<PluginActionResult>();
    final dispatcher = _ControlledDispatcher(completer);
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'button',
          'label': '保存',
          'busyLabel': '保存中…',
          'variant': 'primary',
          'onTap': <String, Object?>{'action': 'test.save'},
        },
      ],
    });
    await _pumpHost(tester, document: document, dispatcher: dispatcher);

    await tester.tap(find.text('保存'));
    await tester.pump();
    expect(dispatcher.calls, 1);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    // 延迟阈值前不出现转圈，避免快动作闪烁。
    expect(find.byType(AppLoadingIndicator), findsNothing);
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byType(AppLoadingIndicator), findsWidgets);
    expect(find.byType(AppLinearProgress), findsWidgets);
    expect(find.text('保存中…'), findsOneWidget);
    expect(find.text('保存'), findsNothing);

    completer.complete(const PluginActionResult());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.text('保存'), findsOneWidget);
    expect(find.byType(AppLoadingIndicator), findsNothing);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
  });

  testWidgets('progress 缺少 value 时显示不确定进度', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'progress',
      'label': '扫描中',
    });
    await _pumpHost(
      tester,
      document: document,
      dispatcher: _ControlledDispatcher(Completer<PluginActionResult>()),
    );

    final indicator = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(indicator.value, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('list.loadingBind 为真时显示骨架屏而不是空态', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'list',
      'items': <String, Object?>{'bind': 'state.rows'},
      'loadingBind': <String, Object?>{'bind': 'state.loading'},
      'emptyText': '还没有数据',
      'item': <String, Object?>{'type': 'text', 'text': 'row'},
    });
    await _pumpHost(
      tester,
      document: document,
      dispatcher: _ControlledDispatcher(Completer<PluginActionResult>()),
      initialState: const <String, Object?>{
        'loading': true,
        'rows': <Object?>[],
      },
    );

    expect(find.byType(AppSkeletonList), findsOneWidget);
    expect(find.text('还没有数据'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

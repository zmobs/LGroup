import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_page_host.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeDispatcher implements PluginActionDispatcher {
  final List<({String action, Map<String, Object?> params})> calls =
      <({String action, Map<String, Object?> params})>[];

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    calls.add((action: action, params: params));
    return const PluginActionResult();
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

Future<void> _pump(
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
  await tester.pumpAndSettle();
}

List<String> _rowOrder(WidgetTester tester, List<String> names) {
  final entries = <({String name, double y})>[
    for (final name in names) (name: name, y: tester.getTopLeft(find.text(name)).dy),
  ];
  entries.sort((a, b) => a.y.compareTo(b.y));
  return <String>[for (final entry in entries) entry.name];
}

void main() {
  testWidgets('dataGrid 可排序表头点击切换升序/降序', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'dataGrid',
      'rows': <String, Object?>{'bind': 'state.rows'},
      'columns': <Object?>[
        <String, Object?>{'key': 'name', 'label': '名称', 'sortable': true},
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: _FakeDispatcher(),
      initialState: const <String, Object?>{
        'rows': <Object?>[
          <String, Object?>{'name': 'B'},
          <String, Object?>{'name': 'A'},
          <String, Object?>{'name': 'C'},
        ],
      },
    );
    expect(_rowOrder(tester, <String>['A', 'B', 'C']), <String>['B', 'A', 'C']);

    await tester.tap(find.text('名称'));
    await tester.pumpAndSettle();
    expect(_rowOrder(tester, <String>['A', 'B', 'C']), <String>['A', 'B', 'C']);

    await tester.tap(find.text('名称'));
    await tester.pumpAndSettle();
    expect(_rowOrder(tester, <String>['A', 'B', 'C']), <String>['C', 'B', 'A']);
  });

  testWidgets('dataGrid stickyHeader 在高度有界时表头固定、数据区滚动', (
    tester,
  ) async {
    final rows = <Object?>[
      for (var i = 0; i < 20; i++) <String, Object?>{'name': 'row-$i'},
    ];
    final document = _document(<String, Object?>{
      'type': 'dataGrid',
      'height': 140,
      'stickyHeader': true,
      'rows': <String, Object?>{'bind': 'state.rows'},
      'columns': <Object?>[
        <String, Object?>{'key': 'name', 'label': '名称'},
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: _FakeDispatcher(),
      initialState: <String, Object?>{'rows': rows},
    );
    expect(find.byType(Table), findsNWidgets(2));
    expect(find.text('名称'), findsOneWidget);
    expect(find.text('row-0'), findsOneWidget);
    final headerBefore = tester.getTopLeft(find.text('名称'));
    final rowBefore = tester.getTopLeft(find.text('row-0'));

    await tester.drag(find.text('row-0'), const Offset(0, -120));
    await tester.pumpAndSettle();
    final headerAfter = tester.getTopLeft(find.text('名称'));
    final rowAfter = tester.getTopLeft(find.text('row-0'));
    expect(headerAfter.dy, headerBefore.dy);
    expect(rowAfter.dy, lessThan(rowBefore.dy));
  });

  testWidgets('text href 渲染链接并点击触发 browser.open', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'text',
          'text': '打开示例',
          'href': 'https://example.com/a',
        },
        <String, Object?>{
          'type': 'text',
          'text': '绑定链接',
          'href': <String, Object?>{'bind': 'state.url'},
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{'url': 'http://example.com/b'},
    );

    await tester.tap(find.text('打开示例'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.last.action, 'browser.open');
    expect(dispatcher.calls.last.params['url'], 'https://example.com/a');

    await tester.tap(find.text('绑定链接'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.last.action, 'browser.open');
    expect(dispatcher.calls.last.params['url'], 'http://example.com/b');
  });
}

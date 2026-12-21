import 'package:do_builder/screens/capability_docs_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

List<Map<String, dynamic>> _catalog() {
  Map<String, dynamic> item({
    required String id,
    required String namespace,
    required bool available,
    bool write = false,
  }) {
    return <String, dynamic>{
      'execution': 'local',
      'spec': <String, dynamic>{
        'id': id,
        'namespace': namespace,
        'trust': 'firstParty',
        'title': id,
        'summary': '$id 摘要',
        'description': '$id 说明',
        'parameters': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'value': <String, dynamic>{'type': 'string', 'description': '示例参数'},
          },
        },
        'errors': <String>['failed'],
        'risk': 'standard',
        'write': write,
        'version': '1.0.0',
        'exposures': <String>['cli', 'ui'],
      },
      'availability': <String, dynamic>{
        'available': available,
        'reason': available ? 'ok' : 'owner_offline',
        if (!available) 'hint': '主终端不在线',
      },
    };
  }

  return <Map<String, dynamic>>[
    item(id: 'os.info', namespace: 'os', available: true),
    item(id: 'app.open', namespace: 'app', available: false, write: true),
  ];
}

void main() {
  testWidgets('能力手册能加载、搜索并按可用性筛选', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CapabilityDocsPage(loadCatalog: () async => _catalog()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ExpansionTile), findsNWidgets(2));
    expect(find.textContaining('显示 2 / 2 项'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'app.open');
    await tester.pumpAndSettle();
    expect(find.byType(ExpansionTile), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ExpansionTile),
        matching: find.text('app.open'),
      ),
      findsOneWidget,
    );

    await tester.enterText(find.byType(TextField), '');
    await tester.tap(find.text('仅可用'));
    await tester.pumpAndSettle();
    expect(find.byType(ExpansionTile), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ExpansionTile),
        matching: find.text('os.info'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('空目录展示空状态', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CapabilityDocsPage(
            loadCatalog: () async => const <Map<String, dynamic>>[],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('还没有能力目录'), findsOneWidget);
  });

  testWidgets('整页打开时显示返回按钮并可返回', (tester) async {
    var back = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CapabilityDocsPage(
            loadCatalog: () async => _catalog(),
            onBack: () => back++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('返回'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    expect(back, 1);
  });
}

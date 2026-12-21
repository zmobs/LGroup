import 'package:do_builder/screens/agent/agent_catalog_views.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_catalog_host.dart';

/// 分身 UI 的应用/插件页只消费 daemon 上报的能力清单，不在本地探测。
void main() {
  late TestAppCatalogHost catalog;
  setUpAll(() async {
    catalog = await TestAppCatalogHost.create();
  });
  tearDownAll(() => catalog.dispose());

  testWidgets('应用页按 daemon 的 app.invoke.actions 展示', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: catalog.wrap(
            AgentAppsView(
              loadCapabilities: () async => <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 'app.invoke',
                  'actions': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'id': 'workbuddy.run',
                      'description': 'WorkBuddy · 执行任务',
                      'parameters': <String, dynamic>{
                        'type': 'object',
                        'properties': <String, dynamic>{
                          'instruction': <String, dynamic>{'type': 'string'},
                        },
                      },
                    },
                  ],
                },
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('WorkBuddy'), findsOneWidget);
    expect(find.textContaining('workbuddy.run'), findsWidgets);
  });

  testWidgets('插件页按 daemon 的 plugin.invoke.actions 展示', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentPluginsView(
            loadCapabilities: () async => <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'plugin.invoke',
                'actions': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'id': 'logs.tail',
                    'description': '读取运行日志：读取 daemon 日志尾部',
                    'parameters': <String, dynamic>{
                      'type': 'object',
                      'properties': <String, dynamic>{
                        'limit': <String, dynamic>{'type': 'integer'},
                      },
                    },
                  },
                ],
              },
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('logs.tail'), findsOneWidget);
    expect(find.textContaining('读取运行日志'), findsOneWidget);
  });
}

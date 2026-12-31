import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup/screens/chat_page.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/services/hub/hub_chat_controller.dart';
import 'package:lgroup_app_kit/services/hub/hub_client_cache.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

Future<void> _waitUntil(
  WidgetTester tester,
  bool Function() condition, {
  String? reason,
}) async {
  for (var i = 0; i < 120; i++) {
    if (condition()) {
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
  fail('等待超时：${reason ?? '条件未满足'}');
}

Future<void> _settle(WidgetTester tester, {int rounds = 12}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
  await tester.pump();
}

void main() {
  testWidgets('Hub 不可达：聊天页展示只读缓存并禁用写操作', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('chat_hub_cache_'),
    ))!;
    addTearDown(() => deleteTempDirectory(directory));

    final now = DateTime.now().millisecondsSinceEpoch;
    final store = HubClientCacheStore(directory);
    await tester.runAsync(
      () => store.save(
        HubClientCacheSnapshot(
          hubId: 'hub_cached',
          updatedAt: now,
          lobbyMessages: <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'm1',
              'room': 'lobby',
              'from': <String, dynamic>{'id': 'term_a', 'name': '桌面'},
              'kind': 'text',
              'text': '缓存里的历史消息',
              'createdAt': now,
              'seq': 1,
            },
            <String, dynamic>{
              'id': 'cf_1',
              'room': 'lobby',
              'from': <String, dynamic>{
                'id': 'bot_dev_1',
                'name': '书房分身',
                'isBot': true,
              },
              'kind': 'confirm',
              'text': '删除文件：/tmp/a',
              'createdAt': now + 1,
              'seq': 2,
              'confirm': <String, dynamic>{
                'status': 'pending',
                'actionLabel': '删除文件',
                'target': '/tmp/a',
                'requesterName': '桌面',
                'expiresAt': now + 3600000,
              },
            },
          ],
          topicMessages: <String, List<Map<String, dynamic>>>{
            'topic_1': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'm2',
                'room': 'lobby',
                'topicId': 'topic_1',
                'from': <String, dynamic>{'id': 'term_a', 'name': '桌面'},
                'kind': 'text',
                'text': '缓存主题消息',
                'createdAt': now + 2,
                'seq': 3,
              },
            ],
          },
          topics: <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'topic_1',
              'name': '缓存主题',
              'status': 'open',
              'origin': 'manual',
              'nameSource': 'user',
              'createdBy': 'term_a',
              'createdAt': now,
              'lastActiveAt': now,
            },
          ],
          bots: <Map<String, dynamic>>[
            <String, dynamic>{'id': 'bot_assistant', 'name': '助手'},
          ],
          devices: <Map<String, dynamic>>[
            <String, dynamic>{
              'terminalId': 'dev_1',
              'botId': 'bot_dev_1',
              'name': '书房分身',
            },
          ],
        ),
      ),
    );

    final controller = HubChatController(
      dataDirectory: directory,
      config: AppConfig(
        rootDirectory: Directory(p.join(directory.path, 'config')),
      ),
      autoLaunchHub: false,
    );
    addTearDown(controller.dispose);
    await tester.runAsync(controller.connect);
    await _waitUntil(
      tester,
      () => controller.isReadOnlyCache,
      reason: '控制器加载本地只读缓存',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatPage(
            dataDirectory: directory,
            isActive: true,
            autoProvision: false,
            config: AppConfig(
              rootDirectory: Directory(p.join(directory.path, 'config')),
            ),
            sharedChatService: controller,
            noCredentialsView: const Text('PAIRING_VIEW_MARKER'),
          ),
        ),
      ),
    );
    await _settle(tester);

    expect(find.text('PAIRING_VIEW_MARKER'), findsNothing);
    expect(find.text('缓存里的历史消息'), findsOneWidget);
    expect(find.text('缓存主题'), findsWidgets);
    expect(find.text('只读缓存 / 主终端服务未运行'), findsOneWidget);
    expect(find.text('只读缓存 · 主终端服务未运行'), findsOneWidget);
    expect(find.textContaining('写操作已禁用'), findsOneWidget);
    expect(find.text('主终端服务未运行，无法确认'), findsOneWidget);
    expect(find.text('确认执行'), findsNothing);
    expect(find.text('拒绝'), findsNothing);

    final textField = tester.widget<TextField>(find.byType(TextField));
    expect(textField.enabled, isFalse);

    // 离线切换到主题时展示该主题的缓存消息。
    controller.selectGroup('topic_1');
    await _settle(tester);
    expect(find.text('缓存主题消息'), findsOneWidget);

    // 不做写请求：离线点发送也不会产生副作用（控制器直接拦截）。
    expect(controller.sendText('离线发送'), isNull);
  });
}

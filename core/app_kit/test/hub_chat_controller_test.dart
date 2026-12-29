import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/services/hub/hub_chat_controller.dart';
import 'package:path/path.dart' as p;
import 'package:lgroup_hub_core/hub_core.dart';

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 8),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待超时：${reason ?? '条件未满足'}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

Future<HttpServer> _startFakeModel(String reply) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    await utf8.decoder.bind(request).join();
    final response = request.response;
    response.statusCode = HttpStatus.ok;
    response.headers.contentType = ContentType.json;
    response.write(
      jsonEncode(<String, dynamic>{
        'id': 'chatcmpl_hub',
        'object': 'chat.completion',
        'choices': <Map<String, dynamic>>[
          <String, dynamic>{
            'index': 0,
            'message': <String, dynamic>{'role': 'assistant', 'content': reply},
            'finish_reason': 'stop',
          },
        ],
      }),
    );
    await response.close();
  });
  return server;
}

void main() {
  test('HubChatController：回环连接、历史、本机助手回复、主题与撤回', () async {
    final temp = await Directory.systemTemp.createTemp('hub_chat_controller_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final model = await _startFakeModel('你好，我是主终端助手。');
    addTearDown(() => model.close(force: true));

    final config = AppConfig(rootDirectory: temp);
    await File(p.join(temp.path, AppConfig.configFileName)).writeAsString(
      jsonEncode(<String, dynamic>{
        'llm': <String, dynamic>{
          'agents': <String, dynamic>{
            'chat': <String, dynamic>{
              'providerId': 'fake',
              'baseUrl': 'http://127.0.0.1:${model.port}/v1',
              'apiKey': 'sk-hub-test',
              'model': 'fake-model',
            },
          },
        },
      }),
    );

    final paths = HubPaths(temp.path);
    final daemon = HubDaemon(paths: paths);
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);

    final controller = HubChatController(
      dataDirectory: temp,
      config: config,
      displayName: '桌面',
    );
    addTearDown(controller.dispose);

    expect(controller.isDaemonBacked, isTrue);
    expect(controller.hasCredentials, isTrue);
    await controller.connect();
    await _waitUntil(() => controller.isConnected, reason: 'Hub SSE 就绪');
    await _waitUntil(() => controller.bots.isNotEmpty, reason: '助手名册加载');
    await _waitUntil(() {
      final chat = daemon.status()['chat'];
      if (chat is! Map) {
        return false;
      }
      final llm = chat['llm'];
      return llm is Map && llm['configured'] == true;
    }, reason: '模型配置推送到 Hub');
    expect(controller.credentials.terminalId, 'term_primary');
    expect(controller.self?.id, 'term_primary');
    final diagnostics = controller.diagnosticSnapshot();
    expect(diagnostics['alive'], isTrue);
    expect(diagnostics['hubId'], daemon.identity!.hubId);
    expect(diagnostics['pid'], isNotNull);
    expect(diagnostics['dbPath'], paths.databaseFile.path);
    expect(diagnostics['peers'], isA<List<Object?>>());
    expect(diagnostics['tasks'], isA<Map<String, Object?>>());
    expect(controller.bots.single.id, 'bot_assistant');
    expect(controller.localBots.single.name, '助手');

    // 发送 @助手：Hub 侧编排模型并广播回复，客户端只收发消息。
    final sentId = controller.sendText('@助手 你好');
    expect(sentId, isNotNull);
    await _waitUntil(
      () => controller.groupMessages.length >= 2,
      reason: '助手回复消息',
    );
    final sent = controller.groupMessages.firstWhere((m) => m.id == sentId);
    expect(sent.sendState, ChatMessageSendState.sent);
    expect(sent.seq, 1);
    final reply = controller.groupMessages.last;
    expect(reply.from.isBot, isTrue);
    expect(reply.from.id, 'bot_assistant');
    expect(reply.text, '你好，我是主终端助手。');
    expect(controller.latestSeq, 2);

    // 历史来自 Hub 本地库：重连后仍能拉到同一批消息。
    await controller.disconnect();
    expect(controller.isConnected, isFalse);
    await controller.connect();
    await _waitUntil(() => controller.isConnected, reason: '重连 SSE');
    await _waitUntil(
      () => controller.groupMessages.length == 2,
      reason: '重连加载历史',
    );
    expect(controller.groupMessages.first.id, sentId);

    // 主题：创建后自动选中并加载时间线，消息落该主题。
    controller.createTopic(name: '主题一', participants: const <String>['term_a']);
    await _waitUntil(() => controller.activeGroup != null, reason: '创建并选中主题');
    final topic = controller.activeGroup!;
    expect(topic.name, '主题一');
    final topicMsgId = controller.sendText('主题消息');
    expect(topicMsgId, isNotNull);
    await _waitUntil(
      () => controller.topicMessages.length == 1,
      reason: '主题消息落库',
    );
    expect(controller.topicMessages.single.topicId, topic.id);
    expect(controller.groupMessages.single.text, '主题消息');
    controller.renameTopic(topic.id, '主题一改名', byUser: true);
    await _waitUntil(
      () => controller.activeGroup?.name == '主题一改名',
      reason: '主题改名',
    );
    controller.selectGroup(null);
    expect(controller.activeGroup, isNull);
    expect(controller.groupMessages.length, 2);

    // 撤回自己的消息：Hub 落墓碑并经事件广播。
    controller.recallMessage(sentId!);
    await _waitUntil(
      () => controller.groupMessages.first.recalled,
      reason: '撤回消息广播',
    );
    controller.archiveTopic(topic.id);
    await _waitUntil(
      () => controller.allTopics.first.archivedAt != null,
      reason: '归档主题',
    );
    expect(controller.topics, isEmpty);

    await controller.disconnect();
  });

  test('Hub 未运行时给出明确错误状态', () async {
    final temp = await Directory.systemTemp.createTemp('hub_chat_offline_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final controller = HubChatController(
      dataDirectory: temp,
      config: AppConfig(rootDirectory: temp),
      autoLaunchHub: false,
    );
    addTearDown(controller.dispose);
    await controller.connect();
    await _waitUntil(
      () => controller.state == ChatConnectionState.error,
      reason: '连接失败进入错误态',
    );
    expect(controller.lastError, contains('主终端服务未运行'));
    expect(controller.sendText('hi'), isNull);
    final diagnostics = controller.diagnosticSnapshot();
    expect(diagnostics['alive'], isFalse);
    expect(diagnostics['peers'], isEmpty);
  });
}

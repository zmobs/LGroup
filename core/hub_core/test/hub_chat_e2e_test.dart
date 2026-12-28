// JSON 响应断言大量按动态 Map 取值，测试文件统一豁免 dynamic 调用提示。
// ignore_for_file: avoid_dynamic_calls

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';
import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

import 'support/fake_ctl_server.dart';
import 'support/fake_openai_server.dart';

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

void main() {
  late Directory temp;
  late HubPaths paths;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_chat_e2e_');
    paths = HubPaths(temp.path);
  });

  tearDown(() {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('本机对话端到端：多轮、记忆、本机工具、SSE、UI 未运行与重启后历史完整', () async {
    final openAi = await FakeOpenAiServer.start();
    addTearDown(openAi.close);
    final ctl = await FakeCtlServer.start(
      dataDirectory: temp,
      handler: (String command, Map<String, Object?> args, bool confirmed) {
        if (command == 'diary.list') {
          return <String, Object?>{
            'items': <Map<String, Object?>>[
              <String, Object?>{'date': '2026-12-28', 'text': '发布日记'},
            ],
            'args': args,
          };
        }
        throw const CtlException('unknown_command', '未知命令');
      },
    );

    openAi.scripted.addAll(<Map<String, dynamic>>[
      // 第一轮第一步：同时调用本地记忆与本机日记工具。
      toolCallsMessage(<({String id, String name, Map<String, dynamic> args})>[
        (
          id: 'call_remember',
          name: 'remember',
          args: <String, dynamic>{'text': '用户喜欢简短回答'},
        ),
        (
          id: 'call_diary',
          name: 'local_capability',
          args: <String, dynamic>{
            'command': 'diary.list',
            'args': <String, dynamic>{'limit': 5},
          },
        ),
      ]),
      // 第一轮第二步：拿到工具结果后给出最终回复。
      textMessage('好的，已记住你喜欢简短回答；今天的日记是「发布日记」。'),
      // 第二轮：模型应看到历史与已记住的长期记忆。
      textMessage('你让我记住：你喜欢简短回答。'),
      // 第三轮（桌面 UI 关闭）：再次尝试调用本机日记工具。
      toolCallsMessage(<({String id, String name, Map<String, dynamic> args})>[
        (
          id: 'call_diary_offline',
          name: 'local_capability',
          args: <String, dynamic>{'command': 'diary.list'},
        ),
      ]),
      textMessage('暂时读不到日记：主终端界面没有运行。'),
    ]);

    final daemon = HubDaemon(paths: paths);
    await daemon.start(primaryTerminalId: 'term_primary');
    final client = HubControlClient(paths);
    addTearDown(() async {
      await daemon.stop();
      client.close();
    });

    final events = <Map<String, dynamic>>[];
    final streamErrors = <Object>[];
    final subscription = client.events().listen(
      events.add,
      onError: streamErrors.add,
    );
    addTearDown(() async {
      await subscription.cancel();
    });
    await _waitUntil(
      () => events.any((e) => e['type'] == 'stream.ready'),
      reason: 'SSE 订阅就绪',
    );
    expect(streamErrors, isEmpty);

    // 未配置模型：状态里明确标记，且不会暗中去连云端。
    expect((await client.status())['chat']['llm']['configured'], isFalse);

    // 桌面把解析后的模型配置推送给 Hub，并持久化到 hub/llm.json。
    final configured = await client.invoke(
      'hub.llm.configure',
      args: <String, dynamic>{
        'agents': <String, dynamic>{
          'assistant': <String, dynamic>{
            'providerId': 'fake',
            'baseUrl': openAi.baseUrl,
            'apiKey': 'sk-secret',
            'model': 'fake-model',
          },
        },
      },
    );
    expect(configured['llm']['configured'], isTrue);
    expect(configured['llm']['agents']['assistant']['hasApiKey'], isTrue);
    expect(
      jsonEncode(configured),
      isNot(contains('sk-secret')),
      reason: '状态输出不得回显 API Key',
    );
    expect(paths.llmConfigFile.existsSync(), isTrue);
    expect(paths.llmConfigFile.readAsStringSync(), contains('sk-secret'));

    // 第一轮：发送 @助手 消息，触发 remember + local_capability 工具循环。
    final firstSend = await client.invoke(
      'chat.message.send',
      args: <String, dynamic>{
        'id': 'msg_user_1',
        'text': '@助手 请记住我喜欢简短回答，并看看我的日记',
        'senderId': 'ui:desktop',
        'senderName': '桌面',
      },
      reqId: 'req_send_1',
    );
    expect(firstSend['message']['id'], 'msg_user_1');
    expect(firstSend['message']['seq'], 1);
    expect(firstSend['message']['localSeq'], 1);

    // 同 reqId 重试走幂等缓存，不重复触发助手。
    final replay = await client.invoke(
      'chat.message.send',
      args: <String, dynamic>{
        'id': 'msg_user_1',
        'text': '@助手 请记住我喜欢简短回答，并看看我的日记',
        'senderId': 'ui:desktop',
        'senderName': '桌面',
      },
      reqId: 'req_send_1',
    );
    expect(replay['seq'], 1);

    await daemon.chatRuntime!.idle;
    await _waitUntil(
      () => events.any(
        (e) =>
            e['type'] == 'bot.run.finished' && e['replyToId'] == 'msg_user_1',
      ),
      reason: '第一轮助手运行结束事件',
    );

    final firstHistory = await client.invoke(
      'chat.history.list',
      args: <String, dynamic>{'room': 'lobby', 'limit': 50},
    );
    final firstMessages = (firstHistory['messages'] as List)
        .cast<Map<String, dynamic>>();
    expect(firstMessages.length, 2);
    expect(firstMessages[0]['id'], 'msg_user_1');
    expect(firstMessages[1]['from']['isBot'], isTrue);
    expect(firstMessages[1]['from']['id'], 'bot_assistant');
    expect(firstMessages[1]['text'], contains('已记住你喜欢简短回答'));
    expect(firstMessages[1]['text'], contains('发布日记'));
    expect(firstHistory['latestSeq'], 2);

    // 模型收到的请求：OpenAI 兼容协议、Bearer 密钥、工具清单、工具结果。
    expect(openAi.requests.length, 2);
    expect(openAi.authHeaders, everyElement('Bearer sk-secret'));
    final firstRequest = openAi.requests[0];
    expect(firstRequest['model'], 'fake-model');
    final toolNames =
        ((firstRequest['tools'] as List).cast<Map<String, dynamic>>().map(
          (t) => (t['function'] as Map)['name'],
        )).toSet();
    expect(
      toolNames,
      containsAll(<String>[
        'remember',
        'list_messages',
        'list_members',
        'local_capability',
      ]),
    );
    final secondRequestMessages = (openAi.requests[1]['messages'] as List)
        .cast<Map<String, dynamic>>();
    final rememberResult = secondRequestMessages.firstWhere(
      (m) => m['role'] == 'tool' && m['name'] == 'remember',
    );
    expect(rememberResult['tool_call_id'], 'call_remember');
    expect(rememberResult['content'], contains('已记住'));
    final diaryResult = secondRequestMessages.firstWhere(
      (m) => m['role'] == 'tool' && m['name'] == 'local_capability',
    );
    expect(diaryResult['tool_call_id'], 'call_diary');
    expect(diaryResult['content'], contains('发布日记'));
    expect(ctl.invokeCount, 1);
    expect(ctl.lastBody?['command'], 'diary.list');
    expect((ctl.lastBody?['args'] as Map)['limit'], 5);
    expect(ctl.lastBody?['confirmed'], isFalse);

    // 长期记忆已落 Hub 本地库。
    final memories = await client.invoke('chat.memory.list');
    final entries = (memories['entries'] as List).cast<Map<String, dynamic>>();
    expect(entries.any((e) => e['text'] == '用户喜欢简短回答'), isTrue);
    expect(entries.single['scope'], 'room:lobby');

    // 运行状态与事件流：消息顺序正确，事件可被 UI 消费。
    final status = await client.status();
    expect(status['chat']['enabled'], isTrue);
    expect(status['chat']['messages'], 2);
    expect(status['chat']['llm']['configured'], isTrue);
    int indexOfEvent(bool Function(Map<String, dynamic>) test) =>
        events.indexWhere(test);
    final userCreatedIndex = indexOfEvent(
      (e) =>
          e['type'] == 'message.created' &&
          (e['message'] as Map)['id'] == 'msg_user_1',
    );
    final runStartedIndex = indexOfEvent((e) => e['type'] == 'bot.run.started');
    final botCreatedIndex = indexOfEvent(
      (e) =>
          e['type'] == 'message.created' &&
          ((e['message'] as Map)['from'] as Map)['isBot'] == true,
    );
    expect(userCreatedIndex, isNonNegative);
    expect(runStartedIndex, greaterThan(userCreatedIndex));
    expect(botCreatedIndex, greaterThan(runStartedIndex));
    expect(events.where((e) => e['type'] == 'bot.tool.finished').length, 2);

    // 第二轮：多轮上下文 + 长期记忆都进入 system/history。
    final secondSend = await client.invoke(
      'chat.message.send',
      args: <String, dynamic>{
        'id': 'msg_user_2',
        'text': '@助手 你记得我喜欢什么吗？',
        'senderId': 'ui:desktop',
        'senderName': '桌面',
      },
    );
    expect(secondSend['seq'], 3);
    await daemon.chatRuntime!.idle;
    expect(openAi.requests.length, 3);
    final thirdRequestMessages = (openAi.requests[2]['messages'] as List)
        .cast<Map<String, dynamic>>();
    expect(thirdRequestMessages.first['role'], 'system');
    expect(
      thirdRequestMessages.first['content'],
      contains('用户喜欢简短回答'),
      reason: '长期记忆应编译进 system prompt',
    );
    final nonSystem = thirdRequestMessages
        .where((m) => m['role'] != 'system')
        .toList();
    expect(nonSystem.map((m) => m['role']), <String>[
      'user',
      'assistant',
      'user',
    ]);
    expect(nonSystem[0]['content'], contains('请记住我喜欢简短回答'));
    expect(nonSystem[1]['content'], contains('已记住你喜欢简短回答'));

    final secondHistory = await client.invoke(
      'chat.history.list',
      args: <String, dynamic>{'room': 'lobby', 'afterSeq': 2},
    );
    expect((secondHistory['messages'] as List).length, 2);
    expect(secondHistory['latestSeq'], 4);
    expect(
      ((secondHistory['messages'] as List).last as Map)['text'],
      '你让我记住：你喜欢简短回答。',
    );

    // 第三轮：关闭桌面 UI（ctl 端点消失），本机数据工具明确报错。
    await ctl.close();
    expect(ctl.endpointFile.existsSync(), isFalse);
    await client.invoke(
      'chat.message.send',
      args: <String, dynamic>{
        'id': 'msg_user_3',
        'text': '@助手 再帮我查一下日记',
        'senderId': 'ui:desktop',
        'senderName': '桌面',
      },
    );
    await daemon.chatRuntime!.idle;
    expect(openAi.requests.length, 5);
    final fourthRequestMessages = (openAi.requests[4]['messages'] as List)
        .cast<Map<String, dynamic>>();
    final failedTool = fourthRequestMessages.lastWhere(
      (m) => m['role'] == 'tool' && m['name'] == 'local_capability',
    );
    expect(failedTool['content'], contains('主终端界面未运行'));
    expect(failedTool['content'], contains('diary.list'));
    await _waitUntil(
      () => events.any(
        (e) => e['type'] == 'bot.tool.failed' && e['failure'] == 'notRunning',
      ),
      reason: '本机工具失败事件',
    );
    final failedEvent = events.lastWhere((e) => e['type'] == 'bot.tool.failed');
    expect(failedEvent['message'], contains('主终端界面未运行'));
    final thirdHistory = await client.invoke(
      'chat.history.list',
      args: <String, dynamic>{'room': 'lobby', 'afterSeq': 4},
    );
    expect((thirdHistory['messages'] as List).length, 2);

    // 运行日志不得泄露模型密钥。
    expect(paths.logFile.readAsStringSync(), isNot(contains('sk-secret')));

    // 重启 daemon：历史、记忆、模型配置全部还在（不依赖桌面 UI）。
    await subscription.cancel();
    await daemon.stop();
    expect(paths.endpointFile.existsSync(), isFalse);

    final restarted = HubDaemon(paths: paths);
    await restarted.start();
    addTearDown(restarted.stop);
    final restartedClient = HubControlClient(paths);
    addTearDown(restartedClient.close);

    final persistedHistory = await restartedClient.invoke(
      'chat.history.list',
      args: <String, dynamic>{'room': 'lobby', 'limit': 50},
    );
    final persistedMessages = (persistedHistory['messages'] as List)
        .cast<Map<String, dynamic>>();
    expect(persistedMessages.length, 6);
    expect(persistedMessages.map((m) => m['localSeq']), <int>[
      1,
      2,
      3,
      4,
      5,
      6,
    ]);
    expect(persistedMessages.first['text'], contains('请记住我喜欢简短回答'));
    expect(persistedMessages.last['text'], '暂时读不到日记：主终端界面没有运行。');
    expect(persistedHistory['latestSeq'], 6);

    final persistedMemory = await restartedClient.invoke('chat.memory.list');
    expect(
      ((persistedMemory['entries'] as List).single as Map)['text'],
      '用户喜欢简短回答',
    );
    final restartedStatus = await restartedClient.status();
    expect(restartedStatus['chat']['messages'], 6);
    expect(restartedStatus['chat']['llm']['configured'], isTrue);
    expect(
      (await restartedClient.invoke('hub.llm.status'))['llm']['configured'],
      isTrue,
    );
    final persistedTopics = await restartedClient.invoke('chat.topics.list');
    expect(persistedTopics['topics'], isEmpty);
    final persistedBots = await restartedClient.invoke('chat.bots.list');
    expect(
      ((persistedBots['bots'] as List).single as Map)['id'],
      'bot_assistant',
    );
  });

  test('模型未配置或密钥锁定时助手失败提示清晰，并落库错误消息', () async {
    final daemon = HubDaemon(paths: paths);
    await daemon.start();
    final client = HubControlClient(paths);
    addTearDown(() async {
      await daemon.stop();
      client.close();
    });
    final events = <Map<String, dynamic>>[];
    final subscription = daemon.eventBus!.stream.listen(events.add);
    addTearDown(subscription.cancel);

    await client.invoke(
      'chat.message.send',
      args: <String, dynamic>{
        'id': 'msg_no_llm',
        'text': '@助手 你好',
        'senderId': 'ui:desktop',
        'senderName': '桌面',
      },
    );
    await daemon.chatRuntime!.idle;
    var history = await client.invoke(
      'chat.history.list',
      args: <String, dynamic>{'room': 'lobby'},
    );
    var messages = (history['messages'] as List).cast<Map<String, dynamic>>();
    expect(messages.length, 2);
    expect(messages[1]['text'], startsWith('模型服务不可用：模型服务未配置'));
    expect(messages[1]['from']['isBot'], isTrue);
    expect(
      events.where((e) => e['type'] == 'bot.run.failed').single['message'],
      contains('模型服务未配置'),
    );
    final runs = daemon.database!.raw.select(
      'SELECT status FROM runs ORDER BY created_at',
    );
    expect(runs.single['status'], 'failed');

    // 桌面推送了密钥但保险箱未解锁：keyLocked 让 Hub 不误用空密钥。
    await client.invoke(
      'hub.llm.configure',
      args: <String, dynamic>{
        'agent': 'assistant',
        'baseUrl': 'http://127.0.0.1:1/v1',
        'apiKey': '',
        'model': 'locked-model',
        'keyLocked': true,
      },
    );
    await client.invoke(
      'chat.message.send',
      args: <String, dynamic>{
        'id': 'msg_locked',
        'text': '@助手 再试一次',
        'senderId': 'ui:desktop',
      },
    );
    await daemon.chatRuntime!.idle;
    history = await client.invoke(
      'chat.history.list',
      args: <String, dynamic>{'room': 'lobby'},
    );
    messages = (history['messages'] as List).cast<Map<String, dynamic>>();
    expect(messages.length, 4);
    expect(messages.last['text'], contains('模型密钥已锁定'));

    // 通讯类错误：模型地址不可达时给出「模型服务不可用」而非云端错误。
    await client.invoke(
      'hub.llm.configure',
      args: <String, dynamic>{
        'agent': 'assistant',
        'baseUrl': 'http://127.0.0.1:1/v1',
        'apiKey': 'sk-local',
        'model': 'unreachable-model',
        'keyLocked': false,
      },
    );
    await client.invoke(
      'chat.message.send',
      args: <String, dynamic>{
        'id': 'msg_unreachable',
        'text': '@助手 第三次',
        'senderId': 'ui:desktop',
      },
    );
    await daemon.chatRuntime!.idle;
    history = await client.invoke(
      'chat.history.list',
      args: <String, dynamic>{'room': 'lobby'},
    );
    messages = (history['messages'] as List).cast<Map<String, dynamic>>();
    expect(messages.length, 6);
    expect(messages.last['text'], startsWith('模型服务不可用：无法连接模型服务'));
  });

  test('非 @助手 消息与机器人自己的消息不会触发运行', () async {
    final daemon = HubDaemon(paths: paths);
    await daemon.start();
    final client = HubControlClient(paths);
    addTearDown(() async {
      await daemon.stop();
      client.close();
    });
    await client.invoke(
      'chat.message.send',
      args: <String, dynamic>{
        'id': 'msg_plain',
        'text': '普通聊天消息',
        'senderId': 'ui:desktop',
      },
    );
    await daemon.chatRuntime!.idle;
    final history = await client.invoke(
      'chat.history.list',
      args: <String, dynamic>{'room': 'lobby'},
    );
    expect((history['messages'] as List).length, 1);
    expect(
      daemon.database!.raw.select('SELECT COUNT(*) AS c FROM runs').first['c'],
      0,
    );
  });
}

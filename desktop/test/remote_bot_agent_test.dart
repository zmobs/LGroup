import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/data/agent_memory_store.dart';
import 'package:lgroup_app_kit/data/project_repository.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_app_kit/models/llm_agent.dart';
import 'package:lgroup_app_kit/models/llm_config.dart';
import 'package:lgroup_app_kit/services/chat/bot_capability_settings.dart';
import 'package:lgroup_app_kit/services/chat/bot_capabilities.dart';
import 'package:lgroup_app_kit/services/chat/chat_credentials_store.dart';
import 'package:lgroup_app_kit/services/chat/remote_bot_agent.dart';
import 'package:lgroup_app_kit/services/chat/system_url_open.dart';
import 'package:lgroup_app_kit/services/git_status_service.dart';
import 'package:lgroup_app_kit/services/llm/llm_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/fake_chat_server.dart';
import 'support/temp_dir.dart';

void main() {
  late Directory dataDirectory;
  late FakeChatServer server;
  late ChatCredentialsStore store;
  late RemoteBotAgent agent;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('dobuilder_agent_');
    store = ChatCredentialsStore(dataDirectory);
  });

  tearDown(() async {
    await agent.stop();
    await server.close();
    // Windows 上刚关闭的 socket / 句柄可能还占着目录几毫秒，重试删除：
    // 不重试的话这条用例会随机失败（errno 32，磁盘上没有任何残留）。
    await deleteTempDirectory(dataDirectory);
  });

  test('收到本机 remote bot 任务后执行并带 taskId 回传结果', () async {
    server = await FakeChatServer.start(
      bots: [
        {
          'id': 'bot_agent',
          'name': '执行助手',
          'type': 'remote',
          'ownerTerminalId': 'term_agent',
          // 设备助手默认同时具备聊天工具与本机能力；两组能力都要进请求。
          'tools': <String>['list_messages', 'list_members'],
          'capabilities': <String>['device.info', 'system.metrics'],
        },
      ],
    );
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_agent',
        token: 'tk',
        room: 'lobby',
        botConsentAccepted: true,
      ),
    );
    final llm = _FakeLlm('远程执行完成');
    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      llm: llm,
      capabilities: BotCapabilities(dataDirectory: dataDirectory),
      configLoader: () async =>
          const LlmConfig(baseUrl: 'http://llm.local', model: 'fake'),
      checkInterval: const Duration(milliseconds: 10),
      totalBudget: const Duration(seconds: 5),
    );

    await agent.start();
    await _waitUntil(() => server.role == 'agent');
    final device = server.authFrames.first['device'] as Map;
    expect(device['capabilities'], contains('builtin.automation.run'));
    expect(device['writeCapabilities'], contains('builtin.automation.run'));
    server.pushBotTask(
      taskId: 'tsk_1',
      botId: 'bot_agent',
      instruction: '看一下项目',
    );

    await _waitUntil(() => server.botResponseFrames.isNotEmpty);
    final response = server.botResponseFrames.single;
    expect(response['botId'], 'bot_agent');
    expect(response['taskId'], 'tsk_1');
    expect(response['replyToId'], 'm1');
    expect(response['text'], '远程执行完成');
    expect(server.botTaskStatusFrames.first['status'], 'running');
    // 两组能力必须真的变成工具交给模型：聊天工具 + 本机能力。
    expect(
      llm.toolBatches.single
          .map((tool) => '${(tool['function'] as Map)['name']}')
          .toSet(),
      unorderedEquals(<String>[
        'list_messages',
        'list_members',
        'device_info',
        'system_metrics',
      ]),
    );
  });

  test('主终端合并连接：一条 socket 同时声明 agent+chat 并可发聊天消息', () async {
    server = await FakeChatServer.start();
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_primary',
        token: 'tk',
        room: 'lobby',
        displayName: 'DESKTOP-783SCFK',
        botConsentAccepted: true,
      ),
    );
    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      capabilities: BotCapabilities(dataDirectory: dataDirectory),
      configLoader: () async =>
          const LlmConfig(baseUrl: 'http://llm.local', model: 'fake'),
      mergeChatConnection: true,
      checkInterval: const Duration(milliseconds: 10),
    );

    await agent.start();
    await _waitUntil(
      () => server.authFrames.isNotEmpty && agent.chatService.isConnected,
    );
    final auth = server.authFrames.single;
    expect(auth['role'], 'chat');
    expect(auth['roles'], <String>['agent', 'chat']);
    expect(auth['device'], isA<Map<String, dynamic>>());
    expect(agent.chatService.hasAgentRole, isTrue);
    expect(agent.chatService.hasChatRole, isTrue);

    final id = agent.chatService.sendText('合并连接测试');
    expect(id, isNotNull);
    await _waitUntil(() => server.messageFrames.isNotEmpty);
    expect(server.messageFrames.single['text'], '合并连接测试');
  });

  test('桌面主终端收到 primary.state 后回调并可回应 primary.follow', () async {
    server = await FakeChatServer.start();
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_win',
        token: 'tk',
        room: 'lobby',
        displayName: 'DESKTOP-01',
        botConsentAccepted: true,
      ),
    );
    final states = <ChatPrimaryState>[];
    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      capabilities: BotCapabilities(dataDirectory: dataDirectory),
      configLoader: () async =>
          const LlmConfig(baseUrl: 'http://llm.local', model: 'fake'),
      mergeChatConnection: true,
      checkInterval: const Duration(milliseconds: 10),
      onPrimaryStateChanged: states.add,
    );
    await agent.start();
    await _waitUntil(
      () => server.authFrames.isNotEmpty && agent.chatService.isConnected,
    );

    server.pushFrame(<String, dynamic>{
      'type': 'primary.state',
      'selfKind': 'desktop',
      'selfTerminalId': 'term_win',
      'controllerKind': 'mobile',
      'controllerTerminalId': 'term_harmony',
      'mobileOnline': true,
      'mode': 'primary',
      'prompt': true,
      'followState': 'requested',
      'epoch': 2,
      'reason': 'mobile_online',
    });
    await _waitUntil(() => states.isNotEmpty);
    expect(states.last.isDesktopPrimary, isTrue);
    expect(states.last.wantsFollowPrompt, isTrue);
    expect(agent.primaryState.controllerKind, ChatPrimaryState.kindMobile);

    agent.respondPrimaryFollow(accepted: true);
    await _waitUntil(() => server.primaryFollowFrames.isNotEmpty);
    expect(server.primaryFollowFrames.single['accepted'], isTrue);

    server.pushFrame(<String, dynamic>{
      'type': 'primary.state',
      'selfKind': 'desktop',
      'selfTerminalId': 'term_win',
      'controllerKind': 'mobile',
      'controllerTerminalId': 'term_harmony',
      'mobileOnline': true,
      'mode': 'satellite',
      'prompt': false,
      'followState': 'satellite',
      'epoch': 2,
      'reason': 'accepted',
    });
    await _waitUntil(() => agent.primaryState.isSatelliteMode);
    expect(states.last.isSatelliteMode, isTrue);
    expect(states.last.wantsFollowPrompt, isFalse);
  });

  test('设备助手没有本机能力时仍能拿到聊天工具', () async {
    server = await FakeChatServer.start(
      bots: [
        {
          'id': 'bot_chat',
          'name': '聊天助手',
          'type': 'remote',
          'ownerTerminalId': 'term_agent',
          'tools': <String>['list_messages', 'list_members'],
          'capabilities': <String>[],
        },
      ],
    );
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_agent',
        token: 'tk',
        room: 'lobby',
        botConsentAccepted: true,
      ),
    );
    final llm = _FakeLlm('今天聊了这些');
    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      llm: llm,
      capabilities: BotCapabilities(dataDirectory: dataDirectory),
      configLoader: () async =>
          const LlmConfig(baseUrl: 'http://llm.local', model: 'fake'),
      checkInterval: const Duration(milliseconds: 10),
      totalBudget: const Duration(seconds: 5),
    );

    await agent.start();
    await _waitUntil(() => server.role == 'agent');
    server.pushBotTask(
      taskId: 'tsk_chat',
      botId: 'bot_chat',
      instruction: '总结一下今天聊了什么',
    );

    await _waitUntil(() => server.botResponseFrames.isNotEmpty);
    expect(server.botResponseFrames.single['text'], '今天聊了这些');
    expect(
      llm.toolBatches.single
          .map((tool) => '${(tool['function'] as Map)['name']}')
          .toSet(),
      unorderedEquals(<String>['list_messages', 'list_members']),
    );
  });

  test('结构化任务直接执行能力，不经过模型', () async {
    server = await FakeChatServer.start(
      bots: [
        {
          'id': 'bot_agent',
          'name': '执行助手',
          'type': 'remote',
          'ownerTerminalId': 'term_agent',
          'capabilities': <String>['notify'],
        },
      ],
    );
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_agent',
        token: 'tk',
        room: 'lobby',
        botConsentAccepted: true,
      ),
    );
    final llm = _FakeLlm('不应该被调用');
    final notified = <String>[];
    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      llm: llm,
      capabilities: BotCapabilities(
        dataDirectory: dataDirectory,
        notifier: notified.add,
      ),
      configLoader: () async =>
          const LlmConfig(baseUrl: 'http://llm.local', model: 'fake'),
      checkInterval: const Duration(milliseconds: 10),
      totalBudget: const Duration(seconds: 5),
    );

    await agent.start();
    await _waitUntil(() => server.role == 'agent');
    server.pushBotTask(
      taskId: 'tsk_struct',
      botId: 'bot_agent',
      actionId: 'notify',
      args: <String, dynamic>{'message': '结构化任务到了'},
    );

    await _waitUntil(() => server.botResponseFrames.isNotEmpty);
    expect(notified, <String>['结构化任务到了']);
    expect(server.botResponseFrames.single['taskId'], 'tsk_struct');
    expect(server.botResponseFrames.single['text'], contains('结构化任务到了'));
    expect(server.botTaskStatusFrames.first['status'], 'running');
    expect(llm.calls, 0);
  });

  test('同一 taskId 重发时重放回执，不重复执行有副作用的动作', () async {
    server = await FakeChatServer.start(
      bots: [
        {
          'id': 'bot_agent',
          'name': '执行助手',
          'type': 'remote',
          'ownerTerminalId': 'term_agent',
          'capabilities': <String>['notify'],
        },
      ],
    );
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_agent',
        token: 'tk',
        room: 'lobby',
        botConsentAccepted: true,
      ),
    );
    final notified = <String>[];
    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      capabilities: BotCapabilities(
        dataDirectory: dataDirectory,
        notifier: notified.add,
      ),
      configLoader: () async =>
          const LlmConfig(baseUrl: 'http://llm.local', model: 'fake'),
      checkInterval: const Duration(milliseconds: 10),
      totalBudget: const Duration(seconds: 5),
    );

    await agent.start();
    await _waitUntil(() => server.role == 'agent');
    void pushOnce() {
      server.pushBotTask(
        taskId: 'tsk_dedupe',
        botId: 'bot_agent',
        actionId: 'notify',
        args: <String, dynamic>{'message': '只通知一次'},
      );
    }

    pushOnce();
    await _waitUntil(() => server.botResponseFrames.isNotEmpty);
    expect(notified, <String>['只通知一次']);

    // 服务端断线重连后会补发同一 taskId：只重放结果，不再次调用 notifier。
    pushOnce();
    await _waitUntil(() => server.botResponseFrames.length >= 2);
    expect(notified, <String>['只通知一次']);
    expect(server.botResponseFrames.last['taskId'], 'tsk_dedupe');
  });

  test('终态回执落盘：分身重启后重发同一 taskId 只重放，不重复执行', () async {
    server = await FakeChatServer.start(
      bots: [
        {
          'id': 'bot_agent',
          'name': '执行助手',
          'type': 'remote',
          'ownerTerminalId': 'term_agent',
          'capabilities': <String>['notify'],
        },
      ],
    );
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_agent',
        token: 'tk',
        room: 'lobby',
        botConsentAccepted: true,
      ),
    );
    // 模拟上一次运行留下的终态回执：重启后服务端补发同一 taskId 时，
    // 应只重放失败状态，不能把（可能不可逆的）动作再执行一遍。
    final chatDirectory = Directory(p.join(dataDirectory.path, 'chat'))
      ..createSync(recursive: true);
    File(p.join(chatDirectory.path, 'finished_task_replies.json'))
        .writeAsStringSync(
          jsonEncode(<String, Object?>{
            'tsk_restart': <String, Object?>{
              'text': null,
              'sessionId': '',
              'status': 'failed',
              'note': '上次执行已失败',
              'retryable': true,
              'at': DateTime.now().millisecondsSinceEpoch,
            },
          }),
        );
    final notified = <String>[];
    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      capabilities: BotCapabilities(
        dataDirectory: dataDirectory,
        notifier: notified.add,
      ),
      configLoader: () async =>
          const LlmConfig(baseUrl: 'http://llm.local', model: 'fake'),
      checkInterval: const Duration(milliseconds: 10),
      totalBudget: const Duration(seconds: 5),
    );

    await agent.start();
    await _waitUntil(() => server.role == 'agent');
    server.pushBotTask(
      taskId: 'tsk_restart',
      botId: 'bot_agent',
      actionId: 'notify',
      args: <String, dynamic>{'message': '重启后不要执行'},
    );
    await _waitUntil(() => server.botTaskStatusFrames.isNotEmpty);

    expect(notified, isEmpty);
    expect(server.botTaskStatusFrames.first['status'], 'failed');
    expect(server.botTaskStatusFrames.first['note'], '上次执行已失败');
  });

  test('分身端只接受结构化任务，自然语言任务直接回绝', () async {
    server = await FakeChatServer.start(
      bots: [
        {
          'id': 'bot_agent',
          'name': '执行助手',
          'type': 'remote',
          'ownerTerminalId': 'term_agent',
          'capabilities': <String>['notify'],
        },
      ],
    );
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_agent',
        token: 'tk',
        room: 'lobby',
        botConsentAccepted: true,
      ),
    );
    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      capabilities: BotCapabilities(
        dataDirectory: dataDirectory,
        notifier: (_) {},
      ),
      structuredOnly: true,
      checkInterval: const Duration(milliseconds: 10),
      totalBudget: const Duration(seconds: 5),
    );

    await agent.start();
    await _waitUntil(() => server.role == 'agent');
    server.pushBotTask(
      taskId: 'tsk_nl',
      botId: 'bot_agent',
      instruction: '看一下项目',
    );

    await _waitUntil(() => server.botTaskStatusFrames.isNotEmpty);
    expect(server.botTaskStatusFrames.single['status'], 'failed');
    expect(server.botTaskStatusFrames.single['note'], contains('只接受结构化任务'));
    expect(server.botResponseFrames, isEmpty);
  });

  test('触发者取消后，排队中的结构化任务不再执行', () async {
    server = await FakeChatServer.start(
      bots: [
        {
          'id': 'bot_agent',
          'name': '执行助手',
          'type': 'remote',
          'ownerTerminalId': 'term_agent',
          'capabilities': <String>['notify'],
        },
      ],
    );
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_agent',
        token: 'tk',
        room: 'lobby',
        botConsentAccepted: true,
      ),
    );
    final notified = <String>[];
    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      capabilities: BotCapabilities(
        dataDirectory: dataDirectory,
        notifier: notified.add,
      ),
      structuredOnly: true,
      checkInterval: const Duration(milliseconds: 10),
      totalBudget: const Duration(seconds: 5),
    );

    await agent.start();
    await _waitUntil(() => server.role == 'agent');
    // 取消帧先到：任务还在排队里就已经被触发者放弃。
    server.pushBotTaskCancel('tsk_cancel');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    server.pushBotTask(
      taskId: 'tsk_cancel',
      botId: 'bot_agent',
      actionId: 'notify',
      args: <String, dynamic>{'message': '不该执行'},
    );

    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(notified, isEmpty);
    expect(server.botResponseFrames, isEmpty);
    expect(
      server.botTaskStatusFrames.where((frame) => frame['status'] == 'running'),
      isEmpty,
    );
  });

  test('能力开关变化后重新注册，上报更新后的能力清单', () async {
    server = await FakeChatServer.start(
      bots: [
        {
          'id': 'bot_agent',
          'name': '执行助手',
          'type': 'remote',
          'ownerTerminalId': 'term_agent',
          'capabilities': <String>['device.info', 'system.metrics'],
        },
      ],
    );
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_agent',
        token: 'tk',
        room: 'lobby',
        botConsentAccepted: true,
      ),
    );
    final settings = BotCapabilitySettings();
    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      llm: _FakeLlm('执行完成'),
      capabilities: BotCapabilities(
        dataDirectory: dataDirectory,
        capabilitySettings: settings,
      ),
      configLoader: () async =>
          const LlmConfig(baseUrl: 'http://llm.local', model: 'fake'),
      checkInterval: const Duration(milliseconds: 10),
      totalBudget: const Duration(seconds: 5),
    );

    await agent.start();
    await _waitUntil(() => server.role == 'agent');
    final first = server.authFrames.first['device'] as Map;
    expect(first['capabilities'], contains('device.metrics'));

    await settings.setEnabled('system.metrics', false);
    await agent.refreshRegistration();
    await _waitUntil(() => server.authFrames.length >= 2);

    final updated = server.authFrames.last['device'] as Map;
    expect(updated['capabilities'], isNot(contains('device.metrics')));
    expect(updated['capabilities'], contains('os.info'));
  });

  test('并发刷新设备档案合并，档案未变化时不重连', () async {
    server = await FakeChatServer.start();
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_agent',
        token: 'tk',
        room: 'lobby',
        botConsentAccepted: true,
      ),
    );
    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      capabilities: BotCapabilities(dataDirectory: dataDirectory),
      configLoader: () async =>
          const LlmConfig(baseUrl: 'http://llm.local', model: 'fake'),
      checkInterval: const Duration(milliseconds: 50),
    );

    await agent.start();
    await _waitUntil(() => server.role == 'agent');
    final before = server.authFrames.length;
    // 应用目录 / 启动目标 / 能力开关同时触发刷新，模拟实际启动期的连发事件；
    // 档案与已上报的一致，不应断开重连，状态灯也不该抖动。
    await Future.wait(<Future<void>>[
      agent.refreshRegistration(),
      agent.refreshRegistration(),
      agent.refreshRegistration(),
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(server.authFrames.length, before);
    expect(agent.chatService.isConnected, isTrue);
  });

  test('没有「允许远程助手」开关：任务直接执行并回报结果', () async {
    server = await FakeChatServer.start(
      bots: [
        {
          'id': 'bot_agent',
          'name': '执行助手',
          'type': 'remote',
          'ownerTerminalId': 'term_agent',
          'capabilities': <String>[],
        },
      ],
    );
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_agent',
        token: 'tk',
        room: 'lobby',
      ),
    );
    final llm = _FakeLlm('已经看过项目了');
    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      llm: llm,
      capabilities: BotCapabilities(dataDirectory: dataDirectory),
      configLoader: () async =>
          const LlmConfig(baseUrl: 'http://llm.local', model: 'fake'),
      checkInterval: const Duration(milliseconds: 10),
      totalBudget: const Duration(seconds: 5),
    );

    await agent.start();
    await _waitUntil(() => server.role == 'agent');
    server.pushBotTask(
      taskId: 'tsk_no_consent',
      botId: 'bot_agent',
      instruction: '看一下项目',
    );

    // 权限由服务端固定：本机不再拦「尚未允许远程机器人使用」。
    await _waitUntil(() => server.botResponseFrames.isNotEmpty);
    expect(server.botResponseFrames.single['text'], contains('已经看过项目了'));
    expect(llm.calls, greaterThan(0));
    expect(
      server.botTaskStatusFrames.where(
        (frame) => frame['note'] == '本机尚未允许远程机器人使用',
      ),
      isEmpty,
    );
  });

  test('不属于本机的任务直接忽略', () async {
    server = await FakeChatServer.start(
      bots: [
        {
          'id': 'bot_other',
          'name': '别的设备',
          'type': 'remote',
          'ownerTerminalId': 'term_other',
          'capabilities': <String>[],
        },
      ],
    );
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_agent',
        token: 'tk',
        room: 'lobby',
        botConsentAccepted: true,
      ),
    );
    final llm = _FakeLlm('不应该被调用');
    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      llm: llm,
      capabilities: BotCapabilities(dataDirectory: dataDirectory),
      configLoader: () async =>
          const LlmConfig(baseUrl: 'http://llm.local', model: 'fake'),
      checkInterval: const Duration(milliseconds: 10),
      totalBudget: const Duration(seconds: 5),
    );

    await agent.start();
    await _waitUntil(() => server.role == 'agent');
    server.pushBotTask(
      taskId: 'tsk_other',
      botId: 'bot_other',
      instruction: '看一下项目',
    );

    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(server.botTaskStatusFrames, isEmpty);
    expect(server.botResponseFrames, isEmpty);
    expect(llm.calls, 0);
  });

  test('分身端上报的是注入的工程清单（agent/projects），不是数据根目录', () async {
    server = await FakeChatServer.start();
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_agent',
        token: 'tk',
        room: 'lobby',
        botConsentAccepted: true,
      ),
    );
    // 工程页的数据在 `agent/projects/`；数据根目录故意留空。
    // 旧实现从根目录读，因此只会报一份空清单。
    final projectDataDirectory = Directory(
      p.join(dataDirectory.path, 'projects'),
    );
    await projectDataDirectory.create(recursive: true);
    await File(p.join(projectDataDirectory.path, 'recent_projects.json'))
        .writeAsString(
          jsonEncode(<Map<String, Object?>>[
            <String, Object?>{
              'path': r'D:\DQQ\LGroup',
              'name': 'LGroup',
              'lastOpenedAt': DateTime.now().millisecondsSinceEpoch,
            },
          ]),
        );

    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      projectRepository: ProjectRepository(projectDataDirectory),
      gitStatusService: _FakeGitStatus('https://gitee.com/dqq/do-builder.git'),
      capabilities: BotCapabilities(dataDirectory: dataDirectory),
      structuredOnly: true,
      checkInterval: const Duration(milliseconds: 10),
    );

    await agent.start();
    await _waitUntil(() => server.projectsReportFrames.isNotEmpty);
    final projects = server.projectsReportFrames.last['projects'] as List;
    expect(projects, hasLength(1));
    final project = projects.single as Map;
    expect(project['name'], 'LGroup');
    expect(project['remoteUrl'], 'https://gitee.com/dqq/do-builder.git');
  });

  test('多步步骤等待预算覆盖两道审批与设备执行超时', () {
    expect(
      agentStepWaitBudget('device.info', const <String, dynamic>{}),
      const Duration(minutes: 27),
    );
    expect(
      agentStepWaitBudget('runtime.run', const <String, dynamic>{
        'timeoutMs': 180000,
      }),
      const Duration(minutes: 27),
    );
    expect(
      agentStepWaitBudget('runtime.run', const <String, dynamic>{
        'timeoutMs': 1800000,
      }),
      const Duration(minutes: 54),
    );
    expect(
      agentStepWaitBudget('runtime.shell', const <String, dynamic>{
        'timeoutMs': 99999999,
      }),
      const Duration(minutes: 54),
    );
    expect(
      agentStepWaitBudget('app.invoke', const <String, dynamic>{}),
      const Duration(minutes: 29),
    );
  });

  test('结构化写任务无人确认时暂停，补发确认通过后恢复执行且不重复弹卡', () async {
    final opened = <String>[];
    server = await FakeChatServer.start(
      bots: [
        {
          'id': 'bot_agent',
          'name': '执行助手',
          'type': 'remote',
          'ownerTerminalId': 'term_agent',
          'tools': <String>[],
          'capabilities': <String>['system.open_url'],
        },
      ],
    );
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_agent',
        token: 'tk',
        room: 'lobby',
      ),
    );
    final opener = SystemUrlOpener(
      platform: 'linux',
      runner: (executable, arguments) async {
        opened.add(arguments.isEmpty ? '' : arguments.last);
        return ProcessResult(0, 0, '', '');
      },
    );
    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      structuredOnly: true,
      capabilities: BotCapabilities(
        dataDirectory: dataDirectory,
        capabilitySettings: BotCapabilitySettings(forceAll: true),
        urlOpener: opener,
      ),
      checkInterval: const Duration(milliseconds: 10),
      totalBudget: const Duration(seconds: 5),
      confirmTimeout: const Duration(milliseconds: 80),
    );
    await agent.start();
    await _waitUntil(() => server.role == 'agent');
    server.pushBotTask(
      taskId: 'tsk_pause',
      botId: 'bot_agent',
      actionId: 'system.open_url',
      args: <String, dynamic>{'url': 'https://example.com/pause'},
    );

    await _waitUntil(() => server.botConfirmRequestFrames.isNotEmpty);
    final confirmId = server.botConfirmRequestFrames.first['id'] as String;
    await _waitUntil(
      () => server.botTaskStatusFrames.any(
        (frame) =>
            frame['status'] == 'progress' &&
            '${frame['note']}'.contains('等待主终端确认'),
      ),
    );
    expect(opened, isEmpty);
    expect(server.botConfirmRequestFrames, hasLength(1));

    server.pushBotConfirmResult(
      confirmId: confirmId,
      approved: true,
      responderName: '桌面主',
    );
    await _waitUntil(() => server.botResponseFrames.isNotEmpty);
    expect(opened, hasLength(1));
    expect(opened.single, contains('example.com/pause'));
    // 恢复执行使用原确认，不会再次弹卡。
    expect(server.botConfirmRequestFrames, hasLength(1));
  });

  test('暂停任务被拒绝后按失败收尾且不执行动作', () async {
    final opened = <String>[];
    server = await FakeChatServer.start(
      bots: [
        {
          'id': 'bot_agent',
          'name': '执行助手',
          'type': 'remote',
          'ownerTerminalId': 'term_agent',
          'tools': <String>[],
          'capabilities': <String>['system.open_url'],
        },
      ],
    );
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_agent',
        token: 'tk',
        room: 'lobby',
      ),
    );
    final opener = SystemUrlOpener(
      platform: 'linux',
      runner: (executable, arguments) async {
        opened.add(arguments.isEmpty ? '' : arguments.last);
        return ProcessResult(0, 0, '', '');
      },
    );
    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      structuredOnly: true,
      capabilities: BotCapabilities(
        dataDirectory: dataDirectory,
        capabilitySettings: BotCapabilitySettings(forceAll: true),
        urlOpener: opener,
      ),
      checkInterval: const Duration(milliseconds: 10),
      totalBudget: const Duration(seconds: 5),
      confirmTimeout: const Duration(milliseconds: 80),
    );
    await agent.start();
    await _waitUntil(() => server.role == 'agent');
    server.pushBotTask(
      taskId: 'tsk_reject',
      botId: 'bot_agent',
      actionId: 'system.open_url',
      args: <String, dynamic>{'url': 'https://example.com/reject'},
    );

    await _waitUntil(() => server.botConfirmRequestFrames.isNotEmpty);
    final confirmId = server.botConfirmRequestFrames.first['id'] as String;
    await _waitUntil(
      () => server.botTaskStatusFrames.any(
        (frame) =>
            frame['status'] == 'progress' &&
            '${frame['note']}'.contains('等待主终端确认'),
      ),
    );
    server.pushBotConfirmResult(
      confirmId: confirmId,
      approved: false,
      responderName: '桌面主',
    );
    await _waitUntil(
      () => server.botTaskStatusFrames.any(
        (frame) => frame['status'] == 'failed',
      ),
    );
    final failed = server.botTaskStatusFrames.lastWhere(
      (frame) => frame['status'] == 'failed',
    );
    expect('${failed['note']}', contains('拒绝'));
    expect(opened, isEmpty);
  });

  test('注入记忆后远程任务只带该 bot scope 的记忆进 prompt', () async {
    server = await FakeChatServer.start(
      bots: [
        {
          'id': 'bot_agent',
          'name': '执行助手',
          'type': 'remote',
          'ownerTerminalId': 'term_agent',
          'tools': <String>['list_messages'],
          'capabilities': <String>['device.info'],
        },
      ],
    );
    await store.write(
      ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_agent',
        token: 'tk',
        room: 'lobby',
        botConsentAccepted: true,
      ),
    );
    final memory = AgentMemoryStore(rootDirectory: dataDirectory);
    await memory.remember(text: '这个 bot 的专属约定', scope: 'bot_agent');
    await memory.remember(text: '另一个 bot 的秘密', scope: 'bot_other');
    await memory.remember(text: '所有 bot 共享的约定', scope: '');

    final llm = _FakeLlm('远程执行完成');
    agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      llm: llm,
      memoryStore: memory,
      capabilities: BotCapabilities(dataDirectory: dataDirectory),
      configLoader: () async =>
          const LlmConfig(baseUrl: 'http://llm.local', model: 'fake'),
      checkInterval: const Duration(milliseconds: 10),
      totalBudget: const Duration(seconds: 5),
    );
    await agent.start();
    await _waitUntil(() => server.role == 'agent');
    server.pushBotTask(
      taskId: 'tsk_mem',
      botId: 'bot_agent',
      instruction: '看一下项目',
    );
    await _waitUntil(() => server.botResponseFrames.isNotEmpty);

    final systemText = llm.messageBatches
        .expand((batch) => batch)
        .where((message) => message['role'] == 'system')
        .map((message) => message['content'] ?? '')
        .join('\n');
    expect(systemText, contains('这个 bot 的专属约定'));
    expect(systemText, contains('所有 bot 共享的约定'));
    expect(systemText, isNot(contains('另一个 bot 的秘密')));
  });
}

class _FakeLlm extends LlmService {
  _FakeLlm(this.reply);

  final String reply;
  int calls = 0;

  /// 每次带工具请求实际发出的 `tools[]`，用于断言能力确实交给了模型。
  final List<List<Map<String, dynamic>>> toolBatches =
      <List<Map<String, dynamic>>>[];

  /// 每次请求实际发出的 messages，用于断言长期记忆按 bot scope 注入。
  final List<List<Map<String, String>>> messageBatches =
      <List<Map<String, String>>>[];

  @override
  Future<String> complete({
    required LlmConfig config,
    required List<Map<String, String>> messages,
    int maxTokens = 700,
    double temperature = 0.2,
    String source = '',
    LlmAgentId? agent,
  }) async {
    calls++;
    messageBatches.add(messages);
    return reply;
  }

  @override
  Future<LlmTurnResult> completeWithTools({
    required LlmConfig config,
    required List<Map<String, dynamic>> messages,
    required List<Map<String, dynamic>> tools,
    int maxTokens = 700,
    double temperature = 0.2,
    Duration? timeout,
    String source = '',
    LlmAgentId? agent,
  }) async {
    calls++;
    toolBatches.add(tools);
    messageBatches.add(messages.map(_stringifyMessage).toList());
    return LlmTurnResult(content: reply);
  }

  static Map<String, String> _stringifyMessage(Map<String, dynamic> message) =>
      <String, String>{
        for (final entry in message.entries) entry.key: '${entry.value}',
      };

  @override
  void close() {}
}

/// 固定返回一个远程地址，避免测试真的 spawn git。
class _FakeGitStatus extends GitStatusService {
  _FakeGitStatus(this.remote);

  final String remote;

  @override
  Future<String?> readRemoteUrl(String projectPath) async => remote;
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待超时，条件仍未满足');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

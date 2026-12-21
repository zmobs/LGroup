import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/models/chat_models.dart';
import 'package:dobuilder_app_kit/modules/task/records/task_center_service.dart';
import 'package:dobuilder_app_kit/services/chat/chat_bot_runner.dart';
import 'package:dobuilder_app_kit/services/chat/chat_service.dart';
import 'package:dobuilder_app_kit/services/chat/command_reviewer.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_chat_server.dart';
import 'support/temp_dir.dart';

void main() {
  test('握手时上报终端凭据与自定义显示名', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server, displayName: '我的机器');

    expect(server.authFrames, hasLength(1));
    final auth = server.authFrames.first;
    expect(auth['terminalId'], 'term_a');
    expect(auth['token'], 'tk');
    expect(auth['room'], 'lobby');
    expect(auth['displayName'], '我的机器');
    expect(service.displayName, '我的机器');
  });

  test('没有自定义显示名时上报空串，由服务端兜底', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server);

    expect(server.authFrames.first['displayName'], '');
    // 服务端回的名字（设备名兜底）成为界面上的显示名。
    expect(service.displayName, '测试终端');
  });

  test('握手时上报本机选的头像', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server, avatar: 'rocket');

    expect(server.authFrames.first['avatar'], 'rocket');
    expect(service.avatar, 'rocket');
  });

  test('换头像发出 avatar 帧并立刻更新本地头像', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server);
    service.setAvatar('star');

    await _waitUntil(() => server.avatarFrames.isNotEmpty);
    expect(server.avatarFrames.first['type'], 'avatar');
    expect(server.avatarFrames.first['avatar'], 'star');
    expect(service.avatar, 'star');
  });

  test('超长的头像 id 不发出帧', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server);
    service.setAvatar('x' * (kChatMaxAvatarLength + 1));

    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(server.avatarFrames, isEmpty);
    expect(service.avatar, '');
  });

  test('发送消息走 message 帧', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server);
    service.sendText('你好');

    await _waitUntil(() => server.messageFrames.isNotEmpty);
    expect(server.messageFrames.first['type'], 'message');
    expect(server.messageFrames.first['text'], '你好');
  });

  test('改名发出 rename 帧并立刻更新本地名字', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server);
    service.rename('书房电脑');

    await _waitUntil(() => server.renameFrames.isNotEmpty);
    expect(server.renameFrames.first['type'], 'rename');
    expect(server.renameFrames.first['displayName'], '书房电脑');
    expect(service.displayName, '书房电脑');
  });

  test('空白或超长的改名不发出帧', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server);
    service.rename('   ');
    service.rename('x' * (kChatMaxDisplayNameLength + 1));

    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(server.renameFrames, isEmpty);
    expect(service.displayName, '测试终端');
  });

  test('服务端广播成员列表后，自己的名字跟着更新', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server, displayName: '旧名字');
    server.pushMembers(name: '服务端给的名字');

    await _waitUntil(() => service.displayName == '服务端给的名字');
    expect(service.displayName, '服务端给的名字');
  });

  test('撤回发出 recall 帧，带上目标消息 id', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server);
    service.recallMessage('m_target');

    await _waitUntil(() => server.recallFrames.isNotEmpty);
    expect(server.recallFrames.first['type'], 'recall');
    expect(server.recallFrames.first['id'], 'm_target');
  });

  test('服务端回 recalled 帧后本地消息翻成墓碑', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server);
    server.pushMessage(text: '要撤回的话', fromId: 'term_a');
    await _waitUntil(() => service.messages.isNotEmpty);
    final targetId = service.messages.last.id;
    expect(service.messages.last.recalled, isFalse);

    server.pushRecalled(id: targetId);
    await _waitUntil(() => service.messages.last.recalled);

    final tomb = service.messages.last;
    expect(tomb.id, targetId);
    expect(tomb.text, '');
    expect(tomb.from.id, 'term_a');
  });

  test('首次进入只装载最新一页，向上翻页按 seq 前插更早消息', () async {
    final server = await FakeChatServer.start(
      history: FakeChatServer.buildHistory(120),
      pageSize: 50,
    );
    addTearDown(server.close);

    final service = await _connect(server);

    expect(service.messages, hasLength(50));
    expect(service.messages.first.id, 'h70');
    expect(service.messages.last.id, 'h119');
    expect(service.hasMoreOlder, isTrue);
    expect(service.historyPrependRevision, 0);

    service.loadOlder();
    await _waitUntil(() => service.messages.length == 100);

    expect(server.historyFrames, hasLength(1));
    // h70 的 seq 是 71，翻页游标必须严格小于它。
    expect(server.historyFrames.first['before'], 71);
    expect(service.messages.first.id, 'h20');
    expect(service.messages.last.id, 'h119');
    expect(service.hasMoreOlder, isTrue);
    expect(service.historyPrependRevision, 1);

    service.loadOlder();
    await _waitUntil(() => service.messages.length == 120);

    expect(service.messages.first.id, 'h0');
    expect(service.messages.last.id, 'h119');
    expect(service.hasMoreOlder, isFalse);
    expect(service.historyPrependRevision, 2);

    // 没有更早的页时不再发帧。
    service.loadOlder();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(server.historyFrames, hasLength(2));
  });

  test('服务端回撤回失败时触发 onRecallError 且不打断连接', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server);
    String? notified;
    service.onRecallError = (message) => notified = message;

    server.pushError(code: 'recall', message: '超过 2 分钟，无法撤回');
    await _waitUntil(() => notified != null);

    expect(notified, '超过 2 分钟，无法撤回');
    // 撤回失败是一次动作错误，不应把连接状态改成 error。
    expect(service.state, ChatConnectionState.connected);
  });

  test('markRead 仅在前进时发 read 帧', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server);

    service.markRead(5);
    await _waitUntil(() => server.readFrames.isNotEmpty);
    expect(server.readFrames.last['type'], 'read');
    expect(server.readFrames.last['lastSeq'], 5);

    // 更小的游标不应再发帧。
    service.markRead(3);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(server.readFrames, hasLength(1));

    service.markRead(9);
    await _waitUntil(() => server.readFrames.length == 2);
    expect(server.readFrames.last['lastSeq'], 9);
  });

  test('收到成员已读广播后能数出读者，且不含自己', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server);

    server.pushRead(readerId: 'term_b', lastSeq: 100);
    await _waitUntil(() => service.readersFor(100).isNotEmpty);

    expect(service.readCountFor(100), 1);
    expect(service.readersFor(100), contains('term_b'));
    // seq 比游标新的消息尚未被该成员读到。
    expect(service.readCountFor(101), 0);

    // 自己（term_a）的已读不计入自己的读者集合。
    server.pushRead(readerId: 'term_a', lastSeq: 200);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(service.readersFor(150), isNot(contains('term_a')));
  });

  test('ready 回填的 readCursors 连上即可用于计数', () async {
    final server = await FakeChatServer.start(
      seenMembers: [
        {'id': 'term_b', 'name': '终端 B', 'avatar': ''},
      ],
      readCursors: {'term_b': 42},
    );
    addTearDown(server.close);

    final service = await _connect(server);

    // 没有收到任何实时广播，仅靠 ready 回填就能算出已读。
    expect(service.readCountFor(42), 1);
    expect(service.readersFor(42), contains('term_b'));
    expect(service.readCountFor(43), 0);
  });

  test('requestReadStatus 拉回已读/未读名单', () async {
    final server = await FakeChatServer.start(
      seenMembers: [
        {'id': 'term_b', 'name': '终端 B'},
        {'id': 'term_c', 'name': '终端 C'},
      ],
      readCursors: {'term_b': 10},
    );
    addTearDown(server.close);

    final service = await _connect(server);
    final status = await service.requestReadStatus(5);

    expect(status, isNotNull);
    expect(status!.readers.map((m) => m.id), contains('term_b'));
    expect(status.unread.map((m) => m.id), contains('term_c'));

    // term_b 游标 10 < 20，对更新的 seq 变未读；自己（term_a）始终排除。
    final later = await service.requestReadStatus(20);
    expect(later, isNotNull);
    expect(later!.unread.map((m) => m.id), containsAll(['term_b', 'term_c']));
    expect(later.readers, isEmpty);
  });

  test('关闭已读回执后 markRead 不再发 read 帧，重开恢复', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server);
    service.setReadReceipts(false);
    service.markRead(100);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(server.readFrames, isEmpty);

    service.setReadReceipts(true);
    service.markRead(200);
    await _waitUntil(() => server.readFrames.isNotEmpty);
    expect(server.readFrames.last['lastSeq'], 200);
  });

  test('auth 帧默认按聊天连接上报 role=chat', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    await _connect(server);

    expect(server.authFrames.first['role'], 'chat');
  });

  test('常驻代理以 role=agent 握手', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    await _connect(server, role: 'agent');

    expect(server.role, 'agent');
  });

  test('常驻代理握手时上报设备档案', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    await _connect(
      server,
      role: 'agent',
      deviceProfile: <String, dynamic>{
        'name': 'MacBook-Pro',
        'platform': 'macos',
        'capabilities': <String>['project.list', 'notify'],
      },
    );

    final device = server.authFrames.first['device'];
    expect(device, isA<Map>());
    final map = device as Map;
    expect(map['name'], 'MacBook-Pro');
    expect(map['platform'], 'macos');
    expect(map['capabilities'], contains('project.list'));
  });

  test('聊天连接不上报设备档案', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    await _connect(server);

    expect(server.authFrames.first.containsKey('device'), isFalse);
  });

  test('bots_updated 整体替换本机名册', () async {
    final server = await FakeChatServer.start(
      bots: [
        {'id': 'bot_assistant', 'name': '助手', 'type': 'local'},
      ],
    );
    addTearDown(server.close);

    final service = await _connect(server);
    expect(service.bots, hasLength(1));

    server.pushBotsUpdated([
      {
        'id': 'bot_term_a',
        'name': '书房电脑',
        'type': 'remote',
        'ownerTerminalId': 'term_a',
        'capabilities': <String>['notify'],
        'allowedRequesters': <String>[],
        'online': true,
        'rustdeskId': '123456789',
      },
    ]);
    await _waitUntil(() => service.bots.any((bot) => bot.id == 'bot_term_a'));

    // 全量替换：旧的「助手」不在新名册里就应该消失。
    expect(service.bots, hasLength(1));
    final bot = service.bots.single;
    expect(bot.isRemote, isTrue);
    expect(bot.name, '书房电脑');
    expect(bot.online, isTrue);
    expect(bot.rustdeskId, '123456789');
    expect(service.localBots, isEmpty);
  });

  test('收到 bot_task 帧后回调 onBotTask', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server, role: 'agent');
    RemoteBotTask? received;
    service.onBotTask = (task) => received = task;

    server.pushBotTask(
      taskId: 'tsk_1',
      botId: 'bot_mac',
      instruction: '备份一下项目',
      context: ['12-05 15:20 张三：下午要发版'],
    );
    await _waitUntil(() => received != null);

    expect(received!.taskId, 'tsk_1');
    expect(received!.botId, 'bot_mac');
    expect(received!.instruction, '备份一下项目');
    expect(received!.context, hasLength(1));
  });

  test('收到 bot_parse 帧后回调 onBotParse', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server, role: 'agent');
    RemoteBotParseRequest? received;
    service.onBotParse = (request) => received = request;

    server.pushBotParse(
      parseId: 'prs_1',
      targetBotId: 'bot_slot_mac',
      targetName: 'Mac mini',
      instruction: '查一下 git 状态',
      approvalMode: 'auto',
      capabilities: [
        {
          'id': 'git.status',
          'description': '查看 Git 状态',
          'write': false,
          'parameters': {'type': 'object'},
        },
      ],
    );
    await _waitUntil(() => received != null);

    expect(received!.parseId, 'prs_1');
    expect(received!.targetName, 'Mac mini');
    expect(received!.approvalMode, 'auto');
    expect(received!.capabilities.single.id, 'git.status');
  });

  test('主终端 Agent 回传解析结果发出 bot_parse_result', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server, role: 'agent');
    service.sendBotParseResult(
      parseId: 'prs_1',
      actionId: 'git.status',
      args: const {'path': '/tmp/project'},
      reason: '用户要查状态',
      verdict: 'approve',
    );

    await _waitUntil(() => server.botParseResultFrames.isNotEmpty);
    final frame = server.botParseResultFrames.single;
    expect(frame['type'], 'bot_parse_result');
    expect(frame['parseId'], 'prs_1');
    expect(frame['actionId'], 'git.status');
    expect(frame['args'], {'path': '/tmp/project'});
    expect(frame['verdict'], 'approve');
  });

  test('ready.pendingTasks 在连上后逐条回调，供离线补做', () async {
    final server = await FakeChatServer.start(
      pendingTasks: [
        {
          'taskId': 'tsk_old',
          'botId': 'bot_mac',
          'instruction': '离线时排队的任务',
          'requesterId': 'term_win',
          'triggerMessageId': 'm_old',
          'context': <String>[],
        },
      ],
    );
    addTearDown(server.close);

    final service = ChatService(
      credentials: ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_a',
        token: 'tk',
        room: 'lobby',
      ),
      role: 'agent',
    );
    addTearDown(service.dispose);
    final received = <RemoteBotTask>[];
    service.onBotTask = received.add;

    await service.connect();
    await _waitUntil(() => service.isConnected && received.isNotEmpty);

    expect(received.single.taskId, 'tsk_old');
    expect(received.single.instruction, '离线时排队的任务');
  });

  test('代理回传任务状态与带 taskId 的 bot_response', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server, role: 'agent');
    service.sendBotTaskStatus(taskId: 'tsk_1', status: 'running', note: '正在执行');
    service.sendBotResponse(
      botId: 'bot_mac',
      replyToId: 'm_1',
      taskId: 'tsk_1',
      text: '已完成',
    );

    await _waitUntil(() => server.botResponseFrames.isNotEmpty);
    expect(server.botTaskStatusFrames.single['taskId'], 'tsk_1');
    expect(server.botTaskStatusFrames.single['status'], 'running');
    expect(server.botTaskStatusFrames.single['note'], '正在执行');
    expect(server.botResponseFrames.single['taskId'], 'tsk_1');
    expect(server.botResponseFrames.single['text'], '已完成');
  });

  test('成功状态不能通过 bot_task_status 表达', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server, role: 'agent');
    service.sendBotTaskStatus(taskId: 'tsk_1', status: 'success');

    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(server.botTaskStatusFrames, isEmpty);
  });

  test('代理发出写操作确认请求帧', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server, role: 'agent');
    service.sendBotConfirmRequest(
      confirmId: 'cf_1',
      botId: 'bot_a',
      taskId: 'tsk_1',
      actionLabel: '执行自动化任务',
      target: '检测库存',
      requesterId: 'term_b',
      requesterName: '终端 B',
    );

    await _waitUntil(() => server.botConfirmRequestFrames.isNotEmpty);
    final frame = server.botConfirmRequestFrames.single;
    expect(frame['id'], 'cf_1');
    expect(frame['botId'], 'bot_a');
    expect(frame['taskId'], 'tsk_1');
    expect(frame['actionLabel'], '执行自动化任务');
    expect(frame['target'], '检测库存');
    expect(frame['requesterId'], 'term_b');
    expect(frame['requesterName'], '终端 B');
  });

  test('chat 终端对确认卡片表态时发出 response 帧', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server);
    service.respondBotConfirm(confirmId: 'cf_1', approved: true);

    await _waitUntil(() => server.botConfirmResponseFrames.isNotEmpty);
    expect(server.botConfirmResponseFrames.single['id'], 'cf_1');
    expect(server.botConfirmResponseFrames.single['approved'], isTrue);
  });

  test('收到 message_update 后替换确认卡片状态', () async {
    final expiresAt = DateTime.now()
        .add(const Duration(minutes: 1))
        .millisecondsSinceEpoch;
    final server = await FakeChatServer.start(
      history: [
        {
          'id': 'cf_1',
          'room': 'lobby',
          'from': {'id': 'bot_a', 'name': '设备助手', 'isBot': true},
          'kind': 'confirm',
          'text': '终端 B 请求执行自动化任务：检测库存',
          'createdAt': 1700000000000,
          'seq': 1,
          'confirm': {
            'status': 'pending',
            'actionLabel': '执行自动化任务',
            'target': '检测库存',
            'requesterName': '终端 B',
            'botId': 'bot_a',
            'taskId': 'tsk_1',
            'expiresAt': expiresAt,
          },
        },
      ],
    );
    addTearDown(server.close);

    final service = await _connect(server);
    await _waitUntil(() => service.messages.isNotEmpty);
    expect(service.messages.single.confirm!.status, BotConfirmStatus.pending);

    server.pushMessageUpdate({
      'id': 'cf_1',
      'room': 'lobby',
      'from': {'id': 'bot_a', 'name': '设备助手', 'isBot': true},
      'kind': 'confirm',
      'text': '终端 B 请求执行自动化任务：检测库存',
      'createdAt': 1700000000000,
      'seq': 1,
      'confirm': {
        'status': 'approved',
        'actionLabel': '执行自动化任务',
        'target': '检测库存',
        'requesterName': '终端 B',
        'botId': 'bot_a',
        'taskId': 'tsk_1',
        'expiresAt': expiresAt,
        'responderName': '笔记本',
      },
    });

    await _waitUntil(
      () =>
          service.messages.single.confirm?.status == BotConfirmStatus.approved,
    );
    expect(service.messages.single.confirm!.responderName, '笔记本');
  });

  test('代理收到写操作确认结果时回调', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server, role: 'agent');
    final results = <(String, bool, String)>[];
    service.onBotConfirmResult = (id, approved, name) {
      results.add((id, approved, name));
    };
    server.pushBotConfirmResult(
      confirmId: 'cf_1',
      approved: true,
      responderName: '笔记本',
    );

    await _waitUntil(() => results.isNotEmpty);
    expect(results.single.$1, 'cf_1');
    expect(results.single.$2, isTrue);
    expect(results.single.$3, '笔记本');
  });

  test('已读回执开关随凭据持久化 round-trip', () {
    const base = ChatCredentials(
      serverUrl: 'https://example.com',
      terminalId: 't',
      token: 'k',
    );
    expect(base.readReceiptsEnabled, isTrue);
    final back = ChatCredentials.tryParse(
      base.copyWith(readReceiptsEnabled: false).toJson(),
    );
    expect(back, isNotNull);
    expect(back!.readReceiptsEnabled, isFalse);
  });
  test('设备就绪快照来自 ready 与 device_status', () async {
    final server = await FakeChatServer.start(
      devices: [
        {
          'terminalId': 'term_mac',
          'botId': 'bot_term_mac',
          'name': 'Mac 分身',
          'kind': 'satellite',
          'online': true,
          'ready': true,
          'capabilities': <String>['device.info'],
          'writeCapabilities': <String>[],
          'capabilitySpecs': [
            {
              'id': 'device.info',
              'description': '读设备信息',
              'write': false,
              'parameters': {
                'type': 'object',
                'properties': {
                  'detail': {'type': 'boolean'},
                },
              },
            },
          ],
        },
      ],
    );
    addTearDown(server.close);

    final service = await _connect(server);

    expect(service.devices, hasLength(1));
    final mac = service.devices.single;
    expect(mac.name, 'Mac 分身');
    expect(mac.isSatellite, isTrue);
    expect(mac.ready, isTrue);
    expect(mac.specFor('device.info')?.description, '读设备信息');
    expect(mac.isWriteAction('device.info'), isFalse);

    server.pushDeviceStatus([
      {
        'terminalId': 'term_mac',
        'botId': 'bot_term_mac',
        'name': 'Mac 分身',
        'kind': 'satellite',
        'online': false,
        'ready': false,
        'reasons': <String>['设备离线'],
        'capabilities': <String>[],
      },
    ]);
    await _waitUntil(
      () => service.devices.length == 1 && !service.devices.single.online,
    );
    expect(service.devices.single.reasons, contains('设备离线'));
  });

  test('派发结构化任务发出 bot_task_dispatch，取消发出 bot_task_cancel', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server);
    final taskId = service.dispatchBotTask(
      botId: 'bot_term_mac',
      actionId: 'device.info',
      args: {'detail': true},
      instruction: '看下设备',
      script: 'return 1 + 1;',
      verdict: 'approve',
      risk: 'low',
      reviewReason: '只读',
    );
    expect(taskId, isNotNull);

    await _waitUntil(() => server.botTaskDispatchFrames.isNotEmpty);
    final frame = server.botTaskDispatchFrames.single;
    expect(frame['type'], 'bot_task_dispatch');
    expect(frame['botId'], 'bot_term_mac');
    expect(frame['actionId'], 'device.info');
    expect(frame['args'], {'detail': true});
    expect(frame['instruction'], '看下设备');
    expect(frame['script'], 'return 1 + 1;');
    expect(frame['verdict'], 'approve');
    expect(frame['risk'], 'low');
    expect(frame['reason'], '只读');
    expect(frame['taskId'], taskId);

    service.cancelBotTask(taskId!);
    await _waitUntil(() => server.botTaskCancelFrames.isNotEmpty);
    expect(server.botTaskCancelFrames.single['taskId'], taskId);
  });

  test('requestPreflight 发出 bot_preflight 并等到目标事实', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);
    final service = await _connect(server);

    final facts = await service.requestPreflight(
      botId: 'bot_mac',
      actionId: 'runtime.run',
      args: <String, dynamic>{'mode': 'write'},
      script: 'await app.fs.write({path: "a"})',
      mode: 'write',
    );
    expect(facts, isNotNull);
    expect(facts!['ok'], isTrue);
    expect((facts['facts'] as Map)['checkOk'], isTrue);

    final frame = server.botPreflightFrames.single;
    expect(frame['requestId'], isA<String>());
    expect(frame['botId'], 'bot_mac');
    expect(frame['actionId'], 'runtime.run');
    expect(frame['script'], contains('fs.write'));
    expect(frame['mode'], 'write');
  });

  test('DispatchTaskTool 在自动审批下把复核结论随派发帧发出', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);
    final service = await _connect(server);
    server.preflightFacts = <String, dynamic>{
      'dryRun': <String, dynamic>{
        'ok': true,
        'grade': 'L1',
        'summary': '只读脚本，无改动',
      },
      'git': <dynamic>[],
    };

    CommandReviewRequest? seen;
    final tool = DispatchTaskTool(
      service,
      devices: const <ChatDeviceStatus>[
        ChatDeviceStatus(
          terminalId: 'term_mac',
          botId: 'bot_mac',
          name: 'Mac mini',
          online: true,
          ready: true,
          approvalMode: 'auto',
          allowWriteAuto: true,
          runtimePolicy: <String, Object?>{
            'roots': <String>['/srv/app'],
            'commands': <String>['git'],
          },
          capabilities: <String>['runtime.run', 'runtime.check'],
          writeCapabilities: <String>['runtime.run'],
          capabilitySpecs: <ChatCapabilitySpec>[
            ChatCapabilitySpec(
              id: 'runtime.run',
              write: true,
              description: '跑脚本',
              parameters: <String, dynamic>{'type': 'object'},
            ),
            ChatCapabilitySpec(
              id: 'runtime.check',
              description: '编译检查',
              parameters: <String, dynamic>{'type': 'object'},
            ),
          ],
        ),
      ],
      reviewer: (request) async {
        seen = request;
        return const CommandReview(
          verdict: 'approve',
          risk: 'low',
          reason: '只读脚本',
        );
      },
    );
    final result = jsonDecode(
      await tool.execute(<String, dynamic>{
        'device': 'Mac mini',
        'action': 'runtime.run',
        'args': <String, dynamic>{'mode': 'write'},
        'script': 'await app.fs.write({path: "a", text: "x"})',
      }, service),
    ) as Map<String, dynamic>;
    expect(result['ok'], isTrue);
    expect(seen?.actionId, 'runtime.run');
    expect(seen?.script, contains('fs.write'));
    expect(seen?.write, isTrue);
    expect(seen?.runtimePolicy['roots'], <String>['/srv/app']);
    expect(seen?.preflight['ok'], isTrue);
    // 预检事实必须从回包的 facts 里摊平，复核器/硬闸才拿得到 dryRun 等级。
    expect((seen?.preflight['dryRun'] as Map?)?['grade'], 'L1');

    await _waitUntil(() => server.botTaskDispatchFrames.isNotEmpty);
    final frame = server.botTaskDispatchFrames.single;
    expect(frame['verdict'], 'approve');
    expect(frame['risk'], 'low');
    expect(frame['reason'], '只读脚本');
    expect(frame['grade'], 'L1');
    expect(frame['script'], 'await app.fs.write({path: "a", text: "x"})');
    expect((frame['args'] as Map)['mode'], 'write');
  });

  test('DispatchTaskTool 复核拒绝时不派发', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);
    final service = await _connect(server);

    final tool = DispatchTaskTool(
      service,
      devices: const <ChatDeviceStatus>[
        ChatDeviceStatus(
          terminalId: 'term_mac',
          botId: 'bot_mac',
          name: 'Mac mini',
          online: true,
          ready: true,
          approvalMode: 'auto',
          allowWriteAuto: true,
          capabilities: <String>['runtime.run'],
          writeCapabilities: <String>['runtime.run'],
          capabilitySpecs: <ChatCapabilitySpec>[
            ChatCapabilitySpec(id: 'runtime.run', write: true),
          ],
        ),
      ],
      reviewer: (_) async =>
          const CommandReview(verdict: 'reject', reason: '试图越权'),
    );
    final result = jsonDecode(
      await tool.execute(<String, dynamic>{
        'device': 'Mac mini',
        'action': 'runtime.run',
        'args': <String, dynamic>{'mode': 'write'},
        'script': 'await app.fs.remove({path: "/etc/hosts"})',
      }, service),
    ) as Map<String, dynamic>;
    expect(result['ok'], isFalse);
    expect('${result['message']}', contains('试图越权'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(server.botTaskDispatchFrames, isEmpty);
  });

  test('对话派发的任务在发起方任务中心建记录并按进度收尾', () async {
    final directory = await Directory.systemTemp.createTemp(
      'chat_dispatch_task_',
    );
    addTearDown(() async {
      // Windows 上 tasks.db 的句柄关闭落后于 tearDown，重试删除。
      await deleteTempDirectory(directory);
    });
    final center = TaskCenterService(storageDirectory: directory);
    final server = await FakeChatServer.start(
      bots: [
        {
          'id': 'bot_slot_mac',
          'name': 'Mac mini',
          'type': 'remote',
          'ownerTerminalId': 'term_mac',
          'capabilities': ['git.status'],
          'source': 'device',
          'online': true,
        },
      ],
      ownerTerminalId: 'term_a',
    );
    addTearDown(server.close);

    await _connect(server, taskCenter: center);
    server.pushBotTaskProgress(
      taskId: 'tsk_1',
      botId: 'bot_slot_mac',
      actionId: 'git.status',
      status: 'pending_approval',
      note: '等待主终端确认',
    );
    await _waitUntil(
      () => center.records.any((record) => record.remoteTaskId == 'tsk_1'),
    );
    final created = center.records.firstWhere(
      (record) => record.remoteTaskId == 'tsk_1',
    );
    expect(created.label, 'Mac mini · git.status');
    expect(created.targetName, 'Mac mini');
    expect(created.isRunning, isTrue);

    server.pushBotTaskProgress(
      taskId: 'tsk_1',
      botId: 'bot_slot_mac',
      actionId: 'git.status',
      status: 'success',
      note: '已完成',
    );
    await _waitUntil(
      () =>
          center.records
              .firstWhere((record) => record.remoteTaskId == 'tsk_1')
              .isRunning ==
          false,
    );
  });

  test('任务进度帧回调给页面', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server);
    final received = <RemoteBotTaskProgress>[];
    service.onBotTaskProgress = received.add;

    server.pushBotTaskProgress(
      taskId: 'tsk_1',
      botId: 'bot_term_mac',
      status: 'running',
      note: '执行中',
      actionId: 'device.info',
    );
    await _waitUntil(() => received.isNotEmpty);

    expect(received.single.taskId, 'tsk_1');
    expect(received.single.status, 'running');
    expect(received.single.isTerminal, isFalse);
  });

  test('ready 下发 ownerTerminalId：本机是主终端时可给分身派发', () async {
    final server = await FakeChatServer.start(
      ownerTerminalId: 'term_a',
      bots: [
        {
          'id': 'bot_term_mac',
          'name': 'Mac 分身',
          'type': 'remote',
          'ownerTerminalId': 'term_mac',
          'kind': 'satellite',
          'capabilities': <String>['device.info'],
          'online': true,
        },
      ],
    );
    addTearDown(server.close);

    final service = await _connect(server);

    expect(service.serverOwnerKnown, isTrue);
    expect(service.serverOwnerId, 'term_a');
    expect(service.isServerOwner, isTrue);
    final satellite = service.bots.single;
    expect(satellite.isSatellite, isTrue);
    expect(service.canDispatchTo(satellite), isTrue);
  });

  test('主终端不是本机时派发被拒，主力端设备不受分身规则影响', () async {
    final server = await FakeChatServer.start(
      ownerTerminalId: 'term_windows',
      bots: [
        {
          'id': 'bot_term_mac',
          'name': 'Mac 分身',
          'type': 'remote',
          'ownerTerminalId': 'term_mac',
          'kind': 'satellite',
          'capabilities': <String>['device.info'],
          'online': true,
        },
        {
          'id': 'bot_term_pc',
          'name': 'PC 主力端',
          'type': 'remote',
          'ownerTerminalId': 'term_pc',
          'kind': 'primary',
          'capabilities': <String>['notify'],
          'online': true,
        },
      ],
    );
    addTearDown(server.close);

    final service = await _connect(server);

    expect(service.isServerOwner, isFalse);
    for (final bot in service.bots) {
      expect(service.canDispatchTo(bot), isNot(bot.isSatellite));
    }
  });

  test('旧服务端不下发 ownerTerminalId 时不做客户端拦截', () async {
    final server = await FakeChatServer.start(
      bots: [
        {
          'id': 'bot_term_mac',
          'name': 'Mac 分身',
          'type': 'remote',
          'ownerTerminalId': 'term_mac',
          'kind': 'satellite',
          'capabilities': <String>['device.info'],
          'online': true,
        },
      ],
    );
    addTearDown(server.close);

    final service = await _connect(server);

    expect(service.serverOwnerKnown, isFalse);
    expect(service.canDispatchTo(service.bots.single), isTrue);
  });

  test('群切换：默认群只保留无主题消息，任务群按时间线加载', () async {
    final server = await FakeChatServer.start(
      topics: [
        {
          'id': 'top_1',
          'name': '发布 1.2',
          'status': 'open',
          'origin': 'manual',
          'nameSource': 'user',
          'appId': '',
          'participants': ['term_a'],
          'createdBy': 'term_a',
          'createdAt': 1,
          'lastActiveAt': 1,
        },
      ],
      history: [
        {
          'id': 'h_lobby',
          'room': 'lobby',
          'from': {'id': 'term_b', 'name': '终端 B'},
          'kind': 'text',
          'text': '大厅',
          'createdAt': 1,
          'seq': 1,
        },
        {
          'id': 'h_group',
          'room': 'lobby',
          'topicId': 'top_1',
          'from': {'id': 'term_b', 'name': '终端 B'},
          'kind': 'text',
          'text': '群内',
          'createdAt': 2,
          'seq': 2,
        },
      ],
    );
    addTearDown(server.close);

    final service = await _connect(server);

    expect(service.activeGroupId, isNull);
    expect(service.groupMessages.map((message) => message.text), ['大厅']);

    service.selectGroup('top_1');
    await _waitUntil(() => service.groupMessages.length == 1);

    expect(service.groupMessages.single.text, '群内');
    expect(server.topicMessagesFrames.single['topicId'], 'top_1');

    service.selectGroup(null);
    expect(service.activeGroupId, isNull);
    expect(service.groupMessages.map((message) => message.text), ['大厅']);
  });

  test('服务端只回单条 topic_created：会话立刻进列表并切过去', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);
    final service = await _connect(server);

    service.createTopic(name: '发布 1.2', participants: const <String>['term_a']);
    await _waitUntil(
      () => service.topics.any((topic) => topic.name == '发布 1.2'),
    );

    final created = service.topics.singleWhere(
      (topic) => topic.name == '发布 1.2',
    );
    // 以前只读 `topics` 列表：单条 `topic` 被丢掉，列表要等 `topics_updated`
    // 副通道才刷新，帧顺序一变或副通道没到就「创建成功但不显示」。
    expect(service.activeGroupId, created.id);
    await _waitUntil(() => server.topicMessagesFrames.isNotEmpty);
    expect(server.topicMessagesFrames.last['topicId'], created.id);
  });

  test('会话创建被服务端拒绝时回调 onTopicError，不静默失败', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);
    server.topicCreateError = '执行终端还没有上报项目「DoBuilder」';
    final service = await _connect(server);

    String? error;
    service.onTopicError = (message) => error = message;
    service.createTopic(
      name: '修 workbuddy 的 bug',
      kind: ChatTopicKind.complex,
      appId: 'workbuddy',
      actionId: 'workbuddy.run',
      projectId: 'p1',
      participants: const <String>['sat_1'],
    );

    await _waitUntil(() => error != null);
    expect(error, '执行终端还没有上报项目「DoBuilder」');
    expect(service.topics, isEmpty);
  });

  test('新建复杂任务：上报 kind / 动作 / 项目，且只带一个执行终端', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final service = await _connect(server);
    service.createTopic(
      name: '修 workbuddy 的 bug',
      kind: ChatTopicKind.complex,
      appId: 'workbuddy',
      actionId: 'workbuddy.run',
      projectId: 'p1',
      participants: const <String>['sat_1'],
      invokeArgs: const <String, dynamic>{
        'allowedTools': <String>['Read', 'Grep'],
      },
    );
    await _waitUntil(() => server.topicCreateFrames.isNotEmpty);

    final frame = server.topicCreateFrames.single;
    expect(frame['kind'], 'complex');
    expect(frame['appId'], 'workbuddy');
    expect(frame['actionId'], 'workbuddy.run');
    expect(frame['projectId'], 'p1');
    expect(frame['participants'], <String>['sat_1']);
    expect(frame['invokeArgs'], <String, dynamic>{
      'allowedTools': <String>['Read', 'Grep'],
    });
  });

  test('复杂任务的时间线按群加载，任务群不受影响', () async {
    final now = DateTime.now().millisecondsSinceEpoch;
    Map<String, dynamic> topic(String id, String kind) => <String, dynamic>{
      'id': id,
      'name': id,
      'kind': kind,
      'status': 'open',
      'origin': 'manual',
      'nameSource': 'user',
      'appId': kind == 'complex' ? 'workbuddy' : '',
      'actionId': kind == 'complex' ? 'workbuddy.run' : '',
      'projectId': kind == 'complex' ? 'p1' : '',
      'participants': <String>['sat_1'],
      'createdBy': 'term_a',
      'createdAt': now,
      'lastActiveAt': now,
    };
    final server = await FakeChatServer.start(
      topics: [topic('tp_group', 'group'), topic('tp_complex', 'complex')],
    );
    addTearDown(server.close);

    final service = await _connect(server);
    expect(
      service.topics.where((item) => item.isComplex).single.id,
      'tp_complex',
    );
    expect(
      service.topics.where((item) => !item.isComplex).single.id,
      'tp_group',
    );

    service.selectGroup('tp_complex');
    await _waitUntil(() => server.topicMessagesFrames.isNotEmpty);
    // 复杂任务的时间线与任务群走同一条机制：拉该主题的消息页。
    expect(server.topicMessagesFrames.single['topicId'], 'tp_complex');
  });

  test('当前群被归档后退回默认群', () async {
    final topic = <String, dynamic>{
      'id': 'top_1',
      'name': '发布 1.2',
      'status': 'open',
      'origin': 'manual',
      'nameSource': 'user',
      'appId': '',
      'participants': ['term_a'],
      'createdBy': 'term_a',
      'createdAt': 1,
      'lastActiveAt': 1,
    };
    final server = await FakeChatServer.start(topics: [topic]);
    addTearDown(server.close);

    final service = await _connect(server);
    service.selectGroup('top_1');
    await _waitUntil(() => service.activeGroupId == 'top_1');

    server.pushTopics([
      {...topic, 'status': 'archived'},
    ]);
    await _waitUntil(() => service.activeGroupId == null);

    // 归档群不再出现在可选列表里，会话回到大厅。
    expect(service.activeGroup, isNull);
    expect(service.groupMessages, isEmpty);
  });
}

Future<ChatService> _connect(
  FakeChatServer server, {
  String displayName = '',
  String avatar = '',
  String role = 'chat',
  Map<String, dynamic>? deviceProfile,
  TaskCenterService? taskCenter,
}) async {
  final service = ChatService(
    role: role,
    deviceProfile: deviceProfile,
    taskCenter: taskCenter,
    credentials: ChatCredentials(
      serverUrl: server.url,
      terminalId: 'term_a',
      token: 'tk',
      room: 'lobby',
      displayName: displayName,
      avatar: avatar,
    ),
  );
  addTearDown(service.dispose);
  await service.connect();
  await _waitUntil(() => service.isConnected);
  return service;
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待超时：条件未满足');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

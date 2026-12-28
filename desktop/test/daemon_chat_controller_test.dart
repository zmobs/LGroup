import 'dart:async';

import 'package:lgroup_app_kit/services/chat/chat_controller.dart';
import 'package:lgroup_app_kit/services/chat/daemon_chat_controller.dart';
import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// 用内存传输覆盖控制面控制器：Windows 上也能跑（真控制面只在 Unix 可用）。
void main() {
  test('connect 把 status 与 snapshot 解析成模型', () async {
    final transport = _FakeTransport();
    final controller = DaemonChatController(transport: transport);
    addTearDown(controller.dispose);

    await controller.connect();

    expect(controller.isConnected, isTrue);
    expect(controller.state, ChatConnectionState.connected);
    expect(controller.isDaemonBacked, isTrue);
    expect(controller.hasCredentials, isTrue);
    expect(controller.displayName, '我');
    expect(controller.avatar, 'a1');
    // UI 拿到的身份里没有 token。
    expect(controller.credentials.token, isEmpty);
    expect(controller.credentials.terminalId, 't1');
    expect(controller.credentials.room, 'u_42/lobby');
    expect(controller.isServerOwner, isTrue);

    expect(controller.groupMessages, hasLength(2));
    expect(controller.groupMessages.last.text, 'hi');
    expect(controller.members.map((m) => m.id), contains('t1'));
    expect(controller.bots.single.id, 'bot_t1');
    expect(controller.localBots, hasLength(1));
    expect(controller.devices.single.terminalId, 't1');
    expect(controller.topics.single.id, 'g1');
    expect(controller.allTopics, hasLength(1));
    expect(controller.self?.id, 't1');
    expect(controller.selfSlot?.id, 'slot_1');
  });

  test('sendText 交给 daemon，pending 从快照回填而不是 UI 伪造', () async {
    final transport = _FakeTransport();
    final controller = DaemonChatController(transport: transport);
    addTearDown(controller.dispose);
    await controller.connect();

    final id = controller.sendText('你好');
    expect(id, isNotNull);
    // 同步阶段 UI 不再自己插占位：daemon 没收住时不能显示「已发送」。
    expect(controller.groupMessages.any((m) => m.id == id), isFalse);

    await _until(() => transport.requests.any((r) => r['cmd'] == 'chat.send'));
    final sent = transport.requests.lastWhere((r) => r['cmd'] == 'chat.send');
    expect(sent['text'], '你好');
    expect(sent['clientId'], id);

    // 占位来自 daemon 快照，并保留 pending 标记。
    await _until(() => controller.groupMessages.any((m) => m.id == id));
    expect(controller.groupMessages.last.pending, isTrue);
  });

  test('切群 / 已读 / 已读名单走命令，人数进缓存', () async {
    final transport = _FakeTransport();
    final controller = DaemonChatController(transport: transport);
    addTearDown(controller.dispose);
    await controller.connect();

    controller.selectGroup('g1');
    expect(controller.activeGroupId, 'g1');
    expect(controller.activeGroup?.name, '任务群');
    await _until(
      () => transport.requests.any((r) => r['cmd'] == 'chat.selectGroup'),
    );
    expect(
      transport.requests.lastWhere(
        (r) => r['cmd'] == 'chat.selectGroup',
      )['groupId'],
      'g1',
    );

    controller.markRead(2);
    await _until(() => transport.requests.any((r) => r['cmd'] == 'chat.read'));

    final status = await controller.requestReadStatus(2);
    expect(status?.readers, hasLength(1));
    expect(controller.readCountFor(2), 1);
    expect(controller.readCountFor(99), 0);
  });

  test('daemon 推送 chat 事件后自动刷新快照', () async {
    final transport = _FakeTransport();
    final controller = DaemonChatController(transport: transport);
    addTearDown(controller.dispose);
    await controller.connect();
    final before = transport.requests
        .where((r) => r['cmd'] == 'chat.snapshot')
        .length;

    transport.pushEvent(<String, dynamic>{
      'event': 'chat',
      'data': <String, dynamic>{'revision': 2},
    });
    await _until(
      () =>
          transport.requests.where((r) => r['cmd'] == 'chat.snapshot').length >
          before,
      timeout: const Duration(seconds: 3),
    );
  });

  test('文件通道走 chat.upload / chat.download 命令，进度来自 transfer 事件', () async {
    final transport = _FakeTransport();
    final controller = DaemonChatController(transport: transport);
    addTearDown(controller.dispose);
    await controller.connect();

    final progress = <int>[];
    final file = await controller.uploadFile(
      '/tmp/a.txt',
      topicId: 'g1',
      onProgress: (sent, total) => progress.add(sent),
    );
    expect(file?.name, 'a.txt');
    expect(file?.url, '/files/a.txt');

    final upload = transport.requests.lastWhere(
      (r) => r['cmd'] == 'chat.upload',
    );
    expect(upload['path'], '/tmp/a.txt');
    expect(upload['topicId'], 'g1');
    expect(upload['transferId'], isNotNull);
    expect(progress, isNotEmpty);

    await controller.downloadFile(file!, '/tmp/out.txt');
    final download = transport.requests.lastWhere(
      (r) => r['cmd'] == 'chat.download',
    );
    expect(download['url'], '/files/a.txt');
    expect(download['targetPath'], '/tmp/out.txt');
  });

  test('cancelTransfer 发 chat.transfer.cancel 命令', () async {
    final transport = _FakeTransport();
    final controller = DaemonChatController(transport: transport);
    addTearDown(controller.dispose);
    await controller.connect();

    expect(controller.cancelTransfer('up_1'), isTrue);
    await _until(
      () => transport.requests.any(
        (request) => request['cmd'] == 'chat.transfer.cancel',
      ),
    );
    final cancel = transport.requests.lastWhere(
      (request) => request['cmd'] == 'chat.transfer.cancel',
    );
    expect(cancel['transferId'], 'up_1');
    // 空 id 不发请求。
    expect(controller.cancelTransfer('   '), isFalse);
  });

  test('daemon 未 ready 时控制面不冒充已连接', () async {
    final transport = _FakeTransport(state: 'connecting');
    final controller = DaemonChatController(transport: transport);
    addTearDown(controller.dispose);

    await controller.connect();

    expect(controller.isConnected, isFalse);
    expect(controller.state, ChatConnectionState.connecting);
  });

  test('daemon 拒收消息时标失败并保留气泡，错误不被空快照清掉，可重试', () async {
    final transport = _FakeTransport(failSend: true);
    final controller = DaemonChatController(transport: transport);
    addTearDown(controller.dispose);
    await controller.connect();

    final id = controller.sendText('发不出去');
    expect(id, isNotNull);

    await _until(() => controller.lastError?.contains('发送失败') == true);
    final failed = controller.groupMessages.firstWhere((m) => m.id == id);
    expect(failed.failed, isTrue);
    expect(failed.pending, isFalse);
    expect(failed.sendError, contains('chat_unavailable'));
    expect(controller.lastError, contains('chat_unavailable'));

    // 发送失败后的快照刷新（lastError 为空）不能把本机失败提示抹掉。
    final before = transport.requests
        .where((r) => r['cmd'] == 'chat.snapshot')
        .length;
    transport.pushEvent(<String, dynamic>{
      'event': 'chat',
      'data': <String, dynamic>{'revision': 3},
    });
    await _until(
      () =>
          transport.requests.where((r) => r['cmd'] == 'chat.snapshot').length >
          before,
      timeout: const Duration(seconds: 3),
    );
    expect(controller.lastError, contains('chat_unavailable'));
    expect(
      controller.groupMessages.firstWhere((m) => m.id == id).failed,
      isTrue,
    );

    // daemon 恢复后重试：复用同一个 clientId 重发，气泡回到发送中。
    transport.failSend = false;
    expect(controller.retryMessage(id!), isTrue);
    await _until(
      () =>
          transport.requests
              .where((r) => r['cmd'] == 'chat.send' && r['clientId'] == id)
              .length ==
          2,
    );
    await _until(
      () => controller.groupMessages.firstWhere((m) => m.id == id).pending,
    );
    expect(controller.lastError, isNull);
  });

  test('ChatPage 只用接口：控制器可赋给 ChatController', () async {
    final transport = _FakeTransport();
    final controller = DaemonChatController(transport: transport);
    addTearDown(controller.dispose);
    final ChatController typed = controller;
    await typed.connect();
    expect(typed.isConnected, isTrue);
    expect(typed.groupMessages, isNotEmpty);
  });

  test('快照补发的待确认权限请求进入 pendingConfirms', () async {
    final transport = _FakeTransport(
      pendingConfirms: <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'cf_1',
          'room': 'lobby',
          'from': <String, dynamic>{
            'id': 'bot_1',
            'name': '代理',
            'avatar': '',
            'isBot': true,
          },
          'kind': 'confirm',
          'text': '用户 请求重启服务：设备一',
          'createdAt': DateTime.now().millisecondsSinceEpoch,
          'confirm': <String, dynamic>{
            'status': 'pending',
            'actionLabel': '重启服务',
            'target': '设备一',
            'requesterName': '用户',
            'botId': 'bot_1',
            'taskId': 'task_1',
            'expiresAt': DateTime.now()
                .add(const Duration(minutes: 10))
                .millisecondsSinceEpoch,
            'approval': true,
          },
        },
      ],
    );
    final controller = DaemonChatController(transport: transport);
    addTearDown(controller.dispose);
    await controller.connect();
    expect(controller.pendingConfirms.map((item) => item.id), ['cf_1']);
    expect(controller.pendingConfirms.single.confirm?.isApproval, isTrue);
  });
}

Future<void> _until(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('条件未在 ${timeout.inSeconds}s 内满足', timeout);
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

class _FakeTransport implements ChatControlTransport {
  _FakeTransport({
    this.state = 'connected',
    this.failSend = false,
    this.pendingConfirms = const <Map<String, dynamic>>[],
  });

  final String state;
  bool failSend;
  final List<Map<String, dynamic>> pendingConfirms;

  /// daemon 已接住、但还没被服务端确认的消息；快照用它回填 pending。
  String lastSendId = '';
  String lastSendText = '';
  final List<Map<String, dynamic>> requests = <Map<String, dynamic>>[];
  final StreamController<Map<String, dynamic>> _events =
      StreamController<Map<String, dynamic>>.broadcast();

  void pushEvent(Map<String, dynamic> event) => _events.add(event);

  @override
  Future<Map<String, dynamic>> send(Map<String, dynamic> request) async {
    requests.add(request);
    switch (request['cmd']) {
      case 'chat.status':
        return _ok(<String, dynamic>{
          'state': state,
          'connected': state == 'connected',
          'hasCredentials': true,
          'terminalId': 't1',
          'displayName': '我',
          'avatar': 'a1',
          'room': 'u_42/lobby',
          'activeGroupId': null,
          'serverOwnerId': 't1',
          'lastError': '',
        });
      case 'chat.send':
        if (failSend) {
          return _error('chat_unavailable');
        }
        lastSendId = '${request['clientId'] ?? ''}';
        lastSendText = '${request['text'] ?? ''}';
        return _ok(<String, dynamic>{'id': request['clientId']});
      case 'chat.snapshot':
      case 'chat.history':
        return _ok(_snapshot());
      case 'chat.readStatus':
        return _ok(<String, dynamic>{
          'seq': request['seq'],
          'readers': <Map<String, dynamic>>[
            <String, dynamic>{'id': 't2', 'name': '另一台'},
          ],
          'unread': <Map<String, dynamic>>[],
        });
      case 'chat.upload':
        // 先推一条进度事件，再回文件元数据：验证控制器把 transfer 事件喂给回调。
        _events.add(<String, dynamic>{
          'event': 'chat.transfer',
          'data': <String, dynamic>{
            'transferId': request['transferId'],
            'sent': 5,
            'total': 10,
            'done': false,
          },
        });
        return _ok(<String, dynamic>{
          'id': 'f_a.txt',
          'name': 'a.txt',
          'size': 10,
          'contentType': 'text/plain',
          'url': '/files/a.txt',
        });
      case 'chat.download':
        return _ok(<String, dynamic>{'path': request['targetPath']});
      default:
        return _ok(<String, dynamic>{});
    }
  }

  @override
  Future<ChatControlEvents> subscribe() async =>
      _FakeEvents(_events.stream, () async {});

  Map<String, dynamic> _ok(Object? data) => <String, dynamic>{
    'ok': true,
    'version': '2',
    'data': data,
  };

  Map<String, dynamic> _error(String message) => <String, dynamic>{
    'ok': false,
    'version': '2',
    'error': message,
  };

  Map<String, dynamic> _snapshot() => <String, dynamic>{
    'revision': 1,
    'activeGroupId': null,
    'messages': <Map<String, dynamic>>[
      <String, dynamic>{
        'id': 'm1',
        'room': 'lobby',
        'from': <String, dynamic>{'id': 't1', 'name': '我'},
        'kind': 'text',
        'text': '早',
        'createdAt': 0,
        'seq': 1,
      },
      <String, dynamic>{
        'id': 'm2',
        'room': 'lobby',
        'from': <String, dynamic>{'id': 't2', 'name': '另一台'},
        'kind': 'text',
        'text': 'hi',
        'createdAt': 1000,
        'seq': 2,
      },
      if (lastSendId.isNotEmpty)
        <String, dynamic>{
          'id': lastSendId,
          'room': 'lobby',
          'from': <String, dynamic>{'id': 't1', 'name': '我'},
          'kind': 'text',
          'text': lastSendText,
          'createdAt': 2000,
          'seq': 3,
          'pending': true,
        },
    ],
    'pendingConfirms': pendingConfirms,
    'hasMoreOlder': true,
    'loadingOlder': false,
    'members': <Map<String, dynamic>>[
      <String, dynamic>{'id': 't1', 'name': '我'},
      <String, dynamic>{'id': 't2', 'name': '另一台'},
    ],
    'bots': <Map<String, dynamic>>[
      <String, dynamic>{
        'id': 'bot_t1',
        'name': '我的机器人',
        'type': 'local',
        'ownerTerminalId': 't1',
        'kind': 'primary',
      },
    ],
    'devices': <Map<String, dynamic>>[
      <String, dynamic>{
        'terminalId': 't1',
        'botId': 'bot_t1',
        'name': '本机',
        'online': true,
        'ready': true,
      },
    ],
    'projects': <Map<String, dynamic>>[],
    'topics': <Map<String, dynamic>>[
      <String, dynamic>{
        'id': 'g1',
        'name': '任务群',
        'nameSource': 'user',
        'origin': 'manual',
        'appId': '',
        'status': 'active',
        'createdBy': 't1',
        'createdAt': 0,
        'lastActiveAt': 0,
      },
    ],
    'self': <String, dynamic>{'id': 't1', 'name': '我', 'avatar': 'a1'},
    'selfSlot': <String, dynamic>{
      'id': 'slot_1',
      'botId': 'bot_t1',
      'label': '这台',
    },
    'serverOwnerId': 't1',
    'state': state,
    'displayName': '我',
    'avatar': 'a1',
    'room': 'u_42/lobby',
  };
}

class _FakeEvents implements ChatControlEvents {
  _FakeEvents(this.events, this._onClose);

  @override
  final Stream<Map<String, dynamic>> events;

  final Future<void> Function() _onClose;

  @override
  Future<void> close() => _onClose();
}

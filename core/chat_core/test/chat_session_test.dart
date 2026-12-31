import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:lgroup_chat_core/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 纯 Dart 下的会话冒烟：不经过 Flutter，直接对着假服务端跑连接、
/// 收消息、发消息、已读与任务派发，证明内核真的能脱离 UI 工作。
void main() {
  test('没有凭据时不建连接，也不排重连', () async {
    final session = ChatSession(auth: _MemoryAuth(null));
    addTearDown(session.dispose);

    await session.connect();
    expect(session.isConnected, isFalse);
    expect(session.state, ChatConnectionState.disconnected);
  });

  test('合并传输：外部 socket 喂 ready 即上线，发帧走桥接', () async {
    final bridge = ChatSocketBridge();
    final sent = <Map<String, dynamic>>[];
    final session = ChatSession(
      transport: bridge,
      credentials: const ChatCredentials(
        serverUrl: 'wss://example.invalid/ws',
        terminalId: 't1',
        token: 'tok',
        displayName: '阿豆',
      ),
    );
    bridge.onClosed = () => session.handleTransportClosed();
    addTearDown(() async {
      session.dispose();
      await bridge.close();
    });

    await session.connect();
    expect(session.state, ChatConnectionState.connecting);
    // 外部传输不自己起 heartbeat；发帧在 ready 前也会被桥接静默丢弃。
    session.sendText('ready 前');
    expect(sent, isEmpty);

    bridge.bindSender(sent.add);
    bridge.markOpen();
    bridge.addFrame(
      jsonEncode(<String, dynamic>{
        'type': 'ready',
        'self': <String, dynamic>{'id': 't1', 'name': '阿豆', 'avatar': ''},
        'members': <dynamic>[],
        'history': <dynamic>[],
        'bots': <dynamic>[],
        'devices': <dynamic>[],
        'topics': <dynamic>[],
        'readCursors': <dynamic>[],
      }),
    );
    await _until(() => session.isConnected);

    final id = session.sendText('你好');
    expect(id, isNotNull);
    expect(sent.single['type'], 'message');
    expect(sent.single['text'], '你好');

    // 宿主断开唯一 socket：会话切回离线，且不自行排重连。
    bridge.markClosed();
    await _until(() => !session.isConnected);
    expect(session.state, ChatConnectionState.disconnected);
  });

  test('合并传输：已解码的 Map 帧也能直接喂进会话', () async {
    final bridge = ChatSocketBridge();
    final sent = <Map<String, dynamic>>[];
    final session = ChatSession(
      transport: bridge,
      credentials: const ChatCredentials(
        serverUrl: 'wss://example.invalid/ws',
        terminalId: 't1',
        token: 'tok',
        displayName: '阿豆',
      ),
    );
    addTearDown(() async {
      session.dispose();
      await bridge.close();
    });
    await session.connect();
    bridge.bindSender(sent.add);
    bridge.markOpen();

    // ChatConnection.onFrameMirror 传的是解码后的 Map，不应要求再序列化成文本。
    bridge.addFrame(<String, dynamic>{
      'type': 'ready',
      'self': <String, dynamic>{'id': 't1', 'name': '阿豆', 'avatar': ''},
      'members': <dynamic>[],
      'history': <dynamic>[],
      'bots': <dynamic>[],
      'devices': <dynamic>[],
      'topics': <dynamic>[],
      'readCursors': <dynamic>[],
    });
    await _until(() => session.isConnected);

    session.sendText('你好');
    expect(sent.single['type'], 'message');
    expect(sent.single['text'], '你好');
  });

  test('新消息回调只触发别人发来的广播，不含自己的回显', () async {
    final bridge = ChatSocketBridge();
    final sent = <Map<String, dynamic>>[];
    final session = ChatSession(
      transport: bridge,
      credentials: const ChatCredentials(
        serverUrl: 'wss://example.invalid/ws',
        terminalId: 't1',
        token: 'tok',
        displayName: '阿豆',
      ),
    );
    addTearDown(() async {
      session.dispose();
      await bridge.close();
    });
    final received = <ChatMessage>[];
    session.onIncomingMessage = received.add;
    await session.connect();
    bridge.bindSender(sent.add);
    bridge.markOpen();
    bridge.addFrame(<String, dynamic>{
      'type': 'ready',
      'self': <String, dynamic>{'id': 't1', 'name': '阿豆', 'avatar': ''},
      'members': <dynamic>[],
      'history': <dynamic>[],
      'bots': <dynamic>[],
      'devices': <dynamic>[],
      'topics': <dynamic>[],
      'readCursors': <dynamic>[],
    });
    await _until(() => session.isConnected);

    // 自己发一条：服务端回显同一个 id 时只是确认乐观消息，不算「到达」。
    session.sendText('我先说');
    final selfEchoId = sent.last['id'] as String;
    bridge.addFrame(<String, dynamic>{
      'type': 'message',
      'message': <String, dynamic>{
        'id': selfEchoId,
        'room': 'lobby',
        'from': <String, dynamic>{'id': 't1', 'name': '阿豆', 'avatar': ''},
        'kind': 'text',
        'text': '我先说',
        'createdAt': DateTime.now().millisecondsSinceEpoch,
        'seq': 1,
      },
    });
    await _until(
      () => session.messages.any(
        (message) => message.id == selfEchoId && !message.pending,
      ),
    );
    expect(received, isEmpty, reason: '自己的回显不该触发提醒');

    // 别人发来的广播才触发一次。
    bridge.addFrame(<String, dynamic>{
      'type': 'message',
      'message': <String, dynamic>{
        'id': 'm_other',
        'room': 'lobby',
        'from': <String, dynamic>{'id': 't2', 'name': '小B', 'avatar': ''},
        'kind': 'text',
        'text': '在吗',
        'createdAt': DateTime.now().millisecondsSinceEpoch,
        'seq': 2,
      },
    });
    await _until(() => received.isNotEmpty);
    expect(received.single.text, '在吗');
    expect(received.single.from.id, 't2');
  });

  test('连上假服务端：收消息、发消息、已读回执都走通', () async {
    final server = await FakeChatServer.start()
      ..echoMessages = true;
    addTearDown(server.close);

    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't1',
      token: 'tok',
      displayName: '阿豆',
      avatar: 'a1',
    );
    final settings = _MemorySettings();
    final logger = _RecordingLogger();
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      settingsSink: settings,
      logger: logger,
      role: 'chat',
      // 真实链路里聊天页先 attachCredentials 再 connect；这里显式给凭据，
      // 显示名就会随 auth 帧上报。懒加载路径由「无凭据」用例覆盖。
      credentials: credentials,
    );
    addTearDown(session.dispose);

    await session.connect();
    await _until(() => session.isConnected);

    // auth 帧带上了身份与角色，且没有把设备档案塞给 chat 连接。
    expect(server.authFrames, hasLength(1));
    final auth = server.authFrames.single;
    expect(auth['terminalId'], 't1');
    expect(auth['role'], 'chat');
    expect(auth['displayName'], '阿豆');
    expect(auth.containsKey('device'), isFalse);

    // 设置接缝拿到了凭据同步：构造时一次（显式凭据）+ 连接时一次。
    expect(settings.synced, hasLength(2));
    expect(settings.synced.last.terminalId, 't1');

    // 发一条消息：本地乐观插入 + message 帧发出。
    final sentId = session.sendText('你好');
    expect(sentId, isNotNull);
    await _until(() => server.messageFrames.isNotEmpty);
    expect(server.messageFrames.single['text'], '你好');
    expect(server.messageFrames.single['id'], sentId);

    // 已读回执：只有前进才发。
    session.markRead(1);
    await _until(() => server.readFrames.isNotEmpty);
    session.markRead(1);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(server.readFrames, hasLength(1));

    // 改名走 rename 帧并同步本地成员。
    session.rename('新名字');
    await _until(() => server.renameFrames.isNotEmpty);
    expect(session.displayName, '新名字');

    expect(logger.warnings, isEmpty);
  });

  test('role=agent 时 auth 帧带设备档案与项目清单', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't2',
      token: 'tok',
    );
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      role: 'agent',
      deviceProfile: <String, dynamic>{
        'name': 'mac',
        'platform': 'macos',
        'capabilities': <String>['project.list'],
      },
      credentials: credentials,
    );
    addTearDown(session.dispose);
    session.updateAgentProjects(<Map<String, dynamic>>[
      <String, dynamic>{'name': 'LGroup', 'remoteUrl': 'git@x:y.git'},
    ]);

    await session.connect();
    await _until(() => server.authFrames.isNotEmpty);
    final auth = server.authFrames.single;
    expect(auth['role'], 'agent');
    expect(auth['displayName'], '');
    expect(auth['device'], isA<Map<String, dynamic>>());
    expect((auth['device'] as Map)['hostname'], isA<String>());
    expect(auth['projects'], hasLength(1));
  });

  test('合并角色：一条连接同时上报聊天身份与执行档案', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't3',
      token: 'tok',
      displayName: 'DESKTOP-783SCFK',
    );
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      role: 'chat',
      roles: const <String>['agent', 'chat'],
      deviceProfile: <String, dynamic>{
        'name': 'DESKTOP-783SCFK',
        'platform': 'windows',
        'capabilities': <String>['app.invoke'],
      },
      credentials: credentials,
    );
    addTearDown(session.dispose);
    session.updateAgentProjects(<Map<String, dynamic>>[
      <String, dynamic>{'name': 'LGroup', 'remoteUrl': 'git@x:y.git'},
    ]);

    await session.connect();
    await _until(() => session.isConnected);
    final auth = server.authFrames.single;
    expect(auth['role'], 'chat');
    expect(auth['roles'], <String>['agent', 'chat']);
    expect(auth['displayName'], 'DESKTOP-783SCFK');
    expect(auth['device'], isA<Map<String, dynamic>>());
    expect(auth['projects'], hasLength(1));

    // 同一连接既能发聊天消息，也能回主终端解析结果。
    expect(session.sendText('你好'), isNotNull);
    session.sendBotParseResult(
      parseId: 'prs_1',
      runId: 'run_1',
      accepted: true,
    );
    await _until(
      () =>
          server.messageFrames.isNotEmpty &&
          server.botParseResultFrames.isNotEmpty,
    );
    expect(server.messageFrames.single['text'], '你好');
    expect(server.botParseResultFrames.single['accepted'], isTrue);
    expect(server.botParseResultFrames.single['runId'], 'run_1');
  });

  test('任务群编排：接收解析/完成帧回调并回传 submit/finish', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);
    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't4',
      token: 'tok',
      displayName: '主终端',
    );
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      role: 'chat',
      roles: const <String>['agent', 'chat'],
      credentials: credentials,
    );
    addTearDown(session.dispose);
    final parsed = Completer<RemoteBotPlanRequest>();
    final completed = Completer<RemoteBotPlanComplete>();
    session.onBotPlanParse = parsed.complete;
    session.onBotPlanComplete = completed.complete;
    await session.connect();
    await _until(() => session.isConnected);

    server.pushFrame(<String, dynamic>{
      'type': 'bot_plan_parse',
      'planId': 'pl_1',
      'topicId': 'tp_1',
      'topicName': '发布检查',
      'instruction': '检查两个平台的构建',
      'appId': 'opencode',
      'actionId': 'opencode.run',
      'projectId': 'proj_1',
      'scopeType': 'project',
      'scopeId': 'proj_1',
      'targets': <Map<String, dynamic>>[
        <String, dynamic>{
          'terminalId': 'term_a',
          'botId': 'bot_a',
          'botName': 'Mac mini',
          'online': true,
        },
      ],
    });
    final request = await parsed.future.timeout(const Duration(seconds: 2));
    expect(request.targets.single.terminalId, 'term_a');
    session.submitBotPlan(
      planId: 'pl_1',
      items: <Map<String, String>>[
        <String, String>{
          'targetTerminalId': 'term_a',
          'instruction': '构建 macOS',
        },
      ],
    );
    session.finishBotPlan(planId: 'pl_1', text: '两个平台都通过');
    await _until(
      () =>
          server.botPlanSubmitFrames.isNotEmpty &&
          server.botPlanFinishFrames.isNotEmpty,
    );
    final submitted = server.botPlanSubmitFrames.single['items'] as List;
    expect((submitted.single as Map)['instruction'], '构建 macOS');
    expect(server.botPlanFinishFrames.single['text'], '两个平台都通过');

    server.pushFrame(<String, dynamic>{
      'type': 'bot_plan_complete',
      'planId': 'pl_1',
      'topicId': 'tp_1',
      'instruction': '检查两个平台的构建',
      'items': <Map<String, dynamic>>[
        <String, dynamic>{
          'itemId': 'itm_1',
          'targetTerminalId': 'term_a',
          'botName': 'Mac mini',
          'status': 'success',
          'output': '构建通过',
        },
      ],
    });
    final done = await completed.future.timeout(const Duration(seconds: 2));
    expect(done.items.single.status, 'success');
  });

  test('派发任务时经 taskSink 落账，结果帧回填预览', () async {
    final server = await FakeChatServer.start(
      bots: <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'bot_t1',
          'name': 'mac 的机器人',
          'ownerTerminalId': 't1',
        },
      ],
    );
    addTearDown(server.close);

    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't1',
      token: 'tok',
    );
    final sink = _MemoryTaskSink();
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      taskSink: sink,
      credentials: credentials,
    );
    addTearDown(session.dispose);

    await session.connect();
    await _until(() => session.isConnected);

    final taskId = session.dispatchBotTask(
      botId: 'bot_t1',
      actionId: 'app.invoke',
      instruction: '打开编辑器',
    );
    expect(taskId, isNotNull);
    await _until(() => server.botTaskDispatchFrames.isNotEmpty);
    expect(server.botTaskDispatchFrames.single['taskId'], taskId);
    expect(sink.begun, hasLength(1));
    expect(sink.begun.single['label'], 'mac 的机器人 · app.invoke');
    expect(sink.begun.single['detail'], '打开编辑器');
  });

  test('任务终态多播监听按 clientTaskId 回传失败结果，且不覆盖一次性回调', () async {
    final server = await FakeChatServer.start(
      bots: <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'bot_t1',
          'name': 'mac 的机器人',
          'ownerTerminalId': 't1',
        },
      ],
    );
    addTearDown(server.close);

    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't1',
      token: 'tok',
    );
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      credentials: credentials,
    );
    addTearDown(session.dispose);
    await session.connect();
    await _until(() => session.isConnected);

    final results = <List<String>>[];
    final remove = session.addBotTaskResultListener((
      clientTaskId,
      serverTaskId,
      botId,
      status,
      preview,
      error,
    ) {
      results.add(<String>[
        clientTaskId,
        serverTaskId,
        botId,
        status,
        preview,
        error,
      ]);
    });
    final legacy = <String>[];
    session.onBotTaskResult = (taskId, status, preview, error) {
      legacy.add('$taskId:$status');
    };

    final clientTaskId = session.dispatchBotTask(
      botId: 'bot_t1',
      actionId: 'app.invoke',
    );
    expect(clientTaskId, isNotNull);
    await _until(() => server.botTaskDispatchFrames.isNotEmpty);
    server.pushFrame(<String, dynamic>{
      'type': 'bot_task_accepted',
      'taskId': 'srv_1',
      'clientTaskId': clientTaskId,
      'botId': 'bot_t1',
      'actionId': 'app.invoke',
    });
    server.pushFrame(<String, dynamic>{
      'type': 'bot_task_result',
      'taskId': 'srv_1',
      'botId': 'bot_t1',
      'actionId': 'app.invoke',
      'status': 'failed',
      'preview': '',
      'error': '暂不支持的参数类型：boolean',
    });
    await _until(() => results.isNotEmpty);
    expect(results.single, <String>[
      clientTaskId!,
      'srv_1',
      'bot_t1',
      'failed',
      '',
      '暂不支持的参数类型：boolean',
    ]);
    expect(legacy, <String>['srv_1:failed']);

    remove();
  });

  test('宿主指定 clientId 时消息 id 与它一致（控制面重试去重）', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);
    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't1',
      token: 'tok',
    );
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      credentials: credentials,
    );
    addTearDown(session.dispose);

    await session.connect();
    await _until(() => session.isConnected);

    final id = session.sendText('重试中的消息', clientId: 'cli_abc_1');
    expect(id, 'cli_abc_1');
    await _until(() => server.messageFrames.isNotEmpty);
    expect(server.messageFrames.single['id'], 'cli_abc_1');
    expect(session.groupMessages.single.id, 'cli_abc_1');
  });

  test('服务端拒绝帧带 clientId 标失败，重试复用同一 id，ack 确认送达', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);
    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't1',
      token: 'tok',
    );
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      credentials: credentials,
      pendingMessageTimeout: const Duration(seconds: 30),
    );
    addTearDown(session.dispose);
    await session.connect();
    await _until(() => session.isConnected);

    final id = session.sendText('第一版')!;
    await _until(() => server.messageFrames.isNotEmpty);
    expect(session.groupMessages.single.pending, isTrue);

    server.pushError(code: 'topic', message: '当前轮次进行中，等待完成或取消', clientId: id);
    await _until(() => session.groupMessages.single.failed);
    expect(session.groupMessages.single.sendError, contains('当前轮次进行中'));

    // 重试不新增气泡、复用同一个 id 再发一帧。
    expect(session.retryMessage(id), isTrue);
    await _until(() => server.messageFrames.length == 2);
    expect(server.messageFrames.last['id'], id);
    expect(server.messageFrames.last['text'], '第一版');
    expect(session.groupMessages, hasLength(1));
    expect(session.groupMessages.single.pending, isTrue);

    // 服务端只回 ack（不广播回显）也能确认并补上 seq。
    server.pushMessageAck(id: id, seq: 7);
    await _until(
      () => session.groupMessages.single.sendState == ChatMessageSendState.sent,
    );
    expect(session.groupMessages.single.pending, isFalse);
    expect(session.groupMessages.single.seq, 7);
    expect(session.groupMessages.single.sendError, isNull);
  });

  test('超时未确认标失败；断线重连保留失败消息并可重试', () async {
    final bridge = ChatSocketBridge();
    final sent = <Map<String, dynamic>>[];
    bridge.bindSender(sent.add);
    bridge.markOpen();
    final session = ChatSession(
      transport: bridge,
      credentials: const ChatCredentials(
        serverUrl: 'wss://example.invalid/ws',
        terminalId: 't1',
        token: 'tok',
      ),
      pendingMessageTimeout: const Duration(milliseconds: 40),
    );
    addTearDown(session.dispose);

    Map<String, dynamic> readyFrame() => <String, dynamic>{
      'type': 'ready',
      'self': <String, dynamic>{'id': 't1', 'name': '阿豆', 'avatar': ''},
      'history': <dynamic>[],
      'members': <dynamic>[],
      'topics': <dynamic>[],
    };

    await session.connect();
    bridge.addFrame(readyFrame());
    await _until(() => session.isConnected);

    // 40ms 内没有 ack / 广播：自动标成超时失败。
    final timedOut = session.sendText('超时消息')!;
    await _until(
      () => session.messages.any((m) => m.id == timedOut && m.failed),
    );
    expect(
      session.messages.firstWhere((m) => m.id == timedOut).sendError,
      contains('超时'),
    );

    // 重试后再次进入发送中，然后断线：失败消息必须保留而不是消失。
    expect(session.retryMessage(timedOut), isTrue);
    await _until(
      () => session.messages.firstWhere((m) => m.id == timedOut).pending,
    );
    session.handleTransportClosed();
    await _until(
      () => session.messages.firstWhere((m) => m.id == timedOut).failed,
    );
    expect(
      session.messages.firstWhere((m) => m.id == timedOut).sendError,
      contains('连接已断开'),
    );

    // 重连 ready（history 为空）不能把失败气泡冲掉；可复用同 id 重试。
    bridge.addFrame(readyFrame());
    await _until(() => session.isConnected);
    final kept = session.messages.firstWhere((m) => m.id == timedOut);
    expect(kept.failed, isTrue);
    expect(kept.text, '超时消息');

    expect(session.retryMessage(timedOut), isTrue);
    await _until(() => sent.length == 3);
    expect(sent.last['id'], timedOut);
    expect(sent.last['text'], '超时消息');
  });

  test('上传与下载走 HTTP：元数据回来、字节一致、进度有回调', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);
    final directory = await Directory.systemTemp.createTemp('chat-file-');
    addTearDown(() => directory.delete(recursive: true));

    final source = File(p.join(directory.path, 'a.txt'));
    await source.writeAsString('payload-bytes');
    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't1',
      token: 'tok',
    );
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      credentials: credentials,
    );
    addTearDown(session.dispose);
    await session.connect();
    await _until(() => session.isConnected);

    final progress = <int>[];
    final file = await session.uploadFile(
      source.path,
      onProgress: (sent, total) => progress.add(sent),
    );
    expect(file, isNotNull);
    expect(file!.name, 'a.txt');
    expect(file.url, '/files/a.txt');
    expect(progress, isNotEmpty);
    expect(server.uploadedFiles['a.txt'], isNotEmpty);

    final target = p.join(directory.path, 'out.txt');
    await session.downloadFile(file, target);
    expect(await File(target).readAsString(), 'payload-bytes');
  });

  test('取消上传：下一个分片处中止并抛错', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);
    final directory = await Directory.systemTemp.createTemp('chat-cancel-');
    addTearDown(() => directory.delete(recursive: true));
    // 2 MB = 至少几十个分片，够在第一个进度回调后叫停。
    final big = File(p.join(directory.path, 'big.bin'));
    await big.writeAsBytes(List<int>.filled(2 * 1024 * 1024, 7));

    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't1',
      token: 'tok',
    );
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      credentials: credentials,
    );
    addTearDown(session.dispose);
    await session.connect();
    await _until(() => session.isConnected);

    var cancelRequested = false;
    await expectLater(
      session.uploadFile(
        big.path,
        transferId: 'up_cancel',
        onProgress: (sent, total) {
          if (cancelRequested) {
            return;
          }
          cancelRequested = session.cancelTransfer('up_cancel');
        },
      ),
      throwsA(
        isA<ChatException>().having(
          (error) => error.message,
          'message',
          contains('已取消'),
        ),
      ),
    );
    expect(cancelRequested, isTrue);
    // 结束之后同一个 id 已经不在册，取消返回 false。
    expect(session.cancelTransfer('up_cancel'), isFalse);
  });

  test('断开后状态回到 disconnected，且不再广播', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);
    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't1',
      token: 'tok',
    );
    final session = ChatSession(auth: _MemoryAuth(credentials));
    addTearDown(session.dispose);

    await session.connect();
    await _until(() => session.isConnected);
    await session.disconnect();
    expect(session.state, ChatConnectionState.disconnected);
  });

  test('等一步结果：超时返回 null，不在 onTimeout 上抛类型错误', () async {
    final session = ChatSession(auth: _MemoryAuth(null));
    addTearDown(session.dispose);

    final result = await session.waitForAgentStepResult(
      'stp_timeout',
      timeout: const Duration(milliseconds: 10),
    );
    expect(result, isNull);
  });

  test('等一步结果：同一步骤的第二个等待者加入后超时也返回 null', () async {
    final session = ChatSession(auth: _MemoryAuth(null));
    addTearDown(session.dispose);

    final first = session.waitForAgentStepResult(
      'stp_join',
      timeout: const Duration(milliseconds: 60),
    );
    final second = session.waitForAgentStepResult(
      'stp_join',
      timeout: const Duration(milliseconds: 10),
    );
    expect(
      await Future.wait<RemoteBotAgentStepResult?>([first, second]),
      everyElement(isNull),
    );
  });

  test('等一步结果：受理态继续等，结束态回包唤醒等待者', () async {
    final bridge = ChatSocketBridge();
    final session = ChatSession(
      transport: bridge,
      credentials: const ChatCredentials(
        serverUrl: 'wss://example.invalid/ws',
        terminalId: 't1',
        token: 'tok',
        displayName: '阿豆',
      ),
    );
    addTearDown(() async {
      session.dispose();
      await bridge.close();
    });
    await session.connect();
    bridge.bindSender((_) {});
    bridge.markOpen();
    bridge.addFrame(
      jsonEncode(<String, dynamic>{
        'type': 'ready',
        'self': <String, dynamic>{'id': 't1', 'name': '阿豆', 'avatar': ''},
        'members': <dynamic>[],
        'history': <dynamic>[],
        'bots': <dynamic>[],
        'devices': <dynamic>[],
        'topics': <dynamic>[],
        'readCursors': <dynamic>[],
      }),
    );
    await _until(() => session.isConnected);

    final pending = session.waitForAgentStepResult(
      'stp_ok',
      timeout: const Duration(seconds: 5),
    );
    bridge.addFrame(
      jsonEncode(<String, dynamic>{
        'type': 'bot_agent_step_result',
        'stepId': 'stp_ok',
        'status': 'dispatched',
      }),
    );
    bridge.addFrame(
      jsonEncode(<String, dynamic>{
        'type': 'bot_agent_step_result',
        'stepId': 'stp_ok',
        'status': 'success',
        'output': '{"ok":true}',
      }),
    );
    final result = await pending;
    expect(result, isNotNull);
    expect(result!.isSuccess, isTrue);
    expect(result.output, '{"ok":true}');
  });

  test('局域网直连结果帧经 injectFrame 能收敛等待者', () async {
    final bridge = ChatSocketBridge();
    final session = ChatSession(
      transport: bridge,
      credentials: const ChatCredentials(
        serverUrl: 'wss://example.invalid/ws',
        terminalId: 't1',
        token: 'tok',
        displayName: '阿豆',
      ),
    );
    addTearDown(() async {
      session.dispose();
      await bridge.close();
    });
    await session.connect();
    bridge.bindSender((_) {});
    bridge.markOpen();

    final pending = session.waitForAgentStepResult(
      'stp_lan',
      timeout: const Duration(seconds: 5),
    );
    // LAN 通道收到 daemon 直回的终态帧，走 injectFrame 喂进同一条语义管线。
    session.injectFrame(<String, dynamic>{
      'type': 'bot_agent_step_result',
      'stepId': 'stp_lan',
      'taskId': 'tsk_x',
      'status': 'success',
      'output': 'lan-ok',
      'truncated': false,
    });
    final result = await pending;
    expect(result, isNotNull);
    expect(result!.isSuccess, isTrue);
    expect(result.output, 'lan-ok');
    expect(result.stepId, 'stp_lan');
  });

  test('等一步结果：连接断开时立即收敛为 failed，不挂到超时', () async {
    final bridge = ChatSocketBridge();
    final session = ChatSession(
      transport: bridge,
      credentials: const ChatCredentials(
        serverUrl: 'wss://example.invalid/ws',
        terminalId: 't1',
        token: 'tok',
        displayName: '阿豆',
      ),
    );
    bridge.onClosed = () => session.handleTransportClosed();
    addTearDown(() async {
      session.dispose();
      await bridge.close();
    });
    await session.connect();
    bridge.bindSender((_) {});
    bridge.markOpen();
    bridge.addFrame(
      jsonEncode(<String, dynamic>{
        'type': 'ready',
        'self': <String, dynamic>{'id': 't1', 'name': '阿豆', 'avatar': ''},
        'members': <dynamic>[],
        'history': <dynamic>[],
        'bots': <dynamic>[],
        'devices': <dynamic>[],
        'topics': <dynamic>[],
        'readCursors': <dynamic>[],
      }),
    );
    await _until(() => session.isConnected);

    final pending = session.waitForAgentStepResult(
      'stp_drop',
      timeout: const Duration(minutes: 1),
    );
    bridge.markClosed();
    final result = await pending;
    expect(result, isNotNull);
    expect(result!.status, 'failed');
    expect(result.error, contains('连接已断开'));
  });

  test('读取任务输出：超时返回空串并清理等待者，不永久挂起', () async {
    final bridge = ChatSocketBridge();
    final sent = <Map<String, dynamic>>[];
    final session = ChatSession(
      transport: bridge,
      credentials: const ChatCredentials(
        serverUrl: 'wss://example.invalid/ws',
        terminalId: 't1',
        token: 'tok',
        displayName: '阿豆',
      ),
    );
    addTearDown(() async {
      session.dispose();
      await bridge.close();
    });
    await session.connect();
    bridge.bindSender(sent.add);
    bridge.markOpen();
    bridge.addFrame(
      jsonEncode(<String, dynamic>{
        'type': 'ready',
        'self': <String, dynamic>{'id': 't1', 'name': '阿豆', 'avatar': ''},
        'members': <dynamic>[],
        'history': <dynamic>[],
        'bots': <dynamic>[],
        'devices': <dynamic>[],
        'topics': <dynamic>[],
        'readCursors': <dynamic>[],
      }),
    );
    await _until(() => session.isConnected);

    final first = await session.readTaskOutput(
      'tsk_x',
      timeout: const Duration(milliseconds: 20),
    );
    expect(first, '');
    final second = await session.readTaskOutput(
      'tsk_x',
      timeout: const Duration(milliseconds: 20),
    );
    expect(second, '');
    expect(sent.where((frame) => frame['type'] == 'task_output'), hasLength(2));
  });

  test('primary.state 更新主终端模式并可回应 primary.follow', () async {
    final bridge = ChatSocketBridge();
    final sent = <Map<String, dynamic>>[];
    final states = <ChatPrimaryState>[];
    final session = ChatSession(
      transport: bridge,
      credentials: const ChatCredentials(
        serverUrl: 'wss://example.invalid/ws',
        terminalId: 'win_term',
        token: 'tok',
        displayName: '桌面主',
      ),
    );
    session.onPrimaryStateChanged = states.add;
    addTearDown(() async {
      session.dispose();
      await bridge.close();
    });
    await session.connect();
    bridge.bindSender(sent.add);
    bridge.markOpen();
    bridge.addFrame(
      jsonEncode(<String, dynamic>{
        'type': 'ready',
        'self': <String, dynamic>{
          'id': 'win_term',
          'name': '桌面主',
          'avatar': '',
        },
        'members': <dynamic>[],
        'history': <dynamic>[],
        'bots': <dynamic>[],
        'devices': <dynamic>[],
        'topics': <dynamic>[],
        'readCursors': <dynamic>[],
      }),
    );
    await _until(() => session.isConnected);

    bridge.addFrame(
      jsonEncode(<String, dynamic>{
        'type': 'primary.state',
        'selfKind': 'desktop',
        'selfTerminalId': 'win_term',
        'controllerKind': 'mobile',
        'controllerTerminalId': 'harmony_term',
        'mobileOnline': true,
        'mode': 'primary',
        'prompt': true,
        'followState': 'requested',
        'epoch': 3,
        'reason': 'mobile_online',
      }),
    );
    await _until(() => states.isNotEmpty);
    expect(session.primaryState.isDesktopPrimary, isTrue);
    expect(session.primaryState.wantsFollowPrompt, isTrue);
    expect(session.primaryState.controllerKind, 'mobile');
    expect(session.primaryState.mode, 'primary');

    session.respondPrimaryFollow(accepted: true);
    await _until(() => sent.any((frame) => frame['type'] == 'primary.follow'));
    final reply = sent.lastWhere((frame) => frame['type'] == 'primary.follow');
    expect(reply['accepted'], isTrue);

    bridge.addFrame(
      jsonEncode(<String, dynamic>{
        'type': 'primary.state',
        'selfKind': 'desktop',
        'selfTerminalId': 'win_term',
        'controllerKind': 'mobile',
        'controllerTerminalId': 'harmony_term',
        'mobileOnline': true,
        'mode': 'satellite',
        'prompt': false,
        'followState': 'satellite',
        'epoch': 3,
        'reason': 'accepted',
      }),
    );
    await _until(() => session.primaryState.isSatelliteMode);
    expect(session.primaryState.wantsFollowPrompt, isFalse);
  });

  test('ready 补发断线期间已出结果的确认，按 confirmId 回调', () async {
    final bridge = ChatSocketBridge();
    final session = ChatSession(
      transport: bridge,
      credentials: const ChatCredentials(
        serverUrl: 'wss://example.invalid/ws',
        terminalId: 'agent_1',
        token: 'tok',
        displayName: '分身',
      ),
    );
    addTearDown(() async {
      session.dispose();
      await bridge.close();
    });
    final results = <(String, bool, String)>[];
    session.onBotConfirmResult = (id, approved, responder) {
      results.add((id, approved, responder));
    };
    await session.connect();
    bridge.bindSender((_) {});
    bridge.markOpen();
    bridge.addFrame(
      jsonEncode(<String, dynamic>{
        'type': 'ready',
        'self': <String, dynamic>{'id': 'agent_1', 'name': '分身', 'avatar': ''},
        'members': <dynamic>[],
        'history': <dynamic>[],
        'bots': <dynamic>[],
        'devices': <dynamic>[],
        'topics': <dynamic>[],
        'readCursors': <dynamic>[],
        'pendingConfirmResults': <dynamic>[
          <String, dynamic>{
            'confirmId': 'cf_1',
            'approved': true,
            'responderName': '桌面主',
          },
          <String, dynamic>{
            'confirmId': 'cf_2',
            'approved': false,
            'responderName': '',
          },
        ],
      }),
    );
    await _until(() => session.isConnected);
    expect(results, <(String, bool, String)>[
      ('cf_1', true, '桌面主'),
      ('cf_2', false, ''),
    ]);
  });

  test('ready 补发待确认权限请求，表态更新后从待确认列表移除', () async {
    final bridge = ChatSocketBridge();
    final session = ChatSession(
      transport: bridge,
      credentials: const ChatCredentials(
        serverUrl: 'wss://example.invalid/ws',
        terminalId: 'win_term',
        token: 'tok',
        displayName: '桌面主',
      ),
    );
    addTearDown(() async {
      session.dispose();
      await bridge.close();
    });
    final pushed = <List<ChatMessage>>[];
    session.onPendingConfirms = pushed.add;
    await session.connect();
    bridge.bindSender((_) {});
    bridge.markOpen();

    Map<String, dynamic> confirmMessage(
      String id, {
      String status = 'pending',
    }) {
      return <String, dynamic>{
        'id': id,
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
        'seq': 1,
        'confirm': <String, dynamic>{
          'status': status,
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
      };
    }

    bridge.addFrame(
      jsonEncode(<String, dynamic>{
        'type': 'ready',
        'self': <String, dynamic>{
          'id': 'win_term',
          'name': '桌面主',
          'avatar': '',
        },
        'members': <dynamic>[],
        'history': <dynamic>[],
        'bots': <dynamic>[],
        'devices': <dynamic>[],
        'topics': <dynamic>[],
        'readCursors': <dynamic>[],
        'pendingConfirms': <dynamic>[confirmMessage('cf_1')],
      }),
    );
    await _until(() => session.isConnected);
    expect(session.pendingConfirms.map((item) => item.id), ['cf_1']);
    expect(pushed, hasLength(1));
    expect(pushed.single.single.confirm?.isApproval, isTrue);

    // 其它终端批准后，服务端广播 message_update：待确认列表清空。
    bridge.addFrame(
      jsonEncode(<String, dynamic>{
        'type': 'message_update',
        'message': confirmMessage('cf_1', status: 'approved'),
      }),
    );
    await _until(() => session.pendingConfirms.isEmpty);

    // 在线期间新到的确认卡同样进入待确认列表。
    bridge.addFrame(
      jsonEncode(<String, dynamic>{
        'type': 'message',
        'message': confirmMessage('cf_2'),
      }),
    );
    await _until(
      () => session.pendingConfirms.any((item) => item.id == 'cf_2'),
    );
  });

  test('ready 带 primaryState，旧 revision 帧不会把模式切回去', () async {
    final bridge = ChatSocketBridge();
    final states = <ChatPrimaryState>[];
    final session = ChatSession(
      transport: bridge,
      credentials: const ChatCredentials(
        serverUrl: 'wss://example.invalid/ws',
        terminalId: 'win_term',
        token: 'tok',
        displayName: '桌面主',
      ),
    );
    session.onPrimaryStateChanged = states.add;
    addTearDown(() async {
      session.dispose();
      await bridge.close();
    });
    await session.connect();
    bridge.bindSender((_) {});
    bridge.markOpen();
    bridge.addFrame(
      jsonEncode(<String, dynamic>{
        'type': 'ready',
        'self': <String, dynamic>{
          'id': 'win_term',
          'name': '桌面主',
          'avatar': '',
        },
        'members': <dynamic>[],
        'history': <dynamic>[],
        'bots': <dynamic>[],
        'devices': <dynamic>[],
        'topics': <dynamic>[],
        'readCursors': <dynamic>[],
        'primaryState': <String, dynamic>{
          'selfKind': 'desktop',
          'selfTerminalId': 'win_term',
          'controllerKind': 'mobile',
          'controllerTerminalId': 'harmony_term',
          'mobileOnline': true,
          'mode': 'satellite',
          'prompt': false,
          'followState': 'satellite',
          'revision': 5,
          'epoch': 3,
          'reason': 'primary_login',
        },
      }),
    );
    await _until(() => session.isConnected);
    expect(session.primaryState.isSatelliteMode, isTrue);
    expect(session.primaryState.revision, 5);
    expect(states.last.revision, 5);

    // 并发发送时旧帧可能晚到：revision 更小的 primary.state 必须丢弃。
    bridge.addFrame(
      jsonEncode(<String, dynamic>{
        'type': 'primary.state',
        'selfKind': 'desktop',
        'selfTerminalId': 'win_term',
        'mobileOnline': true,
        'mode': 'primary',
        'prompt': false,
        'followState': '',
        'revision': 4,
        'epoch': 3,
        'reason': 'stale',
      }),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(session.primaryState.isSatelliteMode, isTrue);
    expect(states, hasLength(1));

    bridge.addFrame(
      jsonEncode(<String, dynamic>{
        'type': 'primary.state',
        'selfKind': 'desktop',
        'selfTerminalId': 'win_term',
        'mobileOnline': true,
        'mode': 'primary',
        'prompt': false,
        'followState': '',
        'revision': 6,
        'epoch': 3,
        'reason': 'accepted',
      }),
    );
    await _until(() => !session.primaryState.isSatelliteMode);
    expect(session.primaryState.revision, 6);
    expect(states.last.revision, 6);
  });

  test('进度帧投影成聊天消息：同一任务就地更新，终态保留为卡片', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't1',
      token: 'tok',
      displayName: '阿豆',
    );
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      credentials: credentials,
      role: 'chat',
    );
    addTearDown(session.dispose);

    await session.connect();
    await _until(() => session.isConnected);

    server.pushBotTaskProgress(
      taskId: 'tsk_progress_1',
      botId: 'bot1',
      actionId: 'device.info',
      status: 'running',
      note: '开始读取',
    );
    await _until(
      () => session.messages.any((item) => item.id == 'prog_tsk_progress_1'),
    );
    final first = session.messages.firstWhere(
      (item) => item.id == 'prog_tsk_progress_1',
    );
    expect(first.body, isA<ChatProgressBody>());
    final firstBody = first.body as ChatProgressBody;
    expect(firstBody.label, contains('device.info'));
    expect(firstBody.note, '开始读取');
    expect(firstBody.isTerminal, isFalse);

    server.pushBotTaskProgress(
      taskId: 'tsk_progress_1',
      botId: 'bot1',
      actionId: 'device.info',
      status: 'progress',
      note: '读取中 50%',
    );
    await _until(() {
      final item = session.messages.firstWhere(
        (message) => message.id == 'prog_tsk_progress_1',
      );
      return (item.body as ChatProgressBody).note == '读取中 50%';
    });
    final updated = session.messages.firstWhere(
      (item) => item.id == 'prog_tsk_progress_1',
    );
    expect(
      session.messages.where((item) => item.id == 'prog_tsk_progress_1'),
      hasLength(1),
    );
    expect(updated.createdAt, first.createdAt);

    server.pushBotTaskProgress(
      taskId: 'tsk_progress_1',
      botId: 'bot1',
      actionId: 'device.info',
      status: 'success',
      note: '读取完成',
    );
    await _until(() {
      final item = session.messages.firstWhere(
        (message) => message.id == 'prog_tsk_progress_1',
      );
      return (item.body as ChatProgressBody).isTerminal;
    });
    expect(
      session.messages.where((item) => item.id == 'prog_tsk_progress_1'),
      hasLength(1),
    );
  });

  test('进度帧按 seq 丢弃乱序，phase 随帧进入进度卡（§6.2）', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't1',
      token: 'tok',
      displayName: '阿豆',
    );
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      credentials: credentials,
      role: 'chat',
    );
    addTearDown(session.dispose);

    await session.connect();
    await _until(() => session.isConnected);

    ChatProgressBody body(String taskId) =>
        session.messages.firstWhere((item) => item.id == 'prog_$taskId').body
            as ChatProgressBody;

    server.pushBotTaskProgress(
      taskId: 'tsk_seq_1',
      botId: 'bot1',
      status: 'progress',
      note: '思考中',
      phase: 'thinking',
      seq: 3,
    );
    await _until(
      () =>
          session.messages.any((item) => item.id == 'prog_tsk_seq_1') &&
          body('tsk_seq_1').phase == 'thinking',
    );
    expect(body('tsk_seq_1').isCancelable, isTrue);

    server.pushBotTaskProgress(
      taskId: 'tsk_seq_1',
      botId: 'bot1',
      status: 'progress',
      note: '过期帧',
      phase: 'working',
      seq: 2,
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(body('tsk_seq_1').phase, 'thinking');
    expect(body('tsk_seq_1').note, '思考中');

    server.pushBotTaskProgress(
      taskId: 'tsk_seq_1',
      botId: 'bot1',
      status: 'success',
      note: '完成',
      phase: 'done',
      seq: 4,
    );
    await _until(() => body('tsk_seq_1').isTerminal);
    expect(body('tsk_seq_1').isCancelable, isFalse);
  });

  test('服务端终态 message_update 替换本地进度卡并同步主题时间线', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't1',
      token: 'tok',
      displayName: '阿豆',
    );
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      credentials: credentials,
      role: 'chat',
    );
    addTearDown(session.dispose);

    await session.connect();
    await _until(() => session.isConnected);
    server.pushTopics(<Map<String, dynamic>>[
      <String, dynamic>{'id': 'tp_1', 'name': '测试主题', 'status': 'open'},
    ]);
    await _until(() => session.topics.any((topic) => topic.id == 'tp_1'));
    session.selectTopic('tp_1');

    server.pushBotTaskProgress(
      taskId: 'tsk_update_1',
      botId: 'bot1',
      actionId: 'device.info',
      status: 'running',
      note: '开始',
    );
    await _until(
      () => session.messages.any((item) => item.id == 'prog_tsk_update_1'),
    );

    server.pushMessageUpdate(<String, dynamic>{
      'id': 'prog_tsk_update_1',
      'room': credentials.room,
      'from': <String, dynamic>{
        'id': 'bot1',
        'name': 'mac mini',
        'avatar': '',
        'isBot': true,
      },
      'kind': 'bot',
      'text': 'mac mini · device.info：执行失败 · 设备掉线',
      'progress': <String, dynamic>{
        'taskId': 'tsk_update_1',
        'botId': 'bot1',
        'actionId': 'device.info',
        'label': 'mac mini · device.info',
        'status': 'failed',
        'note': '设备掉线',
        'at': 1_700_000_000_000,
      },
      'topicId': 'tp_1',
      'createdAt': 1_700_000_000_000,
    });
    await _until(() {
      final item = session.messages.firstWhere(
        (message) => message.id == 'prog_tsk_update_1',
      );
      return (item.body as ChatProgressBody).status == 'failed';
    });

    expect(
      session.messages.where((item) => item.id == 'prog_tsk_update_1'),
      hasLength(1),
    );
    final inTopic = session.topicMessages.where(
      (item) => item.id == 'prog_tsk_update_1',
    );
    expect(inTopic, hasLength(1));
    expect((inTopic.first.body as ChatProgressBody).status, 'failed');
  });

  test('已收敛的终态卡不被迟到过程帧打回 running', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);

    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't1',
      token: 'tok',
      displayName: '阿豆',
    );
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      credentials: credentials,
      role: 'chat',
    );
    addTearDown(session.dispose);

    await session.connect();
    await _until(() => session.isConnected);

    server.pushBotTaskProgress(
      taskId: 'tsk_late_1',
      botId: 'bot1',
      status: 'failed',
      note: '设备掉线',
    );
    await _until(
      () => session.messages.any(
        (message) =>
            message.id == 'prog_tsk_late_1' &&
            (message.body as ChatProgressBody).isTerminal,
      ),
    );

    server.pushBotTaskProgress(
      taskId: 'tsk_late_1',
      botId: 'bot1',
      status: 'running',
      note: '迟到的过程帧',
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final item = session.messages.firstWhere(
      (message) => message.id == 'prog_tsk_late_1',
    );
    final body = item.body as ChatProgressBody;
    expect(body.status, 'failed');
    expect(body.note, '设备掉线');
  });
  test('disconnect 后立刻 connect 仍能重新连上（复用同一 ChatConnection）', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);
    final session = ChatSession(
      auth: _MemoryAuth(
        ChatCredentials(serverUrl: server.url, terminalId: 't1', token: 'tok'),
      ),
    );
    addTearDown(session.dispose);

    await session.connect();
    await _until(() => session.isConnected);
    expect(server.authFrames, hasLength(1));

    await session.disconnect();
    expect(session.state, ChatConnectionState.disconnected);

    await session.connect();
    await _until(() => session.isConnected);
    expect(server.authFrames, hasLength(2));
  });

  test('分身应用任务进度按 bot+app 绑定，可由服务端查询恢复且终态不被迟到帧打回', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);
    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't1',
      token: 'tok',
      displayName: '阿璇',
    );
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      credentials: credentials,
      role: 'chat',
    );
    addTearDown(session.dispose);
    await session.connect();
    await _until(() => session.isConnected);

    final now = DateTime.now().millisecondsSinceEpoch;
    server.botTaskListTasks = <Map<String, dynamic>>[
      <String, dynamic>{
        'taskId': 'tsk_app_1',
        'botId': 'bot1',
        'actionId': 'app.install',
        'app': 'git',
        'status': 'running',
        'note': '下载 5/10 MB (50%)',
        'at': now,
      },
      <String, dynamic>{
        'taskId': 'tsk_other',
        'botId': 'bot1',
        'actionId': 'app.install',
        'app': 'deskflow',
        'status': 'failed',
        'note': '下载失败',
        'at': now - 1000,
      },
    ];

    await session.refreshAppManageTasks(botId: 'bot1');
    expect(server.botTaskQueryFrames.single['botId'], 'bot1');
    final git = session.appTaskProgress(botId: 'bot1', appId: 'git');
    expect(git, isNotNull);
    expect(git!.note, '下载 5/10 MB (50%)');
    expect(git.isTerminal, isFalse);
    expect(
      session.appTaskProgress(botId: 'bot1', appId: 'deskflow')?.note,
      '下载失败',
    );
    expect(session.appTaskProgress(botId: 'bot1', appId: 'vscode'), isNull);

    server.pushBotTaskProgress(
      taskId: 'tsk_app_1',
      botId: 'bot1',
      actionId: 'app.install',
      app: 'git',
      status: 'success',
      note: '安装完成',
    );
    await _until(
      () =>
          session.appTaskProgress(botId: 'bot1', appId: 'git')?.isTerminal ==
          true,
    );
    expect(session.appTaskProgress(botId: 'bot1', appId: 'git')?.note, '安装完成');

    server.pushBotTaskProgress(
      taskId: 'tsk_app_1',
      botId: 'bot1',
      actionId: 'app.install',
      app: 'git',
      status: 'running',
      note: '迟到的过程帧',
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final settled = session.appTaskProgress(botId: 'bot1', appId: 'git');
    expect(settled?.status, 'success');
    expect(settled?.note, '安装完成');
  });

  test('运行事件累积成进度卡时间线（增量 + 恢复列表）', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);
    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't1',
      token: 'tok',
      displayName: '阿豆',
    );
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      credentials: credentials,
      role: 'chat',
    );
    addTearDown(session.dispose);
    await session.connect();
    await _until(() => session.isConnected);

    server.pushBotTaskProgress(
      taskId: 'tsk_events_1',
      botId: 'bot1',
      status: 'progress',
      phase: 'tool_call',
      seq: 1,
      event: <String, dynamic>{
        'seq': 1,
        'kind': 'tool_call',
        'phase': 'tool_call',
        'tool': 'Read',
        'summary': 'Read',
      },
    );
    server.pushBotTaskProgress(
      taskId: 'tsk_events_1',
      botId: 'bot1',
      status: 'progress',
      phase: 'working',
      seq: 2,
      event: <String, dynamic>{
        'seq': 2,
        'kind': 'assistant_text',
        'phase': 'working',
        'text': '正在读取需求',
      },
    );
    await _until(() {
      final item = session.messages.where((m) => m.id == 'prog_tsk_events_1');
      return item.isNotEmpty &&
          (item.first.body as ChatProgressBody).events.length == 2;
    });
    final body =
        session.messages.firstWhere((m) => m.id == 'prog_tsk_events_1').body
            as ChatProgressBody;
    expect(body.events.map((e) => e.seq).toList(), <int>[1, 2]);
    expect(body.events.first.tool, 'Read');
    expect(body.events.last.text, '正在读取需求');
  });

  test('产物事件累积到进度卡并可去重', () async {
    final server = await FakeChatServer.start();
    addTearDown(server.close);
    final credentials = ChatCredentials(
      serverUrl: server.url,
      terminalId: 't1',
      token: 'tok',
      displayName: '阿豆',
    );
    final session = ChatSession(
      auth: _MemoryAuth(credentials),
      credentials: credentials,
      role: 'chat',
    );
    addTearDown(session.dispose);
    await session.connect();
    await _until(() => session.isConnected);

    final artifact = <String, dynamic>{
      'id': 'art_1',
      'name': 'report.pdf',
      'size': 123,
      'contentType': 'application/pdf',
      'url': '/files/u/r/art_1',
    };
    server.pushBotTaskProgress(
      taskId: 'tsk_art_1',
      botId: 'bot1',
      status: 'progress',
      phase: 'working',
      seq: 1,
      artifact: artifact,
    );
    server.pushBotTaskProgress(
      taskId: 'tsk_art_1',
      botId: 'bot1',
      status: 'progress',
      phase: 'working',
      seq: 2,
      artifact: artifact,
    );
    await _until(() {
      final items = session.messages.where((m) => m.id == 'prog_tsk_art_1');
      return items.isNotEmpty &&
          (items.first.body as ChatProgressBody).artifacts.length == 1;
    });
    final body =
        session.messages.firstWhere((m) => m.id == 'prog_tsk_art_1').body
            as ChatProgressBody;
    expect(body.artifacts.single.name, 'report.pdf');
    expect(body.artifacts.single.url, '/files/u/r/art_1');
  });
}

class _MemoryAuth implements ChatAuthProvider {
  _MemoryAuth(this.credentials);

  final ChatCredentials? credentials;

  @override
  Future<ChatCredentials?> load() async => credentials;
}

class _MemorySettings implements ChatSettingsSink {
  final List<ChatCredentials> synced = <ChatCredentials>[];
  bool? readReceipts;
  bool? consent;
  bool? context;

  @override
  void syncCredentials(ChatCredentials credentials) => synced.add(credentials);

  @override
  void setReadReceiptsEnabled(bool enabled) => readReceipts = enabled;

  @override
  void setBotConsentAccepted(bool accepted) => consent = accepted;

  @override
  void setBotContextEnabled(bool enabled) => context = enabled;
}

class _MemoryTaskSink implements ChatTaskSink {
  final List<Map<String, Object?>> begun = <Map<String, Object?>>[];
  final List<Object> handles = <Object>[];

  @override
  Object? beginDispatch({
    required String clientTaskId,
    required String label,
    required String detail,
    String? initiatorId,
    String? initiatorName,
    String? targetTerminalId,
    String? targetName,
    String? appId,
  }) {
    begun.add(<String, Object?>{
      'clientTaskId': clientTaskId,
      'label': label,
      'detail': detail,
      'initiatorId': initiatorId,
      'targetTerminalId': targetTerminalId,
      'targetName': targetName,
      'appId': appId,
    });
    final handle = Object();
    handles.add(handle);
    return handle;
  }

  @override
  void attachServerTaskId(Object handle, String serverTaskId) {}

  @override
  void attachTopic(Object handle, String topicId, String topicName) {}

  @override
  void setResultPreview(Object handle, String preview) {}

  @override
  void completeSuccess(Object handle, String detail) {}

  @override
  void completeCancelled(Object handle, String detail) {}

  @override
  void completeFailed(Object handle, String detail) {}
}

class _RecordingLogger implements ChatLogger {
  final List<String> warnings = <String>[];

  @override
  void debug(String tag, String message) {}

  @override
  void info(String tag, String message) {}

  @override
  void warn(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    warnings.add('$tag: $message');
  }

  @override
  void error(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    warnings.add('$tag: $message');
  }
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

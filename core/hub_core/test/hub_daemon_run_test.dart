// JSON 响应断言按动态 Map 取值，测试文件统一豁免 dynamic 调用提示。
// ignore_for_file: avoid_dynamic_calls

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

Future<void> _waitUntil(
  FutureOr<bool> Function() condition, {
  Duration timeout = const Duration(seconds: 5),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待超时：${reason ?? '条件未满足'}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

class _MemoryLinkChannel implements HubLinkChannel {
  final StreamController<Map<String, dynamic>> _incomingController =
      StreamController<Map<String, dynamic>>.broadcast();
  final List<Map<String, dynamic>> sent = <Map<String, dynamic>>[];
  _MemoryLinkChannel? peer;
  bool closed = false;

  @override
  Stream<Map<String, dynamic>> get incoming => _incomingController.stream;

  Future<void> deliver(Map<String, dynamic> frame) async {
    if (closed || _incomingController.isClosed) {
      return;
    }
    _incomingController.add(Map<String, dynamic>.from(frame));
  }

  @override
  Future<void> send(Map<String, dynamic> frame) async {
    if (closed) {
      return;
    }
    sent.add(Map<String, dynamic>.from(frame));
    await peer?.deliver(frame);
  }

  @override
  Future<void> close() async {
    if (closed) {
      return;
    }
    closed = true;
    if (!_incomingController.isClosed) {
      await _incomingController.close();
    }
  }
}

class _PeerHarness {
  _PeerHarness({
    required this.hubSession,
    required this.peerSession,
    required this.peerFrames,
    required this.subscription,
  });

  final HubLinkSession hubSession;
  final HubLinkSession peerSession;
  final List<Map<String, dynamic>> peerFrames;
  final StreamSubscription<Map<String, dynamic>> subscription;
  bool closed = false;

  Future<void> close() async {
    if (closed) {
      return;
    }
    closed = true;
    await subscription.cancel();
    await hubSession.close();
    await peerSession.close();
  }
}

Future<_PeerHarness> _pairAndAttachPeer({
  required HubDaemon daemon,
  required HubControlClient client,
  required String peerId,
  required DateTime now,
}) async {
  final hubKeys = await HubIdentityKeys.generate();
  final peerKeys = await HubIdentityKeys.generate();
  await client.invoke(
    'hub.peers.pair',
    args: <String, dynamic>{
      'peerId': peerId,
      'kind': 'satellite',
      'name': '书房分身',
      'platform': 'linux',
      'publicKey': peerKeys.signingPublicKeyBase64,
      'keyId': peerKeys.keyId,
      'profile': <String, dynamic>{'version': '0.1.0'},
    },
  );
  final hubChannel = _MemoryLinkChannel();
  final peerChannel = _MemoryLinkChannel();
  hubChannel.peer = peerChannel;
  peerChannel.peer = hubChannel;
  final hubId = daemon.identity!.hubId;
  final hubSession = HubLinkSession.forHub(
    channel: hubChannel,
    identity: hubKeys,
    hubId: hubId,
    peer: HubTrustedPeer(
      peerId: peerId,
      kind: 'satellite',
      name: '书房分身',
      platform: 'linux',
      publicKey: peerKeys.signingPublicKeyBase64,
      keyId: peerKeys.keyId,
      profile: const <String, dynamic>{},
      pairedAtMs: 1,
    ),
    transport: HubLinkTransport.lan,
    clock: () => now,
    random: Random(1),
  );
  final peerSession = HubLinkSession.forPeer(
    channel: peerChannel,
    identity: peerKeys,
    hubId: hubId,
    hubPublicKey: hubKeys.signingPublicKeyBase64,
    deviceId: peerId,
    transport: HubLinkTransport.lan,
    clock: () => now,
    random: Random(2),
  );
  final peerFrames = <Map<String, dynamic>>[];
  final subscription = peerSession.frames.listen(peerFrames.add);
  await peerSession.start();
  await hubSession.start();
  expect(await hubSession.ready.timeout(const Duration(seconds: 5)), isTrue);
  expect(await peerSession.ready.timeout(const Duration(seconds: 5)), isTrue);
  expect(await daemon.attachLink(peerId, hubSession), isTrue);
  return _PeerHarness(
    hubSession: hubSession,
    peerSession: peerSession,
    peerFrames: peerFrames,
    subscription: subscription,
  );
}

Map<String, dynamic> _openCodeAppInvokeSpec({
  String status = 'ready',
  bool remoteSession = true,
  bool sessionResume = true,
  bool projectDirectory = true,
  bool instructionRequired = true,
}) {
  final runParameters = <String, dynamic>{
    'type': 'object',
    'properties': <String, dynamic>{
      'instruction': <String, dynamic>{'type': 'string'},
      'model': <String, dynamic>{'type': 'string'},
    },
    'required': instructionRequired ? <String>['instruction'] : <String>[],
  };
  return <String, dynamic>{
    'id': 'app.invoke',
    'description': '调用应用',
    'write': true,
    'risk': 'standard',
    'parameters': <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'app': <String, dynamic>{'type': 'string'},
        'action': <String, dynamic>{'type': 'string'},
        'args': <String, dynamic>{'type': 'object'},
      },
      'required': <String>['app', 'action'],
    },
    'platforms': <String>['linux', 'macos', 'windows'],
    'apps': <Map<String, dynamic>>[
      <String, dynamic>{
        'appId': 'opencode',
        'name': 'OpenCode',
        'kind': 'smart',
        'status': status,
        if (status != 'ready') 'detail': 'probeMissed',
        'actions': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'opencode.run',
            'description': '执行 OpenCode 任务',
            'parameters': runParameters,
            if (remoteSession) 'remoteSession': true,
            if (sessionResume) 'sessionResume': true,
            if (projectDirectory) 'projectDirectory': true,
          },
        ],
      },
    ],
  };
}

void main() {
  late Directory temp;
  late HubPaths paths;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_daemon_run_');
    paths = HubPaths(temp.path);
  });

  tearDown(() {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test(
    'remote_agent 会话续接：sessionId 持久化到 topic / topic_app_sessions，轮次互斥与重启保留',
    () async {
      final now = 1700000000000;
      DateTime clock() => DateTime.fromMillisecondsSinceEpoch(now);
      final daemon1 = HubDaemon(
        paths: paths,
        enableChat: true,
        taskSweepInterval: null,
        clock: clock,
      );
      await daemon1.start(primaryTerminalId: 'term_primary');
      final client1 = HubControlClient(paths);
      final harness = await _pairAndAttachPeer(
        daemon: daemon1,
        client: client1,
        peerId: 'dev_1',
        now: clock(),
      );
      addTearDown(() async {
        await harness.close();
        client1.close();
        await daemon1.stop();
      });
      await client1.invoke(
        'hub.device.upsert',
        args: <String, dynamic>{
          'botId': 'bot_dev',
          'terminalId': 'dev_1',
          'name': '书房分身',
          'capabilities': <String>['app.invoke', 'diary.list'],
          'writeCapabilities': <String>[],
          'capabilitySpecs': <Map<String, dynamic>>[_openCodeAppInvokeSpec()],
          'approvalMode': 'trust',
        },
      );
      final events = <Map<String, dynamic>>[];
      final eventSub = daemon1.eventBus!.stream.listen(events.add);
      addTearDown(eventSub.cancel);

      final created = await client1.invoke(
        'chat.topic.create',
        args: <String, dynamic>{
          'name': '分身会话',
          'kind': 'complex',
          'dialogMode': 'remote_agent',
          'appId': 'opencode',
          'actionId': 'opencode.run',
          'projectId': 'proj_1',
          'scopeType': 'workspace',
          'scopeId': 'ws_1',
          'participants': <String>['dev_1'],
        },
      );
      final topicId = created['topic']['id'] as String;
      await client1.invoke(
        'chat.message.send',
        args: <String, dynamic>{
          'id': 'msg_turn_1',
          'topicId': topicId,
          'text': '第一轮',
          'senderId': 'ui:1',
          'attachments': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'f1',
              'name': 'a.md',
              'size': 5,
              'contentType': 'text/markdown',
              'url': 'hub://attachment/f1',
              'secret': 'drop-me',
            },
            <String, dynamic>{
              'id': 'bad',
              'name': 'b.txt',
              'url': '/files/u/r/bad',
            },
          ],
        },
      );
      await _waitUntil(
        () => harness.peerFrames.isNotEmpty,
        reason: '第一轮任务派发到 peer',
      );
      final firstFrame = harness.peerFrames.first;
      expect(firstFrame['type'], 'bot_task');
      expect(firstFrame['topicId'], topicId);
      expect(firstFrame['sessionId'], isNull);
      expect(firstFrame['projectId'], 'proj_1');
      expect(firstFrame['scopeType'], 'workspace');
      expect(firstFrame['scopeId'], 'ws_1');
      final attachments = (firstFrame['attachments'] as List<dynamic>)
          .cast<Map<dynamic, dynamic>>();
      expect(attachments, hasLength(1));
      expect(attachments.single['id'], 'f1');
      expect(attachments.single.containsKey('secret'), isFalse);

      await harness.peerSession.send(<String, dynamic>{
        'type': 'bot_task_result',
        'taskId': firstFrame['taskId'],
        'status': 'success',
        'preview': '第一轮输出',
        'sessionId': 'sess_abc',
      });
      await _waitUntil(
        () =>
            daemon1.taskEngine!.store
                .getTask(firstFrame['taskId'] as String)
                ?.status ==
            'success',
        reason: '第一轮任务收敛',
      );
      await _waitUntil(
        () =>
            daemon1.chatRuntime!.room.getTopic(topicId)?.appSessionId ==
            'sess_abc',
        reason: 'topic 会话续接上下文落库',
      );
      expect(
        daemon1.chatRuntime!.room.listTopicAppSessions(topicId),
        <String, String>{'dev_1': 'sess_abc'},
      );

      await client1.invoke(
        'chat.message.send',
        args: <String, dynamic>{
          'id': 'msg_turn_2',
          'topicId': topicId,
          'text': '第二轮',
          'senderId': 'ui:1',
        },
      );
      await _waitUntil(
        () => harness.peerFrames.length == 2,
        reason: '第二轮任务派发到 peer',
      );
      final secondFrame = harness.peerFrames[1];
      expect(secondFrame['type'], 'bot_task');
      expect(secondFrame['sessionId'], 'sess_abc');
      expect(secondFrame['taskId'], isNot(firstFrame['taskId']));

      // 同一主题仍有未终态 task：下一轮派发应被本地互斥拒绝。
      await client1.invoke(
        'chat.message.send',
        args: <String, dynamic>{
          'id': 'msg_turn_3',
          'topicId': topicId,
          'text': '第三轮（应被拒绝）',
          'senderId': 'ui:1',
        },
      );
      await _waitUntil(
        () => events.any(
          (event) =>
              event['type'] == 'task.dispatch_failed' &&
              event['topicId'] == topicId &&
              '${event['error'] ?? ''}'.contains('进行中'),
        ),
        reason: '主题轮次互斥拒绝',
      );
      expect(harness.peerFrames, hasLength(2));

      await harness.peerSession.send(<String, dynamic>{
        'type': 'bot_task_result',
        'taskId': secondFrame['taskId'],
        'status': 'success',
        'preview': '第二轮输出',
        'sessionId': 'sess_def',
      });
      await _waitUntil(
        () =>
            daemon1.chatRuntime!.room.getTopic(topicId)?.appSessionId ==
            'sess_def',
        reason: '第二轮更新会话 ID',
      );
      expect(
        daemon1.chatRuntime!.room.listTopicAppSessions(topicId),
        <String, String>{'dev_1': 'sess_def'},
      );

      // 正文为空（仅附件）不派发新任务。
      await client1.invoke(
        'chat.message.send',
        args: <String, dynamic>{
          'id': 'msg_turn_empty',
          'topicId': topicId,
          'text': '   ',
          'senderId': 'ui:1',
          'attachments': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'f2',
              'name': 'empty.txt',
              'url': 'hub://attachment/f2',
            },
          ],
        },
      );
      await _waitUntil(
        () => events.any(
          (event) =>
              event['type'] == 'task.dispatch_failed' &&
              event['messageId'] == 'msg_turn_empty' &&
              '${event['error'] ?? ''}'.contains('不能为空'),
        ),
        reason: '空正文不派发任务',
      );
      expect(harness.peerFrames, hasLength(2));

      // 重启后会话续接上下文仍保留在本地库。
      await harness.close();
      client1.close();
      await daemon1.stop();
      final daemon2 = HubDaemon(
        paths: paths,
        enableChat: true,
        taskSweepInterval: null,
        clock: clock,
      );
      await daemon2.start(primaryTerminalId: 'term_primary');
      final client2 = HubControlClient(paths);
      addTearDown(() async {
        await daemon2.stop();
        client2.close();
      });
      final topics = await client2.invoke('chat.topics.list');
      final topicJson = (topics['topics'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((item) => item['id'] == topicId);
      expect(topicJson['appSessionId'], 'sess_def');
      expect(
        daemon2.chatRuntime!.room.listTopicAppSessions(topicId),
        <String, String>{'dev_1': 'sess_def'},
      );
    },
  );

  test('controller 主题多步 run 编排：进度卡投影、步骤推进、终态保留与 run.cancel', () async {
    final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
    final daemon = HubDaemon(
      paths: paths,
      enableChat: true,
      taskSweepInterval: null,
      clock: () => now,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    final client = HubControlClient(paths);
    final harness = await _pairAndAttachPeer(
      daemon: daemon,
      client: client,
      peerId: 'dev_1',
      now: now,
    );
    addTearDown(() async {
      await harness.close();
      client.close();
      await daemon.stop();
    });
    await client.invoke(
      'hub.device.upsert',
      args: <String, dynamic>{
        'botId': 'bot_dev',
        'terminalId': 'dev_1',
        'name': '书房分身',
        'capabilities': <String>['diary.list', 'app.invoke'],
        'writeCapabilities': <String>[],
        'approvalMode': 'trust',
      },
    );
    final created = await client.invoke(
      'chat.topic.create',
      args: <String, dynamic>{
        'name': '控制任务',
        'kind': 'complex',
        'dialogMode': 'controller',
        'participants': <String>['dev_1'],
        'invokeArgs': <String, dynamic>{
          'steps': <Map<String, dynamic>>[
            <String, dynamic>{'actionId': 'diary.list', 'instruction': '读日记'},
            <String, dynamic>{'actionId': 'diary.list', 'instruction': '再读日记'},
          ],
        },
      },
    );
    final topicId = created['topic']['id'] as String;
    await client.invoke(
      'chat.message.send',
      args: <String, dynamic>{
        'id': 'msg_ctrl_1',
        'topicId': topicId,
        'text': '开始控制任务',
        'senderId': 'ui:1',
      },
    );
    await _waitUntil(
      () => harness.peerFrames.isNotEmpty,
      reason: 'controller 第一步派发',
    );
    final firstFrame = harness.peerFrames.first;
    expect(firstFrame['type'], 'bot_task');
    expect(firstFrame['topicId'], topicId);

    final listed = await client.invoke(
      'run.list',
      args: <String, dynamic>{'limit': 10},
    );
    final runJson = (listed['runs'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((item) => item['topicId'] == topicId);
    final runId = runJson['runId'] as String;
    expect(runJson['status'], 'running');
    final fetched = await client.invoke(
      'run.get',
      args: <String, dynamic>{'runId': runId},
    );
    final steps = (fetched['steps'] as List).cast<Map<String, dynamic>>();
    expect(steps, hasLength(2));
    expect(steps[0]['status'], 'running');
    expect(steps[0]['taskId'], firstFrame['taskId']);
    expect(steps[1]['status'], 'pending');

    final history = await client.invoke(
      'chat.history.list',
      args: <String, dynamic>{'topicId': topicId, 'limit': 20},
    );
    final cardId = 'prog_run_$runId';
    final card = (history['messages'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((item) => item['id'] == cardId);
    expect(card['kind'], 'bot');
    final progress = card['progress'] as Map<String, dynamic>;
    expect(progress['runId'], runId);
    expect(progress['status'], 'running');
    expect((progress['steps'] as List).cast<Map>(), hasLength(2));

    await harness.peerSession.send(<String, dynamic>{
      'type': 'bot_task_result',
      'taskId': firstFrame['taskId'],
      'status': 'success',
      'preview': '第一段完成',
    });
    await _waitUntil(
      () =>
          harness.peerFrames.length == 2 &&
          (daemon.runEngine!.runs.listSteps(runId)[0].status == 'succeeded'),
      reason: '第一步完成并派发第二步',
    );
    expect(harness.peerFrames[1]['actionId'], 'diary.list');
    expect(harness.peerFrames[1]['taskId'], isNotEmpty);
    expect(harness.peerFrames[1]['taskId'], isNot(firstFrame['taskId']));

    final secondTaskId = harness.peerFrames[1]['taskId'] as String;
    await harness.peerSession.send(<String, dynamic>{
      'type': 'bot_task_result',
      'taskId': secondTaskId,
      'status': 'success',
      'preview': '第二段完成',
    });
    await _waitUntil(
      () => daemon.runEngine!.runs.getRun(runId)?.status == 'succeeded',
      reason: 'controller run 全部完成',
    );
    final doneFetched = await client.invoke(
      'run.get',
      args: <String, dynamic>{'runId': runId},
    );
    expect(
      (doneFetched['steps'] as List).cast<Map<String, dynamic>>().every(
        (step) => step['status'] == 'succeeded',
      ),
      isTrue,
    );
    final doneHistory = await client.invoke(
      'chat.history.list',
      args: <String, dynamic>{'topicId': topicId, 'limit': 20},
    );
    final doneCard = (doneHistory['messages'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((item) => item['id'] == cardId);
    expect((doneCard['progress'] as Map)['status'], 'success');
    expect((doneCard['progress'] as Map)['runStatus'], 'succeeded');
    final afterDone = await client.invoke(
      'run.list',
      args: <String, dynamic>{'limit': 10},
    );
    expect(
      (afterDone['runs'] as List).cast<Map<String, dynamic>>().map(
        (run) => run['runId'],
      ),
      contains(runId),
      reason: '终态 run 保留不删除',
    );

    // run.start 控制命令 + run.cancel 取消并通知执行端。
    final started = await client.invoke(
      'run.start',
      args: <String, dynamic>{
        'botId': 'bot_dev',
        'ownerTerminalId': 'dev_1',
        'requesterId': 'ui:1',
        'triggerMessageId': 'manual_trigger',
        'instruction': '手动 run',
        'steps': <Map<String, dynamic>>[
          <String, dynamic>{'actionId': 'diary.list', 'instruction': '一步'},
        ],
      },
    );
    final manualRunId = started['run']['runId'] as String;
    expect(started['run']['status'], 'running');
    await _waitUntil(
      () => harness.peerFrames.length == 3,
      reason: 'run.start 派发',
    );
    final manualTaskId = harness.peerFrames[2]['taskId'];
    final canceled = await client.invoke(
      'run.cancel',
      args: <String, dynamic>{'runId': manualRunId, 'byId': 'ui:1'},
    );
    expect(canceled['run']['status'], 'canceled');
    await _waitUntil(
      () => harness.peerFrames.any(
        (frame) =>
            frame['type'] == 'bot_task_cancel' &&
            frame['taskId'] == manualTaskId,
      ),
      reason: 'peer 收到 run 步骤取消帧',
    );
  });

  test('remote_agent 派发前校验动作资格与运行参数 Schema', () async {
    final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
    final daemon = HubDaemon(
      paths: paths,
      enableChat: true,
      taskSweepInterval: null,
      clock: () => now,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    final client = HubControlClient(paths);
    final harness = await _pairAndAttachPeer(
      daemon: daemon,
      client: client,
      peerId: 'dev_1',
      now: now,
    );
    addTearDown(() async {
      await harness.close();
      client.close();
      await daemon.stop();
    });

    Future<void> upsertDevice(List<Map<String, dynamic>> specs) async {
      await client.invoke(
        'hub.device.upsert',
        args: <String, dynamic>{
          'botId': 'bot_dev',
          'terminalId': 'dev_1',
          'name': '书房分身',
          'platform': 'linux',
          'capabilities': <String>['app.invoke', 'diary.list'],
          'writeCapabilities': <String>[],
          'capabilitySpecs': specs,
          'approvalMode': 'trust',
        },
      );
    }

    var topicSeq = 0;
    Future<String> createTopic(
      String actionId, {
      Map<String, dynamic> invokeArgs = const <String, dynamic>{},
    }) async {
      final created = await client.invoke(
        'chat.topic.create',
        args: <String, dynamic>{
          'name': '校验主题${topicSeq++}',
          'kind': 'complex',
          'dialogMode': 'remote_agent',
          'appId': 'opencode',
          'actionId': actionId,
          'projectId': 'proj_1',
          'scopeType': 'workspace',
          'scopeId': 'ws_1',
          'participants': <String>['dev_1'],
          if (invokeArgs.isNotEmpty) 'invokeArgs': invokeArgs,
        },
      );
      return created['topic']['id'] as String;
    }

    Future<void> sendMessage(String topicId, String messageId) async {
      await client.invoke(
        'chat.message.send',
        args: <String, dynamic>{
          'id': messageId,
          'topicId': topicId,
          'text': '执行任务',
          'senderId': 'ui:1',
        },
      );
    }

    final events = <Map<String, dynamic>>[];
    final eventSub = daemon.eventBus!.stream.listen(events.add);
    addTearDown(eventSub.cancel);

    Future<void> expectDispatchFailed(
      String messageId,
      String errorContains,
    ) async {
      await _waitUntil(
        () => events.any(
          (event) =>
              event['type'] == 'task.dispatch_failed' &&
              event['messageId'] == messageId &&
              '${event['error'] ?? ''}'.contains(errorContains),
        ),
        reason: 'dispatch_failed 包含：$errorContains',
      );
    }

    await upsertDevice(<Map<String, dynamic>>[_openCodeAppInvokeSpec()]);

    // 合法动作与参数：通过校验并派发。
    final validTopic = await createTopic(
      'opencode.run',
      invokeArgs: <String, dynamic>{'model': 'fast'},
    );
    await sendMessage(validTopic, 'msg_valid');
    await _waitUntil(
      () => harness.peerFrames.isNotEmpty,
      reason: '合法参数通过校验并派发',
    );
    final frame = harness.peerFrames.single;
    expect(frame['type'], 'bot_task');
    final args = frame['args'] as Map<dynamic, dynamic>;
    expect((args['args'] as Map<dynamic, dynamic>)['model'], 'fast');
    expect((args['args'] as Map<dynamic, dynamic>)['instruction'], '执行任务');
    await harness.peerSession.send(<String, dynamic>{
      'type': 'bot_task_result',
      'taskId': frame['taskId'],
      'status': 'success',
    });
    await _waitUntil(
      () =>
          daemon.taskEngine!.store.getTask(frame['taskId'] as String)?.status ==
          'success',
      reason: '合法任务收敛',
    );

    // 参数 Schema 不通过：拒绝且不建任务。
    final badArgsTopic = await createTopic(
      'opencode.run',
      invokeArgs: <String, dynamic>{'model': 123},
    );
    await sendMessage(badArgsTopic, 'msg_bad_args');
    await expectDispatchFailed('msg_bad_args', '运行参数无效');
    expect(harness.peerFrames, hasLength(1));
    expect(
      daemon.taskEngine!.store.listTasks().where(
        (task) => task.triggerMessageId == 'msg_bad_args',
      ),
      isEmpty,
    );

    // 动作资格不通过：remoteSession 未声明。
    await upsertDevice(<Map<String, dynamic>>[
      _openCodeAppInvokeSpec(remoteSession: false),
    ]);
    final noSessionTopic = await createTopic('opencode.run');
    await sendMessage(noSessionTopic, 'msg_no_session');
    await expectDispatchFailed('msg_no_session', 'remoteSession');
    expect(harness.peerFrames, hasLength(1));

    // 动作不存在。
    await upsertDevice(<Map<String, dynamic>>[_openCodeAppInvokeSpec()]);
    final unknownActionTopic = await createTopic('git.status');
    await sendMessage(unknownActionTopic, 'msg_unknown_action');
    await expectDispatchFailed('msg_unknown_action', '没有动作');
    expect(harness.peerFrames, hasLength(1));

    // 设备缺少 app.invoke 能力规格：按 Room 口径拒绝。
    await upsertDevice(const <Map<String, dynamic>>[]);
    final noSpecTopic = await createTopic('opencode.run');
    await sendMessage(noSpecTopic, 'msg_no_spec');
    await expectDispatchFailed('msg_no_spec', '能力规格');
    expect(harness.peerFrames, hasLength(1));
  });
}

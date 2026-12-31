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

class _ConnectedPeer {
  _ConnectedPeer({
    required this.peerId,
    required this.hubSession,
    required this.peerSession,
    required this.frames,
    required this.subscription,
  });

  final String peerId;
  final HubLinkSession hubSession;
  final HubLinkSession peerSession;
  final List<Map<String, dynamic>> frames;
  final StreamSubscription<Map<String, dynamic>> subscription;

  List<Map<String, dynamic>> framesOfType(String type) =>
      <Map<String, dynamic>>[
        for (final frame in frames)
          if (frame['type'] == type) frame,
      ];

  Future<void> dispose() async {
    await subscription.cancel();
    await peerSession.close();
    await hubSession.close();
  }
}

void main() {
  late Directory temp;
  late HubPaths paths;
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
  var seedCounter = 1;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_daemon_client_frames_');
    paths = HubPaths(temp.path);
    seedCounter = 1;
  });

  tearDown(() {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  Future<_ConnectedPeer> connectPeer(
    HubDaemon daemon,
    String peerId, {
    required String name,
    String kind = 'mobile',
    String? profileKind,
    String purpose = 'lan',
  }) async {
    final keys = await HubIdentityKeys.generate();
    daemon.peerStore!.pair(
      peerId: peerId,
      kind: kind,
      name: name,
      platform: 'harmonyos',
      publicKey: keys.signingPublicKeyBase64,
      keyId: keys.keyId,
      profile: <String, dynamic>{
        'name': name,
        'platform': 'harmonyos',
        'kind': profileKind ?? kind,
        'version': 'test',
      },
    );
    final hubChannel = _MemoryLinkChannel();
    final peerChannel = _MemoryLinkChannel();
    hubChannel.peer = peerChannel;
    peerChannel.peer = hubChannel;
    final hubId = daemon.identity!.hubId;
    final hubKeys = daemon.identityKeys!;
    final seed = seedCounter++;
    final hubSession = HubLinkSession.forHubInbound(
      channel: hubChannel,
      identity: hubKeys,
      hubId: hubId,
      peerLookup: daemon.peerStore!.find,
      transport: HubLinkTransport.lan,
      purpose: purpose,
      clock: () => now,
      random: Random(seed),
    );
    final peerSession = HubLinkSession.forPeer(
      channel: peerChannel,
      identity: keys,
      hubId: hubId,
      hubPublicKey: hubKeys.signingPublicKeyBase64,
      deviceId: peerId,
      transport: HubLinkTransport.lan,
      purpose: purpose,
      profile: <String, dynamic>{
        'name': name,
        'platform': 'harmonyos',
        'kind': profileKind ?? kind,
        'version': 'test',
      },
      clock: () => now,
      random: Random(seed + 100),
    );
    final frames = <Map<String, dynamic>>[];
    final subscription = peerSession.frames.listen(frames.add);
    await peerSession.start();
    await hubSession.start();
    expect(
      await hubSession.ready.timeout(const Duration(seconds: 5)),
      isTrue,
      reason: 'hub 侧握手就绪',
    );
    expect(
      await peerSession.ready.timeout(const Duration(seconds: 5)),
      isTrue,
      reason: 'peer 侧握手就绪',
    );
    expect(await daemon.linkManager!.attachReadySession(hubSession), isTrue);
    final peer = _ConnectedPeer(
      peerId: peerId,
      hubSession: hubSession,
      peerSession: peerSession,
      frames: frames,
      subscription: subscription,
    );
    addTearDown(peer.dispose);
    return peer;
  }

  test('手机客户端 message：ack + 广播、身份强制为握手 peer、兼容 message 包装与幂等重发', () async {
    final daemon = HubDaemon(
      paths: paths,
      taskSweepInterval: null,
      clock: () => now,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);

    final phone1 = await connectPeer(daemon, 'phone_1', name: '手机一');
    final phone2 = await connectPeer(daemon, 'phone_2', name: '手机二');

    await phone1.peerSession.send(<String, dynamic>{
      'type': 'message',
      'id': 'msg_client_1',
      'text': '你好 Hub',
      'room': 'lobby',
      'senderId': 'forged_sender',
      'senderName': '冒充者',
      'createdAt': 1234,
      'reqId': 'req_m1',
    });
    await _waitUntil(
      () =>
          phone1.framesOfType('message_ack').isNotEmpty &&
          phone1.framesOfType('message').isNotEmpty &&
          phone2.framesOfType('message').isNotEmpty,
      reason: '收到 ack 与广播',
    );

    final ack = phone1.framesOfType('message_ack').single;
    expect(ack['id'], 'msg_client_1');
    expect(ack['reqId'], 'req_m1');
    expect(ack['seq'], isA<int>());
    expect(ack['seq'], greaterThan(0));

    for (final phone in <_ConnectedPeer>[phone1, phone2]) {
      final broadcast = phone.framesOfType('message').single;
      final message = broadcast['message'] as Map<String, dynamic>;
      expect(message['id'], 'msg_client_1');
      expect(message['text'], '你好 Hub');
      expect(message['senderId'], 'phone_1');
      expect(message['senderName'], '手机一');
      expect(message['from']['id'], 'phone_1');
      expect(message['seq'], ack['seq']);
    }
    final stored = daemon.chatRuntime!.room.getMessage('msg_client_1');
    expect(stored, isNotNull);
    expect(stored!.senderId, 'phone_1');
    expect(stored.senderName, '手机一');

    // 嵌套 message 包装结构 + 伪造身份仍被忽略。
    await phone2.peerSession.send(<String, dynamic>{
      'type': 'message',
      'reqId': 'req_m2',
      'message': <String, dynamic>{
        'id': 'msg_client_2',
        'text': '包装消息',
        'room': 'lobby',
        'senderId': 'forged_sender',
        'senderName': '冒充者',
        'createdAt': 5678,
      },
    });
    await _waitUntil(
      () =>
          phone2.framesOfType('message_ack').length == 1 &&
          phone1.framesOfType('message').length == 2,
      reason: '包装 message 广播',
    );
    final ack2 = phone2.framesOfType('message_ack').single;
    expect(ack2['id'], 'msg_client_2');
    expect(ack2['reqId'], 'req_m2');
    final wrapped = phone1.framesOfType('message').last;
    final wrappedMessage = wrapped['message'] as Map<String, dynamic>;
    expect(wrappedMessage['id'], 'msg_client_2');
    expect(wrappedMessage['text'], '包装消息');
    expect(wrappedMessage['senderId'], 'phone_2');
    expect(wrappedMessage['senderName'], '手机二');

    // 同 id 重发幂等：ack 返回相同 seq，不重复广播。
    await phone1.peerSession.send(<String, dynamic>{
      'type': 'message',
      'id': 'msg_client_1',
      'text': '你好 Hub',
      'room': 'lobby',
      'reqId': 'req_m1_retry',
    });
    await _waitUntil(
      () => phone1.framesOfType('message_ack').length == 2,
      reason: '重复消息回 ack',
    );
    final retryAck = phone1.framesOfType('message_ack').last;
    expect(retryAck['id'], 'msg_client_1');
    expect(retryAck['seq'], ack['seq']);
    expect(retryAck['reqId'], 'req_m1_retry');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(phone1.framesOfType('message').length, 2, reason: '重复消息不重复广播');

    // 未知帧忽略且不影响后续业务帧。
    await phone1.peerSession.send(<String, dynamic>{
      'type': 'unknown_frame_xyz',
      'foo': 'bar',
    });
    await phone1.peerSession.send(<String, dynamic>{
      'type': 'message',
      'id': 'msg_client_3',
      'text': '仍可用',
      'room': 'lobby',
    });
    await _waitUntil(
      () => phone2
          .framesOfType('message')
          .any(
            (frame) =>
                (frame['message'] as Map<String, dynamic>)['id'] ==
                'msg_client_3',
          ),
      reason: '未知帧后仍可处理 message',
    );
  });

  test('客户端 history / topic_list / topic_create / read 全流程', () async {
    final daemon = HubDaemon(
      paths: paths,
      taskSweepInterval: null,
      clock: () => now,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);

    final phone1 = await connectPeer(daemon, 'phone_1', name: '手机一');
    final phone2 = await connectPeer(daemon, 'phone_2', name: '手机二');

    // topic_create：回/广播 topic_created，同时广播 topics_updated。
    await phone1.peerSession.send(<String, dynamic>{
      'type': 'topic_create',
      'name': '项目群',
      'room': 'lobby',
      'createdBy': 'forged_creator',
      'reqId': 'req_topic_1',
    });
    await _waitUntil(
      () =>
          phone1.framesOfType('topic_created').isNotEmpty &&
          phone2.framesOfType('topic_created').isNotEmpty &&
          phone2.framesOfType('topics_updated').isNotEmpty,
      reason: '广播 topic_created / topics_updated',
    );
    final createdFrame = phone1.framesOfType('topic_created').single;
    final topic = createdFrame['topic'] as Map<String, dynamic>;
    final topicId = topic['id'] as String;
    expect(topic['name'], '项目群');
    expect(topic['createdBy'], 'phone_1');
    expect(topic['room'], 'lobby');
    final updatedFrame = phone2.framesOfType('topics_updated').single;
    final updatedTopics = (updatedFrame['topics'] as List)
        .cast<Map<String, dynamic>>();
    expect(updatedTopics.any((item) => item['id'] == topicId), isTrue);
    expect(daemon.chatRuntime!.room.getTopic(topicId), isNotNull);

    // topic_list 查询直接回发起方。
    await phone1.peerSession.send(<String, dynamic>{
      'type': 'topic_list',
      'includeArchived': true,
    });
    await _waitUntil(
      () => phone1.framesOfType('topic_list').isNotEmpty,
      reason: 'topic_list 响应',
    );
    final topicList = phone1.framesOfType('topic_list').single;
    final topics = (topicList['topics'] as List).cast<Map<String, dynamic>>();
    expect(topics.map((item) => item['id']), contains(topicId));

    // 主题内两条消息，验证 history limit / before 分页与 topicId 回显。
    await phone1.peerSession.send(<String, dynamic>{
      'type': 'message',
      'id': 'topic_msg_1',
      'text': '第一条',
      'room': 'lobby',
      'topicId': topicId,
      'reqId': 'req_tm1',
    });
    await phone2.peerSession.send(<String, dynamic>{
      'type': 'message',
      'id': 'topic_msg_2',
      'text': '第二条',
      'room': 'lobby',
      'topicId': topicId,
      'reqId': 'req_tm2',
    });
    await _waitUntil(
      () =>
          phone1.framesOfType('message_ack').length == 1 &&
          phone2.framesOfType('message_ack').length == 1,
      reason: '主题消息 ack',
    );
    final seq1 = phone1.framesOfType('message_ack').single['seq'] as int;
    final seq2 = phone2.framesOfType('message_ack').single['seq'] as int;
    expect(seq2, greaterThan(seq1));

    await phone1.peerSession.send(<String, dynamic>{
      'type': 'history',
      'room': 'lobby',
      'topicId': topicId,
      'limit': 1,
    });
    await _waitUntil(
      () => phone1.framesOfType('history').isNotEmpty,
      reason: 'history 第一页',
    );
    final page1 = phone1.framesOfType('history').single;
    expect(page1['topicId'], topicId);
    expect(page1['latestSeq'], seq2);
    expect(page1['hasMore'], isTrue);
    expect(page1['historyHasMore'], isTrue);
    final page1Messages = (page1['messages'] as List)
        .cast<Map<String, dynamic>>();
    expect(page1Messages, hasLength(1));
    expect(page1Messages.single['id'], 'topic_msg_2');

    await phone1.peerSession.send(<String, dynamic>{
      'type': 'history',
      'room': 'lobby',
      'topicId': topicId,
      'before': seq2,
      'limit': 10,
    });
    await _waitUntil(
      () => phone1.framesOfType('history').length == 2,
      reason: 'history before 翻页',
    );
    final page2 = phone1.framesOfType('history').last;
    expect(page2['topicId'], topicId);
    expect(page2['hasMore'], isFalse);
    final page2Messages = (page2['messages'] as List)
        .cast<Map<String, dynamic>>();
    expect(page2Messages.map((item) => item['id']), <String>['topic_msg_1']);

    // read：回 read_ack 并广播 read_updated；principal 强制为 peerId。
    await phone1.peerSession.send(<String, dynamic>{
      'type': 'read',
      'room': 'lobby',
      'topicId': topicId,
      'lastSeq': seq2,
    });
    await _waitUntil(
      () =>
          phone1.framesOfType('read_ack').isNotEmpty &&
          phone2.framesOfType('read_updated').isNotEmpty,
      reason: 'read ack 与同步广播',
    );
    final readAck = phone1.framesOfType('read_ack').single;
    expect(readAck['lastSeq'], seq2);
    expect(readAck['topicId'], topicId);
    final readUpdated = phone2.framesOfType('read_updated').single;
    expect(readUpdated['principalId'], 'phone_1');
    expect(readUpdated['scope'], 'topic:$topicId');
    expect(readUpdated['lastSeq'], seq2);
    expect(
      daemon.chatRuntime!.room.getReadSeq(
        principalId: 'phone_1',
        topicId: topicId,
      ),
      seq2,
    );
  });

  test('bot_confirm_response 收敛并广播；分身任务链路与断连/非客户端链路隔离', () async {
    final daemon = HubDaemon(
      paths: paths,
      taskSweepInterval: null,
      clock: () => now,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);
    final control = HubControlClient(paths);
    addTearDown(control.close);

    final phone1 = await connectPeer(daemon, 'phone_1', name: '手机一');
    final phone2 = await connectPeer(daemon, 'phone_2', name: '手机二');
    final satellite = await connectPeer(
      daemon,
      'dev_sat',
      name: '书房分身',
      kind: 'satellite',
      profileKind: 'satellite',
    );

    // 分身任务派发（既有任务链路不受客户端分派器影响）。
    final submitted = await control.invoke(
      'task.submit',
      args: <String, dynamic>{
        'botId': 'bot_sat',
        'botName': '书房分身',
        'ownerTerminalId': 'dev_sat',
        'capabilities': <String>['diary.list'],
        'writeCapabilities': <String>[],
        'actionId': 'diary.list',
        'instruction': '读取日记',
        'requesterId': 'phone_1',
        'triggerMessageId': 'msg_task_1',
      },
    );
    final task = submitted['task'] as Map<String, dynamic>;
    final taskId = task['id'] as String;
    expect(task['status'], 'dispatched');
    await _waitUntil(
      () => satellite.framesOfType('bot_task').isNotEmpty,
      reason: '分身收到 bot_task',
    );
    expect(satellite.framesOfType('bot_task').single['taskId'], taskId);

    // 分身发起写确认 → Hub 落确认卡消息并广播给客户端。
    await satellite.peerSession.send(<String, dynamic>{
      'type': 'bot_confirm_request',
      'id': 'confirm_1',
      'botId': 'bot_sat',
      'taskId': taskId,
      'actionLabel': '写提醒',
      'target': '7 点提醒',
      'requesterId': 'phone_1',
    });
    await _waitUntil(
      () =>
          daemon.taskEngine!.store.listPendingConfirmations().isNotEmpty &&
          daemon.chatRuntime!.room.getMessage('cf_bot_sat_confirm_1') != null,
      reason: '确认落库与确认卡消息投影',
    );
    await _waitUntil(
      () => phone1
          .framesOfType('message')
          .any(
            (frame) =>
                (frame['message'] as Map<String, dynamic>)['id'] ==
                'cf_bot_sat_confirm_1',
          ),
      reason: '客户端收到确认卡广播',
    );
    // 分身链路不接收客户端聊天广播。
    expect(
      satellite.frames.where(
        (frame) => <Object?>{
          'message',
          'message_update',
          'topic_created',
          'topic_updated',
          'topics_updated',
          'confirm_resolved',
          'read_updated',
        }.contains(frame['type']),
      ),
      isEmpty,
      reason: '分身链路不接收客户端广播',
    );

    // 手机响应确认：无需携带 botId，resolvedBy 强制为手机 peerId。
    await phone1.peerSession.send(<String, dynamic>{
      'type': 'bot_confirm_response',
      'id': 'confirm_1',
      'confirmId': 'confirm_1',
      'approved': true,
      'resolvedBy': 'forged_user',
    });
    await _waitUntil(
      () =>
          daemon.taskEngine!.store
                  .getConfirmation(botId: 'bot_sat', confirmId: 'confirm_1')
                  ?.status ==
              'approved' &&
          satellite.framesOfType('bot_confirm_result').isNotEmpty &&
          phone1.framesOfType('confirm_resolved').isNotEmpty &&
          phone2.framesOfType('confirm_resolved').isNotEmpty,
      reason: '确认收敛并广播',
    );
    final confirmation = daemon.taskEngine!.store.getConfirmation(
      botId: 'bot_sat',
      confirmId: 'confirm_1',
    )!;
    expect(confirmation.resolvedBy, 'phone_1');
    final confirmResult = satellite.framesOfType('bot_confirm_result').single;
    expect(confirmResult['confirmId'], 'confirm_1');
    expect(confirmResult['approved'], isTrue);
    expect(confirmResult['resolvedBy'], 'phone_1');
    expect(satellite.framesOfType('confirm_resolved'), isEmpty);

    final resolvedBroadcast = phone1.framesOfType('confirm_resolved').single;
    expect(resolvedBroadcast['confirmation']['confirmId'], 'confirm_1');
    expect(resolvedBroadcast['confirmation']['status'], 'approved');
    expect(resolvedBroadcast['confirmation']['resolvedBy'], 'phone_1');

    // 确认卡消息也通过 message_update 广播并更新为 approved。
    await _waitUntil(
      () => phone2
          .framesOfType('message_update')
          .any(
            (frame) =>
                (frame['message'] as Map<String, dynamic>)['id'] ==
                    'cf_bot_sat_confirm_1' &&
                (frame['message'] as Map<String, dynamic>)['confirm'] is Map &&
                ((frame['message'] as Map<String, dynamic>)['confirm']
                        as Map<String, dynamic>)['status'] ==
                    'approved',
          ),
      reason: '确认卡消息更新广播',
    );

    // 重复响应只生效一次：直接回当前状态，不重复广播。
    await phone2.peerSession.send(<String, dynamic>{
      'type': 'bot_confirm_response',
      'confirmId': 'confirm_1',
      'approved': false,
    });
    await _waitUntil(
      () => phone2.framesOfType('confirm_resolved').length == 2,
      reason: '重复确认响应回当前状态',
    );
    expect(
      phone2.framesOfType('confirm_resolved').last['confirmation']['status'],
      'approved',
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(
      phone1.framesOfType('confirm_resolved').length,
      1,
      reason: '重复响应不重复广播',
    );
    expect(
      daemon.taskEngine!.store
          .getConfirmation(botId: 'bot_sat', confirmId: 'confirm_1')!
          .status,
      'approved',
    );

    // 分身任务结果帧继续正常收敛。
    await satellite.peerSession.send(<String, dynamic>{
      'type': 'bot_task_result',
      'taskId': taskId,
      'status': 'success',
      'preview': '5 篇日记',
    });
    await _waitUntil(
      () => daemon.taskEngine!.store.getTask(taskId)?.status == 'success',
      reason: '分身任务结果收敛',
    );

    // purpose=task 的 mobile 链路不参与客户端分派/广播。
    final taskPurposePeer = await connectPeer(
      daemon,
      'phone_task',
      name: '任务通道手机',
      purpose: 'task',
    );
    await taskPurposePeer.peerSession.send(<String, dynamic>{
      'type': 'message',
      'id': 'msg_task_purpose',
      'text': '不应处理',
      'room': 'lobby',
      'reqId': 'req_task_purpose',
    });
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(taskPurposePeer.framesOfType('message_ack'), isEmpty);
    expect(taskPurposePeer.framesOfType('message'), isEmpty);
    expect(daemon.chatRuntime!.room.getMessage('msg_task_purpose'), isNull);

    // 断连客户端不再接收广播（不会因发送失败崩溃）。
    await daemon.linkManager!.removePeer('phone_2');
    await _waitUntil(
      () => !daemon.linkManager!.isOnline('phone_2'),
      reason: 'phone_2 离线',
    );
    final offlineCount = phone2.frames.length;
    await phone1.peerSession.send(<String, dynamic>{
      'type': 'message',
      'id': 'msg_after_disconnect',
      'text': '断连后广播',
      'room': 'lobby',
      'reqId': 'req_after_disconnect',
    });
    await _waitUntil(
      () => phone1
          .framesOfType('message')
          .any(
            (frame) =>
                (frame['message'] as Map<String, dynamic>)['id'] ==
                'msg_after_disconnect',
          ),
      reason: '在线客户端收到广播',
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(phone2.frames.length, offlineCount, reason: '离线客户端不再收广播');
  });

  test('bot_task_input 交互回答：更新状态并广播、转发执行端、重复幂等与过期处理', () async {
    final daemon = HubDaemon(
      paths: paths,
      taskSweepInterval: null,
      clock: () => now,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);
    final control = HubControlClient(paths);
    addTearDown(control.close);

    final phone1 = await connectPeer(daemon, 'phone_1', name: '手机一');
    final phone2 = await connectPeer(daemon, 'phone_2', name: '手机二');
    final satellite = await connectPeer(
      daemon,
      'dev_sat',
      name: '书房分身',
      kind: 'satellite',
      profileKind: 'satellite',
    );

    final submitted = await control.invoke(
      'task.submit',
      args: <String, dynamic>{
        'botId': 'bot_sat',
        'botName': '书房分身',
        'ownerTerminalId': 'dev_sat',
        'capabilities': <String>['diary.list'],
        'writeCapabilities': <String>[],
        'actionId': 'diary.list',
        'instruction': '读取日记',
        'requesterId': 'phone_1',
        'triggerMessageId': 'msg_task_input_1',
      },
    );
    final taskId = (submitted['task'] as Map<String, dynamic>)['id'] as String;
    await _waitUntil(
      () => satellite.framesOfType('bot_task').isNotEmpty,
      reason: '分身收到 bot_task',
    );

    // 分身上报交互卡。
    await satellite.peerSession.send(<String, dynamic>{
      'type': 'bot_task_progress',
      'taskId': taskId,
      'note': '等待回答',
      'interaction': <String, dynamic>{
        'interactionId': 'int_1',
        'kind': 'question',
        'prompt': '继续？',
        'options': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'yes', 'label': '继续'},
        ],
        'expiresAt': now.millisecondsSinceEpoch + 60000,
      },
    });
    await _waitUntil(
      () =>
          daemon.taskEngine!.store.getTaskInteraction(
                taskId,
                'int_1',
              )?['status'] ==
              'pending' &&
          daemon.chatRuntime!.room.getMessage('int_int_1') != null &&
          phone1
              .framesOfType('message')
              .any(
                (frame) =>
                    (frame['message'] as Map<String, dynamic>)['id'] ==
                    'int_int_1',
              ) &&
          phone2
              .framesOfType('message')
              .any(
                (frame) =>
                    (frame['message'] as Map<String, dynamic>)['id'] ==
                    'int_int_1',
              ),
      reason: '交互卡落库并广播给客户端',
    );
    final pendingMessage = daemon.chatRuntime!.room.getMessage('int_int_1')!;
    expect(pendingMessage.kind, 'interaction');
    expect(pendingMessage.interaction!['status'], 'pending');
    expect(pendingMessage.meta!['interactionStatus'], 'pending');
    expect(pendingMessage.meta!['taskId'], taskId);

    // 手机回答：byId 伪造被忽略，状态与回答者强制为握手 peerId。
    await phone1.peerSession.send(<String, dynamic>{
      'type': 'bot_task_input',
      'taskId': taskId,
      'interactionId': 'int_1',
      'answer': 'yes',
      'byId': 'forged_user',
      'reqId': 'req_int_1',
    });
    await _waitUntil(
      () =>
          daemon.taskEngine!.store.getTaskInteraction(
                taskId,
                'int_1',
              )?['status'] ==
              'answered' &&
          satellite.framesOfType('bot_task_input').length == 1 &&
          phone1.framesOfType('interaction_resolved').length == 1 &&
          phone2
              .framesOfType('message_update')
              .any(
                (frame) =>
                    (frame['message'] as Map<String, dynamic>)['id'] ==
                        'int_int_1' &&
                    ((frame['message'] as Map<String, dynamic>)['interaction']
                            as Map<String, dynamic>)['status'] ==
                        'answered',
              ),
      reason: '交互回答收敛、广播并转发执行端',
    );
    final resolved = daemon.taskEngine!.store.getTaskInteraction(
      taskId,
      'int_1',
    )!;
    expect(resolved['status'], 'answered');
    expect(resolved['answer'], 'yes');
    expect(resolved['answeredBy'], 'phone_1');

    final direct = phone1.framesOfType('interaction_resolved').single;
    expect(direct['taskId'], taskId);
    expect(direct['interactionId'], 'int_1');
    expect(direct['status'], 'answered');
    expect(direct['answer'], 'yes');
    expect(direct['reqId'], 'req_int_1');
    final directInteraction = direct['interaction'] as Map<String, dynamic>;
    expect(directInteraction['answeredBy'], 'phone_1');

    final forwarded = satellite.framesOfType('bot_task_input').single;
    expect(forwarded['taskId'], taskId);
    expect(forwarded['interactionId'], 'int_1');
    expect(forwarded['answer'], 'yes');
    expect(forwarded['byId'], 'phone_1');

    final answeredUpdate = phone2
        .framesOfType('message_update')
        .map((frame) => frame['message'] as Map<String, dynamic>)
        .lastWhere((message) => message['id'] == 'int_int_1');
    final answeredInteraction =
        answeredUpdate['interaction'] as Map<String, dynamic>;
    expect(answeredInteraction['status'], 'answered');
    expect(answeredInteraction['answer'], 'yes');
    expect(answeredInteraction['answeredBy'], 'phone_1');
    expect(answeredUpdate['meta']['interactionStatus'], 'answered');

    // 重复回答（另一客户端）：先答者生效且幂等，不覆盖、不重复广播/转发。
    final phone2UpdatesBefore = phone2
        .framesOfType('message_update')
        .where(
          (frame) =>
              (frame['message'] as Map<String, dynamic>)['id'] == 'int_int_1',
        )
        .length;
    await phone2.peerSession.send(<String, dynamic>{
      'type': 'bot_task_input',
      'taskId': taskId,
      'interactionId': 'int_1',
      'answer': 'no',
      'byId': 'forged_user_2',
      'reqId': 'req_dup',
    });
    await _waitUntil(
      () =>
          phone2.framesOfType('interaction_resolved').isNotEmpty &&
          phone2.framesOfType('interaction_resolved').single['reqId'] ==
              'req_dup',
      reason: '重复回答回当前状态',
    );
    final duplicate = phone2.framesOfType('interaction_resolved').single;
    expect(duplicate['status'], 'answered');
    expect(duplicate['answer'], 'yes');
    expect(
      (duplicate['interaction'] as Map<String, dynamic>)['answeredBy'],
      'phone_1',
    );
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final duplicateStored = daemon.taskEngine!.store.getTaskInteraction(
      taskId,
      'int_1',
    )!;
    expect(duplicateStored['answer'], 'yes');
    expect(duplicateStored['answeredBy'], 'phone_1');
    expect(satellite.framesOfType('bot_task_input').length, 1);
    expect(
      phone2
          .framesOfType('message_update')
          .where(
            (frame) =>
                (frame['message'] as Map<String, dynamic>)['id'] == 'int_int_1',
          )
          .length,
      phone2UpdatesBefore,
      reason: '重复回答不重复广播',
    );

    // 已过期交互：不转发执行端，收敛为 expired 并广播 message_update。
    await satellite.peerSession.send(<String, dynamic>{
      'type': 'bot_task_progress',
      'taskId': taskId,
      'note': '等待回答（已过期）',
      'interaction': <String, dynamic>{
        'interactionId': 'int_2',
        'kind': 'question',
        'prompt': '过期提问',
        'expiresAt': now.millisecondsSinceEpoch - 1,
      },
    });
    await _waitUntil(
      () =>
          daemon.taskEngine!.store.getTaskInteraction(
                taskId,
                'int_2',
              )?['status'] ==
              'pending' &&
          daemon.chatRuntime!.room.getMessage('int_int_2') != null &&
          phone1
              .framesOfType('message')
              .any(
                (frame) =>
                    (frame['message'] as Map<String, dynamic>)['id'] ==
                    'int_int_2',
              ),
      reason: '过期交互卡落库并广播',
    );
    await phone1.peerSession.send(<String, dynamic>{
      'type': 'bot_task_input',
      'taskId': taskId,
      'interactionId': 'int_2',
      'answer': 'late',
      'reqId': 'req_int_2',
    });
    await _waitUntil(
      () =>
          daemon.taskEngine!.store.getTaskInteraction(
                taskId,
                'int_2',
              )?['status'] ==
              'expired' &&
          phone1.framesOfType('interaction_resolved').length == 2 &&
          phone2
              .framesOfType('message_update')
              .any(
                (frame) =>
                    (frame['message'] as Map<String, dynamic>)['id'] ==
                        'int_int_2' &&
                    ((frame['message'] as Map<String, dynamic>)['interaction']
                            as Map<String, dynamic>)['status'] ==
                        'expired',
              ),
      reason: '过期交互收敛、回包并广播',
    );
    expect(
      phone1.framesOfType('interaction_resolved').last['status'],
      'expired',
    );
    expect(satellite.framesOfType('bot_task_input').length, 1);
    final expiredMessage = daemon.chatRuntime!.room.getMessage('int_int_2')!;
    expect(expiredMessage.interaction!['status'], 'expired');
    expect(expiredMessage.meta!['interactionStatus'], 'expired');
  });

  test('bot_task_input 非法参数/不存在/非客户端来源不崩溃且不生效', () async {
    final daemon = HubDaemon(
      paths: paths,
      taskSweepInterval: null,
      clock: () => now,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);

    final phone1 = await connectPeer(daemon, 'phone_1', name: '手机一');
    final satellite = await connectPeer(
      daemon,
      'dev_sat',
      name: '书房分身',
      kind: 'satellite',
      profileKind: 'satellite',
    );

    await phone1.peerSession.send(<String, dynamic>{
      'type': 'bot_task_input',
      'interactionId': 'int_x',
      'answer': 'yes',
    });
    await _waitUntil(
      () => phone1.framesOfType('hub_error').length == 1,
      reason: '缺少 taskId 返回 hub_error',
    );
    expect(phone1.framesOfType('hub_error').single['code'], 'invalid_args');

    await phone1.peerSession.send(<String, dynamic>{
      'type': 'bot_task_input',
      'taskId': 'tsk_missing',
      'interactionId': 'int_x',
      'answer': 'yes',
    });
    await _waitUntil(
      () => phone1.framesOfType('hub_error').length == 2,
      reason: '任务不存在返回 hub_error',
    );
    expect(phone1.framesOfType('hub_error').last['code'], 'not_found');

    await phone1.peerSession.send(<String, dynamic>{
      'type': 'bot_task_input',
      'taskId': 'tsk_missing',
      'interactionId': 'int_x',
      'answer': '',
    });
    await _waitUntil(
      () => phone1.framesOfType('hub_error').length == 3,
      reason: '缺少 answer 返回 hub_error',
    );
    expect(phone1.framesOfType('hub_error').last['code'], 'invalid_args');

    // 非客户端链路（分身）发来的 bot_task_input 被分派器忽略。
    await satellite.peerSession.send(<String, dynamic>{
      'type': 'bot_task_input',
      'taskId': 'tsk_missing',
      'interactionId': 'int_x',
      'answer': 'yes',
    });
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(satellite.framesOfType('hub_error'), isEmpty);
    expect(phone1.framesOfType('hub_error').length, 3);

    // 错误帧不影响后续正常客户端帧。
    await phone1.peerSession.send(<String, dynamic>{
      'type': 'message',
      'id': 'msg_after_task_input_error',
      'text': '仍然可用',
      'room': 'lobby',
      'reqId': 'req_after_err',
    });
    await _waitUntil(
      () =>
          phone1.framesOfType('message_ack').isNotEmpty &&
          satellite.framesOfType('message').isEmpty,
      reason: '错误帧后 message 仍正常处理',
    );
    expect(
      phone1.framesOfType('message_ack').single['id'],
      'msg_after_task_input_error',
    );
  });

  test('执行端离线时交互回答保持 pending，重连 link.changed 后自动补偿投递且不重复', () async {
    final daemon = HubDaemon(
      paths: paths,
      taskSweepInterval: null,
      clock: () => now,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);
    final control = HubControlClient(paths);
    addTearDown(control.close);

    final phone = await connectPeer(daemon, 'phone_retry', name: '手机重连');
    final satellite = await connectPeer(
      daemon,
      'dev_sat',
      name: '书房分身',
      kind: 'satellite',
      profileKind: 'satellite',
    );

    final submitted = await control.invoke(
      'task.submit',
      args: <String, dynamic>{
        'botId': 'bot_sat',
        'botName': '书房分身',
        'ownerTerminalId': 'dev_sat',
        'capabilities': <String>['diary.list'],
        'writeCapabilities': <String>[],
        'actionId': 'diary.list',
        'instruction': '读取日记',
        'requesterId': 'phone_retry',
        'triggerMessageId': 'msg_task_input_retry',
      },
    );
    final taskId = (submitted['task'] as Map<String, dynamic>)['id'] as String;
    await _waitUntil(
      () => satellite.framesOfType('bot_task').isNotEmpty,
      reason: '分身收到 bot_task',
    );
    await satellite.peerSession.send(<String, dynamic>{
      'type': 'bot_task_progress',
      'taskId': taskId,
      'note': '等待回答',
      'interaction': <String, dynamic>{
        'interactionId': 'int_retry',
        'kind': 'question',
        'prompt': '继续？',
        'expiresAt': now.millisecondsSinceEpoch + 60000,
      },
    });
    await _waitUntil(
      () =>
          daemon.taskEngine!.store.getTaskInteraction(
            taskId,
            'int_retry',
          )?['status'] ==
          'pending',
      reason: '交互卡落库',
    );

    // 执行端离线后回答：Hub 收敛状态但保持待投递。
    await daemon.linkManager!.removePeer('dev_sat');
    await _waitUntil(
      () => !daemon.linkManager!.isOnline('dev_sat'),
      reason: '执行端离线',
    );
    await phone.peerSession.send(<String, dynamic>{
      'type': 'bot_task_input',
      'taskId': taskId,
      'interactionId': 'int_retry',
      'answer': 'yes',
      'reqId': 'req_retry_1',
    });
    await _waitUntil(
      () =>
          daemon.taskEngine!.store.getTaskInteraction(
                taskId,
                'int_retry',
              )?['status'] ==
              'answered' &&
          phone.framesOfType('interaction_resolved').length == 1,
      reason: '交互回答收敛',
    );
    final pending = daemon.taskEngine!.store.getTaskInputDelivery(
      taskId,
      'int_retry',
    )!;
    expect(pending.status, 'pending');
    expect(pending.peerId, 'dev_sat');
    expect(pending.answer, 'yes');
    expect(pending.answeredBy, 'phone_retry');
    expect(satellite.framesOfType('bot_task_input'), isEmpty);

    // 执行端重连：link.changed 触发补偿投递。
    final reconnected = await connectPeer(
      daemon,
      'dev_sat',
      name: '书房分身',
      kind: 'satellite',
      profileKind: 'satellite',
    );
    await _waitUntil(
      () => reconnected.framesOfType('bot_task_input').length == 1,
      reason: '重连后自动补偿投递 bot_task_input',
    );
    final forward = reconnected.framesOfType('bot_task_input').single;
    expect(forward['taskId'], taskId);
    expect(forward['interactionId'], 'int_retry');
    expect(forward['answer'], 'yes');
    expect(forward['byId'], 'phone_retry');
    final delivered = daemon.taskEngine!.store.getTaskInputDelivery(
      taskId,
      'int_retry',
    )!;
    expect(delivered.status, 'delivered');
    expect(delivered.attempts, 1);
    expect(delivered.deliveredAtMs, isNotNull);

    // 再次移除/重连或重复扫描不重复投递。
    await daemon.linkManager!.removePeer('dev_sat');
    await _waitUntil(
      () => !daemon.linkManager!.isOnline('dev_sat'),
      reason: '再次离线',
    );
    final reconnectedAgain = await connectPeer(
      daemon,
      'dev_sat',
      name: '书房分身',
      kind: 'satellite',
      profileKind: 'satellite',
    );
    await daemon.taskEngine!.flushPendingTaskInputs(peerId: 'dev_sat');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(reconnectedAgain.framesOfType('bot_task_input'), isEmpty);
    expect(
      daemon.taskEngine!.store
          .getTaskInputDelivery(taskId, 'int_retry')!
          .status,
      'delivered',
    );
  });

  test('hub_error 回显 reqId/id/interactionId/taskId，未知帧报错且不误伤其他服务帧', () async {
    final daemon = HubDaemon(
      paths: paths,
      taskSweepInterval: null,
      clock: () => now,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);

    final phone = await connectPeer(daemon, 'phone_1', name: '手机一');

    await phone.peerSession.send(<String, dynamic>{
      'type': 'bot_task_input',
      'reqId': 'req_err_invalid',
      'id': 'int_err_invalid',
      'interactionId': 'int_err_invalid',
      'taskId': 'tsk_err_missing',
      'answer': '',
    });
    await _waitUntil(
      () => phone.framesOfType('hub_error').length == 1,
      reason: 'invalid_args hub_error',
    );
    final invalid = phone.framesOfType('hub_error').single;
    expect(invalid['code'], 'invalid_args');
    expect(invalid['reqId'], 'req_err_invalid');
    expect(invalid['id'], 'int_err_invalid');
    expect(invalid['interactionId'], 'int_err_invalid');
    expect(invalid['taskId'], 'tsk_err_missing');
    expect(invalid['fatal'], isFalse);

    await phone.peerSession.send(<String, dynamic>{
      'type': 'bot_task_input',
      'reqId': 'req_err_not_found',
      'interactionId': 'int_missing',
      'taskId': 'tsk_missing',
      'answer': 'yes',
    });
    await _waitUntil(
      () => phone.framesOfType('hub_error').length == 2,
      reason: 'not_found hub_error',
    );
    final notFound = phone.framesOfType('hub_error').last;
    expect(notFound['code'], 'not_found');
    expect(notFound['reqId'], 'req_err_not_found');
    expect(notFound['interactionId'], 'int_missing');
    expect(notFound['taskId'], 'tsk_missing');
    expect(notFound.containsKey('id'), isFalse);

    await phone.peerSession.send(<String, dynamic>{
      'type': 'message',
      'reqId': 'req_msg_empty',
      'message': <String, dynamic>{
        'id': 'msg_empty',
        'text': '',
        'room': 'lobby',
      },
    });
    await _waitUntil(
      () => phone.framesOfType('hub_error').length == 3,
      reason: 'message invalid_args hub_error',
    );
    final messageError = phone.framesOfType('hub_error').last;
    expect(messageError['code'], 'invalid_args');
    expect(messageError['reqId'], 'req_msg_empty');
    expect(messageError['id'], 'msg_empty');

    await phone.peerSession.send(<String, dynamic>{
      'type': 'bot_confirm_response',
      'reqId': 'req_confirm_invalid',
      'id': 'confirm_missing',
      'approved': true,
    });
    await _waitUntil(
      () => phone.framesOfType('hub_error').length == 4,
      reason: 'confirm not_found hub_error',
    );
    final confirmError = phone.framesOfType('hub_error').last;
    expect(confirmError['code'], 'not_found');
    expect(confirmError['reqId'], 'req_confirm_invalid');
    expect(confirmError['id'], 'confirm_missing');

    await phone.peerSession.send(<String, dynamic>{
      'type': 'unknown_frame_xyz',
      'reqId': 'req_unknown',
      'id': 'obj_unknown',
      'interactionId': 'int_unknown',
      'taskId': 'tsk_unknown',
    });
    await _waitUntil(
      () => phone.framesOfType('hub_error').length == 5,
      reason: '未知帧返回 bad_frame hub_error',
    );
    final unknownError = phone.framesOfType('hub_error').last;
    expect(unknownError['code'], 'bad_frame');
    expect(unknownError['reqId'], 'req_unknown');
    expect(unknownError['id'], 'obj_unknown');
    expect(unknownError['interactionId'], 'int_unknown');
    expect(unknownError['taskId'], 'tsk_unknown');

    // 附件/任务链路消费的帧不由分派器重复报错。
    await phone.peerSession.send(<String, dynamic>{
      'type': 'blob_put_ack',
      'blobId': '0' * 64,
      'ok': true,
      'reqId': 'req_blob_ack',
    });
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(phone.framesOfType('hub_error').length, 5);

    await phone.peerSession.send(<String, dynamic>{
      'type': 'message',
      'id': 'msg_after_error',
      'text': '错误后仍可用',
      'room': 'lobby',
    });
    await _waitUntil(
      () => phone
          .framesOfType('message_ack')
          .any((frame) => frame['id'] == 'msg_after_error'),
      reason: 'hub_error 不打断后续业务帧',
    );
  });
}

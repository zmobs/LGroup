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

void main() {
  late Directory temp;
  late HubPaths paths;
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_daemon_tasks_');
    paths = HubPaths(temp.path);
  });

  tearDown(() {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('daemon 装配：配对 pin、LAN 链路任务派发/结果收敛/审批/确认/取消/撤销', () async {
    final daemon = HubDaemon(
      paths: paths,
      enableChat: false,
      taskSweepInterval: null,
      clock: () => now,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    final client = HubControlClient(paths);
    addTearDown(() async {
      await daemon.stop();
      client.close();
    });

    // 1. 配对 pin 写入与查询。
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    final paired = await client.invoke(
      'hub.peers.pair',
      args: <String, dynamic>{
        'peerId': 'dev_1',
        'kind': 'satellite',
        'name': '书房分身',
        'platform': 'linux',
        'publicKey': peerKeys.signingPublicKeyBase64,
        'keyId': peerKeys.keyId,
        'profile': <String, dynamic>{'version': '0.1.0'},
      },
    );
    expect(paired['peer']['peerId'], 'dev_1');
    expect(
      await client.invoke(
        'hub.peers.list',
        args: <String, dynamic>{'includeRevoked': true},
      ),
      containsPair('peers', hasLength(1)),
    );

    // 2. 握手后把链路交给 daemon，状态快照可见在线。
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
        peerId: 'dev_1',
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
      deviceId: 'dev_1',
      transport: HubLinkTransport.lan,
      clock: () => now,
      random: Random(2),
    );
    addTearDown(() async {
      await hubSession.close();
      await peerSession.close();
    });
    final peerFrames = <Map<String, dynamic>>[];
    final peerSub = peerSession.frames.listen(peerFrames.add);
    addTearDown(peerSub.cancel);
    await peerSession.start();
    await hubSession.start();
    expect(await hubSession.ready.timeout(const Duration(seconds: 5)), isTrue);
    expect(await peerSession.ready.timeout(const Duration(seconds: 5)), isTrue);
    expect(await daemon.attachLink('dev_1', hubSession), isTrue);

    final linkStatus = await client.invoke('hub.link.status');
    final peers = (linkStatus['peers'] as List).cast<Map<String, dynamic>>();
    expect(peers.single['peerId'], 'dev_1');
    expect(peers.single['online'], isTrue);
    expect(peers.single['transports'], <String>['lan']);
    final status = await client.status();
    expect((status['peers'] as List), hasLength(1));
    expect(status['tasks']['active'], 0);

    // 3. 读任务经 LAN 下发；reqId 重试幂等不重复发帧。
    final submitted = await client.invoke(
      'task.submit',
      args: <String, dynamic>{
        'botId': 'bot_dev',
        'botName': '书房分身',
        'ownerTerminalId': 'dev_1',
        'capabilities': <String>['diary.list', 'reminder.create'],
        'writeCapabilities': <String>['reminder.create'],
        'approvalMode': 'confirm',
        'actionId': 'diary.list',
        'instruction': '读取日记',
        'requesterId': 'ui:1',
        'triggerMessageId': 'msg_1',
      },
      reqId: 'req_task_1',
    );
    final task = submitted['task'] as Map<String, dynamic>;
    expect(task['status'], 'dispatched');
    expect(task['transport'], 'lan');
    final replay = await client.invoke(
      'task.submit',
      args: <String, dynamic>{
        'botId': 'bot_dev',
        'ownerTerminalId': 'dev_1',
        'capabilities': <String>['diary.list'],
        'writeCapabilities': <String>[],
        'actionId': 'diary.list',
        'triggerMessageId': 'msg_1',
      },
      reqId: 'req_task_1',
    );
    expect(replay['task']['id'], task['id']);
    await _waitUntil(() => peerFrames.isNotEmpty, reason: 'peer 收到 bot_task 帧');
    expect(peerFrames.single['type'], 'bot_task');
    expect(peerFrames.single['taskId'], task['id']);
    expect(peerFrames.length, 1, reason: '重试不重复派发');

    // 4. peer 回任务结果；daemon 自动把任务收敛成功。
    await peerSession.send(<String, dynamic>{
      'type': 'bot_task_result',
      'taskId': task['id'],
      'status': 'success',
      'preview': '3 篇日记',
    });
    await _waitUntil(
      () =>
          daemon.taskEngine!.store.getTask(task['id'] as String)?.status ==
          'success',
      reason: '任务结果收敛',
    );
    final fetched = await client.invoke(
      'task.get',
      args: <String, dynamic>{'taskId': task['id']},
    );
    expect(fetched['task']['status'], 'success');
    final events = (fetched['events'] as List).cast<Map<String, dynamic>>();
    expect(events.map((e) => e['kind']), <String>['dispatched', 'result']);
    expect(events.last['payload']['preview'], '3 篇日记');

    // 5. 写任务待审批 → 批准派发 → 写确认请求 → 一次性响应。
    final pending = await client.invoke(
      'task.submit',
      args: <String, dynamic>{
        'botId': 'bot_dev',
        'botName': '书房分身',
        'ownerTerminalId': 'dev_1',
        'capabilities': <String>['diary.list', 'reminder.create'],
        'writeCapabilities': <String>['reminder.create'],
        'approvalMode': 'confirm',
        'actionId': 'reminder.create',
        'args': <String, dynamic>{'text': '7 点提醒'},
        'instruction': '创建提醒',
        'requesterId': 'ui:1',
        'triggerMessageId': 'msg_2',
      },
    );
    final pendingTask = pending['task'] as Map<String, dynamic>;
    expect(pendingTask['status'], 'pending_approval');
    expect(pendingTask['approval'], 'user');

    final approved = await client.invoke(
      'task.approve',
      args: <String, dynamic>{
        'taskId': pendingTask['id'],
        'approved': true,
        'resolvedBy': 'ui:1',
        'isWriteOverride': true,
      },
    );
    expect(approved['task']['status'], 'dispatched');
    await _waitUntil(() => peerFrames.length == 2, reason: 'peer 收到写任务');
    expect(peerFrames.last['taskId'], pendingTask['id']);
    expect(peerFrames.last['approval'], 'user');

    await peerSession.send(<String, dynamic>{
      'type': 'bot_confirm_request',
      'id': 'confirm_1',
      'botId': 'bot_dev',
      'taskId': pendingTask['id'],
      'actionLabel': '写提醒',
      'target': '7 点提醒',
      'requesterId': 'ui:1',
    });
    await _waitUntil(
      () => daemon.taskEngine!.store.listPendingConfirmations().isNotEmpty,
      reason: '写确认落库',
    );
    final pendingConfirms = await client.invoke('task.confirm.pending');
    expect((pendingConfirms['confirmations'] as List), hasLength(1));

    final resolved = await client.invoke(
      'task.confirm.resolve',
      args: <String, dynamic>{
        'botId': 'bot_dev',
        'confirmId': 'confirm_1',
        'approved': true,
        'resolvedBy': 'ui:desktop',
      },
    );
    expect(resolved['confirmation']['status'], 'approved');
    await _waitUntil(
      () => peerFrames.any((f) => f['type'] == 'bot_confirm_result'),
      reason: 'peer 收到确认结果',
    );
    final confirmResult = peerFrames.lastWhere(
      (f) => f['type'] == 'bot_confirm_result',
    );
    expect(confirmResult['approved'], true);

    // 6. 取消任务并通知执行端。
    final cancelled = await client.invoke(
      'task.cancel',
      args: <String, dynamic>{'taskId': pendingTask['id'], 'byId': 'ui:1'},
    );
    expect(cancelled['task']['status'], 'canceled');
    await _waitUntil(
      () => peerFrames.any((f) => f['type'] == 'bot_task_cancel'),
      reason: 'peer 收到取消帧',
    );

    // 7. 任务列表与手动超时扫描命令。
    final listed = await client.invoke(
      'task.list',
      args: <String, dynamic>{'botId': 'bot_dev'},
    );
    expect((listed['tasks'] as List), hasLength(2));
    final sweep = await client.invoke('task.sweep');
    expect(sweep['timedOutTasks'], 0);

    // 8. 撤销 pin：立即断开该 peer 全部链路并拒绝在线。
    final revoked = await client.invoke(
      'hub.peers.revoke',
      args: <String, dynamic>{'peerId': 'dev_1'},
    );
    expect(revoked['revoked'], isTrue);
    expect(daemon.linkManager!.isOnline('dev_1'), isFalse);
    expect(daemon.peerStore!.find('dev_1')!.revoked, isTrue);
    final afterRevoke = await client.invoke('hub.link.status');
    expect(afterRevoke['peers'], isEmpty);
  });

  test('daemon 持久化设备密钥并在 status 暴露 Hub 公钥，重启身份不变', () async {
    final first = HubDaemon(
      paths: paths,
      enableChat: false,
      taskSweepInterval: null,
    );
    await first.start(primaryTerminalId: 'term_primary');
    final firstStatus = first.status();
    expect(firstStatus['hubKey'], isNotEmpty);
    expect(firstStatus['hubKeyId'], isNotEmpty);
    expect(paths.identityFile.existsSync(), isTrue);
    expect(first.identityKeys, isNotNull);
    final hubKey = firstStatus['hubKey'] as String;
    final hubKeyId = firstStatus['hubKeyId'] as String;
    await first.stop();

    final second = HubDaemon(
      paths: paths,
      enableChat: false,
      taskSweepInterval: null,
    );
    await second.start(primaryTerminalId: 'term_primary');
    addTearDown(second.stop);
    final secondStatus = second.status();
    expect(secondStatus['hubKey'], hubKey);
    expect(secondStatus['hubKeyId'], hubKeyId);
    expect(second.identityKeys!.keyId, hubKeyId);
  });

  test('task.submit 参数错误返回明确控制错误码', () async {
    final daemon = HubDaemon(
      paths: paths,
      enableChat: false,
      taskSweepInterval: null,
    );
    await daemon.start();
    final client = HubControlClient(paths);
    addTearDown(() async {
      await daemon.stop();
      client.close();
    });
    await expectLater(
      client.invoke(
        'task.submit',
        args: <String, dynamic>{
          'botId': 'bot_dev',
          'ownerTerminalId': 'dev_1',
          'capabilities': <String>['diary.list'],
          'writeCapabilities': <String>[],
          'actionId': 'not.allowed',
          'triggerMessageId': 'msg_x',
        },
      ),
      throwsA(
        isA<HubControlException>().having(
          (HubControlException e) => e.code,
          'code',
          'invalid_action',
        ),
      ),
    );
    await expectLater(
      client.invoke('task.get', args: <String, dynamic>{'taskId': 'missing'}),
      throwsA(
        isA<HubControlException>().having(
          (HubControlException e) => e.code,
          'code',
          'not_found',
        ),
      ),
    );
  });
}

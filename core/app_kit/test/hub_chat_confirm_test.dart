import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/services/hub/hub_chat_controller.dart';
import 'package:lgroup_hub_core/hub_core.dart';

Future<void> _waitUntil(
  FutureOr<bool> Function() condition, {
  Duration timeout = const Duration(seconds: 8),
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
  final StreamController<Map<String, dynamic>> _incoming =
      StreamController<Map<String, dynamic>>.broadcast();
  _MemoryLinkChannel? peer;
  bool closed = false;

  @override
  Stream<Map<String, dynamic>> get incoming => _incoming.stream;

  Future<void> deliver(Map<String, dynamic> frame) async {
    if (closed || _incoming.isClosed) {
      return;
    }
    _incoming.add(Map<String, dynamic>.from(frame));
  }

  @override
  Future<void> send(Map<String, dynamic> frame) async {
    if (closed) {
      return;
    }
    await peer?.deliver(frame);
  }

  @override
  Future<void> close() async {
    if (closed) {
      return;
    }
    closed = true;
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }
}

void main() {
  test('HubChatController 补弹确认卡：SSE 收到请求、一次性响应并回送执行端', () async {
    final temp = Directory.systemTemp.createTempSync('hub_chat_confirm_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final paths = HubPaths(temp.path);
    final daemon = HubDaemon(
      paths: paths,
      enableChat: false,
      taskSweepInterval: null,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);
    final controller = HubChatController(
      dataDirectory: temp,
      config: AppConfig(rootDirectory: temp),
      autoLaunchHub: false,
    );
    addTearDown(controller.dispose);
    await controller.connect();
    await _waitUntil(() => controller.isConnected, reason: 'Hub SSE 连接');

    // 配对并挂一条 LAN 链路（模拟分身执行端）。
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    daemon.peerStore!.pair(
      peerId: 'dev_1',
      kind: 'satellite',
      name: '书房分身',
      platform: 'linux',
      publicKey: peerKeys.signingPublicKeyBase64,
      keyId: peerKeys.keyId,
    );
    final hubChannel = _MemoryLinkChannel();
    final peerChannel = _MemoryLinkChannel();
    hubChannel.peer = peerChannel;
    peerChannel.peer = hubChannel;
    final hubId = daemon.identity!.hubId;
    const now = 1700000000000;
    final hubSession = HubLinkSession.forHub(
      channel: hubChannel,
      identity: hubKeys,
      hubId: hubId,
      peer: daemon.peerStore!.find('dev_1')!,
      transport: HubLinkTransport.lan,
      clock: () => DateTime.fromMillisecondsSinceEpoch(now),
      random: Random(1),
    );
    final peerSession = HubLinkSession.forPeer(
      channel: peerChannel,
      identity: peerKeys,
      hubId: hubId,
      hubPublicKey: hubKeys.signingPublicKeyBase64,
      deviceId: 'dev_1',
      transport: HubLinkTransport.lan,
      clock: () => DateTime.fromMillisecondsSinceEpoch(now),
      random: Random(2),
    );
    addTearDown(() async {
      await hubSession.close();
      await peerSession.close();
    });
    final peerFrames = <Map<String, dynamic>>[];
    final sub = peerSession.frames.listen(peerFrames.add);
    addTearDown(sub.cancel);
    await peerSession.start();
    await hubSession.start();
    expect(await hubSession.ready.timeout(const Duration(seconds: 5)), isTrue);
    expect(await daemon.attachLink('dev_1', hubSession), isTrue);

    // 名册设备同步：在线状态/就绪由 Hub 链路派生并推给客户端。
    daemon.deviceStore!.upsertDevice(
      botId: 'bot_dev',
      terminalId: 'dev_1',
      name: '书房分身',
      kind: 'satellite',
      capabilities: const <String>['diary.list', 'reminder.create'],
      writeCapabilities: const <String>['reminder.create'],
    );
    await _waitUntil(() => controller.devices.isNotEmpty, reason: '客户端加载设备名册');
    final device = controller.devices.single;
    expect(device.terminalId, 'dev_1');
    expect(device.botId, 'bot_dev');
    expect(device.name, '书房分身');
    expect(device.online, isTrue);
    expect(device.ready, isTrue);
    expect(device.capabilities, contains('diary.list'));

    // 派发结构化任务：经 Hub 任务引擎走 LAN 发给设备，结果经 SSE 回调。
    final taskResults = <List<String>>[];
    controller.onBotTaskResult =
        (String taskId, String status, String preview, String error) {
          taskResults.add(<String>[taskId, status, preview, error]);
        };
    final clientTaskId = controller.dispatchBotTask(
      botId: 'bot_dev',
      actionId: 'diary.list',
      instruction: '读取日记',
    );
    expect(clientTaskId, isNotNull);
    await _waitUntil(
      () => peerFrames.any((f) => f['type'] == 'bot_task'),
      reason: '设备收到 bot_task',
    );
    final botTask = peerFrames.lastWhere((f) => f['type'] == 'bot_task');
    expect(botTask['actionId'], 'diary.list');
    expect(botTask['instruction'], '读取日记');
    final serverTaskId = botTask['taskId'] as String;

    await peerSession.send(<String, dynamic>{
      'type': 'bot_task_result',
      'taskId': serverTaskId,
      'status': 'success',
      'preview': '今天 3 篇日记',
    });
    await _waitUntil(() => taskResults.isNotEmpty, reason: '客户端收到任务结果回调');
    expect(taskResults.last[0], clientTaskId);
    expect(taskResults.last[1], 'success');
    expect(taskResults.last[2], '今天 3 篇日记');
    expect(taskResults.last[3], isEmpty);

    // Hub 上已有在途任务（写确认归属该任务链路）。
    final task1 = daemon.taskEngine!.store.createTask(
      botId: 'bot_dev',
      triggerMessageId: 'msg_confirm_1',
      requesterId: 'ui:1',
      ownerTerminalId: 'dev_1',
      actionId: 'reminder.create',
      status: 'dispatched',
      approval: 'user',
      transport: 'lan',
    );

    // 执行端请求写确认：Hub 落库并广播事件，客户端补弹出确认卡。
    await peerSession.send(<String, dynamic>{
      'type': 'bot_confirm_request',
      'id': 'confirm_1',
      'botId': 'bot_dev',
      'taskId': task1.id,
      'actionLabel': '写提醒',
      'target': '7 点提醒',
      'requesterId': 'ui:1',
    });
    await _waitUntil(
      () => controller.pendingConfirms.isNotEmpty,
      reason: '客户端收到确认卡',
    );
    final pending = controller.pendingConfirms.single;
    expect(pending.id, 'confirm_1');
    expect(pending.confirm?.actionLabel, '写提醒');
    expect(pending.confirm?.target, '7 点提醒');
    expect(pending.confirm?.isActionable, isTrue);

    // 用户确认：客户端调用 task.confirm.resolve，执行端收到 bot_confirm_result。
    controller.respondBotConfirm(confirmId: 'confirm_1', approved: true);
    await _waitUntil(
      () => peerFrames.any((f) => f['type'] == 'bot_confirm_result'),
      reason: '执行端收到确认结果',
    );
    final resultFrame = peerFrames.lastWhere(
      (f) => f['type'] == 'bot_confirm_result',
    );
    expect(resultFrame['confirmId'], 'confirm_1');
    expect(resultFrame['approved'], true);
    expect(resultFrame['resolvedBy'], 'term_primary');
    await _waitUntil(
      () => controller.pendingConfirms.isEmpty,
      reason: '客户端待确认列表收敛',
    );
    expect(
      daemon.taskEngine!.store
          .getConfirmation(botId: 'bot_dev', confirmId: 'confirm_1')!
          .status,
      'approved',
    );

    // 重连补拉：新建一张待确认，重新连接后能恢复。
    final task2 = daemon.taskEngine!.store.createTask(
      botId: 'bot_dev',
      triggerMessageId: 'msg_confirm_2',
      requesterId: 'ui:1',
      ownerTerminalId: 'dev_1',
      actionId: 'reminder.create',
      status: 'dispatched',
      approval: 'user',
      transport: 'lan',
    );
    await peerSession.send(<String, dynamic>{
      'type': 'bot_confirm_request',
      'id': 'confirm_2',
      'botId': 'bot_dev',
      'taskId': task2.id,
      'actionLabel': '删除提醒',
      'target': '旧提醒',
      'requesterId': 'ui:1',
    });
    await _waitUntil(
      () => controller.pendingConfirms.any((m) => m.id == 'confirm_2'),
      reason: '第二张确认卡到达',
    );
    await controller.disconnect();
    controller.respondBotConfirm(confirmId: 'confirm_2', approved: false);
    await controller.connect();
    await _waitUntil(
      () => controller.isConnected && controller.pendingConfirms.isNotEmpty,
      reason: '重连补拉待确认',
    );
    expect(controller.pendingConfirms.map((m) => m.id), contains('confirm_2'));
  });
}

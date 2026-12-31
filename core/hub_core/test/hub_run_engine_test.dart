import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

class _FakeLinkPort implements HubTaskLinkPort {
  final Map<String, String> transports = <String, String>{};
  final List<({String peerId, String transport, Map<String, dynamic> frame})>
  sent = <({String peerId, String transport, Map<String, dynamic> frame})>[];
  bool acceptSend = true;

  @override
  String? pickTransport(String peerId) => transports[peerId];

  @override
  Future<bool> sendFrame(
    String peerId,
    String transport,
    Map<String, dynamic> frame,
  ) async {
    sent.add((
      peerId: peerId,
      transport: transport,
      frame: Map<String, dynamic>.from(frame),
    ));
    return acceptSend;
  }
}

void main() {
  late Directory temp;
  late HubDatabase db;
  late HubEventBus events;
  late HubRoom room;
  late HubRunStore runStore;
  late HubTaskStore taskStore;
  late HubTaskEngine taskEngine;
  late HubRoomTaskProjector projector;
  late HubRunEngine runEngine;
  late _FakeLinkPort port;
  late HubTopic topic;
  late HubMessage trigger;
  var now = 10000;

  DateTime clock() => DateTime.fromMillisecondsSinceEpoch(now);

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_run_engine_');
    db = HubDatabase.open(HubPaths(temp.path).databaseFile);
    events = HubEventBus();
    room = HubRoom(db, events: events, clock: clock);
    runStore = HubRunStore(db, clock: clock);
    taskStore = HubTaskStore(db, clock: clock);
    port = _FakeLinkPort();
    projector = HubRoomTaskProjector(
      room: room,
      store: taskStore,
      botNameResolver: (botId) => switch (botId) {
        'bot_dev1' => '书房分身',
        'bot_dev2' => '客厅分身',
        _ => '',
      },
    );
    taskEngine = HubTaskEngine(
      store: taskStore,
      linkPort: port,
      events: events,
      projector: projector,
      clock: clock,
    );
    runEngine = HubRunEngine(
      runs: runStore,
      taskEngine: taskEngine,
      projector: projector,
      events: events,
      clock: clock,
    );
    topic = room.createTopic(
      room: 'lobby',
      name: '任务群',
      kind: 'group',
      createdBy: 'ui:1',
    );
    trigger = room.appendMessage(
      room: 'lobby',
      topicId: topic.id,
      senderId: 'ui:1',
      text: '帮我跑个多步任务',
    );
  });

  tearDown(() async {
    await events.close();
    db.close();
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  List<HubRunStepSpec> twoSteps() => const <HubRunStepSpec>[
    HubRunStepSpec(
      actionId: 'diary.list',
      instruction: '读取日记',
      ownerTerminalId: 'dev_1',
    ),
    HubRunStepSpec(
      actionId: 'reminder.create',
      instruction: '创建提醒',
      botId: 'bot_dev2',
      botName: '客厅分身',
      ownerTerminalId: 'dev_2',
      args: <String, dynamic>{'text': '7 点提醒'},
    ),
  ];

  test('多步 run：逐步派发、跨 bot 推进、进度卡投影与终态保留', () async {
    port.transports['dev_1'] = 'lan';
    port.transports['dev_2'] = 'lan';
    final run = await runEngine.startRun(
      botId: 'bot_dev1',
      botName: '书房分身',
      ownerTerminalId: 'dev_1',
      requesterId: 'ui:1',
      topicId: topic.id,
      triggerMessageId: trigger.id,
      instruction: '整理任务',
      steps: twoSteps(),
    );
    expect(run, isNotNull);
    expect(run!.status, 'running');
    expect(run.cardMessageId, 'prog_run_${run.runId}');
    final steps = runStore.listSteps(run.runId);
    expect(steps, hasLength(2));
    expect(steps[0].status, 'running');
    expect(steps[0].taskId, isNotEmpty);
    expect(steps[1].status, 'pending');

    expect(port.sent, hasLength(1));
    expect(port.sent.single.peerId, 'dev_1');
    expect(port.sent.single.frame['type'], 'bot_task');
    expect(port.sent.single.frame['taskId'], steps[0].taskId);
    expect(port.sent.single.frame['actionId'], 'diary.list');

    final card = room.getMessage(run.cardMessageId)!;
    expect(card.kind, 'bot');
    expect(card.topicId, topic.id);
    expect(card.progress!['runId'], run.runId);
    expect(card.progress!['status'], 'running');
    expect(card.progress!['label'], '书房分身 · 任务');
    final cardSteps = (card.progress!['steps'] as List).cast<Map>();
    expect(cardSteps, hasLength(2));
    expect(cardSteps[0]['status'], 'running');
    expect(cardSteps[1]['status'], 'pending');
    final taskCard = room.getMessage('prog_${steps[0].taskId}');
    expect(taskCard, isNotNull);
    expect(taskCard!.topicId, topic.id);
    expect(taskCard.progress!['taskId'], steps[0].taskId);

    now += 100;
    taskEngine.handleIncomingFrame('dev_1', <String, dynamic>{
      'type': 'bot_task_result',
      'taskId': steps[0].taskId,
      'status': 'success',
      'preview': '找到 2 篇日记',
    });
    await runEngine.idle;
    final afterFirst = runStore.listSteps(run.runId);
    expect(afterFirst[0].status, 'succeeded');
    expect(afterFirst[0].summary, '找到 2 篇日记');
    expect(afterFirst[1].status, 'running');
    expect(afterFirst[1].taskId, isNotEmpty);
    expect(port.sent, hasLength(2));
    expect(port.sent.last.peerId, 'dev_2');
    expect(port.sent.last.frame['botId'], 'bot_dev2');
    expect(port.sent.last.frame['actionId'], 'reminder.create');
    expect(runStore.getRun(run.runId)!.status, 'running');
    final midCard = room.getMessage(run.cardMessageId)!;
    expect(midCard.localSeq, card.localSeq);
    expect(midCard.rev, greaterThan(card.rev));
    expect(
      ((midCard.progress!['steps'] as List)[1] as Map)['status'],
      'running',
    );

    now += 100;
    taskEngine.handleIncomingFrame('dev_2', <String, dynamic>{
      'type': 'bot_task_result',
      'taskId': afterFirst[1].taskId,
      'status': 'success',
      'preview': '提醒已创建',
    });
    await runEngine.idle;
    final done = runStore.getRun(run.runId)!;
    expect(done.status, 'succeeded');
    final doneSteps = runStore.listSteps(run.runId);
    expect(doneSteps.every((step) => step.status == 'succeeded'), isTrue);
    expect(doneSteps[1].summary, '提醒已创建');
    expect(runStore.listRuns().map((r) => r.runId), contains(run.runId));
    final doneCard = room.getMessage(done.cardMessageId)!;
    expect(doneCard.progress!['status'], 'success');
    expect(doneCard.progress!['runStatus'], 'succeeded');
    expect(room.getMessage('prog_${afterFirst[1].taskId}'), isNotNull);
  });

  test('取消 run：在途步骤任务发 cancel，剩余步骤与 run 收敛 canceled 并投影', () async {
    port.transports['dev_1'] = 'lan';
    port.transports['dev_2'] = 'lan';
    final run = await runEngine.startRun(
      botId: 'bot_dev1',
      ownerTerminalId: 'dev_1',
      requesterId: 'ui:1',
      topicId: topic.id,
      triggerMessageId: trigger.id,
      instruction: '可取消任务',
      steps: twoSteps(),
    );
    final canceled = await runEngine.cancelRun(run!.runId, byId: 'ui:1');
    expect(canceled!.status, 'canceled');
    final steps = runStore.listSteps(run.runId);
    expect(steps[0].status, 'canceled');
    expect(steps[1].status, 'canceled');
    expect(steps[1].summary, '运行已终止');
    expect(
      port.sent.where((item) => item.frame['type'] == 'bot_task_cancel'),
      hasLength(1),
    );
    expect(
      port.sent
          .lastWhere((item) => item.frame['type'] == 'bot_task_cancel')
          .frame['taskId'],
      steps[0].taskId,
    );
    final card = room.getMessage(run.cardMessageId)!;
    expect(card.progress!['status'], 'canceled');
    expect(card.progress!['runStatus'], 'canceled');
    // 重复取消无副作用。
    final sentBefore = port.sent.length;
    await runEngine.cancelRun(run.runId);
    expect(port.sent.length, sentBefore);
  });

  test('run 超时扫描：当前步骤与任务收敛 timeout，卡片落终态', () async {
    port.transports['dev_1'] = 'lan';
    port.transports['dev_2'] = 'lan';
    final run = await runEngine.startRun(
      botId: 'bot_dev1',
      ownerTerminalId: 'dev_1',
      requesterId: 'ui:1',
      topicId: topic.id,
      triggerMessageId: trigger.id,
      instruction: '超时任务',
      ttl: const Duration(seconds: 1),
      steps: twoSteps(),
    );
    final step0TaskId = runStore.listSteps(run!.runId)[0].taskId;
    now += 2000;
    final sweep = runEngine.sweepExpired();
    expect(sweep.timedOutRuns, 1);
    final expired = runStore.getRun(run.runId)!;
    expect(expired.status, 'timeout');
    final steps = runStore.listSteps(run.runId);
    expect(steps[0].status, 'timeout');
    expect(steps[1].status, 'canceled');
    expect(taskStore.getTask(step0TaskId)!.status, 'timeout');
    final card = room.getMessage(run.cardMessageId)!;
    expect(card.progress!['status'], 'timeout');
    expect(card.progress!['runStatus'], 'timeout');
    expect(runEngine.sweepExpired().timedOutRuns, 0);
  });

  test('重启恢复：残留 run/step 标记 interrupted，进度卡投影回中断终态', () async {
    final dir = Directory.systemTemp.createTempSync('hub_run_restart_');
    addTearDown(() {
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    });
    final dbFile = HubPaths(dir.path).databaseFile;
    final clock = () => DateTime.fromMillisecondsSinceEpoch(10000);
    final db1 = HubDatabase.open(dbFile);
    final events1 = HubEventBus();
    final room1 = HubRoom(db1, events: events1, clock: clock);
    final runs1 = HubRunStore(db1, clock: clock);
    final tasks1 = HubTaskStore(db1, clock: clock);
    final port1 = _FakeLinkPort()..transports['dev_1'] = 'lan';
    final taskEngine1 = HubTaskEngine(
      store: tasks1,
      linkPort: port1,
      events: events1,
      clock: clock,
    );
    final projector1 = HubRoomTaskProjector(room: room1, store: tasks1);
    final engine1 = HubRunEngine(
      runs: runs1,
      taskEngine: taskEngine1,
      projector: projector1,
      events: events1,
      clock: clock,
    );
    final topic1 = room1.createTopic(
      room: 'lobby',
      name: '任务群',
      createdBy: 'ui:1',
    );
    final trigger1 = room1.appendMessage(
      room: 'lobby',
      topicId: topic1.id,
      senderId: 'ui:1',
      text: '跨重启任务',
    );
    final run = await engine1.startRun(
      botId: 'bot_dev1',
      ownerTerminalId: 'dev_1',
      requesterId: 'ui:1',
      topicId: topic1.id,
      triggerMessageId: trigger1.id,
      instruction: '重启前',
      steps: twoSteps(),
    );
    final cardId = run!.cardMessageId;
    expect(room1.getMessage(cardId)!.progress!['runStatus'], 'running');
    await events1.close();
    db1.close();

    final db2 = HubDatabase.open(dbFile);
    final events2 = HubEventBus();
    addTearDown(() async {
      await events2.close();
      db2.close();
    });
    final room2 = HubRoom(db2, events: events2, clock: clock);
    final runs2 = HubRunStore(db2, clock: clock);
    expect(runs2.markInterrupted(), 1);
    expect(runs2.getRun(run.runId)!.status, 'interrupted');
    expect(
      runs2.listSteps(run.runId).every((step) => step.status == 'interrupted'),
      isTrue,
    );
    expect(room2.getMessage(cardId), isNotNull, reason: '重启后进度卡仍在本地库');

    final tasks2 = HubTaskStore(db2, clock: clock);
    final taskEngine2 = HubTaskEngine(
      store: tasks2,
      linkPort: _FakeLinkPort(),
      events: events2,
      clock: clock,
    );
    final projector2 = HubRoomTaskProjector(room: room2, store: tasks2);
    final engine2 = HubRunEngine(
      runs: runs2,
      taskEngine: taskEngine2,
      projector: projector2,
      events: events2,
      clock: clock,
    );
    expect(engine2.projectInterruptedRuns(), 1);
    final recovered = room2.getMessage(cardId)!;
    expect(recovered.progress!['runStatus'], 'interrupted');
    expect(recovered.progress!['status'], 'failed');
    expect(recovered.progress!['note'], contains('中断'));
    expect(
      room2.listMessages(topicId: topic1.id).messages.map((m) => m.id),
      contains(cardId),
    );
    expect(runs2.getRun(run.runId)!.status, 'interrupted');
  });

  test('确认卡本地落 messages：创建/批准/过期都更新同一行', () async {
    port.transports['dev_1'] = 'lan';
    final pending = await taskEngine.submitTask(
      HubTaskSubmitRequest(
        botId: 'bot_dev1',
        botName: '书房分身',
        ownerTerminalId: 'dev_1',
        capabilities: const <String>{'reminder.create'},
        writeCapabilities: const <String>{'reminder.create'},
        approvalMode: HubTaskApprovalMode.confirm,
        actionId: 'reminder.create',
        instruction: '创建提醒',
        requesterId: 'ui:1',
        triggerMessageId: trigger.id,
        topicId: topic.id,
        review: const HubTaskReview(verdict: 'approve'),
      ),
    );
    expect(pending.status, 'pending_approval');
    final run = await taskEngine.resolveApproval(
      taskId: pending.id,
      approved: true,
      isWriteOverride: true,
    );
    expect(run.status, 'dispatched');

    taskEngine.handleIncomingFrame('dev_1', <String, dynamic>{
      'type': 'bot_confirm_request',
      'id': 'confirm_1',
      'botId': 'bot_dev1',
      'taskId': run.id,
      'actionLabel': '写提醒',
      'target': '7 点提醒',
      'requesterId': 'ui:1',
    });
    final messageId = HubRoomTaskProjector.confirmationMessageId(
      'bot_dev1',
      'confirm_1',
    );
    final card = room.getMessage(messageId)!;
    expect(card.kind, 'confirm');
    expect(card.topicId, topic.id);
    expect(card.text, contains('写提醒'));
    final meta = card.meta!;
    expect(meta['confirmationId'], 'confirm_1');
    expect((meta['confirm'] as Map)['status'], 'pending');
    expect((meta['confirm'] as Map)['actionLabel'], '写提醒');
    expect((meta['confirm'] as Map)['target'], '7 点提醒');
    expect(card.toJson()['confirm'], isA<Map>());

    now += 100;
    await taskEngine.resolveConfirmation(
      botId: 'bot_dev1',
      confirmId: 'confirm_1',
      approved: true,
      resolvedBy: 'ui:desktop',
    );
    final resolvedCard = room.getMessage(messageId)!;
    expect(resolvedCard.localSeq, card.localSeq);
    expect(resolvedCard.rev, greaterThan(card.rev));
    expect((resolvedCard.meta!['confirm'] as Map)['status'], 'approved');
    expect(
      (resolvedCard.meta!['confirm'] as Map)['responderName'],
      'ui:desktop',
    );

    taskEngine.handleIncomingFrame('dev_1', <String, dynamic>{
      'type': 'bot_confirm_request',
      'id': 'confirm_2',
      'botId': 'bot_dev1',
      'taskId': run.id,
      'actionLabel': '写提醒',
      'target': '8 点提醒',
    });
    final secondId = HubRoomTaskProjector.confirmationMessageId(
      'bot_dev1',
      'confirm_2',
    );
    expect(
      (room.getMessage(secondId)!.meta!['confirm'] as Map)['status'],
      'pending',
    );
    now += HubTaskPolicy.confirmTtl.inMilliseconds + 1;
    taskEngine.sweepExpired();
    final expiredCard = room.getMessage(secondId)!;
    expect((expiredCard.meta!['confirm'] as Map)['status'], 'expired');
    expect(expiredCard.text, contains('已过期'));
  });
}

import 'dart:async';
import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

class _FakeLinkPort implements HubTaskLinkPort {
  _FakeLinkPort();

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
  late HubTaskStore store;
  late _FakeLinkPort port;
  late HubTaskEngine engine;
  var now = 10000;

  const capabilities = <String>{
    'diary.list',
    'reminder.create',
    'runtime.run',
    'runtime.shell',
    'app.install',
    'app.invoke',
  };
  const writeCapabilities = <String>{
    'reminder.create',
    'runtime.run',
    'runtime.shell',
    'app.install',
    'app.invoke',
  };

  HubTaskSubmitRequest request({
    String actionId = 'diary.list',
    Map<String, dynamic> args = const <String, dynamic>{},
    HubTaskApprovalMode mode = HubTaskApprovalMode.confirm,
    HubTaskReview review = const HubTaskReview(verdict: 'approve'),
    bool allowWriteAuto = false,
    bool allowMediumAuto = false,
    Object? userConfirmed,
    String trigger = 'msg_1',
    String owner = 'dev_1',
  }) => HubTaskSubmitRequest(
    botId: 'bot_dev',
    botName: '书房分身',
    ownerTerminalId: owner,
    capabilities: capabilities,
    writeCapabilities: writeCapabilities,
    approvalMode: mode,
    allowWriteAuto: allowWriteAuto,
    allowMediumAuto: allowMediumAuto,
    actionId: actionId,
    args: args,
    instruction: '执行 $actionId',
    requesterId: 'ui:1',
    triggerMessageId: trigger,
    review: review,
    userConfirmed: userConfirmed,
  );

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_task_engine_');
    db = HubDatabase.open(HubPaths(temp.path).databaseFile);
    events = HubEventBus();
    store = HubTaskStore(
      db,
      clock: () => DateTime.fromMillisecondsSinceEpoch(now),
    );
    port = _FakeLinkPort();
    engine = HubTaskEngine(
      store: store,
      linkPort: port,
      events: events,
      clock: () => DateTime.fromMillisecondsSinceEpoch(now),
    );
  });

  tearDown(() async {
    await events.close();
    db.close();
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('无链路时直接收敛失败：不排队等云端', () async {
    final task = await engine.submitTask(request());
    expect(task.status, 'failed');
    expect(task.error, '分身未连接主终端');
    expect(task.transport, 'none');
    expect(port.sent, isEmpty);
    expect(store.listEvents(task.id).map((e) => e.kind), <String>['status']);
  });

  test('只读任务经 LAN 派发：落库、事件、bot_task 帧与执行端二次校验字段', () async {
    port.transports['dev_1'] = 'lan';
    final emitted = <Map<String, dynamic>>[];
    final sub = events.stream.listen(emitted.add);
    addTearDown(sub.cancel);

    final task = await engine.submitTask(request());
    expect(task.status, 'dispatched');
    expect(task.approval, 'trusted');
    expect(task.transport, 'lan');
    expect(task.expiresAtMs, now + Duration(hours: 24).inMilliseconds);
    expect(port.sent.single.peerId, 'dev_1');
    expect(port.sent.single.transport, 'lan');
    final frame = port.sent.single.frame;
    expect(frame['type'], 'bot_task');
    expect(frame['taskId'], task.id);
    expect(frame['botId'], 'bot_dev');
    expect(frame['actionId'], 'diary.list');
    expect(frame['requesterId'], 'ui:1');
    expect(frame['triggerMessageId'], 'msg_1');
    expect(frame['approval'], 'trusted');
    expect(store.listEvents(task.id).map((e) => e.kind), <String>[
      'dispatched',
    ]);
    expect(emitted.map((e) => e['type']), contains('task.created'));
    expect(emitted.map((e) => e['type']), contains('task.updated'));

    // 同触发消息重发幂等：不新建任务、不重复发帧。
    final replay = await engine.submitTask(request());
    expect(replay.id, task.id);
    expect(port.sent.length, 1);
  });

  test('确认模式写操作先 pending_approval；批准后派发、拒绝收敛 rejected', () async {
    port.transports['dev_1'] = 'lan';
    final emitted = <Map<String, dynamic>>[];
    final sub = events.stream.listen(emitted.add);
    addTearDown(sub.cancel);

    final pending = await engine.submitTask(
      request(actionId: 'reminder.create', trigger: 'msg_w1'),
    );
    expect(pending.status, 'pending_approval');
    expect(pending.approval, 'user');
    expect(pending.expiresAtMs, now + HubTaskPolicy.approvalTtl.inMilliseconds);
    expect(port.sent, isEmpty);
    expect(
      emitted.where((e) => e['type'] == 'task.approval_required').length,
      1,
    );

    now = 11000;
    final approved = await engine.resolveApproval(
      taskId: pending.id,
      approved: true,
      resolvedBy: 'ui:1',
    );
    expect(approved.status, 'dispatched');
    expect(approved.approval, 'user');
    expect(approved.transport, 'lan');
    expect(port.sent.single.frame['approval'], 'user');
    expect(store.listEvents(pending.id).map((e) => e.kind), <String>[
      'status',
      'dispatched',
    ]);

    final pending2 = await engine.submitTask(
      request(actionId: 'reminder.create', trigger: 'msg_w2'),
    );
    final rejected = await engine.resolveApproval(
      taskId: pending2.id,
      approved: false,
      resolvedBy: 'ui:1',
    );
    expect(rejected.status, 'rejected');
    expect(rejected.error, '用户拒绝了任务');

    await expectLater(
      engine.resolveApproval(taskId: rejected.id, approved: true),
      throwsA(
        isA<HubTaskException>().having(
          (HubTaskException e) => e.code,
          'code',
          'invalid_state',
        ),
      ),
    );
    await expectLater(
      engine.resolveApproval(taskId: 'missing', approved: true),
      throwsA(isA<HubTaskException>()),
    );
  });

  test('批准后链路仍不可用收敛失败；审批期间离线仍可先建审批卡', () async {
    port.transports.remove('dev_1');
    final pending = await engine.submitTask(
      request(actionId: 'reminder.create', trigger: 'msg_offline'),
    );
    expect(pending.status, 'pending_approval');
    final failed = await engine.resolveApproval(
      taskId: pending.id,
      approved: true,
    );
    expect(failed.status, 'failed');
    expect(failed.error, '分身未连接主终端');
  });

  test('复核拒绝、动作不在白名单、参数/脚本超限被拒', () async {
    await expectLater(
      engine.submitTask(request(actionId: 'not.allowed')),
      throwsA(
        isA<HubTaskException>().having(
          (HubTaskException e) => e.code,
          'code',
          'invalid_action',
        ),
      ),
    );
    await expectLater(
      engine.submitTask(
        request(
          mode: HubTaskApprovalMode.auto,
          review: const HubTaskReview(verdict: 'reject', reason: '越权'),
        ),
      ),
      throwsA(
        isA<HubTaskException>().having(
          (HubTaskException e) => e.message,
          'message',
          contains('越权'),
        ),
      ),
    );
    await expectLater(
      engine.submitTask(
        request(
          args: <String, dynamic>{
            'big': 'x' * (HubTaskPolicy.maxArgsJsonLength + 1),
          },
        ),
      ),
      throwsA(
        isA<HubTaskException>().having(
          (HubTaskException e) => e.code,
          'code',
          'invalid_args',
        ),
      ),
    );
  });

  test('自动写任务按策略直接派发；userConfirmed 应用管理放行', () async {
    port.transports['dev_1'] = 'relay';
    final auto = await engine.submitTask(
      request(
        actionId: 'reminder.create',
        mode: HubTaskApprovalMode.auto,
        allowWriteAuto: true,
        trigger: 'msg_auto',
      ),
    );
    expect(auto.status, 'dispatched');
    expect(auto.approval, 'llm');
    expect(auto.transport, 'relay');
    expect(auto.expiresAtMs, now + HubTaskPolicy.writeTaskTtl.inMilliseconds);

    final install = await engine.submitTask(
      request(
        actionId: 'app.install',
        args: <String, dynamic>{'app': 'wechat'},
        mode: HubTaskApprovalMode.confirm,
        userConfirmed: true,
        trigger: 'msg_install',
      ),
    );
    expect(install.status, 'dispatched');
    expect(install.approval, 'user');

    // 同设备同应用在途复用。
    final dup = await engine.submitTask(
      request(
        actionId: 'app.install',
        args: <String, dynamic>{'app': 'wechat'},
        userConfirmed: true,
        trigger: 'msg_install_2',
      ),
    );
    expect(dup.id, install.id);
  });

  test('执行帧收敛：accepted → running → progress → result；终态后迟到帧忽略', () async {
    port.transports['dev_1'] = 'lan';
    final task = await engine.submitTask(request());
    final emitted = <Map<String, dynamic>>[];
    final sub = events.stream.listen(emitted.add);
    addTearDown(sub.cancel);

    // 其他设备的帧被拒。
    expect(
      engine.handleIncomingFrame('dev_other', <String, dynamic>{
        'type': 'bot_task_accepted',
        'taskId': task.id,
      }),
      isFalse,
    );

    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_accepted',
        'taskId': task.id,
        'clientTaskId': 'ct_1',
      }),
      isTrue,
    );
    expect(store.getTask(task.id)!.status, 'running');

    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': task.id,
        'status': 'progress',
        'note': '正在读取日记',
        'phase': 'reading',
        'seq': 2,
      }),
      isTrue,
    );
    expect(store.getTask(task.id)!.progress, '正在读取日记');

    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_progress',
        'taskId': task.id,
        'note': '整理结果',
      }),
      isTrue,
    );
    expect(store.getTask(task.id)!.progress, '整理结果');

    // status(success) 被忽略：成功只能走 bot_task_result。
    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': task.id,
        'status': 'success',
      }),
      isFalse,
    );
    expect(store.getTask(task.id)!.status, 'running');

    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_result',
        'taskId': task.id,
        'status': 'success',
        'preview': '今天的日记 3 篇',
        'fullText': '{"ok":true}',
      }),
      isTrue,
    );
    final done = store.getTask(task.id)!;
    expect(done.status, 'success');
    expect(done.progress, '已完成');
    expect(done.error, isNull);
    expect(store.listEvents(task.id).map((e) => e.kind), <String>[
      'dispatched',
      'accepted',
      'status',
      'progress',
      'result',
    ]);
    expect(emitted.where((e) => e['type'] == 'task.result').length, 1);

    // 终态后迟到帧忽略。
    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_result',
        'taskId': task.id,
        'status': 'failed',
        'error': 'late',
      }),
      isFalse,
    );
    expect(store.getTask(task.id)!.status, 'success');
  });

  test('失败状态帧带 note 与默认文案收敛', () async {
    port.transports['dev_1'] = 'lan';
    final task = await engine.submitTask(request(actionId: 'reminder.create'));
    // 写任务在 confirm 模式默认待审批；先批准。
    final run = await engine.resolveApproval(taskId: task.id, approved: true);
    expect(run.status, 'dispatched');
    engine.handleIncomingFrame('dev_1', <String, dynamic>{
      'type': 'bot_task_status',
      'taskId': task.id,
      'status': 'failed',
    });
    final failed = store.getTask(task.id)!;
    expect(failed.status, 'failed');
    expect(failed.error, '执行失败');

    final t2 = await engine.submitTask(request(trigger: 'msg_timeout'));
    engine.handleIncomingFrame('dev_1', <String, dynamic>{
      'type': 'bot_task_status',
      'taskId': t2.id,
      'status': 'timeout',
      'note': '超过 90 秒',
    });
    expect(store.getTask(t2.id)!.error, '超过 90 秒');
  });

  test('写确认：请求落库并广播、只解析一次、结果回执行端', () async {
    port.transports['dev_1'] = 'lan';
    final task = await engine.submitTask(request(actionId: 'reminder.create'));
    final run = await engine.resolveApproval(taskId: task.id, approved: true);
    final emitted = <Map<String, dynamic>>[];
    final sub = events.stream.listen(emitted.add);
    addTearDown(sub.cancel);

    engine.handleIncomingFrame('dev_1', <String, dynamic>{
      'type': 'bot_confirm_request',
      'id': 'confirm_1',
      'botId': 'bot_dev',
      'taskId': run.id,
      'actionLabel': '写提醒',
      'target': '7 点提醒',
      'requesterId': 'ui:1',
    });
    final pending = store.getConfirmation(
      botId: 'bot_dev',
      confirmId: 'confirm_1',
    )!;
    expect(pending.status, 'pending');
    expect(pending.actionLabel, '写提醒');
    expect(emitted.where((e) => e['type'] == 'confirm.requested').length, 1);

    // 重复请求幂等。
    engine.handleIncomingFrame('dev_1', <String, dynamic>{
      'type': 'bot_confirm_request',
      'confirmId': 'confirm_1',
      'botId': 'bot_dev',
      'taskId': run.id,
    });
    expect(store.listPendingConfirmations().length, 1);

    final resolved = await engine.resolveConfirmation(
      botId: 'bot_dev',
      confirmId: 'confirm_1',
      approved: true,
      resolvedBy: 'ui:desktop',
    );
    expect(resolved!.status, 'approved');
    final resultFrame = port.sent.last.frame;
    expect(resultFrame['type'], 'bot_confirm_result');
    expect(resultFrame['confirmId'], 'confirm_1');
    expect(resultFrame['approved'], true);
    expect(emitted.where((e) => e['type'] == 'confirm.resolved').length, 1);
    expect(store.listEvents(run.id).map((e) => e.kind), contains('confirm'));

    // 重复响应不改状态、不重发帧。
    final sentBefore = port.sent.length;
    final again = await engine.resolveConfirmation(
      botId: 'bot_dev',
      confirmId: 'confirm_1',
      approved: false,
      resolvedBy: 'ui:other',
    );
    expect(again!.status, 'approved');
    expect(port.sent.length, sentBefore);
    expect(
      await engine.resolveConfirmation(
        botId: 'bot_dev',
        confirmId: 'missing',
        approved: true,
      ),
      isNull,
    );
  });

  test('取消任务：终态、事件与 bot_task_cancel 帧；重复取消无副作用', () async {
    port.transports['dev_1'] = 'lan';
    final task = await engine.submitTask(request());
    final cancelled = await engine.cancelTask(task.id, byId: 'ui:1');
    expect(cancelled!.status, 'canceled');
    expect(cancelled.error, '已取消');
    expect(port.sent.last.frame['type'], 'bot_task_cancel');
    expect(port.sent.last.frame['taskId'], task.id);
    expect(store.listEvents(task.id).map((e) => e.kind), <String>[
      'dispatched',
      'cancel',
    ]);

    final sentBefore = port.sent.length;
    final again = await engine.cancelTask(task.id, byId: 'ui:1');
    expect(again!.status, 'canceled');
    expect(port.sent.length, sentBefore);
    expect(await engine.cancelTask('missing'), isNull);
  });

  test('超时扫描：仅待审批/待处理过期收敛，已派发/执行中不被掐断，过期确认卡置 expired', () async {
    port.transports['dev_1'] = 'lan';
    final pending = await engine.submitTask(
      request(actionId: 'reminder.create', trigger: 'msg_pending'),
    );
    final dispatched = await engine.submitTask(
      request(trigger: 'msg_dispatch'),
    );
    final waiting = store.createTask(
      botId: 'bot_dev',
      triggerMessageId: 'msg_waiting',
      actionId: 'diary.list',
      status: 'pending',
      expiresAtMs: now + 100,
    );
    store.createConfirmation(
      botId: 'bot_dev',
      confirmId: 'confirm_old',
      taskId: dispatched.id,
    );

    now += HubTaskPolicy.readTaskTtl.inMilliseconds + 1;
    final sweep = engine.sweepExpired();
    expect(sweep.timedOutTasks, 2);
    expect(sweep.expiredConfirmations, 1);
    expect(store.getTask(pending.id)!.status, 'expired');
    expect(store.getTask(pending.id)!.error, '确认超时');
    expect(store.getTask(waiting.id)!.status, 'timeout');
    expect(store.getTask(waiting.id)!.error, '任务超时');
    expect(store.getTask(dispatched.id)!.status, 'dispatched');
    expect(
      store.getConfirmation(botId: 'bot_dev', confirmId: 'confirm_old')!.status,
      'expired',
    );
    expect(store.listActiveTasks().map((t) => t.id), <String>[dispatched.id]);
    expect(engine.sweepExpired().timedOutTasks, 0);
  });

  test('Peer 重连按同 taskId 重发未终态任务，不改任务 id、不重复审批', () async {
    port.transports['dev_1'] = 'lan';
    final dispatched = await engine.submitTask(request(trigger: 'msg_1'));
    final pending = await engine.submitTask(
      request(actionId: 'reminder.create', trigger: 'msg_2'),
    );
    final done = await engine.submitTask(request(trigger: 'msg_3'));
    engine.handleIncomingFrame('dev_1', <String, dynamic>{
      'type': 'bot_task_result',
      'taskId': done.id,
      'status': 'success',
    });
    port.sent.clear();

    port.transports['dev_1'] = 'relay';
    final count = await engine.redispatchPeer('dev_1');
    expect(count, 1);
    expect(port.sent.single.transport, 'relay');
    expect(port.sent.single.frame['type'], 'bot_task');
    expect(port.sent.single.frame['taskId'], dispatched.id);
    expect(port.sent.single.frame['taskId'], isNot(done.id));
    expect(store.getTask(dispatched.id)!.transport, 'relay');
    expect(store.getTask(dispatched.id)!.status, 'dispatched');
    expect(store.getTask(pending.id)!.status, 'pending_approval');
    expect(store.listEvents(dispatched.id).last.payload['redispatch'], isTrue);
    expect(await engine.redispatchPeer('offline_peer'), 0);
  });

  test('P6 入站事件/交互/产物落库，交互回答转发 bot_task_input 且幂等', () async {
    port.transports['dev_1'] = 'lan';
    final task = await engine.submitTask(
      HubTaskSubmitRequest(
        botId: 'bot_dev',
        botName: '书房分身',
        ownerTerminalId: 'dev_1',
        capabilities: capabilities,
        writeCapabilities: writeCapabilities,
        approvalMode: HubTaskApprovalMode.trust,
        actionId: 'app.invoke',
        args: const <String, dynamic>{
          'app': 'opencode',
          'action': 'opencode.run',
          'args': <String, dynamic>{'instruction': '整理需求'},
        },
        instruction: '整理需求',
        requesterId: 'ui:1',
        triggerMessageId: 'msg_p6',
        topicId: 'topic_1',
        projectId: 'proj_1',
        scopeType: 'workspace',
        scopeId: 'ws_1',
        appId: 'opencode',
        attachments: const <Map<String, dynamic>>[
          <String, dynamic>{'id': 'f1', 'name': 'a.md', 'url': '/files/u/r/f1'},
        ],
      ),
    );
    expect(task.topicId, 'topic_1');
    expect(task.projectId, 'proj_1');
    expect(task.scopeType, 'workspace');
    expect(task.scopeId, 'ws_1');
    final frame = port.sent.last.frame;
    expect(frame['topicId'], 'topic_1');
    expect(frame['projectId'], 'proj_1');
    expect(frame['scopeType'], 'workspace');
    expect(frame['scopeId'], 'ws_1');
    expect((frame['attachments'] as List<dynamic>).length, 1);

    final handled = engine.handleIncomingFrame('dev_1', <String, dynamic>{
      'type': 'bot_task_status',
      'taskId': task.id,
      'status': 'progress',
      'note': '调用工具',
      'phase': 'tool_call',
      'seq': 1,
      'event': <String, dynamic>{
        'seq': 1,
        'kind': 'tool_call',
        'phase': 'tool_call',
        'tool': 'Read',
      },
      'interaction': <String, dynamic>{
        'interactionId': 'int_1',
        'kind': 'question',
        'prompt': '继续？',
        'options': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'yes', 'label': '继续'},
        ],
      },
      'artifact': <String, dynamic>{
        'id': 'art_1',
        'name': 'report.pdf',
        'size': 10,
        'url': '/files/u/r/art_1',
      },
    });
    expect(handled, isTrue);
    expect(store.getTaskInteraction(task.id, 'int_1')!['status'], 'pending');
    expect(store.listTaskArtifacts(task.id).single['name'], 'report.pdf');
    expect(
      store.listEvents(task.id).any((item) => item.kind == 'run_event'),
      isTrue,
    );

    port.sent.clear();
    final resolved = await engine.resolveInteraction(
      taskId: task.id,
      interactionId: 'int_1',
      answer: 'yes',
      resolvedBy: 'ui:1',
    );
    expect(resolved!['status'], 'answered');
    expect(port.sent.single.frame['type'], 'bot_task_input');
    expect(port.sent.single.frame['answer'], 'yes');
    expect(port.sent.single.frame['interactionId'], 'int_1');

    final again = await engine.resolveInteraction(
      taskId: task.id,
      interactionId: 'int_1',
      answer: 'no',
      resolvedBy: 'ui:2',
    );
    expect(again!['answer'], 'yes');
  });

  test('交互回答执行端离线保持 pending，重连补偿投递成功且不重复发送', () async {
    port.transports['dev_1'] = 'lan';
    final task = await engine.submitTask(request(trigger: 'msg_input_offline'));
    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': task.id,
        'status': 'progress',
        'interaction': <String, dynamic>{
          'interactionId': 'int_off',
          'kind': 'question',
          'prompt': '继续？',
          'options': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'yes', 'label': '继续'},
          ],
        },
      }),
      isTrue,
    );
    port.transports.remove('dev_1');
    port.sent.clear();

    final resolved = await engine.resolveInteraction(
      taskId: task.id,
      interactionId: 'int_off',
      answer: 'yes',
      resolvedBy: 'phone_1',
    );
    expect(resolved!['status'], 'answered');
    expect(
      port.sent.where((item) => item.frame['type'] == 'bot_task_input'),
      isEmpty,
      reason: '执行端离线时不发帧，保持待投递',
    );
    var delivery = store.getTaskInputDelivery(task.id, 'int_off')!;
    expect(delivery.status, 'pending');
    expect(delivery.peerId, 'dev_1');
    expect(delivery.taskId, task.id);
    expect(delivery.interactionId, 'int_off');
    expect(delivery.answer, 'yes');
    expect(delivery.answeredBy, 'phone_1');
    expect(delivery.deliveredAtMs, isNull);

    port.transports['dev_1'] = 'relay';
    final delivered = await engine.flushPendingTaskInputs(peerId: 'dev_1');
    expect(delivered, 1);
    final forward = port.sent.singleWhere(
      (item) => item.frame['type'] == 'bot_task_input',
    );
    expect(forward.peerId, 'dev_1');
    expect(forward.transport, 'relay');
    expect(forward.frame['taskId'], task.id);
    expect(forward.frame['interactionId'], 'int_off');
    expect(forward.frame['answer'], 'yes');
    expect(forward.frame['byId'], 'phone_1');

    delivery = store.getTaskInputDelivery(task.id, 'int_off')!;
    expect(delivery.status, 'delivered');
    expect(delivery.deliveredAtMs, isNotNull);
    expect(delivery.attempts, 1);

    // 重复 flush / 重复回答都不再发送。
    expect(await engine.flushPendingTaskInputs(), 0);
    await engine.resolveInteraction(
      taskId: task.id,
      interactionId: 'int_off',
      answer: 'no',
      resolvedBy: 'phone_2',
    );
    expect(
      port.sent.where((item) => item.frame['type'] == 'bot_task_input').length,
      1,
    );
    expect(store.getTaskInteraction(task.id, 'int_off')!['answer'], 'yes');
  });

  test('sendFrame 失败保持 pending，后续补偿成功标记 delivered', () async {
    port.transports['dev_1'] = 'lan';
    final task = await engine.submitTask(request(trigger: 'msg_input_fail'));
    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': task.id,
        'status': 'progress',
        'interaction': <String, dynamic>{
          'interactionId': 'int_fail',
          'kind': 'question',
          'prompt': '继续？',
        },
      }),
      isTrue,
    );
    port.sent.clear();
    port.acceptSend = false;
    await engine.resolveInteraction(
      taskId: task.id,
      interactionId: 'int_fail',
      answer: 'ok',
      resolvedBy: 'phone_1',
    );
    var delivery = store.getTaskInputDelivery(task.id, 'int_fail')!;
    expect(delivery.status, 'pending');
    expect(delivery.attempts, 1);
    expect(
      port.sent.where((item) => item.frame['type'] == 'bot_task_input').length,
      1,
    );

    port.acceptSend = true;
    expect(await engine.flushPendingTaskInputs(peerId: 'dev_1'), 1);
    delivery = store.getTaskInputDelivery(task.id, 'int_fail')!;
    expect(delivery.status, 'delivered');
    expect(delivery.attempts, 2);
    expect(await engine.flushPendingTaskInputs(peerId: 'dev_1'), 0);
    expect(
      port.sent.where((item) => item.frame['type'] == 'bot_task_input').length,
      2,
      reason: '失败一次 + 补偿成功一次，不再重复',
    );
  });

  test('任务终态/超时/取消清理待投递回答，恢复在线也不重发', () async {
    Future<HubTask> taskWithPendingInteraction(
      String trigger,
      String interactionId,
    ) async {
      port.transports['dev_1'] = 'lan';
      final task = await engine.submitTask(request(trigger: trigger));
      expect(
        engine.handleIncomingFrame('dev_1', <String, dynamic>{
          'type': 'bot_task_status',
          'taskId': task.id,
          'status': 'progress',
          'interaction': <String, dynamic>{
            'interactionId': interactionId,
            'kind': 'question',
            'prompt': '继续？',
          },
        }),
        isTrue,
      );
      port.transports.remove('dev_1');
      await engine.resolveInteraction(
        taskId: task.id,
        interactionId: interactionId,
        answer: 'yes',
        resolvedBy: 'phone_1',
      );
      expect(
        store.getTaskInputDelivery(task.id, interactionId)!.status,
        'pending',
      );
      return task;
    }

    // 取消：清理 pending。
    final cancelTask = await taskWithPendingInteraction(
      'msg_input_cancel',
      'int_cancel',
    );
    await engine.cancelTask(cancelTask.id);
    expect(
      store.getTaskInputDelivery(cancelTask.id, 'int_cancel')!.status,
      'canceled',
    );

    // 超时：清理 pending。
    final timeoutTask = await taskWithPendingInteraction(
      'msg_input_timeout',
      'int_timeout',
    );
    engine.expireTask(timeoutTask.id);
    expect(
      store.getTaskInputDelivery(timeoutTask.id, 'int_timeout')!.status,
      'canceled',
    );

    // 执行端正常结果终态：清理 pending。
    final resultTask = await taskWithPendingInteraction(
      'msg_input_success',
      'int_success',
    );
    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_result',
        'taskId': resultTask.id,
        'status': 'success',
      }),
      isTrue,
    );
    expect(
      store.getTaskInputDelivery(resultTask.id, 'int_success')!.status,
      'canceled',
    );

    port.transports['dev_1'] = 'lan';
    port.sent.clear();
    expect(await engine.flushPendingTaskInputs(), 0);
    expect(
      port.sent.where((item) => item.frame['type'] == 'bot_task_input'),
      isEmpty,
      reason: '终态任务不再补偿投递',
    );
    expect(store.listPendingTaskInputDeliveries(), isEmpty);
  });

  test('定时扫描 sweepExpired 自动补偿执行端离线的待投递交互回答', () async {
    port.transports['dev_1'] = 'lan';
    final task = await engine.submitTask(request(trigger: 'msg_input_sweep'));
    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': task.id,
        'status': 'progress',
        'interaction': <String, dynamic>{
          'interactionId': 'int_sweep',
          'kind': 'question',
          'prompt': '继续？',
        },
      }),
      isTrue,
    );
    port.transports.remove('dev_1');
    await engine.resolveInteraction(
      taskId: task.id,
      interactionId: 'int_sweep',
      answer: 'yes',
      resolvedBy: 'phone_1',
    );
    port.sent.clear();
    expect(store.getTaskInputDelivery(task.id, 'int_sweep')!.status, 'pending');

    port.transports['dev_1'] = 'lan';
    engine.sweepExpired();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final inputs = port.sent
        .where((item) => item.frame['type'] == 'bot_task_input')
        .toList();
    expect(inputs, hasLength(1));
    expect(inputs.single.frame['interactionId'], 'int_sweep');
    expect(
      store.getTaskInputDelivery(task.id, 'int_sweep')!.status,
      'delivered',
    );
  });

  test('多 task/多 peer 待投递回答按目标 peer 路由正确', () async {
    port.transports['dev_1'] = 'lan';
    port.transports['dev_2'] = 'relay';
    final task1 = await engine.submitTask(
      request(owner: 'dev_1', trigger: 'msg_multi_1'),
    );
    final task2 = await engine.submitTask(
      request(owner: 'dev_2', trigger: 'msg_multi_2'),
    );
    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': task1.id,
        'status': 'progress',
        'interaction': <String, dynamic>{
          'interactionId': 'int_a',
          'kind': 'question',
          'prompt': 'A？',
        },
      }),
      isTrue,
    );
    expect(
      engine.handleIncomingFrame('dev_2', <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': task2.id,
        'status': 'progress',
        'interaction': <String, dynamic>{
          'interactionId': 'int_b',
          'kind': 'question',
          'prompt': 'B？',
        },
      }),
      isTrue,
    );
    port.transports.clear();
    port.sent.clear();
    await engine.resolveInteraction(
      taskId: task1.id,
      interactionId: 'int_a',
      answer: 'one',
      resolvedBy: 'phone',
    );
    await engine.resolveInteraction(
      taskId: task2.id,
      interactionId: 'int_b',
      answer: 'two',
      resolvedBy: 'phone',
    );
    expect(store.getTaskInputDelivery(task1.id, 'int_a')!.peerId, 'dev_1');
    expect(store.getTaskInputDelivery(task2.id, 'int_b')!.peerId, 'dev_2');

    port.transports['dev_1'] = 'lan';
    expect(await engine.flushPendingTaskInputs(peerId: 'dev_1'), 1);
    final first = port.sent
        .where((item) => item.frame['type'] == 'bot_task_input')
        .toList();
    expect(first, hasLength(1));
    expect(first.single.peerId, 'dev_1');
    expect(first.single.transport, 'lan');
    expect(first.single.frame['taskId'], task1.id);
    expect(first.single.frame['interactionId'], 'int_a');
    expect(first.single.frame['answer'], 'one');
    expect(store.getTaskInputDelivery(task2.id, 'int_b')!.status, 'pending');
    expect(store.getTaskInputDelivery(task1.id, 'int_a')!.status, 'delivered');

    port.transports['dev_2'] = 'relay';
    expect(await engine.flushPendingTaskInputs(peerId: 'dev_2'), 1);
    final all = port.sent
        .where((item) => item.frame['type'] == 'bot_task_input')
        .toList();
    expect(all, hasLength(2));
    final second = all.last;
    expect(second.peerId, 'dev_2');
    expect(second.transport, 'relay');
    expect(second.frame['taskId'], task2.id);
    expect(second.frame['interactionId'], 'int_b');
    expect(second.frame['answer'], 'two');
    expect(await engine.flushPendingTaskInputs(), 0);
  });

  test('app.invoke 使用 30 分钟 TTL，避免远程应用会话被 5 分钟掐断', () async {
    port.transports['dev_1'] = 'lan';
    final task = await engine.submitTask(
      HubTaskSubmitRequest(
        botId: 'bot_dev',
        ownerTerminalId: 'dev_1',
        capabilities: capabilities,
        writeCapabilities: writeCapabilities,
        approvalMode: HubTaskApprovalMode.trust,
        actionId: 'app.invoke',
        args: const <String, dynamic>{
          'app': 'opencode',
          'action': 'opencode.run',
          'args': <String, dynamic>{'instruction': '长任务'},
        },
        instruction: '长任务',
        triggerMessageId: 'msg_invoke_ttl',
      ),
    );
    expect(task.status, 'dispatched');
    expect(
      task.expiresAtMs,
      now + HubTaskPolicy.appInvokeTaskTtl.inMilliseconds,
    );
  });

  test('app.invoke 缺少 app/action 或内层 args 非法时拒绝派发', () async {
    port.transports['dev_1'] = 'lan';
    await expectLater(
      engine.submitTask(
        HubTaskSubmitRequest(
          botId: 'bot_dev',
          ownerTerminalId: 'dev_1',
          capabilities: capabilities,
          writeCapabilities: writeCapabilities,
          approvalMode: HubTaskApprovalMode.trust,
          actionId: 'app.invoke',
          args: const <String, dynamic>{'action': 'opencode.run'},
          instruction: '缺 app',
          triggerMessageId: 'msg_invoke_bad_app',
        ),
      ),
      throwsA(
        isA<HubTaskException>().having(
          (HubTaskException e) => e.code,
          'code',
          'invalid_args',
        ),
      ),
    );
    await expectLater(
      engine.submitTask(
        HubTaskSubmitRequest(
          botId: 'bot_dev',
          ownerTerminalId: 'dev_1',
          capabilities: capabilities,
          writeCapabilities: writeCapabilities,
          approvalMode: HubTaskApprovalMode.trust,
          actionId: 'app.invoke',
          args: const <String, dynamic>{
            'app': 'opencode',
            'action': 'opencode.run',
            'args': 'not-a-map',
          },
          instruction: '坏 args',
          triggerMessageId: 'msg_invoke_bad_args',
        ),
      ),
      throwsA(
        isA<HubTaskException>().having(
          (HubTaskException e) => e.code,
          'code',
          'invalid_args',
        ),
      ),
    );
  });

  test('结果终态关闭挂起交互；终态后回答不生效且幂等', () async {
    port.transports['dev_1'] = 'lan';
    final task = await engine.submitTask(request(trigger: 'msg_term_inter'));
    engine.handleIncomingFrame('dev_1', <String, dynamic>{
      'type': 'bot_task_status',
      'taskId': task.id,
      'status': 'progress',
      'interaction': <String, dynamic>{
        'interactionId': 'int_open',
        'kind': 'question',
        'prompt': '继续？',
        'options': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'yes', 'label': '继续'},
        ],
      },
    });
    expect(store.getTaskInteraction(task.id, 'int_open')!['status'], 'pending');
    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_result',
        'taskId': task.id,
        'status': 'success',
      }),
      isTrue,
    );
    expect(
      store.getTaskInteraction(task.id, 'int_open')!['status'],
      'canceled',
    );

    final terminalTask = store.getTask(task.id)!;
    final manual = store.createTaskInteraction(
      taskId: terminalTask.id,
      interaction: const <String, dynamic>{
        'interactionId': 'int_after_terminal',
        'kind': 'question',
        'prompt': '还能回答吗？',
      },
      messageId: 'int_int_after_terminal',
    );
    expect(manual['status'], 'pending');
    final result = await engine.resolveInteraction(
      taskId: terminalTask.id,
      interactionId: 'int_after_terminal',
      answer: 'yes',
      resolvedBy: 'ui:2',
    );
    expect(result!['status'], 'pending');
    expect(result['answer'], '');
    final again = await engine.resolveInteraction(
      taskId: terminalTask.id,
      interactionId: 'int_after_terminal',
      answer: 'yes',
      resolvedBy: 'ui:3',
    );
    expect(again!['status'], 'pending');
    expect(again['answer'], '');
    expect(
      store.getTaskInputDelivery(terminalTask.id, 'int_after_terminal'),
      isNull,
    );
  });

  test('交互回答校验：拒绝空 answer 与非选项值，permission allow/deny 不受限', () async {
    port.transports['dev_1'] = 'lan';
    final task = await engine.submitTask(
      request(trigger: 'msg_answer_validate'),
    );
    engine.handleIncomingFrame('dev_1', <String, dynamic>{
      'type': 'bot_task_status',
      'taskId': task.id,
      'status': 'progress',
      'interaction': <String, dynamic>{
        'interactionId': 'int_choice',
        'kind': 'question',
        'prompt': '选一个',
        'allowFreeText': false,
        'options': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'yes', 'label': '是'},
          <String, dynamic>{'id': 'no', 'label': '否'},
        ],
      },
    });
    await expectLater(
      engine.resolveInteraction(
        taskId: task.id,
        interactionId: 'int_choice',
        answer: '   ',
      ),
      throwsA(
        isA<HubTaskException>().having(
          (HubTaskException e) => e.code,
          'code',
          'invalid_args',
        ),
      ),
    );
    await expectLater(
      engine.resolveInteraction(
        taskId: task.id,
        interactionId: 'int_choice',
        answer: 'maybe',
      ),
      throwsA(
        isA<HubTaskException>().having(
          (HubTaskException e) => e.code,
          'code',
          'invalid_args',
        ),
      ),
    );
    expect(
      store.getTaskInteraction(task.id, 'int_choice')!['status'],
      'pending',
    );

    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': task.id,
        'status': 'progress',
        'interaction': <String, dynamic>{
          'interactionId': 'int_perm',
          'kind': 'permission',
          'prompt': '允许写？',
          'options': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'allow', 'label': '允许'},
            <String, dynamic>{'id': 'deny', 'label': '拒绝'},
          ],
        },
      }),
      isTrue,
    );
    final denied = await engine.resolveInteraction(
      taskId: task.id,
      interactionId: 'int_perm',
      answer: 'deny',
      resolvedBy: 'ui:1',
    );
    expect(denied!['status'], 'rejected');
  });

  test('run_event seq 单调去重，重复交互/产物帧不重复追加事件', () async {
    port.transports['dev_1'] = 'lan';
    final task = await engine.submitTask(request(trigger: 'msg_dedupe'));
    int countKind(String kind) => store
        .listEvents(task.id, limit: 500)
        .where((e) => e.kind == kind)
        .length;

    Map<String, dynamic> frame({
      required int seq,
      required String interactionId,
      required String artifactId,
    }) => <String, dynamic>{
      'type': 'bot_task_status',
      'taskId': task.id,
      'status': 'progress',
      'note': 's$seq',
      'event': <String, dynamic>{'seq': seq, 'kind': 'tool_call'},
      'interaction': <String, dynamic>{
        'interactionId': interactionId,
        'kind': 'question',
        'prompt': '继续？',
      },
      'artifact': <String, dynamic>{
        'id': artifactId,
        'name': 'a.txt',
        'url': 'hub://attachment/$artifactId',
      },
    };

    engine.handleIncomingFrame(
      'dev_1',
      frame(seq: 1, interactionId: 'i1', artifactId: 'a1'),
    );
    engine.handleIncomingFrame(
      'dev_1',
      frame(seq: 2, interactionId: 'i1', artifactId: 'a1'),
    );
    engine.handleIncomingFrame(
      'dev_1',
      frame(seq: 2, interactionId: 'i1', artifactId: 'a1'),
    );
    engine.handleIncomingFrame(
      'dev_1',
      frame(seq: 1, interactionId: 'i1', artifactId: 'a1'),
    );

    final runEvents = store
        .listEvents(task.id, limit: 500)
        .where((e) => e.kind == 'run_event')
        .map((e) => e.payload['seq'])
        .toList();
    expect(runEvents, <int>[1, 2]);
    expect(countKind('interaction'), 1);
    expect(countKind('artifact'), 1);
    expect(store.listTaskInteractions(task.id), hasLength(1));
    expect(store.listTaskArtifacts(task.id), hasLength(1));
  });

  test('等待状态流转：progress→waiting→running→result，不设 error 不终态', () async {
    port.transports['dev_1'] = 'lan';
    final task = await engine.submitTask(request(trigger: 'msg_wait_flow'));
    expect(task.status, 'dispatched');

    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': task.id,
        'status': 'progress',
        'note': '准备执行',
        'phase': 'working',
      }),
      isTrue,
    );

    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': task.id,
        'status': 'waiting_input',
        'note': '等待回答',
        'phase': 'waiting',
        'interaction': <String, dynamic>{
          'interactionId': 'int_wait_flow',
          'kind': 'question',
          'prompt': '继续？',
        },
      }),
      isTrue,
    );
    var current = store.getTask(task.id)!;
    expect(current.status, 'waiting_input');
    expect(current.isActive, isTrue);
    expect(current.isTerminal, isFalse);
    expect(current.error, isNull);
    expect(current.progress, '等待回答');
    expect(
      store.getTaskInteraction(task.id, 'int_wait_flow')!['status'],
      'pending',
    );
    expect(store.listEvents(task.id).last.kind, 'status');
    expect(store.listEvents(task.id).last.payload['status'], 'waiting_input');

    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_progress',
        'taskId': task.id,
        'note': '继续执行',
        'phase': 'tool_call',
      }),
      isTrue,
    );
    current = store.getTask(task.id)!;
    expect(current.status, 'running');
    expect(current.error, isNull);

    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': task.id,
        'status': 'waiting_approval',
        'note': '等待审批',
      }),
      isTrue,
    );
    current = store.getTask(task.id)!;
    expect(current.status, 'waiting_approval');
    expect(current.isActive, isTrue);
    expect(current.error, isNull);

    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': task.id,
        'status': 'running',
        'note': '已批准执行',
      }),
      isTrue,
    );
    expect(store.getTask(task.id)!.status, 'running');

    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_result',
        'taskId': task.id,
        'status': 'success',
        'preview': '完成',
      }),
      isTrue,
    );
    current = store.getTask(task.id)!;
    expect(current.status, 'success');
    expect(current.isTerminal, isTrue);
  });

  test('waiting 任务回答交互后转回 running 并用最新任务广播', () async {
    port.transports['dev_1'] = 'lan';
    final task = await engine.submitTask(request(trigger: 'msg_wait_answer'));
    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': task.id,
        'status': 'waiting_input',
        'interaction': <String, dynamic>{
          'interactionId': 'int_wait_answer',
          'kind': 'question',
          'prompt': '继续？',
          'options': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'yes', 'label': '是'},
          ],
        },
      }),
      isTrue,
    );
    expect(store.getTask(task.id)!.status, 'waiting_input');

    final emitted = <Map<String, dynamic>>[];
    final sub = events.stream.listen(emitted.add);
    addTearDown(sub.cancel);
    emitted.clear();
    port.sent.clear();

    final resolved = await engine.resolveInteraction(
      taskId: task.id,
      interactionId: 'int_wait_answer',
      answer: 'yes',
      resolvedBy: 'ui:1',
    );
    expect(resolved!['status'], 'answered');
    final current = store.getTask(task.id)!;
    expect(current.status, 'running');
    expect(current.error, isNull);
    expect(port.sent.single.frame['type'], 'bot_task_input');
    expect(port.sent.single.frame['answer'], 'yes');

    await Future<void>.delayed(Duration.zero);
    final updates = emitted
        .where((item) => item['type'] == 'task.updated')
        .toList();
    expect(updates, isNotEmpty);
    final lastTask = Map<String, dynamic>.from(
      updates.last['task'] as Map<dynamic, dynamic>,
    );
    expect(lastTask['status'], 'running');
  });

  test('waiting 任务到期收敛 timeout 并关闭挂起交互，dispatched/running 不收敛', () async {
    port.transports['dev_1'] = 'lan';
    final waitingInput = store.createTask(
      botId: 'bot_dev',
      triggerMessageId: 'msg_wi_timeout',
      actionId: 'diary.list',
      ownerTerminalId: 'dev_1',
      transport: 'lan',
      status: 'waiting_input',
      expiresAtMs: now + 100,
    );
    store.createTaskInteraction(
      taskId: waitingInput.id,
      interaction: const <String, dynamic>{
        'interactionId': 'int_wi_timeout',
        'kind': 'question',
        'prompt': '继续？',
      },
      messageId: 'int_int_wi_timeout',
    );
    final waitingApproval = store.createTask(
      botId: 'bot_dev',
      triggerMessageId: 'msg_wa_timeout',
      actionId: 'diary.list',
      ownerTerminalId: 'dev_1',
      transport: 'lan',
      status: 'waiting_approval',
      expiresAtMs: now + 100,
    );
    final dispatched = store.createTask(
      botId: 'bot_dev',
      triggerMessageId: 'msg_disp_timeout',
      actionId: 'diary.list',
      ownerTerminalId: 'dev_1',
      transport: 'lan',
      status: 'dispatched',
      expiresAtMs: now + 100,
    );
    final running = store.createTask(
      botId: 'bot_dev',
      triggerMessageId: 'msg_run_timeout',
      actionId: 'diary.list',
      ownerTerminalId: 'dev_1',
      transport: 'lan',
      status: 'running',
      expiresAtMs: now + 100,
    );

    now += 200;
    final sweep = engine.sweepExpired();
    expect(sweep.timedOutTasks, 2);
    expect(store.getTask(waitingInput.id)!.status, 'timeout');
    expect(store.getTask(waitingInput.id)!.error, '任务超时');
    expect(store.getTask(waitingApproval.id)!.status, 'timeout');
    expect(store.getTask(dispatched.id)!.status, 'dispatched');
    expect(store.getTask(running.id)!.status, 'running');
    expect(
      store.getTaskInteraction(waitingInput.id, 'int_wi_timeout')!['status'],
      'expired',
    );
    expect(
      store.listActiveTasks().map((task) => task.id),
      containsAll(<String>[dispatched.id, running.id]),
    );
    expect(
      store.listActiveTasks().map((task) => task.id),
      isNot(contains(waitingInput.id)),
    );
  });

  test('交互过期通知执行端：sweep 发送 bot_task_interaction_expired，离线静默', () async {
    port.transports['dev_1'] = 'lan';
    final task = await engine.submitTask(
      request(trigger: 'msg_int_expired_frame'),
    );
    expect(
      engine.handleIncomingFrame('dev_1', <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': task.id,
        'status': 'waiting_input',
        'interaction': <String, dynamic>{
          'interactionId': 'int_expired_frame',
          'kind': 'question',
          'prompt': '继续？',
          'expiresAt': now + 50,
        },
      }),
      isTrue,
    );
    port.sent.clear();
    now += 100;
    engine.sweepExpired();
    await Future<void>.delayed(Duration.zero);
    expect(
      store.getTaskInteraction(task.id, 'int_expired_frame')!['status'],
      'expired',
    );
    final frames = port.sent
        .where((item) => item.frame['type'] == 'bot_task_interaction_expired')
        .toList();
    expect(frames, hasLength(1));
    expect(frames.single.peerId, 'dev_1');
    expect(frames.single.transport, 'lan');
    expect(frames.single.frame['taskId'], task.id);
    expect(frames.single.frame['interactionId'], 'int_expired_frame');

    final offlineTask = store.createTask(
      botId: 'bot_dev',
      triggerMessageId: 'msg_int_expired_offline',
      actionId: 'diary.list',
      ownerTerminalId: 'dev_1',
      transport: 'lan',
      status: 'waiting_input',
    );
    store.createTaskInteraction(
      taskId: offlineTask.id,
      interaction: <String, dynamic>{
        'interactionId': 'int_expired_offline',
        'kind': 'question',
        'prompt': '继续？',
        'expiresAt': now + 50,
      },
      messageId: 'int_int_expired_offline',
    );
    port.transports.remove('dev_1');
    port.sent.clear();
    now += 100;
    engine.sweepExpired();
    await Future<void>.delayed(Duration.zero);
    expect(
      store.getTaskInteraction(
        offlineTask.id,
        'int_expired_offline',
      )!['status'],
      'expired',
    );
    expect(
      port.sent.where(
        (item) => item.frame['type'] == 'bot_task_interaction_expired',
      ),
      isEmpty,
    );
  });
}

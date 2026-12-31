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

  test('超时扫描：待审批 → expired，派发/执行中 → timeout，过期确认卡置 expired', () async {
    port.transports['dev_1'] = 'lan';
    final pending = await engine.submitTask(
      request(actionId: 'reminder.create', trigger: 'msg_pending'),
    );
    final dispatched = await engine.submitTask(
      request(trigger: 'msg_dispatch'),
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
    expect(store.getTask(dispatched.id)!.status, 'timeout');
    expect(store.getTask(dispatched.id)!.error, '任务超时');
    expect(
      store.getConfirmation(botId: 'bot_dev', confirmId: 'confirm_old')!.status,
      'expired',
    );
    expect(store.listActiveTasks(), isEmpty);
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
        appId: 'opencode',
        attachments: const <Map<String, dynamic>>[
          <String, dynamic>{'id': 'f1', 'name': 'a.md', 'url': '/files/u/r/f1'},
        ],
      ),
    );
    expect(task.topicId, 'topic_1');
    final frame = port.sent.last.frame;
    expect(frame['topicId'], 'topic_1');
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
}

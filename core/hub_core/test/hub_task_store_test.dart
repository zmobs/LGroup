import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late HubDatabase db;
  var now = 1000;

  HubTaskStore buildStore() =>
      HubTaskStore(db, clock: () => DateTime.fromMillisecondsSinceEpoch(now));

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_task_store_');
    db = HubDatabase.open(HubPaths(temp.path).databaseFile);
    now = 1000;
  });

  tearDown(() {
    db.close();
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  HubTask createSample(
    HubTaskStore store, {
    String? id,
    String botId = 'bot_dev',
    String trigger = 'msg_1',
    String actionId = 'diary.list',
    Map<String, dynamic> args = const <String, dynamic>{},
    String status = 'dispatched',
    int? expiresAtMs,
  }) => store.createTask(
    id: id,
    botId: botId,
    triggerMessageId: trigger,
    requesterId: 'ui:1',
    ownerTerminalId: 'dev_1',
    instruction: '看看日记',
    actionId: actionId,
    args: args,
    expiresAtMs: expiresAtMs,
    status: status,
    approval: 'trusted',
    transport: 'lan',
  );

  test('任务创建幂等：同 id / 同 (bot, trigger) 不重复建行，字段完整回读', () {
    final store = buildStore();
    final first = createSample(
      store,
      id: 'tsk_1',
      args: <String, dynamic>{'k': 'v'},
      expiresAtMs: 9999,
    );
    expect(first.id, 'tsk_1');
    expect(first.createdAtMs, 1000);
    expect(first.updatedAtMs, 1000);
    expect(first.args, containsPair('k', 'v'));
    expect(first.transport, 'lan');
    expect(first.isActive, isTrue);
    expect(first.isTerminal, isFalse);

    now = 2000;
    final sameId = createSample(store, id: 'tsk_1', trigger: 'msg_2');
    expect(sameId.id, 'tsk_1');
    expect(sameId.triggerMessageId, 'msg_1');

    final sameTrigger = createSample(store, id: 'tsk_2', trigger: 'msg_1');
    expect(sameTrigger.id, 'tsk_1');
    expect(store.listTasks().length, 1);
  });

  test('任务更新只改非空字段；列表筛选、活跃任务与终态判定', () {
    final store = buildStore();
    createSample(store, id: 'tsk_1', trigger: 'msg_1');
    createSample(
      store,
      id: 'tsk_2',
      trigger: 'msg_2',
      botId: 'bot_other',
      status: 'pending_approval',
    );

    now = 3000;
    final updated = store.updateTask(
      'tsk_1',
      status: 'success',
      progress: '完成',
      resultMessageId: 'msg_result',
    )!;
    expect(updated.status, 'success');
    expect(updated.progress, '完成');
    expect(updated.resultMessageId, 'msg_result');
    expect(updated.approval, 'trusted');
    expect(updated.ownerTerminalId, 'dev_1');
    expect(updated.updatedAtMs, 3000);
    expect(updated.isTerminal, isTrue);

    expect(store.updateTask('missing', status: 'failed'), isNull);
    expect(store.listActiveTasks().map((t) => t.id), <String>['tsk_2']);
    expect(store.listPendingApprovalTasks().single.id, 'tsk_2');
    expect(store.listTasks(botId: 'bot_other').map((t) => t.id), <String>[
      'tsk_2',
    ]);
    expect(
      store.listTasks(statuses: const <String>['success']).single.id,
      'tsk_1',
    );
  });

  test('应用管理同设备同应用在途任务复用；终态后不再复用', () {
    final store = buildStore();
    final active = createSample(
      store,
      id: 'tsk_install_1',
      trigger: 'msg_install_1',
      actionId: 'app.install',
      args: <String, dynamic>{'app': 'wechat'},
      status: 'dispatched',
    );
    final found = store.findActiveAppManageTask(
      botId: 'bot_dev',
      actionId: 'app.install',
      appId: 'wechat',
    );
    expect(found?.id, active.id);
    expect(
      store.findActiveAppManageTask(
        botId: 'bot_dev',
        actionId: 'app.install',
        appId: 'other',
      ),
      isNull,
    );
    expect(
      store.findActiveAppManageTask(
        botId: 'bot_dev',
        actionId: 'app.update',
        appId: 'wechat',
      ),
      isNull,
    );

    store.updateTask(active.id, status: 'failed', error: '安装失败');
    expect(
      store.findActiveAppManageTask(
        botId: 'bot_dev',
        actionId: 'app.install',
        appId: 'wechat',
      ),
      isNull,
    );
  });

  test('任务事件只追加：seq 每任务独立单调递增，可按 afterSeq 增量拉取', () {
    final store = buildStore();
    createSample(store, id: 'tsk_1', trigger: 'msg_1');
    createSample(store, id: 'tsk_2', trigger: 'msg_2');

    final e1 = store.appendEvent('tsk_1', 'dispatched', <String, dynamic>{
      'transport': 'lan',
    });
    final e2 = store.appendEvent('tsk_1', 'accepted');
    final other = store.appendEvent('tsk_2', 'dispatched');
    now = 2000;
    final e3 = store.appendEvent('tsk_1', 'result', <String, dynamic>{
      'status': 'success',
    });
    expect(e1.seq, 1);
    expect(e2.seq, 2);
    expect(other.seq, 1);
    expect(e3.seq, 3);
    expect(e3.createdAtMs, 2000);
    expect(e1.payload['transport'], 'lan');

    final all = store.listEvents('tsk_1');
    expect(all.map((e) => e.kind), <String>[
      'dispatched',
      'accepted',
      'result',
    ]);
    expect(all.first.payload['transport'], 'lan');
    expect(store.listEvents('tsk_1', afterSeq: 2).map((e) => e.seq), <int>[3]);
    expect(store.listEvents('missing'), isEmpty);
  });

  test('确认卡幂等创建、只解析一次、待确认列表与过期扫描', () {
    final store = buildStore();
    final first = store.createConfirmation(
      id: 'cf_1',
      botId: 'bot_dev',
      taskId: 'tsk_1',
      confirmId: 'confirm_1',
      actionLabel: '写提醒',
      target: 'dev_1',
      requester: 'ui:1',
    );
    expect(first.status, 'pending');
    expect(first.isPending, isTrue);
    expect(first.createdAtMs, 1000);

    final dup = store.createConfirmation(
      botId: 'bot_dev',
      taskId: 'tsk_1',
      confirmId: 'confirm_1',
    );
    expect(dup.id, 'cf_1');

    expect(store.listPendingConfirmations().single.id, 'cf_1');
    expect(store.listPendingConfirmations(botId: 'bot_dev'), hasLength(1));
    expect(store.listPendingConfirmations(botId: 'other'), isEmpty);

    now = 2000;
    expect(
      store.resolveConfirmation(
        botId: 'bot_dev',
        confirmId: 'confirm_1',
        status: 'approved',
        resolvedBy: 'ui:1',
      ),
      isTrue,
    );
    final resolved = store.getConfirmation(
      botId: 'bot_dev',
      confirmId: 'confirm_1',
    )!;
    expect(resolved.status, 'approved');
    expect(resolved.resolvedAtMs, 2000);
    expect(resolved.resolvedBy, 'ui:1');
    expect(
      store.resolveConfirmation(
        botId: 'bot_dev',
        confirmId: 'confirm_1',
        status: 'denied',
        resolvedBy: 'ui:2',
      ),
      isFalse,
      reason: '重复响应只生效一次',
    );
    expect(store.listPendingConfirmations(), isEmpty);
    expect(
      store.resolveConfirmation(
        botId: 'bot_dev',
        confirmId: 'missing',
        status: 'approved',
      ),
      isFalse,
    );
    expect(
      () => store.resolveConfirmation(
        botId: 'bot_dev',
        confirmId: 'confirm_1',
        status: 'bogus',
      ),
      throwsArgumentError,
    );

    // 过期扫描：新增两张待确认，按 TTL 只过期超时的。
    store.createConfirmation(
      botId: 'bot_dev',
      confirmId: 'confirm_old',
      taskId: 'tsk_2',
    );
    now = 3000;
    store.createConfirmation(
      botId: 'bot_dev',
      confirmId: 'confirm_new',
      taskId: 'tsk_3',
    );
    now = 4000;
    expect(store.expirePendingConfirmations(ttlMs: 1500), 1);
    expect(
      store.getConfirmation(botId: 'bot_dev', confirmId: 'confirm_old')!.status,
      'expired',
    );
    expect(
      store.getConfirmation(botId: 'bot_dev', confirmId: 'confirm_new')!.status,
      'pending',
    );
  });

  test('P6 任务会话字段、交互与产物存取', () {
    final store = buildStore();
    final task = store.createTask(
      botId: 'bot_dev',
      triggerMessageId: 'msg_p6',
      actionId: 'app.invoke',
      topicId: 'topic_1',
      appSessionId: 'sess_1',
      appId: 'opencode',
      attachments: const <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'f1',
          'name': 'a.md',
          'size': 5,
          'contentType': 'text/markdown',
          'url': '/files/u/r/f1',
        },
      ],
    );
    expect(task.topicId, 'topic_1');
    expect(task.appSessionId, 'sess_1');
    expect(task.appId, 'opencode');
    expect(task.attachments.single['name'], 'a.md');
    final frame = HubTaskEngine.botTaskFrame(task);
    expect(frame['topicId'], 'topic_1');
    expect(frame['sessionId'], 'sess_1');
    expect(frame['appId'], 'opencode');
    expect((frame['attachments'] as List<dynamic>).length, 1);

    final interaction = store.createTaskInteraction(
      taskId: task.id,
      interaction: const <String, dynamic>{
        'interactionId': 'int_1',
        'kind': 'question',
        'prompt': '继续？',
        'options': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'yes', 'label': '继续'},
        ],
      },
      messageId: 'int_int_1',
    );
    expect(interaction['status'], 'pending');
    expect(
      store.resolveTaskInteraction(
        taskId: task.id,
        interactionId: 'int_1',
        status: 'answered',
        answer: 'yes',
        answeredBy: 'ui',
      ),
      isTrue,
    );
    expect(store.getTaskInteraction(task.id, 'int_1')!['answer'], 'yes');

    store.addTaskArtifact(task.id, const <String, dynamic>{
      'id': 'art_1',
      'name': 'report.pdf',
      'size': 10,
      'contentType': 'application/pdf',
      'url': '/files/u/r/art_1',
    });
    expect(store.listTaskArtifacts(task.id).single['name'], 'report.pdf');
  });

  test('任务工程/作用域字段持久化并透传到 bot_task 帧；为空时省略', () {
    final store = buildStore();
    final task = store.createTask(
      botId: 'bot_dev',
      triggerMessageId: 'msg_scope',
      actionId: 'app.invoke',
      topicId: 'topic_1',
      projectId: 'proj_1',
      scopeType: 'workspace',
      scopeId: 'ws_1',
      appId: 'opencode',
    );
    expect(task.projectId, 'proj_1');
    expect(task.scopeType, 'workspace');
    expect(task.scopeId, 'ws_1');
    expect(task.toJson()['projectId'], 'proj_1');
    expect(task.toJson()['scopeType'], 'workspace');
    expect(task.toJson()['scopeId'], 'ws_1');
    final frame = HubTaskEngine.botTaskFrame(task);
    expect(frame['projectId'], 'proj_1');
    expect(frame['scopeType'], 'workspace');
    expect(frame['scopeId'], 'ws_1');

    final plain = store.createTask(
      botId: 'bot_dev',
      triggerMessageId: 'msg_plain',
      actionId: 'diary.list',
    );
    final plainFrame = HubTaskEngine.botTaskFrame(plain);
    expect(plainFrame.containsKey('projectId'), isFalse);
    expect(plainFrame.containsKey('scopeType'), isFalse);
    expect(plainFrame.containsKey('scopeId'), isFalse);
    expect(plain.toJson().containsKey('projectId'), isFalse);
  });

  test('事件日志每任务最多保留最近 300 条，尾部事件可读取最新', () {
    final store = buildStore();
    createSample(store, id: 'tsk_trim', trigger: 'msg_trim');
    for (var i = 0; i < 305; i++) {
      store.appendEvent('tsk_trim', 'run_event', <String, dynamic>{'seq': i});
    }
    final all = store.listEvents('tsk_trim', limit: 500);
    expect(all, hasLength(HubTaskStore.maxTaskEventsPerTask));
    expect(all.first.seq, 6);
    expect(all.last.seq, 305);
    final tail = store.listLatestEvents('tsk_trim', limit: 10);
    expect(tail.map((e) => e.seq), <int>[
      296,
      297,
      298,
      299,
      300,
      301,
      302,
      303,
      304,
      305,
    ]);
  });

  test('交互未提供 expiresAt 时使用 10 分钟兜底过期并被扫描', () {
    final store = buildStore();
    createSample(store, id: 'tsk_int_ttl', trigger: 'msg_int_ttl');
    final interaction = store.createTaskInteraction(
      taskId: 'tsk_int_ttl',
      interaction: const <String, dynamic>{
        'interactionId': 'int_default_ttl',
        'kind': 'question',
        'prompt': '继续？',
      },
      messageId: 'int_int_default_ttl',
    );
    expect(
      interaction['expiresAt'],
      now + HubTaskStore.defaultInteractionTtlMs,
    );
    expect(
      store.expirePendingTaskInteractions(
        nowMs: now + HubTaskStore.defaultInteractionTtlMs - 1,
      ),
      isEmpty,
    );
    final expired = store.expirePendingTaskInteractions(
      nowMs: now + HubTaskStore.defaultInteractionTtlMs + 1,
    );
    expect(expired, hasLength(1));
    expect(expired.single['interactionId'], 'int_default_ttl');
    expect(
      store.getTaskInteraction('tsk_int_ttl', 'int_default_ttl')!['status'],
      'expired',
    );
  });

  test('waiting_input/waiting_approval 计入活跃任务与主题互斥', () {
    final store = buildStore();
    final waitingInput = store.createTask(
      botId: 'bot_dev',
      triggerMessageId: 'msg_wait_input',
      actionId: 'diary.list',
      status: 'waiting_input',
      topicId: 'topic_wait_input',
    );
    expect(waitingInput.isActive, isTrue);
    expect(waitingInput.isTerminal, isFalse);
    expect(
      store.findActiveTaskForTopic('topic_wait_input')?.id,
      waitingInput.id,
    );
    expect(
      store.listActiveTasks().map((task) => task.id),
      contains(waitingInput.id),
    );

    store.updateTask(waitingInput.id, status: 'timeout');
    expect(store.findActiveTaskForTopic('topic_wait_input'), isNull);

    final waitingApproval = store.createTask(
      botId: 'bot_dev',
      triggerMessageId: 'msg_wait_approval',
      actionId: 'diary.list',
      status: 'waiting_approval',
      topicId: 'topic_wait_approval',
    );
    expect(waitingApproval.isActive, isTrue);
    expect(
      store.findActiveTaskForTopic('topic_wait_approval')?.id,
      waitingApproval.id,
    );
    expect(
      store.listActiveTasks().map((task) => task.id),
      contains(waitingApproval.id),
    );
  });
}

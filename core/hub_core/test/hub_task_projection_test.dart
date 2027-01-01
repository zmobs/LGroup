import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

class _FakeLinkPort implements HubTaskLinkPort {
  String? transport = 'lan';
  bool acceptSend = true;

  @override
  String? pickTransport(String peerId) => transport;

  @override
  Future<bool> sendFrame(
    String peerId,
    String transport,
    Map<String, dynamic> frame,
  ) async => acceptSend;
}

void main() {
  late Directory temp;
  late HubDatabase db;
  late HubEventBus events;
  late HubRoom room;
  late HubTaskStore store;
  late HubTaskEngine engine;
  late _FakeLinkPort port;
  var now = 10000;

  DateTime clock() => DateTime.fromMillisecondsSinceEpoch(now);

  HubTaskSubmitRequest request({String actionId = 'diary.list'}) =>
      HubTaskSubmitRequest(
        botId: 'bot_dev',
        botName: '书房分身',
        ownerTerminalId: 'dev_1',
        capabilities: const <String>{'diary.list', 'reminder.create'},
        writeCapabilities: const <String>{'reminder.create'},
        approvalMode: HubTaskApprovalMode.confirm,
        actionId: actionId,
        instruction: '执行 $actionId',
        requesterId: 'ui:1',
        triggerMessageId: 'msg_1',
        review: const HubTaskReview(verdict: 'approve'),
      );

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_task_projection_');
    db = HubDatabase.open(HubPaths(temp.path).databaseFile);
    events = HubEventBus();
    room = HubRoom(db, events: events, clock: clock);
    store = HubTaskStore(db, clock: clock);
    port = _FakeLinkPort();
    engine = HubTaskEngine(
      store: store,
      linkPort: port,
      events: events,
      projector: HubRoomTaskProjector(
        room: room,
        botNameResolver: (botId) => botId == 'bot_dev' ? '书房分身' : '',
      ),
      clock: clock,
    );
  });

  tearDown(() async {
    await events.close();
    db.close();
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('任务生命周期投影为同一张进度卡消息并写入终态', () async {
    final kinds = <String>[];
    final sub = events.stream.listen((event) {
      if (event['type'] == 'message.created' ||
          event['type'] == 'message.updated') {
        kinds.add('${event['type']}');
      }
    });
    addTearDown(sub.cancel);

    final task = await engine.submitTask(request());
    final messageId = 'prog_${task.id}';
    final dispatched = room.getMessage(messageId)!;
    expect(dispatched.kind, 'bot');
    expect(dispatched.senderId, 'bot_dev');
    expect(dispatched.senderName, '书房分身');
    expect(dispatched.progress!['label'], '书房分身 · diary.list');
    expect(dispatched.progress!['status'], 'running');
    expect(dispatched.progress!['taskId'], task.id);
    expect(dispatched.text, contains('执行中'));
    expect(kinds, <String>['message.created']);

    now += 100;
    engine.handleIncomingFrame('dev_1', <String, dynamic>{
      'type': 'bot_task_accepted',
      'taskId': task.id,
    });
    now += 100;
    engine.handleIncomingFrame('dev_1', <String, dynamic>{
      'type': 'bot_task_progress',
      'taskId': task.id,
      'note': '正在读取日记',
      'phase': 'working',
    });
    final running = room.getMessage(messageId)!;
    expect(running.localSeq, dispatched.localSeq);
    expect(running.progress!['status'], 'running');
    expect(running.progress!['note'], '正在读取日记');
    expect(running.progress!['phase'], 'working');
    expect(running.rev, greaterThan(dispatched.rev));

    now += 100;
    engine.handleIncomingFrame('dev_1', <String, dynamic>{
      'type': 'bot_task_result',
      'taskId': task.id,
      'status': 'success',
      'preview': '找到 2 篇日记',
    });
    final done = room.getMessage(messageId)!;
    expect(done.progress!['status'], 'success');
    expect(done.progress!['note'], '找到 2 篇日记');
    expect(done.text, contains('执行完成'));
    expect(store.getTask(task.id)!.resultMessageId, messageId);
    expect(kinds.first, 'message.created');
    expect(kinds.skip(1).every((kind) => kind == 'message.updated'), isTrue);
  });

  test('派发失败与取消也会投影终态卡片，应用管理任务携带 app', () async {
    port.acceptSend = false;
    final failedTask = await engine.submitTask(request());
    final failedMsg = room.getMessage('prog_${failedTask.id}')!;
    expect(failedMsg.progress!['status'], 'failed');
    expect(failedMsg.progress!['note'], '分身未连接主终端');
    expect(
      store.getTask(failedTask.id)!.resultMessageId,
      'prog_${failedTask.id}',
    );

    port.acceptSend = true;
    final appTask = await engine.submitTask(
      HubTaskSubmitRequest(
        botId: 'bot_dev',
        ownerTerminalId: 'dev_1',
        capabilities: const <String>{'app.install'},
        writeCapabilities: const <String>{'app.install'},
        approvalMode: HubTaskApprovalMode.confirm,
        actionId: 'app.install',
        args: const <String, dynamic>{'app': 'git'},
        triggerMessageId: 'msg_app',
        review: const HubTaskReview(verdict: 'approve'),
      ),
    );
    final appMsg = room.getMessage('prog_${appTask.id}')!;
    expect(appMsg.progress!['app'], 'git');
    expect(appMsg.progress!['actionId'], 'app.install');

    final canceled = await engine.cancelTask(appTask.id, byId: 'ui:1');
    expect(canceled!.status, 'canceled');
    final canceledMsg = room.getMessage('prog_${appTask.id}')!;
    expect(canceledMsg.progress!['status'], 'canceled');
    expect(canceledMsg.progress!['note'], '已取消');
  });

  test('HubDaemon 装配投影：任务失败也落进度卡消息并可从历史读取', () async {
    final daemonDir = Directory.systemTemp.createTempSync('hub_daemon_proj_');
    final paths = HubPaths(daemonDir.path);
    final daemon = HubDaemon(
      paths: paths,
      enableChat: true,
      taskSweepInterval: null,
      clock: clock,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    final client = HubControlClient(paths);
    addTearDown(() async {
      await daemon.stop();
      client.close();
      if (daemonDir.existsSync()) {
        daemonDir.deleteSync(recursive: true);
      }
    });
    final result = await client.invoke(
      'task.submit',
      args: <String, dynamic>{
        'botId': 'bot_dev',
        'botName': '书房分身',
        'ownerTerminalId': 'dev_1',
        'capabilities': <String>['diary.list'],
        'writeCapabilities': <String>[],
        'actionId': 'diary.list',
        'triggerMessageId': 'msg_daemon',
        'requesterId': 'ui:1',
      },
    );
    final task = result['task'] as Map<String, dynamic>;
    final history = await client.invoke(
      'chat.history.list',
      args: <String, dynamic>{'room': 'lobby', 'limit': 10},
    );
    final messages = history['messages'] as List<dynamic>;
    final card = messages.whereType<Map<dynamic, dynamic>>().firstWhere(
      (m) => m['id'] == 'prog_${task['id']}',
    );
    expect(card['kind'], 'bot');
    final progress = card['progress'] as Map<dynamic, dynamic>;
    expect(progress['status'], 'failed');
    expect(progress['note'], '分身未连接主终端');
  });

  test('触发消息在主题内时进度卡跟随同一主题', () async {
    final topic = room.createTopic(
      room: 'lobby',
      name: '任务群',
      createdBy: 'ui:1',
    );
    final trigger = room.appendMessage(
      room: 'lobby',
      topicId: topic.id,
      senderId: 'ui:1',
      text: '帮我查日记',
    );
    final task = await engine.submitTask(
      HubTaskSubmitRequest(
        botId: 'bot_dev',
        ownerTerminalId: 'dev_1',
        capabilities: const <String>{'diary.list'},
        writeCapabilities: const <String>{},
        approvalMode: HubTaskApprovalMode.auto,
        actionId: 'diary.list',
        triggerMessageId: trigger.id,
        review: const HubTaskReview(verdict: 'approve'),
      ),
    );
    final msg = room.getMessage('prog_${task.id}')!;
    expect(msg.topicId, topic.id);
    expect(msg.room, 'lobby');
  });

  test('交互卡创建/过期扫描更新消息 interaction 与 meta 状态并广播更新', () async {
    final task = await engine.submitTask(request());
    engine.handleIncomingFrame('dev_1', <String, dynamic>{
      'type': 'bot_task_progress',
      'taskId': task.id,
      'note': '等待输入',
      'interaction': <String, dynamic>{
        'interactionId': 'int_exp',
        'kind': 'question',
        'prompt': '还在吗？',
        'options': <String>['yes'],
        'expiresAt': now - 1,
      },
    });
    final messageId = 'int_int_exp';
    final pending = room.getMessage(messageId)!;
    expect(pending.kind, 'interaction');
    expect(pending.interaction!['status'], 'pending');
    expect(pending.interaction!['taskId'], task.id);
    expect(pending.meta!['interactionStatus'], 'pending');
    expect(pending.meta!['interactionId'], 'int_exp');

    final updatedMessages = <Map<String, dynamic>>[];
    final sub = events.stream.listen((event) {
      if (event['type'] == 'message.updated') {
        updatedMessages.add(Map<String, dynamic>.from(event));
      }
    });
    addTearDown(sub.cancel);

    final sweep = engine.sweepExpired();
    expect(sweep.timedOutTasks, 0);
    expect(store.getTaskInteraction(task.id, 'int_exp')!['status'], 'expired');
    final expired = room.getMessage(messageId)!;
    expect(expired.interaction!['status'], 'expired');
    expect(expired.meta!['interactionStatus'], 'expired');
    expect(updatedMessages, isNotEmpty);
    expect(
      (updatedMessages.last['message'] as Map<String, dynamic>)['id'],
      messageId,
    );
    // 幂等：再次扫描不重复更新。
    final updatesAfterFirstSweep = updatedMessages.length;
    engine.sweepExpired();
    expect(updatedMessages.length, updatesAfterFirstSweep);
  });

  test('进度卡读取最新运行事件，长任务不被最早事件冻结', () async {
    final task = store.createTask(
      botId: 'bot_dev',
      triggerMessageId: 'msg_long_events',
      actionId: 'app.invoke',
    );
    for (var seq = 1; seq <= 520; seq++) {
      store.appendEvent(task.id, 'run_event', <String, dynamic>{
        'seq': seq,
        'kind': 'tool_call',
      });
    }
    final projector = HubRoomTaskProjector(
      room: room,
      botNameResolver: (botId) => botId == 'bot_dev' ? '书房分身' : '',
      store: store,
    );
    final projected = projector.project(task)!;
    final events = (projected.progress!['events'] as List<dynamic>)
        .cast<Map<dynamic, dynamic>>();
    expect(events, hasLength(50));
    expect(events.first['seq'], 471);
    expect(events.last['seq'], 520);
  });
}

import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late HubDatabase db;
  late HubEventBus events;
  late HubRoom room;
  var now = 1000;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_room_');
    db = HubDatabase.open(HubPaths(temp.path).databaseFile);
    events = HubEventBus();
    room = HubRoom(
      db,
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

  test('消息追加幂等：同 id 重发返回原消息、不占新 seq、不重复广播', () {
    final received = <Map<String, dynamic>>[];
    final sub = events.stream.listen(received.add);
    addTearDown(sub.cancel);

    final first = room.appendMessage(
      id: 'msg_client_1',
      senderId: 'ui:1',
      senderName: '桌面',
      text: '你好',
    );
    final retry = room.appendMessage(
      id: 'msg_client_1',
      senderId: 'ui:1',
      senderName: '桌面',
      text: '重发内容不应覆盖',
    );
    final second = room.appendMessage(senderId: 'ui:1', text: '第二条');

    expect(first.localSeq, 1);
    expect(retry.id, 'msg_client_1');
    expect(retry.localSeq, 1);
    expect(retry.text, '你好');
    expect(second.localSeq, 2);
    expect(room.latestSeq(room: 'lobby'), 2);
    expect(received.where((e) => e['type'] == 'message.created').length, 2);
  });

  test('历史分页：最近窗口、beforeSeq 向前翻页、afterSeq 重连补拉', () {
    for (var i = 1; i <= 5; i++) {
      room.appendMessage(senderId: 'ui:1', text: 'm$i');
    }
    final topic = room.createTopic(name: '主题一');
    room.appendMessage(
      senderId: 'ui:1',
      topicId: topic.id,
      text: 'topic-message',
    );

    final latest = room.listMessages(room: 'lobby', limit: 2);
    expect(latest.messages.map((m) => m.text), <String>['m4', 'm5']);
    expect(latest.latestSeq, 5);
    expect(latest.hasMore, isTrue);

    final older = room.listMessages(room: 'lobby', beforeSeq: 4, limit: 2);
    expect(older.messages.map((m) => m.text), <String>['m2', 'm3']);
    expect(older.hasMore, isTrue);

    final oldest = room.listMessages(room: 'lobby', beforeSeq: 2, limit: 5);
    expect(oldest.messages.map((m) => m.text), <String>['m1']);
    expect(oldest.hasMore, isFalse);

    final incremental = room.listMessages(
      room: 'lobby',
      afterSeq: 3,
      limit: 10,
    );
    expect(incremental.messages.map((m) => m.text), <String>['m4', 'm5']);
    expect(incremental.latestSeq, 5);
    expect(incremental.hasMore, isFalse);

    final topicPage = room.listMessages(topicId: topic.id, limit: 10);
    expect(topicPage.messages.single.text, 'topic-message');
    expect(topicPage.messages.single.topicId, topic.id);
    expect(topicPage.latestSeq, 6);
  });

  test('消息更新自增 rev；撤回仅发送者本人且保留墓碑', () {
    final message = room.appendMessage(
      id: 'msg_1',
      senderId: 'ui:1',
      senderName: '甲',
      text: '原文',
      meta: <String, dynamic>{'foo': 'bar'},
    );
    final updated = room.updateMessage(
      message.id,
      text: '改后',
      progress: <String, dynamic>{'state': 'working', 'text': '进行中'},
    )!;
    expect(updated.rev, 2);
    expect(updated.text, '改后');
    expect(updated.progress, containsPair('state', 'working'));
    expect(updated.meta, containsPair('foo', 'bar'));

    expect(
      () => room.recallMessage(message.id, byId: 'ui:2'),
      throwsA(
        isA<HubRoomException>().having(
          (HubRoomException e) => e.code,
          'code',
          'forbidden',
        ),
      ),
    );
    final recalled = room.recallMessage(message.id, byId: 'ui:1');
    expect(recalled.recalled, isTrue);
    expect(recalled.text, isEmpty);
    expect(recalled.rev, 3);
    expect(recalled.localSeq, 1);
    final page = room.listMessages(room: 'lobby');
    expect(page.messages.single.recalled, isTrue);
  });

  test('主题 CRUD、参与者与改名历史', () {
    final topic = room.createTopic(
      id: 'topic_1',
      name: '初版主题',
      createdBy: 'ui:1',
      participants: const <String>['term_a', 'term_b'],
      invokeArgs: <String, dynamic>{'k': 'v'},
    );
    expect(topic.room, 'lobby');
    expect(topic.createdAtMs, 1000);
    expect(topic.participants, <String>['term_a', 'term_b']);

    room.appendMessage(senderId: 'ui:1', topicId: topic.id, text: 'hi');
    now = 2000;
    final renamed = room.renameTopic(topic.id, '新版主题', byId: 'ui:1');
    expect(renamed.name, '新版主题');
    expect(renamed.nameSource, 'user');

    final updated = room.updateTopic(
      topic.id,
      participants: const <String>['term_c'],
      projectId: 'proj_1',
    );
    expect(updated.participants, <String>['term_c']);
    expect(updated.projectId, 'proj_1');
    expect(updated.invokeArgs, containsPair('k', 'v'));

    final history = db.raw.select(
      'SELECT old_name, new_name, by_id FROM topic_name_history '
      'WHERE topic_id = ?',
      <Object?>[topic.id],
    );
    expect(history.length, 1);
    expect(history.first['old_name'], '初版主题');
    expect(history.first['new_name'], '新版主题');

    final archived = room.archiveTopic(topic.id);
    expect(archived.status, 'archived');
    expect(archived.archivedAtMs, 2000);
    expect(room.listTopics(includeArchived: false), isEmpty);
    expect(room.listTopics(includeArchived: true).length, 1);

    expect(
      () => room.archiveTopic('missing'),
      throwsA(
        isA<HubRoomException>().having(
          (HubRoomException e) => e.code,
          'code',
          'not_found',
        ),
      ),
    );
  });

  test('已读水位只增不减并按 principal 隔离', () {
    final first = room.markRead(principalId: 'ui:1', seq: 5);
    expect(first.scope, 'room:lobby');
    expect(first.lastSeq, 5);
    final lower = room.markRead(principalId: 'ui:1', seq: 3);
    expect(lower.lastSeq, 5);
    final higher = room.markRead(principalId: 'ui:1', seq: 9);
    expect(higher.lastSeq, 9);
    expect(room.getReadSeq(principalId: 'ui:1'), 9);
    expect(room.getReadSeq(principalId: 'ui:2'), 0);

    room.markRead(principalId: 'ui:2', topicId: 'topic_x', seq: 2);
    expect(room.getReadSeq(principalId: 'ui:2', topicId: 'topic_x'), 2);
    expect(room.readStates('ui:2').single.scope, 'topic:topic_x');
    expect(
      () => room.markRead(principalId: ' ', seq: 1),
      throwsA(isA<HubRoomException>()),
    );
  });

  test('长期记忆：幂等追加、编译预算、按作用域隔离与清空', () {
    final memory = HubMemoryStore(
      db,
      events: events,
      clock: () => DateTime.fromMillisecondsSinceEpoch(now),
    );
    final global = memory.add(text: '用户偏好简短回答');
    final again = memory.add(text: '用户偏好简短回答');
    expect(again.id, global.id);
    final lobby = memory.add(scope: 'room:lobby', text: '当前在讨论发布');
    memory.add(scope: 'room:other', text: '别的房间记忆');
    expect(memory.list().length, 3);

    final compiled = memory.compile(scope: 'room:lobby');
    expect(compiled, contains('当前在讨论发布'));
    expect(compiled, contains('用户偏好简短回答'));
    expect(compiled, isNot(contains('别的房间记忆')));

    // 预算很小：只保留尽量少的内容，不截断单条。
    final tiny = memory.compile(scope: 'room:lobby', tokenBudget: 25);
    expect(tiny, isEmpty);

    expect(memory.remove(global.id), isTrue);
    expect(memory.remove('missing'), isFalse);
    expect(memory.list().length, 2);
    expect(memory.clear(scope: 'room:other'), 1);
    expect(memory.list().map((e) => e.id), <String>[lobby.id]);
    expect(memory.clear(), 1);
    expect(memory.list(), isEmpty);
  });

  test('本地助手名册：默认助手、@提及解析、覆盖与删除', () {
    final bots = HubBotStore(
      db,
      events: events,
      clock: () => DateTime.fromMillisecondsSinceEpoch(now),
    );
    expect(bots.listBots().single.id, 'bot_assistant');
    expect(bots.listBots().single.name, '助手');

    final mention = matchHubBotMention('@助手 帮我总结今天聊天', bots.listBots());
    expect(mention, isNotNull);
    expect(mention!.bot.id, 'bot_assistant');
    expect(mention.instruction, '帮我总结今天聊天');
    expect(matchHubBotMention('你好 @助手 帮我看看', bots.listBots()), isNotNull);
    expect(matchHubBotMention('你好 @助手', bots.listBots()), isNull);
    expect(matchHubBotMention('@助手', bots.listBots()), isNull);
    expect(matchHubBotMention('@不存在 hi', bots.listBots()), isNull);
    expect(
      matchHubBotMention('@助手你好', bots.listBots()),
      isNull,
      reason: '名字后必须是空白或结尾',
    );

    final custom = bots.upsertBot(
      id: 'helper',
      name: '小帮手',
      systemPrompt: '只回答重点',
      tools: const <String>['remember', 'list_messages'],
    );
    expect(custom.id, 'bot_helper');
    expect(bots.listBots().length, 2);
    final updated = bots.upsertBot(
      id: 'bot_helper',
      name: '小帮手',
      systemPrompt: '新提示',
    );
    expect(updated.tools, HubBot.defaultToolNames);
    expect(bots.listBots().length, 2);
    expect(bots.removeBot('helper'), isTrue);
    expect(bots.listBots().single.id, 'bot_assistant');
  });

  test('运行记录：启动、终态与重启时残留 running 标记为 interrupted', () {
    final runs = HubRunStore(
      db,
      clock: () => DateTime.fromMillisecondsSinceEpoch(now),
    );
    runs.start(runId: 'run_1', botId: 'bot_assistant', instruction: 'hi');
    runs.finish('run_1', status: 'succeeded');
    runs.start(runId: 'run_2', botId: 'bot_assistant', instruction: 'pending');
    expect(runs.getRun('run_1')!.status, 'succeeded');

    expect(runs.markInterrupted(), 1);
    expect(runs.getRun('run_2')!.status, 'interrupted');
    expect(runs.listRuns().map((r) => r.runId), <String>['run_2', 'run_1']);
  });
}

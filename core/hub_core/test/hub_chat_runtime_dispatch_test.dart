import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late HubDatabase db;
  late HubChatRuntime runtime;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_chat_runtime_dispatch_');
    db = HubDatabase.open(HubPaths(temp.path).databaseFile);
    runtime = HubChatRuntime(paths: HubPaths(temp.path), db: db);
  });

  tearDown(() async {
    await runtime.dispose();
    db.close();
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test(
    'controller 主题带 appId 时优先走 controllerDispatcher，不误走 remote_agent',
    () async {
      final topic = runtime.room.createTopic(
        room: 'lobby',
        name: '控制任务',
        kind: 'complex',
        dialogMode: 'controller',
        appId: 'opencode',
        actionId: 'opencode.run',
      );
      var controllerCalls = 0;
      var remoteCalls = 0;
      runtime.controllerDispatcher = (message, topic) async {
        controllerCalls++;
      };
      runtime.remoteAgentDispatcher = (message, topic) async {
        remoteCalls++;
      };
      runtime.room.appendMessage(
        room: 'lobby',
        topicId: topic.id,
        senderId: 'ui:1',
        text: '开始',
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(controllerCalls, 1);
      expect(remoteCalls, 0);
    },
  );

  test('controller 主题未装配 controllerDispatcher 时也不误走 remote_agent', () async {
    final topic = runtime.room.createTopic(
      room: 'lobby',
      name: '控制任务',
      kind: 'complex',
      dialogMode: 'controller',
      appId: 'opencode',
      actionId: 'opencode.run',
    );
    var remoteCalls = 0;
    runtime.remoteAgentDispatcher = (message, topic) async {
      remoteCalls++;
    };
    runtime.room.appendMessage(
      room: 'lobby',
      topicId: topic.id,
      senderId: 'ui:1',
      text: '开始',
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(remoteCalls, 0);
  });
}

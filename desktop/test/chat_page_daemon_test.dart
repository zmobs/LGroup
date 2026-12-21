import 'dart:async';
import 'dart:io';

import 'package:dobuilder_app_kit/data/app_config.dart';
import 'package:do_builder/screens/chat_page.dart';
import 'package:dobuilder_app_kit/services/chat/daemon_chat_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

/// daemon 托管形态下的聊天页：不读本机凭据，只消费控制面快照。
void main() {
  testWidgets('有凭据时不显示配对视图，消息来自 daemon 快照', (tester) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('chat_daemon_'),
    ))!;
    addTearDown(() => deleteTempDirectory(directory));

    final transport = _SnapshotTransport(
      status: _status(hasCredentials: true),
      snapshot: _snapshot(
        messages: <Map<String, dynamic>>[_message('m1', '来自 daemon 的消息')],
      ),
    );
    final controller = DaemonChatController(transport: transport);
    addTearDown(controller.dispose);
    await tester.runAsync(() => controller.connect());

    await tester.pumpWidget(_app(directory: directory, controller: controller));
    await _settle(tester);

    expect(find.text('PAIRING_VIEW_MARKER'), findsNothing);
    expect(find.text('来自 daemon 的消息'), findsOneWidget);
    expect(find.text('已连接'), findsOneWidget);
    expect(transport.requests.any((r) => r['cmd'] == 'chat.snapshot'), isTrue);
  });

  testWidgets('daemon 未配对时仍显示配对视图', (tester) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('chat_daemon_'),
    ))!;
    addTearDown(() => deleteTempDirectory(directory));

    final transport = _SnapshotTransport(
      status: _status(hasCredentials: false),
      snapshot: _snapshot(messages: const <Map<String, dynamic>>[]),
    );
    final controller = DaemonChatController(transport: transport);
    addTearDown(controller.dispose);
    await tester.runAsync(() => controller.connect());

    await tester.pumpWidget(_app(directory: directory, controller: controller));
    await _settle(tester);

    expect(find.text('PAIRING_VIEW_MARKER'), findsOneWidget);
  });
}

Widget _app({
  required Directory directory,
  required DaemonChatController controller,
}) {
  return MaterialApp(
    home: Scaffold(
      body: ChatPage(
        dataDirectory: directory,
        isActive: true,
        autoProvision: false,
        config: AppConfig(
          rootDirectory: Directory(p.join(directory.path, 'config')),
        ),
        sharedChatService: controller,
        noCredentialsView: const Text('PAIRING_VIEW_MARKER'),
      ),
    ),
  );
}

/// 让异步（控制器连接、页面 bootstrap）跑完再判定。
Future<void> _settle(WidgetTester tester, {int rounds = 12}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
  await tester.pump();
}

Map<String, Object?> _status({required bool hasCredentials}) =>
    <String, Object?>{
      'state': 'connected',
      'connected': true,
      'hasCredentials': hasCredentials,
      'terminalId': hasCredentials ? 'term_a' : '',
      'displayName': '分身',
      'avatar': '',
      'activeGroupId': null,
      'serverOwnerId': '',
      'lastError': '',
    };

Map<String, Object?> _snapshot({
  required List<Map<String, dynamic>> messages,
}) => <String, Object?>{
  'revision': 1,
  'activeGroupId': null,
  'messages': messages,
  'hasMoreOlder': false,
  'loadingOlder': false,
  'members': <Map<String, dynamic>>[
    <String, dynamic>{'id': 'term_a', 'name': '分身'},
  ],
  'topics': <Map<String, dynamic>>[],
  'bots': <Map<String, dynamic>>[],
  'devices': <Map<String, dynamic>>[],
  'projects': <Map<String, dynamic>>[],
  'self': <String, dynamic>{'id': 'term_a', 'name': '分身'},
  'selfSlot': null,
  'serverOwnerId': '',
  'state': 'connected',
  'displayName': '分身',
  'avatar': '',
};

Map<String, dynamic> _message(String id, String text) => <String, dynamic>{
  'id': id,
  'room': 'lobby',
  'from': <String, dynamic>{'id': 'term_a', 'name': '分身'},
  'kind': 'text',
  'text': text,
  'createdAt': 0,
  'seq': 1,
};

class _SnapshotTransport implements ChatControlTransport {
  _SnapshotTransport({required this.status, required this.snapshot});

  final Map<String, Object?> status;
  final Map<String, Object?> snapshot;
  final List<Map<String, dynamic>> requests = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> send(Map<String, dynamic> request) async {
    requests.add(request);
    final data = request['cmd'] == 'chat.status' ? status : snapshot;
    return <String, dynamic>{'ok': true, 'version': '2', 'data': data};
  }

  @override
  Future<ChatControlEvents> subscribe() async =>
      _NoopEvents(Stream<Map<String, dynamic>>.empty());
}

class _NoopEvents implements ChatControlEvents {
  _NoopEvents(this.events);

  @override
  final Stream<Map<String, dynamic>> events;

  @override
  Future<void> close() async {}
}

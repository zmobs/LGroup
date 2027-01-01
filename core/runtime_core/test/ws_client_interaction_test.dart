import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:lgroup_runtime_core/lgroup_runtime_core.dart';
import 'package:test/test.dart';

void main() {
  test('收到 bot_task_interaction_expired 帧时投递到 interactionExpireds 流', () async {
    final server = await _MinimalAgentServer.start();
    addTearDown(server.close);

    final client = AgentWsClient(
      config: RuntimeConnectionConfig(
        serverUrl: server.url,
        terminalId: 'term_sat',
        slotId: 'slot_sat',
        room: 'lobby',
        displayName: 'sat',
        claimedAt: 0,
      ),
      token: 'tok',
      logger: const NoopChatLogger(),
      bots: AgentBotRegistry(),
      capabilities: AgentCapabilities(
        feed: AgentTaskFeed(),
        includeBuiltIns: false,
      ),
      endpoint: const RuntimeEndpointInfo(
        version: 'test',
        artifact: 'satellite',
        platform: 'linux',
      ),
      onTokenRotated: (_) async => true,
      onTask: (_) async {},
      onState: (_, _) {},
    );
    final running = client.run();
    addTearDown(() async {
      await client.stop();
      await running.timeout(const Duration(seconds: 3));
    });

    await _until(() => client.isConnected);
    final expired = client.interactionExpireds.first;
    server.send(<String, dynamic>{
      'type': kBotTaskInteractionExpiredType,
      'taskId': 'tsk_1',
      'interactionId': 'int_1',
    });
    final frame = await expired.timeout(const Duration(seconds: 3));
    expect(frame['taskId'], 'tsk_1');
    expect(frame['interactionId'], 'int_1');
  });
}

Future<void> _until(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待条件超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

class _MinimalAgentServer {
  _MinimalAgentServer._(this._server, this._sockets);

  final HttpServer _server;
  final List<WebSocket> _sockets;

  String get url => 'http://127.0.0.1:${_server.port}';

  static Future<_MinimalAgentServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final sockets = <WebSocket>[];
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      sockets.add(socket);
      socket.listen((raw) {
        final frame = decodeFrame(raw);
        if (frame?['type'] == 'auth') {
          socket.add('{"type":"ready","bots":[]}');
        }
      });
    });
    return _MinimalAgentServer._(server, sockets);
  }

  void send(Map<String, dynamic> frame) {
    for (final socket in _sockets) {
      socket.add(_encode(frame));
    }
  }

  Future<void> close() async {
    for (final socket in _sockets) {
      await socket.close();
    }
    await _server.close(force: true);
  }
}

String _encode(Map<String, dynamic> frame) {
  return const JsonEncoder().convert(frame);
}

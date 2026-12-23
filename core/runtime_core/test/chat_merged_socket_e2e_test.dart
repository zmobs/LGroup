import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:lgroup_runtime_core/lgroup_runtime_core.dart';
import 'package:test/test.dart';

/// 端到端回归：分身的 `agent+chat` 合并 socket 发消息，必须经服务端广播
/// 到主终端的聊天连接。覆盖「daemon → 云 → 主终端」整条链路，防止再次出现
/// 「分身在本地显示已发送、主终端大厅却收不到」。
void main() {
  test('分身合并连接发的消息，会经服务端广播到主终端', () async {
    final server = await _EchoRoomServer.start();
    addTearDown(server.close);

    final primary = ChatSession(
      credentials: ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_primary',
        token: 'tok',
        room: 'lobby',
        displayName: '主终端',
      ),
    );
    addTearDown(primary.dispose);

    final bridge = ChatSocketBridge();
    final satellite = ChatSession(
      transport: bridge,
      credentials: ChatCredentials(
        serverUrl: server.url,
        terminalId: 'term_sat',
        token: 'tok',
        room: 'lobby',
        displayName: 'Mac mini 分身',
      ),
    );
    addTearDown(() async {
      satellite.dispose();
      await bridge.close();
    });

    final client = AgentWsClient(
      config: RuntimeConnectionConfig(
        serverUrl: server.url,
        terminalId: 'term_sat',
        slotId: 'slot_sat',
        room: 'lobby',
        displayName: 'Mac mini 分身',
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
      chatBridge: bridge,
      chatDisplayName: () => 'Mac mini 分身',
      chatAvatar: () => '',
    );
    final running = client.run();
    addTearDown(() async {
      await client.stop();
      await running.timeout(const Duration(seconds: 3));
    });

    await primary.connect();
    await satellite.connect();
    await _until(() => primary.isConnected && satellite.isConnected);

    final id = satellite.sendText('来自 Mac mini 大厅');
    expect(id, isNotNull);

    await _until(
      () => primary.groupMessages.any(
        (message) => message.text == '来自 Mac mini 大厅',
      ),
    );
    final received = primary.groupMessages.lastWhere(
      (message) => message.text == '来自 Mac mini 大厅',
    );
    expect(received.from.id, 'term_sat');
    expect(received.from.name, 'Mac mini 分身');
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

/// 最小多连接聊天服务端：auth 回 ready，message 原样广播给所有连接。
class _EchoRoomServer {
  _EchoRoomServer._(this._server);

  final HttpServer _server;
  final List<WebSocket> _sockets = <WebSocket>[];
  final Map<WebSocket, Map<String, dynamic>> _members =
      <WebSocket, Map<String, dynamic>>{};
  int _seq = 0;

  String get url => 'http://127.0.0.1:${_server.port}';

  static Future<_EchoRoomServer> start() async {
    final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final server = _EchoRoomServer._(http);
    http.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      server._sockets.add(socket);
      socket.listen(
        (raw) {
          if (raw is String) {
            server._handle(socket, raw);
          }
        },
        onDone: () {
          server._sockets.remove(socket);
          server._members.remove(socket);
        },
      );
    });
    return server;
  }

  Future<void> close() async {
    for (final socket in List<WebSocket>.of(_sockets)) {
      await socket.close();
    }
    await _server.close(force: true);
  }

  void _handle(WebSocket socket, String raw) {
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map) {
      return;
    }
    final frame = Map<String, dynamic>.from(decoded);
    switch (frame['type']) {
      case 'auth':
        final member = <String, dynamic>{
          'id': '${frame['terminalId'] ?? ''}',
          'name': '${frame['displayName'] ?? '终端'}',
          'avatar': '',
        };
        _members[socket] = member;
        _send(socket, <String, dynamic>{
          'type': 'ready',
          'room': frame['room'] ?? 'lobby',
          'self': member,
          'members': <dynamic>[member],
          'history': <dynamic>[],
          'historyHasMore': false,
          'readCursors': <dynamic>[],
          'bots': <dynamic>[],
          'devices': <dynamic>[],
          'topics': <dynamic>[],
          'projects': <dynamic>[],
          'ownerTerminalId': '',
        });
        return;
      case 'message':
        final topicId = frame['topicId'];
        final message = <String, dynamic>{
          'id': '${frame['id'] ?? 'm${++_seq}'}',
          'room': 'lobby',
          'from':
              _members[socket] ??
              <String, dynamic>{'id': '', 'name': '', 'avatar': ''},
          'kind': 'text',
          'text': '${frame['text'] ?? ''}',
          'createdAt': DateTime.now().millisecondsSinceEpoch,
          'seq': ++_seq,
          if (topicId is String && topicId.isNotEmpty) 'topicId': topicId,
        };
        for (final target in List<WebSocket>.of(_sockets)) {
          _send(target, <String, dynamic>{
            'type': 'message',
            'message': message,
          });
        }
        return;
      case 'history':
        _send(socket, <String, dynamic>{
          'type': 'history',
          'messages': <dynamic>[],
          'hasMore': false,
        });
        return;
      case 'ping':
        _send(socket, <String, dynamic>{
          'type': 'pong',
          'at': DateTime.now().millisecondsSinceEpoch,
        });
        return;
    }
  }

  void _send(WebSocket socket, Map<String, dynamic> frame) {
    try {
      socket.add(jsonEncode(frame));
    } catch (_) {
      // 连接已断开：测试收尾阶段忽略。
    }
  }
}

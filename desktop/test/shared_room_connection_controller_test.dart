import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:lgroup_app_kit/services/chat/account_service.dart';
import 'package:lgroup_app_kit/services/chat/shared_room_connection_controller.dart';

import 'support/temp_dir.dart';

class _FakeAccount extends AccountService {
  _FakeAccount(Directory directory, this.serverUrlValue)
    : super(dataDirectory: directory);

  final String serverUrlValue;

  @override
  bool get signedIn => true;

  @override
  AccountUser? get user => const AccountUser(
    id: 'usr_1',
    email: 'owner@example.com',
    role: 'member',
    displayName: '测试用户',
  );

  @override
  String get serverUrl => serverUrlValue;

  @override
  Future<String?> ensureAccess() async => 'access-token';
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待超时，条件仍未满足');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('shared_room_ctl_');
  });

  tearDown(() async {
    await deleteTempDirectory(dataDirectory);
  });

  test('ready 延迟到达时不会误报连接失败，就绪后清空错误', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = Completer<void>();
    server.transform(WebSocketTransformer()).listen((socket) {
      socket.listen((data) {
        if (data is! String) {
          return;
        }
        final frame = jsonDecode(data) as Map<String, dynamic>;
        if (frame['type'] != 'auth') {
          return;
        }
        if (!accepted.isCompleted) {
          accepted.complete();
        }
        Timer(const Duration(milliseconds: 150), () {
          socket.add(
            jsonEncode(<String, Object?>{
              'type': 'ready',
              'room': frame['room'],
              'self': <String, Object?>{
                'id': frame['terminalId'],
                'name': frame['displayName'] ?? '测试用户',
                'avatar': frame['avatar'] ?? '',
              },
              'members': <Object?>[],
              'history': <Object?>[],
              'historyHasMore': false,
              'readCursors': <Object?>[],
            }),
          );
        });
      });
    });

    final account = _FakeAccount(
      dataDirectory,
      'http://127.0.0.1:${server.port}',
    );
    final controller = SharedRoomConnectionController(account);
    addTearDown(() {
      controller.dispose();
      return server.close(force: true);
    });

    const room = SharedRoomInfo(
      id: 'sr_1',
      name: '测试房间',
      members: 1,
      joined: true,
    );
    await controller.open(room);
    await accepted.future;
    // connect() 在 auth 发出后即返回，此时服务端还没发 ready：
    // 控制器不得把“还没 ready”判成“连接失败”。
    expect(controller.error, isEmpty);
    expect(controller.isConnecting, isTrue);

    await _waitUntil(() => controller.isConnected);
    expect(controller.error, isEmpty);
    expect(controller.room?.id, 'sr_1');
    expect(controller.lastConnectedAt, isNotNull);
    expect(controller.lastActivityAt, isNotNull);

    await controller.close();
    expect(controller.room, isNull);
    expect(controller.session, isNull);
  });

  test('membership 错误透传为终态错误且不再重连', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var connections = 0;
    server.transform(WebSocketTransformer()).listen((socket) {
      connections++;
      socket.listen((data) {
        if (data is! String) {
          return;
        }
        final frame = jsonDecode(data) as Map<String, dynamic>;
        if (frame['type'] != 'auth') {
          return;
        }
        socket.add(
          jsonEncode(<String, Object?>{
            'type': 'error',
            'code': 'membership',
            'message': '你还没有加入这个聊天室',
          }),
        );
        Timer(
          const Duration(milliseconds: 20),
          () => socket.close(1008, 'closed'),
        );
      });
    });

    final account = _FakeAccount(
      dataDirectory,
      'http://127.0.0.1:${server.port}',
    );
    final controller = SharedRoomConnectionController(account);
    addTearDown(() {
      controller.dispose();
      return server.close(force: true);
    });

    await controller.open(
      const SharedRoomInfo(id: 'sr_2', name: '未加入房间', members: 1),
    );
    await _waitUntil(() => controller.error.isNotEmpty);
    expect(controller.error, '你还没有加入这个聊天室');
    expect(controller.session?.chatDisabledReason, '你还没有加入这个聊天室');
    expect(controller.session?.state, ChatConnectionState.error);
    // 终态错误停止重连：等过退避窗口，服务端不应再收到新连接。
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(connections, 1);
    expect(controller.session?.state, ChatConnectionState.error);
    await controller.close();
  });
}

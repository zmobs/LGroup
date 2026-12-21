import 'package:dobuilder_chat_core/dobuilder_chat_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_chat_server.dart';

/// 验证「用户聊天室」的第二条连接：`role=user` + 会话 token，不碰终端凭据。
void main() {
  test('role=user 连接共享房间：能收发纯文本', () async {
    final server = await FakeChatServer.start();
    server.echoMessages = true;
    final session = ChatSession(
      credentials: ChatCredentials(
        serverUrl: server.url,
        terminalId: 'usr_1',
        token: 'access-token',
        room: 'g_sr_1',
      ),
      role: 'user',
    );
    try {
      await session.connect();
      await _waitUntil(() => session.isConnected);
      expect(server.authFrames.single['role'], 'user');
      expect(server.authFrames.single['room'], 'g_sr_1');

      session.sendText('你好，共享聊天室');
      await _waitUntil(
        () => session.messages.any(
          (message) => message.text == '你好，共享聊天室' && !message.pending,
        ),
      );
      final message = session.messages.lastWhere(
        (item) => item.text == '你好，共享聊天室',
      );
      expect(message.from.id, 'usr_1');
      expect(server.messageFrames.single['text'], '你好，共享聊天室');
    } finally {
      session.dispose();
      await server.close();
    }
  });
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待超时，条件仍未满足');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

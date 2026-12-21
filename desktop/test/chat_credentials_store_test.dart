import 'dart:io';

import 'package:dobuilder_app_kit/models/chat_models.dart';
import 'package:dobuilder_app_kit/services/chat/chat_credentials_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ChatCredentialsStore round-trips credentials', () async {
    final directory = await Directory.systemTemp.createTemp('dobuilder_chat_');
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    final store = ChatCredentialsStore(directory);

    expect(await store.read(), isNull);

    const credentials = ChatCredentials(
      serverUrl: 'https://chat.example.workers.dev',
      terminalId: 'term_a',
      token: 'plain-token-value',
      room: 'team',
      userId: 'usr_1',
      displayName: '台式机',
    );
    await store.write(credentials);

    final raw = await store.file.readAsString();
    if (Platform.isWindows) {
      expect(raw.contains('plain-token-value'), isFalse);
    }

    final parsed = await store.read();
    expect(parsed, isNotNull);
    expect(parsed!.terminalId, 'term_a');
    expect(parsed.token, 'plain-token-value');
    expect(parsed.room, 'team');
    expect(parsed.userId, 'usr_1');
    expect(parsed.displayName, '台式机');

    await store.clear();
    expect(await store.file.exists(), isFalse);
  });

  test('旧凭据文件没有 userId 时按空串读取（登录页据此重新领取）', () async {
    final directory = await Directory.systemTemp.createTemp('dobuilder_chat_');
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    final store = ChatCredentialsStore(directory);
    await store.file.parent.create(recursive: true);
    await store.file.writeAsString(
      '{"serverUrl":"https://chat.example.com","terminalId":"term_old",'
      '"token":"legacy-token","room":"lobby"}',
    );

    final parsed = await store.read();
    expect(parsed?.terminalId, 'term_old');
    expect(parsed?.userId, '');
  });
}

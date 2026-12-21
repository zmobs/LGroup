import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/models/chat_models.dart';
import 'package:dobuilder_app_kit/models/chat_usage.dart';
import 'package:dobuilder_app_kit/services/chat/chat_credentials_store.dart';
import 'package:dobuilder_app_kit/services/chat/chat_usage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, Object?> _payload() {
  return {
    'ok': true,
    'scope': 'terminal',
    'terminalId': 'term_a',
    'totals': {
      'messages': 12,
      'files': 3,
      'bytes': 2048,
      'rooms': 2,
      'terminals': 1,
      'days': 4,
    },
    'rooms': [
      {'label': 'lobby', 'messages': 10, 'files': 2, 'bytes': 1024},
    ],
    'days': [
      {'label': '2026-11-30', 'messages': 12, 'files': 3, 'bytes': 2048},
    ],
    'generatedAt': 1764480000000,
  };
}

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('dobuilder_usage_');
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  Future<ChatCredentialsStore> storeWithCredentials() async {
    final store = ChatCredentialsStore(directory);
    await store.write(
      const ChatCredentials(
        serverUrl: 'https://chat.example.workers.dev',
        terminalId: 'term_a',
        token: 'plain-token',
        room: 'lobby',
        displayName: '台式机',
      ),
    );
    return store;
  }

  test('ChatUsage parses totals and buckets defensively', () {
    final usage = ChatUsage.fromJson(_payload());

    expect(usage.scope, 'terminal');
    expect(usage.terminalId, 'term_a');
    expect(usage.totals.messages, 12);
    expect(usage.totals.files, 3);
    expect(usage.totals.bytes, 2048);
    expect(usage.totals.activeDays, 4);
    expect(usage.rooms.single.label, 'lobby');
    expect(usage.days.single.messages, 12);
    expect(usage.isAdmin, isFalse);

    final partial = ChatUsage.fromJson(<String, Object?>{
      'totals': <String, Object?>{},
    });
    expect(partial.totals.messages, 0);
    expect(partial.rooms, isEmpty);
    expect(
      () => ChatUsage.fromJson(<String, Object?>{}),
      throwsA(isA<FormatException>()),
    );
  });

  test(
    'refresh sends terminal headers and parses the usage response',
    () async {
      final store = await storeWithCredentials();
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode(_payload()),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final service = ChatUsageService(store: store, client: client);
      addTearDown(service.dispose);

      await service.refresh();

      expect(
        captured.url.toString(),
        'https://chat.example.workers.dev/api/usage',
      );
      expect(captured.headers['x-terminal-id'], 'term_a');
      expect(captured.headers['x-terminal-token'], 'plain-token');
      expect(service.usage, isNotNull);
      expect(service.usage!.totals.messages, 12);
      expect(service.error, isNull);
      expect(service.serverReachable, isTrue);
    },
  );

  test('checkHealth reports an unreachable worker', () async {
    final store = await storeWithCredentials();
    final client = MockClient((request) async {
      return http.Response('ok', 200);
    });
    final service = ChatUsageService(store: store, client: client);
    addTearDown(service.dispose);

    expect(await service.checkHealth(), isTrue);
    expect(service.serverReachable, isTrue);
    expect(service.healthError, isNull);
  });

  test('refresh without credentials reports a friendly error', () async {
    final service = ChatUsageService(
      store: ChatCredentialsStore(directory),
      client: MockClient((request) async => http.Response('{}', 200)),
    );
    addTearDown(service.dispose);

    await service.refresh();

    expect(service.usage, isNull);
    expect(service.error, contains('尚未配置云端凭据'));
  });
}

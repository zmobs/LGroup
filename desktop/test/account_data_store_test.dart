import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_app_kit/services/chat/account_data_store.dart';
import 'package:lgroup_app_kit/services/chat/account_service.dart';
import 'package:lgroup_app_kit/services/chat/inventory_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

const _jsonHeaders = <String, String>{
  'content-type': 'application/json; charset=utf-8',
};

const _credentials = ChatCredentials(
  serverUrl: 'https://chat.example.com',
  terminalId: 'term_main',
  token: 'tk_main',
  room: 'lobby',
);

Map<String, Object?> _authPayload(String userId) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return <String, Object?>{
    'ok': true,
    'user': <String, Object?>{
      'id': userId,
      'email': '$userId@example.com',
      'role': 'owner',
    },
    'access': 'access-$userId',
    'refresh': 'refresh-$userId',
    'accessExpiresAt': now + 3600 * 1000,
    'refreshExpiresAt': now + 30 * 24 * 3600 * 1000,
  };
}

Map<String, Object?> _roomsPayload(String suffix) => <String, Object?>{
  'defaultRoomId': 'sr_$suffix',
  'rooms': <Map<String, Object?>>[
    <String, Object?>{
      'id': 'sr_$suffix',
      'name': 'room-$suffix',
      'members': 2,
      'joined': true,
      'canDelete': false,
      'joinPolicy': 'open',
      'createdAt': 1,
    },
  ],
};

Map<String, Object?> _devicesPayload(String suffix) => <String, Object?>{
  'ok': true,
  'room': 'lobby',
  'devices': <Object?>[
    <String, Object?>{
      'id': 'term_$suffix',
      'name': 'device-$suffix',
      'artifact': 'primary',
      'isPrimary': true,
      'online': true,
    },
  ],
  'limits': <String, Object?>{
    'satellites': 4,
    'used': 1,
    'remaining': 3,
    'primaries': 2,
    'primaryUsed': 1,
    'primaryRemaining': 1,
  },
};

Map<String, Object?> _inventoryPayload() => <String, Object?>{
  'rev': 3,
  'projects': <Map<String, Object?>>[
    <String, Object?>{'id': 'pj_1', 'name': 'LGroup', 'sort': 1},
  ],
  'apps': <Map<String, Object?>>[
    <String, Object?>{'id': 'workbuddy', 'enabled': true},
  ],
};

class _Server {
  int roomsCalls = 0;
  int devicesCalls = 0;
  int inventoryCalls = 0;
  bool fail = false;
  String accountTag = 'u1';
  Completer<void>? roomsGate;

  late final MockClient client = MockClient((request) async {
    final path = request.url.path;
    if (path == '/api/auth/login') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final email = body['email'] as String? ?? '';
      final userId = email.startsWith('usr_')
          ? email.split('@').first
          : 'usr_1';
      return http.Response(
        jsonEncode(_authPayload(userId)),
        200,
        headers: _jsonHeaders,
      );
    }
    if (path == '/api/auth/logout' || path == '/api/auth/logout-all') {
      return http.Response('{"ok":true}', 200, headers: _jsonHeaders);
    }
    if (path == '/api/me/rooms') {
      roomsCalls++;
      final gate = roomsGate;
      if (gate != null) {
        await gate.future;
      }
      if (fail) {
        return http.Response(
          '{"error":"server busy"}',
          500,
          headers: _jsonHeaders,
        );
      }
      return http.Response(
        jsonEncode(_roomsPayload(accountTag)),
        200,
        headers: _jsonHeaders,
      );
    }
    if (path == '/api/me/terminals' && request.method == 'GET') {
      devicesCalls++;
      if (fail) {
        return http.Response(
          '{"error":"server busy"}',
          500,
          headers: _jsonHeaders,
        );
      }
      return http.Response(
        jsonEncode(_devicesPayload(accountTag)),
        200,
        headers: _jsonHeaders,
      );
    }
    if (path == '/api/me/inventory') {
      inventoryCalls++;
      if (fail) {
        return http.Response(
          '{"error":"server busy"}',
          500,
          headers: _jsonHeaders,
        );
      }
      return http.Response(
        jsonEncode(_inventoryPayload()),
        200,
        headers: _jsonHeaders,
      );
    }
    return http.Response('{"error":"Not found"}', 404, headers: _jsonHeaders);
  });
}

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('dobuilder_data_');
  });

  tearDown(() async {
    await deleteTempDirectory(dataDirectory);
  });

  AccountDataStore createStore(AccountService service, _Server server) {
    return AccountDataStore(
      dataDirectory: dataDirectory,
      account: service,
      inventoryService: InventoryService(
        dataDirectory: dataDirectory,
        client: server.client,
      ),
    );
  }

  Future<void> waitUntilGone(File file) async {
    for (var i = 0; i < 100 && await file.exists(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<AccountService> loginService(_Server server) async {
    final service = AccountService(
      dataDirectory: dataDirectory,
      client: server.client,
    );
    await service.login(
      serverUrl: 'https://chat.example.com',
      email: 'usr_1@example.com',
      code: '123456',
    );
    return service;
  }

  test('restart reads local cache first without refetching', () async {
    final server = _Server();
    final service = await loginService(server);
    final store = createStore(service, server);

    final rooms = await store.loadRooms(refresh: true, force: true);
    final devices = await store.loadDevices(refresh: true, force: true);
    final inventory = await store.loadInventory(
      refresh: true,
      force: true,
      credentials: _credentials,
    );
    expect(rooms.single.name, 'room-u1');
    expect(devices.devices.single.id, 'term_u1');
    expect(devices.limits?.remaining, 3);
    expect(inventory?.rev, 3);
    expect(server.roomsCalls, 1);
    expect(server.devicesCalls, 1);
    expect(server.inventoryCalls, 1);
    store.dispose();
    service.dispose();

    final service2 = AccountService(
      dataDirectory: dataDirectory,
      client: server.client,
    );
    await service2.load();
    final store2 = createStore(service2, server);
    expect((await store2.loadRooms()).single.name, 'room-u1');
    expect((await store2.loadDevices()).devices.single.id, 'term_u1');
    expect((await store2.loadInventory())?.rev, 3);
    expect(server.roomsCalls, 1);
    expect(server.devicesCalls, 1);
    expect(server.inventoryCalls, 1);
    store2.dispose();
    service2.dispose();
  });

  test('refresh respects TTL, force bypasses cache', () async {
    final server = _Server();
    final service = await loginService(server);
    final store = createStore(service, server);

    expect(
      (await store.loadRooms(refresh: true, force: true)).single.name,
      'room-u1',
    );
    expect(server.roomsCalls, 1);

    server.accountTag = 'u2';
    expect((await store.loadRooms(refresh: true)).single.name, 'room-u1');
    expect(server.roomsCalls, 1, reason: 'TTL 内不应重复拉取');

    expect(
      (await store.loadRooms(refresh: true, force: true)).single.name,
      'room-u2',
    );
    expect(server.roomsCalls, 2);
    store.dispose();
    service.dispose();
  });

  test('concurrent loads share a single request per domain', () async {
    final server = _Server();
    final service = await loginService(server);
    final store = createStore(service, server);
    final gate = Completer<void>();
    server.roomsGate = gate;

    final futures = <Future<List<SharedRoomInfo>>>[
      store.loadRooms(refresh: true, force: true),
      store.loadRooms(refresh: true, force: true),
      store.loadRooms(refresh: true, force: true),
    ];
    gate.complete();
    final results = await Future.wait(futures);

    expect(server.roomsCalls, 1);
    expect(results.every((rooms) => rooms.single.name == 'room-u1'), isTrue);
    store.dispose();
    service.dispose();
  });

  test('failed refresh keeps stale cache and records error', () async {
    final server = _Server();
    final service = await loginService(server);
    final store = createStore(service, server);

    await store.loadRooms(refresh: true, force: true);
    await store.loadDevices(refresh: true, force: true);
    expect(store.rooms.single.name, 'room-u1');

    server.fail = true;
    await store.loadRooms(refresh: true, force: true);
    await store.loadDevices(refresh: true, force: true);

    expect(store.rooms.single.name, 'room-u1', reason: '失败不应清空缓存');
    expect(store.roomsError, 'server busy');
    expect(store.devices.single.id, 'term_u1');
    expect(store.devicesError, 'server busy');
    store.dispose();
    service.dispose();
  });

  test('account switch and logout clear memory and disk cache', () async {
    final server = _Server();
    final service = await loginService(server);
    final store = createStore(service, server);

    await store.loadRooms(refresh: true, force: true);
    await store.loadDevices(refresh: true, force: true);
    await store.loadInventory(
      refresh: true,
      force: true,
      credentials: _credentials,
    );
    final cacheFile = store.cacheFile;
    expect(await cacheFile.exists(), isTrue);

    server.accountTag = 'u2';
    await service.login(
      serverUrl: 'https://chat.example.com',
      email: 'usr_2@example.com',
      code: '123456',
    );
    await Future<void>.delayed(Duration.zero);
    expect(store.rooms, isEmpty);
    expect(store.devices, isEmpty);
    expect(store.inventory, isNull);
    await waitUntilGone(cacheFile);
    expect(await cacheFile.exists(), isFalse, reason: '换账号必须删旧缓存');

    await store.loadRooms(refresh: true, force: true);
    expect(store.rooms.single.name, 'room-u2');

    await service.logout();
    await Future<void>.delayed(Duration.zero);
    expect(store.rooms, isEmpty);
    expect(store.devices, isEmpty);
    expect(store.inventory, isNull);
    await waitUntilGone(cacheFile);
    expect(await cacheFile.exists(), isFalse);
    store.dispose();
    service.dispose();
  });

  test('cache is isolated per account', () async {
    final server = _Server();
    final service = await loginService(server);
    final store = createStore(service, server);
    await store.loadRooms(refresh: true, force: true);
    store.dispose();
    service.dispose();

    final cacheFile = File(
      p.join(dataDirectory.path, 'account', 'account_data.json'),
    );
    final raw =
        jsonDecode(await cacheFile.readAsString()) as Map<String, dynamic>;
    raw['accountKey'] = 'https://chat.example.com|usr_other';
    await cacheFile.writeAsString(jsonEncode(raw));

    final service2 = AccountService(
      dataDirectory: dataDirectory,
      client: server.client,
    );
    await service2.load();
    final store2 = createStore(service2, server);
    expect(await store2.loadRooms(), isEmpty);
    store2.dispose();
    service2.dispose();
  });
}

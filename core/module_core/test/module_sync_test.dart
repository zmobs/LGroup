import 'dart:convert';
import 'dart:io';

import 'package:lgroup_module_core/lgroup_module_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('module_sync_engine_');
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('ensureLocalDeviceId 首次生成 dev_ 标识，之后复用同一份', () async {
    final first = await ensureLocalDeviceId(root);
    expect(first, startsWith('dev_'));
    final file = File(p.join(root.path, 'device.json'));
    expect(await file.exists(), isTrue);
    expect(await readLocalDeviceId(root), first);

    final second = await ensureLocalDeviceId(root);
    expect(second, first);
  });

  test('同步客户端：终端凭据走 x-terminal-*，都不给时明确失败', () async {
    late http.Request captured;
    final client = ModuleSyncClient(
      client: MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode(<String, Object?>{
            'module': 'reminders',
            'revision': 1,
            'records': <Object?>[],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      }),
    );
    final result = await client.sync(
      serverUrl: 'https://example.test/',
      terminalId: 'term_1',
      terminalToken: 'tk_1',
      module: 'reminders',
      since: 0,
      changes: const <SyncRecord>[],
    );
    expect(result.revision, 1);
    expect(
      captured.url.toString(),
      'https://example.test/api/modules/reminders/sync',
    );
    expect(captured.headers['x-terminal-id'], 'term_1');
    expect(captured.headers['x-terminal-token'], 'tk_1');
    expect(captured.headers.containsKey('authorization'), isFalse);

    expect(
      () => client.sync(
        serverUrl: 'https://example.test',
        module: 'reminders',
        since: 0,
        changes: const <SyncRecord>[],
      ),
      throwsA(isA<ModuleSyncException>()),
    );
    client.close();
  });

  test('同步引擎：经适配表推送本地变更并把远端合并结果落回', () async {
    final remoteData = <String, Object?>{'id': 'r2', 'title': '远端提醒'};
    final pushed = <Map<String, dynamic>>[];
    final client = ModuleSyncClient(
      client: MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        for (final item in body['changes'] as List) {
          pushed.add(Map<String, dynamic>.from(item as Map));
        }
        return http.Response(
          jsonEncode(<String, Object?>{
            'module': 'reminders',
            'revision': 5,
            'records': <Map<String, Object?>>[
              ...pushed,
              <String, Object?>{
                'id': 'r2',
                'updatedAt': 900,
                'deviceId': 'dev_other',
                'deleted': false,
                'data': remoteData,
                'rev': 5,
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      }),
    );
    var local = <String, Map<String, Object?>>{
      'r1': <String, Object?>{'id': 'r1', 'title': '本机提醒'},
    };
    var appliedCount = 0;
    final engine = ModuleSyncEngine(
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
      client: client,
      sessionProvider: () async => ModuleSyncSession(
        serverUrl: 'https://example.test',
        accessToken: 'token',
        deviceId: 'dev_local',
        rootDirectory: root,
      ),
      adapters: <ModuleSyncAdapter>[
        ModuleSyncAdapter(
          module: 'reminders',
          load: (_) async => local,
          apply: (_, records) async {
            local = records;
            appliedCount++;
          },
        ),
      ],
    );
    addTearDown(engine.dispose);

    await engine.syncNow();

    expect(pushed.single['id'], 'r1');
    expect(pushed.single['deviceId'], 'dev_local');
    expect(appliedCount, 1);
    expect(local.keys, containsAll(<String>['r1', 'r2']));
    expect(
      await File(p.join(root.path, 'sync', 'reminders.json')).exists(),
      isTrue,
    );
  });

  test('同步引擎：账本落后且本地无变更时只发纯拉取请求并落回远端新增', () async {
    var local = <String, Map<String, Object?>>{
      'r1': <String, Object?>{'id': 'r1', 'title': '本机提醒'},
    };
    await const ModuleSyncLedgerStore().save(
      root,
      'reminders',
      SyncLedger(
        revision: 58,
        entries: <String, SyncLedgerEntry>{
          'r1': SyncLedgerEntry(
            updatedAt: 1000,
            deviceId: 'dev_local',
            deleted: false,
            hash: syncPayloadDigest(local['r1']!),
          ),
        },
      ),
    );
    final requests = <Map<String, dynamic>>[];
    final client = ModuleSyncClient(
      client: MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        requests.add(body);
        return http.Response(
          jsonEncode(<String, Object?>{
            'module': 'reminders',
            'revision': 2705,
            'records': <Object?>[
              <String, Object?>{
                'id': 'dostory-admin-setup-2985',
                'updatedAt': 900,
                'deviceId': 'app:app_1',
                'deleted': false,
                'data': <String, Object?>{'title': 'DoStory 管理员初始化'},
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      }),
    );
    final engine = ModuleSyncEngine(
      client: client,
      sessionProvider: () async => ModuleSyncSession(
        serverUrl: 'https://example.test',
        accessToken: 'token',
        deviceId: 'dev_local',
        rootDirectory: root,
      ),
      adapters: <ModuleSyncAdapter>[
        ModuleSyncAdapter(
          module: 'reminders',
          load: (_) async => local,
          apply: (_, records) async {
            local = records;
          },
        ),
      ],
    );
    addTearDown(engine.dispose);

    await engine.syncNow();

    expect(requests, hasLength(1));
    expect(requests.single['since'], 58);
    expect(requests.single['changes'], isEmpty);
    expect(local.keys, contains('dostory-admin-setup-2985'));
    final ledger = await const ModuleSyncLedgerStore().load(root, 'reminders');
    expect(ledger.revision, 2705);
  });

  test('同步客户端默认超时为 30 秒', () {
    final client = ModuleSyncClient();
    addTearDown(client.close);
    expect(client.timeout, const Duration(seconds: 30));
  });

  test('同步引擎：本地落盘失败时保留旧 revision，下轮可重拉', () async {
    var appliedCount = 0;
    var local = <String, Map<String, Object?>>{};
    final client = ModuleSyncClient(
      client: MockClient(
        (_) async => http.Response(
          jsonEncode(<String, Object?>{
            'module': 'reminders',
            'revision': 5,
            'records': <Object?>[
              <String, Object?>{
                'id': 'r2',
                'updatedAt': 900,
                'deviceId': 'dev_other',
                'deleted': false,
                'data': <String, Object?>{'title': '远端提醒'},
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        ),
      ),
    );
    final warnings = <String>[];
    final engine = ModuleSyncEngine(
      client: client,
      logger: ModuleSyncLogger(
        warn: (message, {error, stackTrace}) => warnings.add(message),
      ),
      sessionProvider: () async => ModuleSyncSession(
        serverUrl: 'https://example.test',
        accessToken: 'token',
        deviceId: 'dev_local',
        rootDirectory: root,
      ),
      adapters: <ModuleSyncAdapter>[
        ModuleSyncAdapter(
          module: 'reminders',
          load: (_) async => local,
          apply: (_, records) async {
            appliedCount++;
            if (appliedCount == 1) {
              throw const FileSystemException('disk full');
            }
            local = records;
          },
        ),
      ],
    );
    addTearDown(engine.dispose);

    await engine.syncNow();
    expect(warnings.any((m) => m.contains('落盘失败')), isTrue);
    var ledger = await const ModuleSyncLedgerStore().load(root, 'reminders');
    expect(ledger.revision, 0);
    expect(ledger.entries, isEmpty);

    await engine.syncNow();
    ledger = await const ModuleSyncLedgerStore().load(root, 'reminders');
    expect(ledger.revision, 5);
    expect(local.keys, contains('r2'));
  });

  test('同步引擎：modules 过滤只同步指定模块', () async {
    final requested = <String>[];
    final client = ModuleSyncClient(
      client: MockClient((request) async {
        final module = request.url.pathSegments[2];
        requested.add(module);
        return http.Response(
          jsonEncode(<String, Object?>{
            'module': module,
            'revision': 1,
            'records': <Object?>[],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      }),
    );
    final engine = ModuleSyncEngine(
      client: client,
      sessionProvider: () async => ModuleSyncSession(
        serverUrl: 'https://example.test',
        accessToken: 'token',
        deviceId: 'dev_local',
        rootDirectory: root,
      ),
      adapters: <ModuleSyncAdapter>[
        ModuleSyncAdapter(
          module: 'reminders',
          load: (_) async => <String, Map<String, Object?>>{},
          apply: (_, _) async {},
        ),
        ModuleSyncAdapter(
          module: 'dashboard_panels',
          load: (_) async => <String, Map<String, Object?>>{},
          apply: (_, _) async {},
        ),
      ],
    );
    addTearDown(engine.dispose);

    await engine.syncNow(modules: const <String>{'reminders'});

    expect(requested, <String>['reminders']);
  });
}

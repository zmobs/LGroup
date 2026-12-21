import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/models/chat_models.dart';
import 'package:dobuilder_app_kit/services/chat/inventory_service.dart';
import 'package:do_builder/screens/topics_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

const _credentials = ChatCredentials(
  serverUrl: 'https://chat.example.com',
  terminalId: 'term_main',
  token: 'tk_main',
  room: 'lobby',
);

Map<String, Object?> _payload() => <String, Object?>{
  'rev': 7,
  'projects': <Map<String, Object?>>[
    <String, Object?>{
      'id': 'pj_1',
      'name': 'DoBuilder',
      'remoteUrl': 'gitee.com/dqq/do-builder',
      'alias': '',
      'grp': 'Story',
      'sort': 3,
      'updatedAt': 123,
      'cloneable': true,
      'presence': <Map<String, Object?>>[
        <String, Object?>{'terminalId': 'term_main', 'present': true},
        <String, Object?>{'terminalId': 'sat_mac', 'present': false},
      ],
    },
    <String, Object?>{
      'id': 'pj_2',
      'name': 'LocalOnly',
      'remoteUrl': '',
      'cloneable': false,
      'presence': <Map<String, Object?>>[],
    },
  ],
  'projectGroups': <Map<String, Object?>>[
    <String, Object?>{'name': 'Story', 'sort': 1},
    <String, Object?>{'name': 'Empty', 'sort': 2},
  ],
  'apps': <Map<String, Object?>>[
    <String, Object?>{'id': 'workbuddy', 'enabled': true, 'updatedAt': 100},
    <String, Object?>{'id': 'opencode', 'enabled': false, 'updatedAt': 101},
  ],
  'plugins': <Map<String, Object?>>[
    <String, Object?>{
      'id': 'demo',
      'enabled': true,
      'installedVersion': '1.0.0',
      'source': 'builtin',
    },
  ],
};

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('dobuilder_inv_');
  });

  tearDown(() async {
    await deleteTempDirectory(dataDirectory);
  });

  test('拉取账号清单：解析工程与 presence，并写入缓存', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/api/me/inventory');
      expect(request.headers['x-terminal-id'], 'term_main');
      expect(request.headers['x-terminal-token'], 'tk_main');
      return http.Response(
        jsonEncode(_payload()),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    });
    final service = InventoryService(
      dataDirectory: dataDirectory,
      client: client,
    );

    final inventory = await service.load(
      refresh: true,
      credentials: _credentials,
    );

    expect(inventory, isNotNull);
    expect(inventory!.rev, 7);
    expect(inventory.projects, hasLength(2));
    final doBuilder = inventory.projects.first;
    expect(doBuilder.name, 'DoBuilder');
    expect(doBuilder.remoteUrl, 'gitee.com/dqq/do-builder');
    // presence 只收 present=true 的终端。
    expect(doBuilder.presentTerminals, <String>{'term_main'});
    expect(doBuilder.isPresentOn('term_main'), isTrue);
    expect(doBuilder.isPresentOn('sat_mac'), isFalse);
    expect(doBuilder.group, 'Story');
    expect(doBuilder.sort, 3);
    expect(doBuilder.updatedAt?.millisecondsSinceEpoch, 123);
    // 账号级分组（含空分组）单独下发，客户端用它恢复分组顺序。
    expect(inventory.projectGroups.map((group) => group.name), <String>[
      'Story',
      'Empty',
    ]);
    expect(inventory.projects.last.cloneable, isFalse);
    // 账号启用清单：只收 enabled=true 的应用 id。
    expect(inventory.enabledAppIds, <String>{'workbuddy'});
    expect(inventory.appById('opencode')?.enabled, isFalse);
    expect(inventory.plugins.single.installedVersion, '1.0.0');

    final cacheFile = File(p.join(dataDirectory.path, 'cloud_inventory.json'));
    expect(await cacheFile.exists(), isTrue);
    // 缓存要带上 apps/plugins，断网重开时白名单不会退回全量。
    final cached = jsonDecode(await cacheFile.readAsString()) as Map;
    expect((cached['apps'] as List), hasLength(2));
    expect((cached['projectGroups'] as List), hasLength(2));
    service.close();
  });

  test('断网时读缓存；旧服务端 404 返回 null', () async {
    final online = InventoryService(
      dataDirectory: dataDirectory,
      client: MockClient(
        (_) async => http.Response(jsonEncode(_payload()), 200),
      ),
    );
    await online.load(refresh: true, credentials: _credentials);
    online.close();

    final offline = InventoryService(
      dataDirectory: dataDirectory,
      client: MockClient((_) async => http.Response('', 500)),
    );
    final cached = await offline.load();
    expect(cached?.projects.first.name, 'DoBuilder');
    offline.close();

    final fresh = InventoryService(
      dataDirectory: dataDirectory,
      client: MockClient((_) async => http.Response('Not found', 404)),
    );
    final missing = await fresh.load(refresh: true, credentials: _credentials);
    // 404 时保留缓存，调用方按旧服务端处理。
    expect(missing?.projects.first.name, 'DoBuilder');
    fresh.close();
  });

  test('保鲜期内不重复拉清单，过期后才重新拉', () async {
    var calls = 0;
    final service = InventoryService(
      dataDirectory: dataDirectory,
      client: MockClient((_) async {
        calls++;
        return http.Response(jsonEncode(_payload()), 200);
      }),
    );

    await service.load(refresh: true, credentials: _credentials);
    expect(calls, 1);

    // 保鲜期内直接用缓存：反复开新建对话框不该每次都打一次网络。
    await service.load(
      refresh: true,
      credentials: _credentials,
      maxAge: const Duration(minutes: 1),
    );
    expect(calls, 1);

    // 保鲜期过了（或不设保鲜期）才重新拉。
    await service.load(
      refresh: true,
      credentials: _credentials,
      maxAge: Duration.zero,
    );
    expect(calls, 2);
    service.close();
  });

  test('TopicProjectOption 按执行终端判断未下载', () {
    const option = TopicProjectOption(
      name: 'DoBuilder',
      projectId: 'pj_1',
      fromCloud: true,
      presentTerminals: <String>{'term_main'},
    );
    expect(option.selectable, isTrue);
    expect(option.isPresentOn('term_main'), isTrue);
    expect(option.isPresentOn('sat_mac'), isFalse);
    expect(option.isPresentOn(''), isFalse);

    const legacy = TopicProjectOption(name: 'Old', projectId: 'pj_old');
    expect(legacy.fromCloud, isFalse);
    expect(legacy.isPresentOn('sat_mac'), isFalse);
  });
}

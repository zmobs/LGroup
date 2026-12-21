import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_module_core/dobuilder_module_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('dashboard_panels_sync_');
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('存储：未配置返回 null，保存后按顺序去重读回，清除后回到未配置', () async {
    final store = DashboardPanelStore(root);
    expect(await store.load(), isNull);

    await store.save(
      const DashboardPanelPrefs(homePanelIds: ['disk', 'tasks', 'disk']),
    );
    final loaded = await store.load();
    expect(loaded?.homePanelIds, ['disk', 'tasks']);

    await store.clear();
    expect(await store.load(), isNull);
    expect(await store.file.exists(), isFalse);
  });

  test('存储：损坏文件经 onError 上报并按未配置处理', () async {
    final errors = <String>[];
    final file = File(p.join(root.path, 'dashboard_panels.json'));
    await file.writeAsString('{bad');
    final store = DashboardPanelStore(
      root,
      onError: (message, error, stackTrace) => errors.add(message),
    );
    expect(await store.load(), isNull);
    expect(errors, hasLength(1));
  });

  test('存储：目录可切换，读取跟随新目录', () async {
    final a = Directory(p.join(root.path, 'a'));
    final b = Directory(p.join(root.path, 'b'));
    await DashboardPanelStore(a)
        .save(const DashboardPanelPrefs(homePanelIds: ['only_a']));
    final store = DashboardPanelStore(b);
    expect(await store.load(), isNull);
    await store.setDirectory(a);
    expect((await store.load())?.homePanelIds, ['only_a']);
  });

  test('适配器：加载为单条 home_panels 记录，应用时过滤并截断到四个槽位', () async {
    final adapter = dashboardPanelsSyncAdapter();
    expect(adapter.module, 'dashboard_panels');
    expect(await adapter.load(root), isEmpty);

    await DashboardPanelStore(
      root,
    ).save(const DashboardPanelPrefs(homePanelIds: ['disk', 'unknown_local']));
    expect(await adapter.load(root), <String, Map<String, Object?>>{
      'home_panels': <String, Object?>{
        'homePanelIds': ['disk', 'unknown_local'],
      },
    });

    var applied = 0;
    final merging = dashboardPanelsSyncAdapter(
      onApplied: (root) async => applied++,
    );
    await merging.apply(root, <String, Map<String, Object?>>{
      'home_panels': <String, Object?>{
        'homePanelIds': <Object?>[' b ', 'a', 'b', 42, '', 'c', 'd', 'e'],
      },
    });
    expect(applied, 1);
    expect((await DashboardPanelStore(root).load())?.homePanelIds, [
      'b',
      'a',
      'c',
      'd',
    ]);

    // 远端没有这条记录（墓碑 / 从未配置）：清掉本地配置。
    await merging.apply(root, const <String, Map<String, Object?>>{});
    expect(await DashboardPanelStore(root).load(), isNull);
  });

  test('同步引擎：本地选择上行，远端较新的选择整份覆盖落盘并回调', () async {
    await DashboardPanelStore(root)
        .save(const DashboardPanelPrefs(homePanelIds: ['local_panel']));
    final pushed = <Map<String, dynamic>>[];
    final client = ModuleSyncClient(
      client: MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        for (final item in body['changes'] as List) {
          pushed.add(Map<String, dynamic>.from(item as Map));
        }
        return http.Response(
          jsonEncode(<String, Object?>{
            'module': 'dashboard_panels',
            'revision': 3,
            'records': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'home_panels',
                'updatedAt': 9000,
                'deviceId': 'dev_remote',
                'deleted': false,
                'data': <String, Object?>{
                  'homePanelIds': ['remote_panel', 'disk'],
                },
                'rev': 3,
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      }),
    );
    final appliedRoots = <Directory>[];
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
        dashboardPanelsSyncAdapter(
          onApplied: (root) async => appliedRoots.add(root),
        ),
      ],
    );
    addTearDown(engine.dispose);

    await engine.syncNow();

    expect(pushed.single['id'], 'home_panels');
    expect(pushed.single['deviceId'], 'dev_local');
    expect((pushed.single['data'] as Map)['homePanelIds'], ['local_panel']);
    expect(appliedRoots, hasLength(1));
    expect((await DashboardPanelStore(root).load())?.homePanelIds, [
      'remote_panel',
      'disk',
    ]);
  });
}

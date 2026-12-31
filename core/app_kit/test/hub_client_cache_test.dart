import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/hub/hub_client_cache.dart';
import 'package:path/path.dart' as p;

Map<String, dynamic> _message({
  required String id,
  required String text,
  String? topicId,
  int seq = 1,
  int createdAt = 1000,
}) => <String, dynamic>{
  'id': id,
  'room': 'lobby',
  'from': <String, dynamic>{'id': 'term_a', 'name': '桌面'},
  'kind': 'text',
  'text': text,
  'topicId': ?topicId,
  'createdAt': createdAt,
  'seq': seq,
  'attachments': <Map<String, dynamic>>[
    <String, dynamic>{
      'id': 'att_1',
      'name': '报告.txt',
      'size': 12,
      'contentType': 'text/plain',
      'url': 'hub://attachment/att_1',
    },
  ],
  'card': <String, dynamic>{
    'type': 'app_status',
    'title': '应用状态',
    'fields': <Map<String, dynamic>>[
      <String, dynamic>{'label': '安装', 'value': '已安装'},
    ],
  },
};

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('hub_client_cache_test_');
  });

  tearDown(() async {
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  test('缓存写入/读取：带 schema 版本、附件元数据与卡片字段', () async {
    final store = HubClientCacheStore(temp, maxBytes: 64 * 1024);
    final now = DateTime.now().millisecondsSinceEpoch;
    await store.save(
      HubClientCacheSnapshot(
        hubId: 'hub_a',
        updatedAt: now,
        lobbyMessages: <Map<String, dynamic>>[_message(id: 'm1', text: '大厅消息')],
        topicMessages: <String, List<Map<String, dynamic>>>{
          'topic_1': <Map<String, dynamic>>[
            _message(id: 'm2', text: '主题消息', topicId: 'topic_1', seq: 2),
          ],
        },
        topics: <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'topic_1',
            'name': '发布 1.2',
            'status': 'open',
            'createdAt': now,
            'lastActiveAt': now,
          },
        ],
        bots: <Map<String, dynamic>>[
          <String, dynamic>{'id': 'bot_assistant', 'name': '助手'},
        ],
        devices: <Map<String, dynamic>>[
          <String, dynamic>{
            'terminalId': 'dev_1',
            'botId': 'bot_dev_1',
            'name': '书房分身',
          },
        ],
      ),
    );

    final file = store.snapshotFile('hub_a');
    expect(await file.exists(), isTrue);
    final decoded = jsonDecode(await file.readAsString()) as Map;
    expect(decoded['schema'], HubClientCacheStore.schemaVersion);

    final loaded = await store.loadActive();
    expect(loaded, isNotNull);
    expect(loaded!.hubId, 'hub_a');
    expect(loaded.updatedAt, now);
    expect(loaded.lobbyMessages.single['id'], 'm1');
    expect(loaded.lobbyMessages.single['attachments'], isNotEmpty);
    expect((loaded.lobbyMessages.single['card'] as Map)['title'], '应用状态');
    expect(loaded.topicMessages['topic_1']!.single['text'], '主题消息');
    expect(loaded.topics.single['name'], '发布 1.2');
    expect(loaded.bots.single['id'], 'bot_assistant');
    expect(loaded.devices.single['terminalId'], 'dev_1');

    final byHub = await store.loadHub('hub_a');
    expect(byHub, isNotNull);
    expect(byHub!.hubId, 'hub_a');
  });

  test('损坏恢复：坏 JSON / 版本不匹配 / active 指针损坏都不崩溃', () async {
    final store = HubClientCacheStore(temp, maxBytes: 64 * 1024);
    final now = DateTime.now().millisecondsSinceEpoch;
    final snapshot = HubClientCacheSnapshot(
      hubId: 'hub_a',
      updatedAt: now,
      lobbyMessages: <Map<String, dynamic>>[_message(id: 'm1', text: '缓存消息')],
    );
    await store.save(snapshot);
    final file = store.snapshotFile('hub_a');

    await file.writeAsString('{not-json');
    expect(await store.loadHub('hub_a'), isNull);
    expect(await store.loadActive(), isNull);

    await file.writeAsString(
      jsonEncode(<String, dynamic>{
        'schema': HubClientCacheStore.schemaVersion + 1,
        'hubId': 'hub_a',
        'updatedAt': now,
      }),
    );
    expect(await store.loadHub('hub_a'), isNull);

    // 再次保存可覆盖损坏快照恢复正常。
    await store.save(snapshot);
    expect((await store.loadHub('hub_a'))!.lobbyMessages.single['id'], 'm1');

    // active 指针损坏时回退扫描最新有效快照。
    await File(p.join(store.root.path, HubClientCacheStore.activeFileName))
        .writeAsString('broken');
    final recovered = await store.loadActive();
    expect(recovered, isNotNull);
    expect(recovered!.hubId, 'hub_a');
  });

  test('大小上限：超出 maxBytes 时裁剪最旧消息并保留最新', () async {
    final store = HubClientCacheStore(
      temp,
      maxBytes: 1800,
      maxLobbyMessages: 100,
    );
    final now = DateTime.now().millisecondsSinceEpoch;
    final messages = <Map<String, dynamic>>[
      for (var i = 0; i < 80; i++)
        _message(
          id: 'm$i',
          text: '消息内容 ${'x' * 80} $i',
          seq: i,
          createdAt: now + i,
        ),
    ];
    await store.save(
      HubClientCacheSnapshot(
        hubId: 'hub_a',
        updatedAt: now,
        lobbyMessages: messages,
      ),
    );

    final file = store.snapshotFile('hub_a');
    final bytes = await file.length();
    expect(bytes, lessThanOrEqualTo(1800));
    final loaded = await store.loadHub('hub_a');
    expect(loaded, isNotNull);
    expect(loaded!.lobbyMessages.length, lessThan(messages.length));
    expect(loaded.lobbyMessages.last['id'], 'm79');
  });

  test('TTL：过期快照不被加载，cleanupExpired 清除旧命名空间保留新快照', () async {
    final store = HubClientCacheStore(temp, ttl: const Duration(days: 1));
    final now = DateTime.now().millisecondsSinceEpoch;
    final old = now - const Duration(days: 3).inMilliseconds;
    await store.save(
      HubClientCacheSnapshot(
        hubId: 'hub_old',
        updatedAt: old,
        lobbyMessages: <Map<String, dynamic>>[
          _message(id: 'old', text: '过期消息'),
        ],
      ),
    );
    await store.save(
      HubClientCacheSnapshot(
        hubId: 'hub_new',
        updatedAt: now,
        lobbyMessages: <Map<String, dynamic>>[
          _message(id: 'new', text: '新鲜消息'),
        ],
      ),
    );

    expect(await store.loadHub('hub_old'), isNull);
    expect(await store.loadHub('hub_new'), isNotNull);

    // 再保存一条过期快照后执行清理：旧目录被删，新目录保留。
    await store.save(
      HubClientCacheSnapshot(hubId: 'hub_stale', updatedAt: old),
    );
    await store.cleanupExpired();
    expect(await store.snapshotFile('hub_stale').exists(), isFalse);
    expect(await store.snapshotFile('hub_new').exists(), isTrue);
  });

  test('多设备/切换 Hub 缓存隔离与隐私清理', () async {
    final store = HubClientCacheStore(temp);
    final now = DateTime.now().millisecondsSinceEpoch;
    await store.save(
      HubClientCacheSnapshot(
        hubId: 'hub_a',
        updatedAt: now,
        lobbyMessages: <Map<String, dynamic>>[
          _message(id: 'a1', text: 'Hub A 的消息'),
        ],
      ),
    );
    await store.save(
      HubClientCacheSnapshot(
        hubId: 'hub_b',
        updatedAt: now + 1,
        lobbyMessages: <Map<String, dynamic>>[
          _message(id: 'b1', text: 'Hub B 的消息'),
        ],
      ),
    );

    expect(
      store.namespaceDirectory('hub_a').path,
      isNot(store.namespaceDirectory('hub_b').path),
    );
    final a = await store.loadHub('hub_a');
    final b = await store.loadHub('hub_b');
    expect(a!.lobbyMessages.single['text'], 'Hub A 的消息');
    expect(b!.lobbyMessages.single['text'], 'Hub B 的消息');
    expect((await store.loadActive())!.hubId, 'hub_b');

    await store.clearHub('hub_a');
    expect(await store.loadHub('hub_a'), isNull);
    expect(await store.loadHub('hub_b'), isNotNull);

    await store.clearAll();
    expect(await store.loadHub('hub_b'), isNull);
    expect(
      await File(p.join(store.root.path, HubClientCacheStore.activeFileName))
          .exists(),
      isFalse,
    );
  });
}

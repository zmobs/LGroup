import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_core/app_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

UserAppEntry _entry(
  String appId,
  String version, [
  Map<String, dynamic>? overrides,
]) => UserAppEntry(
  appId: appId,
  version: version,
  overrides: overrides ?? const <String, dynamic>{},
);

UserManifest _manifest(
  List<UserAppEntry> entries, {
  int revision = 1,
  Map<String, List<String>> lock = const <String, List<String>>{},
}) => UserManifest(revision: revision, entries: entries, lock: lock);

http.Response _json(Object? body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: <String, String>{'content-type': 'application/json; charset=utf-8'},
);

void main() {
  group('账号清单纯函数', () {
    test('按 appId 计算新增、移除与变更', () {
      final local = _manifest(<UserAppEntry>[
        _entry('jadx', '1.5.7'),
        _entry('old', '1'),
        _entry('changed', '1'),
      ]);
      final remote = _manifest(<UserAppEntry>[
        _entry('jadx', '1.5.7'),
        _entry('changed', '2'),
        _entry('new', '1'),
      ]);
      final diff = diffManifests(local, remote);
      expect(diff.added, <String>['new']);
      expect(diff.removed, <String>['old']);
      expect(diff.changed, <String>['changed']);
      expect(diff.isEmpty, isFalse);
      expect(diff.summary, contains('changed'));
      expect(diffManifests(remote, remote).isEmpty, isTrue);
    });

    test('合并冲突只保留用户点名的本地 appId，revision 取服务端', () {
      final local = _manifest(<UserAppEntry>[
        _entry('jadx', '1.5.7'),
        _entry('keepme', '1'),
      ], revision: 3);
      final remote = _manifest(<UserAppEntry>[
        _entry('jadx', '1.5.6'),
        _entry('other', '2'),
      ], revision: 5);
      final merged = mergeManifestConflict(
        local: local,
        remote: remote,
        keepLocalApps: <String>{'jadx', 'keepme'},
      );
      expect(merged.revision, 5);
      expect(
        merged.entries.map((entry) => '${entry.appId}@${entry.version}'),
        <String>['jadx@1.5.7', 'other@2', 'keepme@1'],
      );
    });

    test('递归剥离本机字段，不改入参', () {
      final settings = <String, dynamic>{
        'theme': 'dark',
        'workingDirectory': r'D:\work',
        'nested': <String, dynamic>{'sessionId': 'abc', 'keep': 1},
      };
      final clean = stripLocalSettings(settings);
      expect(clean.containsKey('workingDirectory'), isFalse);
      expect((clean['nested'] as Map)['sessionId'], isNull);
      expect((clean['nested'] as Map)['keep'], 1);
      expect(settings.containsKey('workingDirectory'), isTrue);

      final manifest = _manifest(<UserAppEntry>[
        _entry('jadx', '1.5.7', <String, dynamic>{'installDir': 'D:\\app'}),
      ]);
      expect(
        stripLocalFromManifest(manifest).entries.single.overrides,
        isEmpty,
      );
    });

    test('lock 合并保留同 id 多版本并按版本号排序', () {
      final merged = mergeLocks(
        <String, List<String>>{
          'jdk21': <String>['21.0.13.1'],
        },
        <String, List<String>>{
          'jdk21': <String>['21.0.9', '21.0.13.1'],
          'jadx': <String>['1.5.7'],
        },
      );
      expect(merged['jdk21'], <String>['21.0.9', '21.0.13.1']);
      expect(merged['jadx'], <String>['1.5.7']);
    });
  });

  group('AppManifestService', () {
    late Directory temp;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('dobuilder_manifest_test');
    });

    tearDown(() {
      temp.deleteSync(recursive: true);
    });

    test('新账号拉空清单不报错，revision 为 0', () async {
      final client = MockClient(
        (request) async =>
            _json(<String, dynamic>{'revision': 0, 'manifest': null}),
      );
      final service = AppManifestService(
        baseUrl: 'https://example.com/',
        httpClient: client,
        bearerToken: 'token',
      );
      final fetched = await service.fetch();
      expect(fetched.revision, 0);
      expect(fetched.fromCache, isFalse);
      expect(fetched.manifest.entries, isEmpty);
    });

    test('写入带 baseRevision，并先剥掉本机字段', () async {
      Map<String, dynamic>? sent;
      final client = MockClient((request) async {
        expect(request.method, 'PUT');
        expect(request.url.path, '/api/apps/manifest');
        sent = jsonDecode(request.body) as Map<String, dynamic>;
        return _json(<String, dynamic>{
          'revision': 2,
          'manifest': (sent!['manifest'] as Map<String, dynamic>)
            ..['revision'] = 2,
        });
      });
      final service = AppManifestService(
        baseUrl: 'https://example.com',
        httpClient: client,
        bearerToken: 'token',
        cacheFilePath: '${temp.path}/manifest.json',
      );
      final saved = await service.save(
        _manifest(<UserAppEntry>[
          _entry('jadx', '1.5.7', <String, dynamic>{
            'workingDirectory': r'C:\temp',
            'theme': 'dark',
          }),
        ]),
        baseRevision: 1,
      );
      expect(saved.revision, 2);
      expect(sent!['baseRevision'], 1);
      final sentManifest = sent!['manifest'] as Map<String, dynamic>;
      final entries = sentManifest['entries'] as List<dynamic>;
      expect((entries.first as Map)['overrides'], <String, dynamic>{
        'theme': 'dark',
      });
      final cached = await service.readCache();
      expect(cached?.revision, 2);
    });

    test('409 抛冲突异常并带回服务端清单与 diff', () async {
      final remote = _manifest(<UserAppEntry>[
        _entry('other', '2'),
      ], revision: 4);
      final client = MockClient(
        (request) async => _json(<String, dynamic>{
          'error': '清单已被其他设备更新',
          'baseRevision': 1,
          'revision': 4,
          'manifest': remote.toJson(),
        }, status: 409),
      );
      final service = AppManifestService(
        baseUrl: 'https://example.com',
        httpClient: client,
        bearerToken: 'token',
      );
      try {
        await service.save(
          _manifest(<UserAppEntry>[_entry('jadx', '1.5.7')]),
          baseRevision: 1,
        );
        fail('应当抛出冲突异常');
      } on AppManifestConflictException catch (error) {
        expect(error.remoteRevision, 4);
        expect(error.diff.added, <String>['other']);
        expect(error.remote.entries.single.appId, 'other');
        expect(error.toString(), contains('revision=4'));
      }
    });

    test('网络失败回退本地缓存并标记 fromCache', () async {
      final cachePath = '${temp.path}/manifest.json';
      final service = AppManifestService(
        baseUrl: 'https://example.com',
        httpClient: MockClient((request) async {
          throw http.ClientException('offline');
        }),
        bearerToken: 'token',
        cacheFilePath: cachePath,
      );
      await service.writeCache(
        _manifest(<UserAppEntry>[_entry('jadx', '1.5.7')], revision: 6),
      );
      final fetched = await service.fetch();
      expect(fetched.fromCache, isTrue);
      expect(fetched.revision, 6);
      expect(fetched.manifest.entries.single.appId, 'jadx');
    });
  });
}

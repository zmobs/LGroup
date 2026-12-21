import 'dart:convert';

import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:dobuilder_app_kit/services/backup/baidu_drive_client.dart';
import 'package:dobuilder_app_kit/services/backup/baidu_oauth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

BaiduDriveClient _drive(MockClient client) {
  return BaiduDriveClient(
    config: BackupConfig(
      appKey: 'app-key',
      appSecret: 'app-secret',
      appName: 'DoBuilder',
      accessToken: 'access-token',
      refreshToken: 'refresh-token',
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
    ),
    oauth: BaiduOAuth(client: client),
    onConfigChanged: (_) async {},
    client: client,
  );
}

http.Response _ok({Map<String, Object?> extra = const {}}) {
  return http.Response(
    jsonEncode({'errno': 0, ...extra}),
    200,
    headers: {'content-type': 'application/json'},
  );
}

void main() {
  test('fetches quota from the official endpoint', () async {
    late http.Request captured;
    final client = MockClient((request) async {
      captured = request;
      return http.Response(
        jsonEncode({
          'total': 107374182400,
          'used': 25769803776,
          'free': 81604378624,
          'expire': true,
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });

    final quota = await _drive(client).fetchQuota();

    expect(captured.method, 'GET');
    expect(captured.url.host, 'pan.baidu.com');
    expect(captured.url.path, '/api/quota');
    expect(captured.url.queryParameters['checkfree'], '1');
    expect(captured.url.queryParameters['checkexpire'], '1');
    expect(captured.headers['User-Agent'], 'pan.baidu.com');
    expect(quota, isNotNull);
    expect(quota!.total, 107374182400);
    expect(quota.used, 25769803776);
    expect(quota.free, 81604378624);
    expect(quota.expireSoon, isTrue);
    expect(quota.usedFraction, closeTo(0.24, 0.001));
  });

  test('surfaces quota API errors', () async {
    final client = MockClient((_) async {
      return http.Response(
        jsonEncode({'error_code': 31034, 'error_msg': '请求过于频繁'}),
        200,
        headers: {'content-type': 'application/json'},
      );
    });

    expect(
      () => _drive(client).fetchQuota(),
      throwsA(
        isA<BaiduApiException>().having(
          (error) => error.message,
          'message',
          contains('请求过于频繁'),
        ),
      ),
    );
  });

  test('deletes files with opera in the query string', () async {
    late http.Request captured;
    final client = MockClient((request) async {
      captured = request;
      return _ok(
        extra: {
          'info': [
            {'errno': 0, 'path': '/apps/DoBuilder/DoBuilder/diary/a.md.dbb'},
          ],
        },
      );
    });

    await _drive(client)
        .deletePaths(['/apps/DoBuilder/DoBuilder/diary/a.md.dbb']);

    expect(captured.method, 'POST');
    expect(captured.url.path, '/rest/2.0/xpan/file');
    expect(captured.url.queryParameters['method'], 'filemanager');
    expect(captured.url.queryParameters['opera'], 'delete');
    expect(captured.bodyFields.containsKey('opera'), isFalse);
    expect(jsonDecode(captured.bodyFields['filelist']!), [
      {'path': '/apps/DoBuilder/DoBuilder/diary/a.md.dbb'},
    ]);
  });

  test('moves files through the filemanager interface', () async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      return _ok(
        extra: {
          'info': [
            {
              'errno': 0,
              'path': '/apps/DoBuilder/DoBuilder/db/do_builder.db',
              'to_path':
                  '/apps/DoBuilder/DoBuilder/trash/batch/db/do_builder.db',
            },
          ],
        },
      );
    });

    await _drive(client).movePath(
      from: '/apps/DoBuilder/DoBuilder/db/do_builder.db',
      to: '/apps/DoBuilder/DoBuilder/trash/batch/db/do_builder.db',
    );

    // 百度网盘不会自动创建父目录，移动前先建好批次目录（create 会带上父目录）。
    final creates = requests
        .where((request) => request.url.queryParameters['method'] == 'create')
        .map((request) => request.bodyFields['path'])
        .toList();
    expect(creates, ['/apps/DoBuilder/DoBuilder/trash/batch/db']);

    final move = requests.last;
    expect(move.url.queryParameters['method'], 'filemanager');
    expect(move.url.queryParameters['opera'], 'move');
    expect(move.bodyFields.containsKey('opera'), isFalse);
    expect(move.bodyFields['async'], '0');
    expect(jsonDecode(move.bodyFields['filelist']!), [
      {
        'path': '/apps/DoBuilder/DoBuilder/db/do_builder.db',
        'dest': '/apps/DoBuilder/DoBuilder/trash/batch/db',
        'newname': 'do_builder.db',
      },
    ]);
  });

  test('surfaces show_msg and errno for unmapped failures', () async {
    final client = MockClient((request) async {
      if (request.url.queryParameters['method'] == 'create') {
        return _ok();
      }
      return http.Response(
        jsonEncode({'errno': 20023, 'show_msg': '缺少必需的路径参数'}),
        200,
        headers: {'content-type': 'application/json'},
      );
    });

    expect(
      () => _drive(client).movePath(from: '/a/b', to: '/a/c/b'),
      throwsA(
        isA<BaiduApiException>()
            .having((error) => error.code, 'code', 20023)
            .having((error) => error.message, 'message', contains('缺少必需的路径参数')),
      ),
    );
  });

  test('falls back to errno when the response has no message', () async {
    final client = MockClient((request) async {
      if (request.url.queryParameters['method'] == 'create') {
        return _ok();
      }
      return http.Response(
        jsonEncode({'errno': 99999}),
        200,
        headers: {'content-type': 'application/json'},
      );
    });

    expect(
      () => _drive(client).movePath(from: '/a/b', to: '/a/c/b'),
      throwsA(
        isA<BaiduApiException>().having(
          (error) => error.message,
          'message',
          contains('errno 99999'),
        ),
      ),
    );
  });
}

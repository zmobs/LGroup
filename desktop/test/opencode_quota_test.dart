import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/data/app_config.dart';
import 'package:dobuilder_app_kit/services/plugins/opencode_quota_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

Map<String, Object?> _usagePayload({
  int rolling = 24,
  int weekly = 41,
  int monthly = 100,
  String monthlyStatus = 'rate-limited',
}) {
  return {
    'usage': {
      'rolling': {
        'status': 'ok',
        'percent': rolling,
        'resetsAt': '2026-11-04T18:41:15Z',
      },
      'weekly': {
        'status': 'ok',
        'percent': weekly,
        'resetsAt': '2026-11-07T00:00:00Z',
      },
      'monthly': {
        'status': monthlyStatus,
        'percent': monthly,
        'resetsAt': '2026-12-01T00:00:00Z',
      },
    },
  };
}

void main() {
  late Directory tempDirectory;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('do_builder_quota_');
  });

  tearDown(() async {
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  AppConfig createConfig() {
    return AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
  }

  test('queries the Go usage endpoint with the configured key', () async {
    late http.Request captured;
    final client = MockClient((request) async {
      captured = request;
      return http.Response(
        jsonEncode(_usagePayload()),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final service = OpencodeQuotaService(
      client: client,
      config: createConfig(),
    );
    addTearDown(service.close);

    await service.saveApiKey('  go-test-key  ');

    expect(captured.url.toString(), 'https://opencode.ai/zen/go/v1/usage');
    expect(captured.headers['Authorization'], 'Bearer go-test-key');
    expect(service.hasApiKey, isTrue);
    expect(service.error, isNull);
    expect(service.quota?.rolling.percent, 24);
    expect(service.quota?.weekly.percent, 41);
    expect(service.quota?.monthly.percent, 100);
    expect(service.quota?.monthly.isRateLimited, isTrue);
    expect(service.quota?.monthly.isExhausted, isTrue);
    expect(service.quota?.rolling.resetsAt, isNotNull);
  });

  test('persists the key and reloads it through a new service', () async {
    final config = createConfig();
    final first = OpencodeQuotaService(
      client: MockClient(
        (_) async => http.Response(jsonEncode(_usagePayload()), 200),
      ),
      config: config,
    );
    addTearDown(first.close);
    await first.saveApiKey('persisted-key');

    if (Platform.isWindows) {
      final raw = await config.configFile.readAsString();
      expect(raw, isNot(contains('persisted-key')));
      expect(raw, contains('dpapi:v1:'));
    }

    final second = OpencodeQuotaService(
      client: MockClient(
        (_) async => http.Response(jsonEncode(_usagePayload()), 200),
      ),
      config: config,
    );
    addTearDown(second.close);
    await second.loadConfig();
    expect(second.hasApiKey, isTrue);
    expect(second.apiKey, 'persisted-key');
  });

  test('maps 401 to an invalid key message', () async {
    final service = OpencodeQuotaService(
      client: MockClient((_) async => http.Response('', 401)),
      config: createConfig(),
    );
    addTearDown(service.close);

    await service.saveApiKey('bad-key');

    expect(service.error, 'API Key 无效或已过期');
    expect(service.quota, isNull);
  });

  test('maps 403 to a missing subscription message', () async {
    final service = OpencodeQuotaService(
      client: MockClient((_) async => http.Response('', 403)),
      config: createConfig(),
    );
    addTearDown(service.close);

    await service.saveApiKey('valid-but-free-key');

    expect(service.error, '该 API Key 未订阅 OpenCode Go');
  });

  test('treats malformed responses as an error instead of 0%', () async {
    final service = OpencodeQuotaService(
      client: MockClient(
        (_) async => http.Response(jsonEncode({'usage': 'nope'}), 200),
      ),
      config: createConfig(),
    );
    addTearDown(service.close);

    await service.saveApiKey('key');

    expect(service.error, '额度数据格式无法识别');
    expect(service.quota, isNull);
  });

  test('does not call the endpoint without a key', () async {
    var requested = false;
    final service = OpencodeQuotaService(
      client: MockClient((_) async {
        requested = true;
        return http.Response('', 200);
      }),
      config: createConfig(),
    );
    addTearDown(service.close);

    await service.refresh();

    expect(requested, isFalse);
    expect(service.error, '尚未配置 API Key');
  });
}

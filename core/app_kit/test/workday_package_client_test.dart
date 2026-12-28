import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:lgroup_app_kit/services/calendar/workday_calendar_service.dart';
import 'package:lgroup_app_kit/services/calendar/workday_local_collector.dart';
import 'package:lgroup_app_kit/services/calendar/workday_package_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const String _endpoint = 'https://example.test/api/calendar/cn-workdays';
final DateTime _now = DateTime.utc(2026, 6, 1, 2);

Map<String, Object?> _payload({
  String version = '2027.1',
  String coverageEnd = '2027-12-31',
}) => <String, Object?>{
  'id': 'cn-workday',
  'version': version,
  'coverageStart': '2026-01-01',
  'coverageEnd': coverageEnd,
  'holidays': <String>['2027-01-01'],
  'workdays': <String>['2027-02-06'],
};

String _body(
  Map<String, Object?> payload, {
  String? checksum,
  String? signature,
}) => jsonEncode(<String, Object?>{
  'schemaVersion': 1,
  'publishedAt': '2026-05-20T00:00:00Z',
  'payload': payload,
  'checksum': checksum ?? workdayPayloadChecksum(payload),
  'signature': ?signature,
});

http.Response _ok(String body, {String? etag}) => http.Response(
  body,
  200,
  headers: <String, String>{
    'content-type': 'application/json; charset=utf-8',
    'etag': ?etag,
  },
);

void main() {
  group('WorkdayPackageClient', () {
    test('合法数据包返回 updated', () async {
      final client = WorkdayPackageClient(
        endpoint: Uri.parse(_endpoint),
        httpClient: MockClient((request) async => _ok(_body(_payload()))),
        clock: () => _now,
      );
      final result = await client.fetch();
      expect(result.status, WorkdayPackageStatus.updated);
      expect(result.package!.data.version, '2027.1');
      expect(result.package!.data.coverageEnd, '2027-12-31');
      expect(result.package!.data.holidays, contains('2027-01-01'));
      expect(result.package!.checksum, startsWith('sha256:'));
    });

    test('带 ETag 的 304 返回 notModified', () async {
      final seen = <String, String>{};
      final client = WorkdayPackageClient(
        endpoint: Uri.parse(_endpoint),
        httpClient: MockClient((request) async {
          seen.addAll(request.headers);
          return http.Response(
            '',
            304,
            headers: <String, String>{'etag': '"v1"'},
          );
        }),
        clock: () => _now,
      );
      final result = await client.fetch(etag: '"v1"');
      expect(result.status, WorkdayPackageStatus.notModified);
      expect(seen['if-none-match'], '"v1"');
      expect(result.etag, '"v1"');
    });

    test('checksum 不匹配时拒绝', () async {
      final client = WorkdayPackageClient(
        endpoint: Uri.parse(_endpoint),
        httpClient: MockClient(
          (request) async =>
              _ok(_body(_payload(), checksum: 'sha256:deadbeef')),
        ),
        clock: () => _now,
      );
      final result = await client.fetch();
      expect(result.status, WorkdayPackageStatus.unavailable);
      expect(result.message, contains('checksum'));
    });

    test('覆盖期已过期时拒绝', () async {
      final client = WorkdayPackageClient(
        endpoint: Uri.parse(_endpoint),
        httpClient: MockClient(
          (request) async => _ok(_body(_payload(coverageEnd: '2026-01-01'))),
        ),
        clock: () => _now,
      );
      final result = await client.fetch();
      expect(result.status, WorkdayPackageStatus.unavailable);
      expect(result.message, contains('覆盖期'));
    });

    test('配置公钥后校验 Ed25519 签名', () async {
      final algorithm = Ed25519();
      final keyPair = await algorithm.newKeyPair();
      final publicKey = await keyPair.extractPublicKey();
      final payload = _payload();
      final signature = await algorithm.sign(
        utf8.encode(canonicalWorkdayJson(payload)),
        keyPair: keyPair,
      );
      final publicKeyBase64 = base64Encode(publicKey.bytes);
      final signatureBase64 = base64Encode(signature.bytes);
      final body = _body(payload, signature: signatureBase64);

      final valid = WorkdayPackageClient(
        endpoint: Uri.parse(_endpoint),
        httpClient: MockClient((request) async => _ok(body)),
        publicKeyBase64: publicKeyBase64,
        clock: () => _now,
      );
      expect((await valid.fetch()).status, WorkdayPackageStatus.updated);

      final tampered = _body(
        _payload(version: '2027.2'),
        signature: signatureBase64,
      );
      final invalid = WorkdayPackageClient(
        endpoint: Uri.parse(_endpoint),
        httpClient: MockClient((request) async => _ok(tampered)),
        publicKeyBase64: publicKeyBase64,
        clock: () => _now,
      );
      final result = await invalid.fetch();
      expect(result.status, WorkdayPackageStatus.unavailable);
      expect(result.message, contains('签名'));
    });
  });

  group('WorkdayLocalCollector 本机采集', () {
    test('直接抓取 holiday-cn 年度文件并合并成数据包', () async {
      final client = MockClient((request) async {
        final year = request.url.pathSegments.last.replaceAll('.json', '');
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'year': int.parse(year),
              'days': <Object?>[
                <String, Object?>{
                  'name': '元旦',
                  'date': '$year-01-01',
                  'isOffDay': true,
                },
                <String, Object?>{
                  'name': '调休',
                  'date': '$year-02-06',
                  'isOffDay': false,
                },
              ],
            }),
          ),
          200,
          headers: <String, String>{
            'content-type': 'application/json; charset=utf-8',
          },
        );
      });
      final collector = WorkdayLocalCollector(
        httpClient: client,
        clock: () => _now,
      );
      final result = await collector.collect();
      expect(
        result.status,
        WorkdayPackageStatus.updated,
        reason: result.message,
      );
      final data = result.package!.data;
      expect(data.version, '2026-2027');
      expect(data.coverageStart, '2026-01-01');
      expect(data.coverageEnd, '2027-12-31');
      expect(data.holidays, containsAll(<String>['2026-01-01', '2027-01-01']));
      expect(data.workdays, containsAll(<String>['2026-02-06', '2027-02-06']));
    });

    test('镜像全部失败时返回 unavailable 并可回落服务端兜底', () async {
      final client = MockClient((request) async {
        if (request.url.path.contains('cn-workdays')) {
          return _ok(_body(_payload()), etag: '"v1"');
        }
        return http.Response('not found', 404);
      });
      final collector = WorkdayLocalCollector(
        httpClient: client,
        clock: () => _now,
      );
      final directory = Directory.systemTemp.createTempSync('workday_local_');
      addTearDown(() => directory.deleteSync(recursive: true));
      final service = WorkdayCalendarService(clock: () => _now);
      await service.configure(
        directory,
        packageUrl: Uri.parse(_endpoint),
        packageHttpClient: client,
        localCollector: collector,
        autoSync: false,
      );
      final result = await service.sync(force: true);
      expect(result.status, WorkdayPackageStatus.updated);
      expect(service.version, '2027.1');
    });
  });

  group('WorkdayCalendarService 同步', () {
    late Directory directory;
    late WorkdayCalendarService service;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('workday_package_');
      service = WorkdayCalendarService(clock: () => _now);
    });

    tearDown(() {
      directory.deleteSync(recursive: true);
    });

    test('同步成功后原子写入本机数据并通知监听者', () async {
      final client = MockClient(
        (request) async => _ok(_body(_payload()), etag: '"v1"'),
      );
      await service.configure(
        directory,
        packageUrl: Uri.parse(_endpoint),
        packageHttpClient: client,
        autoSync: false,
      );
      var notified = 0;
      service.addListener(() => notified++);

      final result = await service.sync(force: true);

      expect(result.status, WorkdayPackageStatus.updated);
      expect(service.version, '2027.1');
      expect(service.coverageEnd, '2027-12-31');
      expect(service.usingFallback, isFalse);
      expect(notified, greaterThan(0));
      final file = File(
        '${directory.path}${Platform.pathSeparator}calendar'
        '${Platform.pathSeparator}${WorkdayCalendarService.fileName}',
      );
      expect(file.existsSync(), isTrue);
      expect(file.readAsStringSync(), isNot(contains('schemaVersion')));
      expect(service.packageChecksum, startsWith('sha256:'));
    });

    test('第二次同步带 ETag，304 不改写本机文件', () async {
      var requests = 0;
      String? ifNoneMatch;
      final client = MockClient((request) async {
        requests++;
        ifNoneMatch = request.headers['if-none-match'];
        if (requests == 1) {
          return _ok(_body(_payload()), etag: '"v1"');
        }
        return http.Response(
          '',
          304,
          headers: <String, String>{'etag': '"v1"'},
        );
      });
      await service.configure(
        directory,
        packageUrl: Uri.parse(_endpoint),
        packageHttpClient: client,
        autoSync: false,
      );
      await service.sync(force: true);
      final result = await service.sync(force: true);
      expect(result.status, WorkdayPackageStatus.notModified);
      expect(ifNoneMatch, '"v1"');
      expect(service.version, '2027.1');
    });

    test('校验失败不覆盖已有数据包', () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        if (requests == 1) {
          return _ok(_body(_payload()), etag: '"v1"');
        }
        return _ok(_body(_payload(version: '2027.2'), checksum: 'sha256:bad'));
      });
      await service.configure(
        directory,
        packageUrl: Uri.parse(_endpoint),
        packageHttpClient: client,
        autoSync: false,
      );
      await service.sync(force: true);
      final result = await service.sync(force: true);

      expect(result.status, WorkdayPackageStatus.unavailable);
      expect(service.version, '2027.1');
      expect(service.lastSyncError, contains('checksum'));
    });

    test('旧覆盖期数据包不回退本机数据', () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        if (requests == 1) {
          return _ok(_body(_payload()), etag: '"v1"');
        }
        return _ok(
          _body(_payload(version: '2026.9', coverageEnd: '2026-12-31')),
        );
      });
      await service.configure(
        directory,
        packageUrl: Uri.parse(_endpoint),
        packageHttpClient: client,
        autoSync: false,
      );
      await service.sync(force: true);
      final result = await service.sync(force: true);

      expect(result.status, WorkdayPackageStatus.unavailable);
      expect(result.message, contains('覆盖期'));
      expect(service.coverageEnd, '2027-12-31');
    });
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:lgroup_site_identity_core/site_identity_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory directory;
  late HttpServer server;
  late File endpointFile;
  String? seenAuthorization;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('site_identity_client_');
    final token = generateSiteIdentityAppToken();
    seenAuthorization = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      seenAuthorization = request.headers.value(
        siteIdentityAppAuthorizationHeader,
      );
      final response = request.response;
      final path = request.uri.path;
      if (path == siteIdentityAppHealthPath) {
        response.write(
          jsonEncode(<String, Object?>{
            'ok': true,
            'data': <String, Object?>{
              'service': siteIdentityAppServiceName,
              'protocol': siteIdentityAppProtocolVersion,
              'unlocked': true,
            },
          }),
        );
      } else if (seenAuthorization != 'Bearer $token') {
        response.statusCode = HttpStatus.unauthorized;
        response.write(
          jsonEncode(<String, Object?>{
            'ok': false,
            'error': <String, Object?>{
              'code': 'token_invalid',
              'message': '令牌无效',
            },
          }),
        );
      } else if (path == siteIdentityAppSignPath) {
        response.write(
          jsonEncode(<String, Object?>{
            'ok': true,
            'data': <String, Object?>{
              'site': 'site-1',
              'algorithm': 'Ed25519',
              'signature': 'c2ln',
              'publicKey': 'cHVibGlj',
              'fingerprint': 'abcd 1234',
              'signedAt': '2026-12-25T00:00:00.000Z',
            },
          }),
        );
      } else if (path == siteIdentityAppRegisterPath) {
        response.write(
          jsonEncode(<String, Object?>{
            'ok': true,
            'data': <String, Object?>{
              'site': 'site-new',
              'publicKey': 'cHVibGlj',
              'fingerprint': 'abcd 1234',
              'algorithm': 'Ed25519',
            },
          }),
        );
      } else {
        response.statusCode = HttpStatus.notFound;
        response.write(
          jsonEncode(<String, Object?>{
            'ok': false,
            'error': <String, Object?>{'code': 'not_found', 'message': '接口不存在'},
          }),
        );
      }
      await response.close();
    });

    endpointFile = siteIdentityAppEndpointFileForDataDirectory(directory);
    await endpointFile.parent.create(recursive: true);
    await endpointFile.writeAsString(
      jsonEncode(
        SiteIdentityAppEndpoint(
          port: server.port,
          protocol: siteIdentityAppProtocolVersion,
          token: token,
          pid: pid,
          startedAt: DateTime.now(),
        ).toJson(),
      ),
    );
  });

  tearDown(() async {
    await server.close(force: true);
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  test('health 不需要令牌并能读到解锁状态', () async {
    final client = SiteIdentityAppClient(endpointFile: endpointFile);
    final health = await client.health();
    expect(health.unlocked, isTrue);
    expect(health.protocol, siteIdentityAppProtocolVersion);
    expect(seenAuthorization, isNull);
  });

  test('sign 带令牌并解析签名', () async {
    final client = SiteIdentityAppClient(endpointFile: endpointFile);
    final signature = await client.sign(siteId: 'site-1', challenge: 'n-1');
    expect(seenAuthorization, startsWith('Bearer dbsi_'));
    expect(signature.site, 'site-1');
    expect(signature.algorithm, 'Ed25519');
    expect(signature.signature, 'c2ln');
    expect(signature.publicKey, 'cHVibGlj');
  });

  test('register 返回站点 ID 与公钥', () async {
    final client = SiteIdentityAppClient(endpointFile: endpointFile);
    final registration = await client.register(
      name: '管理台',
      clientLabel: 'lg-admin',
    );
    expect(registration.siteId, 'site-new');
    expect(registration.publicKey, 'cHVibGlj');
    expect(registration.fingerprint, 'abcd 1234');
  });

  test('令牌不匹配时抛 token_invalid', () async {
    await endpointFile.writeAsString(
      jsonEncode(
        SiteIdentityAppEndpoint(
          port: server.port,
          protocol: siteIdentityAppProtocolVersion,
          token: generateSiteIdentityAppToken(),
        ).toJson(),
      ),
    );
    final client = SiteIdentityAppClient(endpointFile: endpointFile);
    await expectLater(
      client.sign(siteId: 'site-1', challenge: 'n-1'),
      throwsA(
        isA<SiteIdentityException>().having(
          (error) => error.code,
          'code',
          'token_invalid',
        ),
      ),
    );
  });

  test('端点文件不存在时抛 app_unavailable', () async {
    await endpointFile.delete();
    final client = SiteIdentityAppClient(endpointFile: endpointFile);
    await expectLater(
      client.health(),
      throwsA(
        isA<SiteIdentityException>().having(
          (error) => error.code,
          'code',
          'app_unavailable',
        ),
      ),
    );
  });
}

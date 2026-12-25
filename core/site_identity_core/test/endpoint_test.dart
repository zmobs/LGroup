import 'dart:convert';
import 'dart:io';

import 'package:lgroup_site_identity_core/site_identity_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('site_identity_core_');
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  test('端点文件固定在 vault/site_identity_app.json', () {
    final file = siteIdentityAppEndpointFileForDataDirectory(directory);
    expect(
      file.path,
      p.join(directory.path, 'vault', 'site_identity_app.json'),
    );
  });

  test('端点文件往返保持端口与令牌', () async {
    final token = generateSiteIdentityAppToken();
    final file = siteIdentityAppEndpointFileForDataDirectory(directory);
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode(
        SiteIdentityAppEndpoint(
          port: 51234,
          protocol: siteIdentityAppProtocolVersion,
          token: token,
          pid: 1234,
          startedAt: DateTime.utc(2026, 12, 25),
        ).toJson(),
      ),
    );

    final endpoint = await SiteIdentityAppEndpoint.read(file);
    expect(endpoint.port, 51234);
    expect(endpoint.token, token);
    expect(endpoint.pid, 1234);
    expect(endpoint.protocol, siteIdentityAppProtocolVersion);
  });

  test('端点文件不存在时报 app_unavailable', () async {
    final file = siteIdentityAppEndpointFileForDataDirectory(directory);
    await expectLater(
      SiteIdentityAppEndpoint.read(file),
      throwsA(
        isA<SiteIdentityException>().having(
          (error) => error.code,
          'code',
          'app_unavailable',
        ),
      ),
    );
  });

  test('协议版本不一致、端口非法、令牌非法都被拒绝', () {
    final token = generateSiteIdentityAppToken();
    expect(
      () => SiteIdentityAppEndpoint.fromJson(<String, Object?>{
        'protocol': siteIdentityAppProtocolVersion + 1,
        'port': 5000,
        'token': token,
      }),
      throwsA(isA<SiteIdentityException>()),
    );
    expect(
      () => SiteIdentityAppEndpoint.fromJson(<String, Object?>{
        'protocol': siteIdentityAppProtocolVersion,
        'port': 0,
        'token': token,
      }),
      throwsA(isA<SiteIdentityException>()),
    );
    expect(
      () => SiteIdentityAppEndpoint.fromJson(<String, Object?>{
        'protocol': siteIdentityAppProtocolVersion,
        'port': 5000,
        'token': 'plain-token',
      }),
      throwsA(isA<SiteIdentityException>()),
    );
  });
}

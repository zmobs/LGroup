import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:dobuilder_app_kit/data/app_database.dart';
import 'package:dobuilder_app_kit/services/vault/site_identity.dart';
import 'package:dobuilder_app_kit/services/vault/vault_site_keys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory dataDirectory;
  late Database db;
  late VaultSiteKeyRepository sites;
  late SiteIdentityServer server;
  late HttpClient client;
  late int port;

  var unlocked = true;
  var confirmResult = true;
  var confirmCalls = 0;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('dobuilder_site_');
    db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    await AppDatabase.createSchema(db);
    sites = VaultSiteKeyRepository(db);

    unlocked = true;
    confirmResult = true;
    confirmCalls = 0;
    server = SiteIdentityServer(
      port: 0,
      sitesProvider: () => unlocked ? sites : null,
      confirmer: (request) async {
        confirmCalls++;
        return confirmResult;
      },
    );
    await server.start();
    port = server.boundPort!;
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
    await db.close();
    await dataDirectory.delete(recursive: true);
  });

  Future<(int, Map<String, Object?>)> send(String method, String path) async {
    final request = await client.open(method, '127.0.0.1', port, path);
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    final json = body.trim().isEmpty
        ? <String, Object?>{}
        : jsonDecode(body) as Map<String, Object?>;
    return (response.statusCode, json);
  }

  Future<(int, Map<String, Object?>, HttpHeaders)> postSign(
    Map<String, Object?> body, {
    String? origin,
  }) async {
    final request = await client.post('127.0.0.1', port, '/v1/sign');
    if (origin != null) {
      request.headers.set('origin', origin);
    }
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    final json = text.trim().isEmpty
        ? <String, Object?>{}
        : jsonDecode(text) as Map<String, Object?>;
    return (response.statusCode, json, response.headers);
  }

  test('健康检查不需要凭据', () async {
    final (status, body) = await send('GET', '/v1/health');
    expect(status, HttpStatus.ok);
    expect(body['ok'], isTrue);
    expect(body['service'], 'dobuilder-site-identity');
    expect(body['unlocked'], isTrue);
  });

  test('读取凭据的旧端点已移除', () async {
    final (status, _) = await send('GET', '/v1/credentials/BookSite');
    expect(status, HttpStatus.notFound);
  });

  test('保险箱未解锁时健康检查与签名都不可用', () async {
    unlocked = false;
    final (healthStatus, health) = await send('GET', '/v1/health');
    expect(healthStatus, HttpStatus.ok);
    expect(health['unlocked'], isFalse);

    final site = await sites.create(
      name: '书单',
      origin: 'https://book.laizutuan.com',
    );
    final (status, body, _) = await postSign({
      'site': site.id,
      'challenge': 'challenge-123',
    }, origin: 'https://book.laizutuan.com');
    expect(status, HttpStatus.serviceUnavailable);
    expect(body.containsKey('signature'), isFalse);
  });

  test('Host 头只接受回环地址', () {
    expect(SiteIdentityServer.isAllowedHost('127.0.0.1:47821'), isTrue);
    expect(SiteIdentityServer.isAllowedHost('localhost:47821'), isTrue);
    expect(SiteIdentityServer.isAllowedHost('[::1]:47821'), isTrue);
    expect(SiteIdentityServer.isAllowedHost('evil.example.com'), isFalse);
    expect(SiteIdentityServer.isAllowedHost(''), isFalse);
    expect(SiteIdentityServer.isAllowedHost(null), isFalse);
  });

  test('配对站点的 Origin 可以拿到可验证的签名', () async {
    final site = await sites.create(
      name: '书单',
      origin: 'https://book.laizutuan.com',
    );
    final (status, body, _) = await postSign({
      'site': site.id,
      'challenge': 'challenge-123',
    }, origin: 'https://book.laizutuan.com');
    expect(status, HttpStatus.ok);
    expect(body['algorithm'], 'Ed25519');
    expect(confirmCalls, 1);

    final publicKey = SimplePublicKey(
      base64.decode(site.publicKey),
      type: KeyPairType.ed25519,
    );
    expect(publicKey.bytes, hasLength(32));
    final verified = await Ed25519().verify(
      utf8.encode('challenge-123'),
      signature: Signature(
        base64.decode(body['signature'] as String),
        publicKey: publicKey,
      ),
    );
    expect(verified, isTrue);
  });

  test('Origin 不匹配时不签名', () async {
    final site = await sites.create(
      name: '书单',
      origin: 'https://book.laizutuan.com',
    );
    final (status, _, _) = await postSign({
      'site': site.id,
      'challenge': 'challenge-123',
    }, origin: 'https://evil.example.com');
    expect(status, HttpStatus.forbidden);
    expect(confirmCalls, 0);
  });

  test('用户在本机取消时返回 403 且不给签名', () async {
    final site = await sites.create(
      name: '书单',
      origin: 'https://book.laizutuan.com',
    );
    confirmResult = false;
    final (status, body, _) = await postSign({
      'site': site.id,
      'challenge': 'challenge-123',
    }, origin: 'https://book.laizutuan.com');
    expect(status, HttpStatus.forbidden);
    expect(body.containsKey('signature'), isFalse);
  });

  test('预检只对已配对站点回显 CORS 与本地网络许可', () async {
    final site = await sites.create(
      name: '书单',
      origin: 'https://book.laizutuan.com',
    );
    expect(site.origin, 'https://book.laizutuan.com');

    final request = await client.open('OPTIONS', '127.0.0.1', port, '/v1/sign');
    request.headers.set('origin', 'https://book.laizutuan.com');
    request.headers.set('access-control-request-method', 'POST');
    final response = await request.close();
    await response.drain();
    expect(response.statusCode, HttpStatus.noContent);
    expect(
      response.headers.value('access-control-allow-origin'),
      'https://book.laizutuan.com',
    );
    expect(
      response.headers.value('access-control-allow-private-network'),
      'true',
    );

    final unknown = await client.open('OPTIONS', '127.0.0.1', port, '/v1/sign');
    unknown.headers.set('origin', 'https://evil.example.com');
    final unknownResponse = await unknown.close();
    await unknownResponse.drain();
    expect(
      unknownResponse.headers.value('access-control-allow-origin'),
      isNull,
    );
  });

  test('公钥指纹固定且格式可读', () async {
    final site = await sites.create(name: '书单', origin: 'https://a.example');
    final fingerprint = VaultSiteKeyRepository.fingerprint(site.publicKey);
    expect(fingerprint.split(' ').length, 8);
    expect(VaultSiteKeyRepository.fingerprint(site.publicKey), fingerprint);
  });

  test('Origin 归一化去掉末尾斜杠与大小写差异', () {
    expect(
      VaultSiteKeyRepository.normalizeOrigin('HTTPS://Book.LaiZuTuan.com/'),
      'https://book.laizutuan.com',
    );
  });
}

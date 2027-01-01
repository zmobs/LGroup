import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/data/app_database.dart';
import 'package:lgroup_app_kit/data/password_repository.dart';
import 'package:lgroup_app_kit/models/password_entry.dart';
import 'package:lgroup_app_kit/services/vault/vault_cli_keypass_store.dart';
import 'package:lgroup_app_kit/services/vault/vault_cli_server.dart';
import 'package:lgroup_app_kit/services/vault/vault_gateway.dart';
import 'package:lgroup_vault_access_core/vault_access_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Database db;
  late PasswordRepository repository;
  late Directory dataDirectory;
  late VaultCliKeypassStore keypasses;
  late VaultCliServer server;
  late List<String> audit;
  PasswordRepository? repositoryForServer;
  late int githubId;

  VaultShare apiShare() => VaultShare(
    id: generateVaultShareId(),
    entryId: githubId,
    key: 'api_token',
    label: 'GitHub · api_token',
    secret: false,
  );

  VaultShare keyShare() => VaultShare(
    id: generateVaultShareId(),
    entryId: githubId,
    key: 'private_key',
    label: 'GitHub · private_key',
    secret: true,
  );

  setUp(() async {
    db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    await AppDatabase.createSchema(db);
    repository = PasswordRepository(db);
    githubId = await repository.insert(
      PasswordEntry(
        title: 'GitHub',
        username: 'octocat',
        password: 'password-secret',
        notes: '不要把备注发给 CLI',
        group: '代码托管',
        options: const <PasswordOption>[
          PasswordOption(key: 'api_token', value: 'tok-1', cliReadable: true),
          PasswordOption(
            key: 'private_key',
            value: '-----BEGIN KEY-----\nabc\n-----END KEY-----',
            secret: true,
            cliReadable: true,
          ),
          PasswordOption(key: 'hidden', value: 'hidden-value'),
        ],
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      ),
    );
    await repository.insert(
      PasswordEntry(
        title: '无开放项',
        username: 'nobody',
        password: 'x',
        notes: '',
        options: const <PasswordOption>[
          PasswordOption(key: 'closed', value: 'closed-value'),
        ],
        createdAt: DateTime(2026, 1, 2),
        updatedAt: DateTime(2026, 1, 2),
      ),
    );

    dataDirectory = await Directory.systemTemp.createTemp('vault_cli_test_');
    keypasses = VaultCliKeypassStore();
    await keypasses.init(dataDirectory);
    audit = <String>[];
    repositoryForServer = repository;
    server = VaultCliServer(
      keypasses: keypasses,
      gateway: VaultGateway(repositoryProvider: () => repositoryForServer),
      audit: audit.add,
    );
    await server.start();
  });

  tearDown(() async {
    await server.stop();
    await db.close();
    try {
      await dataDirectory.delete(recursive: true);
    } on FileSystemException {
      // 临时目录清理失败不影响结论。
    }
  });

  Future<({int status, Map<String, Object?> json})> request(
    String method,
    String path, {
    String? token,
    Map<String, Object?>? body,
    String protocol = '2',
    String? host,
  }) async {
    final client = HttpClient()..findProxy = ((_) => 'DIRECT');
    try {
      final req = await client.openUrl(
        method,
        Uri.parse('http://127.0.0.1:${server.boundPort}$path'),
      );
      if (token != null) {
        req.headers.set('Authorization', 'Bearer $token');
      }
      req.headers.set('X-Vault-Protocol', protocol);
      if (host != null) {
        req.headers.set(HttpHeaders.hostHeader, host);
      }
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final res = await req.close();
      final text = await utf8.decoder.bind(res).join();
      final decoded = text.trim().isEmpty ? null : jsonDecode(text);
      return (
        status: res.statusCode,
        json: decoded is Map
            ? decoded.cast<String, Object?>()
            : <String, Object?>{},
      );
    } finally {
      client.close(force: true);
    }
  }

  test('list 只返回 shareId 与标签；普通 keypass 看不到密钥项', () async {
    final share = apiShare();
    final issued = await keypasses.issue(
      label: '普通',
      ttl: const Duration(minutes: 30),
      allowSecret: false,
      shares: <VaultShare>[share],
    );
    final result = await request('GET', '/v1/options', token: issued.plaintext);
    expect(result.status, 200);
    final data = result.json['data']! as Map;
    final shares = data['shares']! as List;
    expect(shares, hasLength(1));
    final item = shares.single as Map;
    expect(item['shareId'], share.id);
    expect(item['label'], 'GitHub · api_token');
    expect(item.containsKey('entryId'), isFalse);
    expect(item.containsKey('key'), isFalse);
  });

  test('普通选项可读；未绑定 shareId 与密码字段不返回', () async {
    final share = apiShare();
    final issued = await keypasses.issue(
      label: '普通',
      ttl: const Duration(minutes: 30),
      allowSecret: false,
      shares: <VaultShare>[share],
    );
    final ok = await request(
      'POST',
      '/v1/options/read',
      token: issued.plaintext,
      body: <String, Object?>{'shareId': share.id},
    );
    expect(ok.status, 200);
    final data = ok.json['data']! as Map;
    expect(data['value'], 'tok-1');
    expect(data.containsKey('password'), isFalse);
    expect(jsonEncode(ok.json), isNot(contains('password-secret')));
    expect(jsonEncode(ok.json), isNot(contains('不要把备注发给 CLI')));

    final unbound = await request(
      'POST',
      '/v1/options/read',
      token: issued.plaintext,
      body: <String, Object?>{'shareId': generateVaultShareId()},
    );
    expect(unbound.status, 404);
    expect((unbound.json['error']! as Map)['code'], 'not_found');
  });

  test('普通 keypass 读不到密钥项；secret keypass 可读', () async {
    final secretShare = keyShare();
    final normal = await keypasses.issue(
      label: '普通',
      ttl: const Duration(minutes: 30),
      allowSecret: false,
      shares: <VaultShare>[apiShare()],
    );
    // 签发时普通 keypass 拒绝绑定密钥项，因此 secret shareId 不属于它。
    final denied = await request(
      'POST',
      '/v1/options/read',
      token: normal.plaintext,
      body: <String, Object?>{'shareId': secretShare.id},
    );
    expect(denied.status, 404);
    expect((denied.json['error']! as Map)['code'], 'not_found');

    final secret = await keypasses.issue(
      label: 'secret',
      ttl: const Duration(minutes: 30),
      allowSecret: true,
      shares: <VaultShare>[secretShare],
    );
    final allowed = await request(
      'POST',
      '/v1/options/read',
      token: secret.plaintext,
      body: <String, Object?>{'shareId': secretShare.id},
    );
    expect(allowed.status, 200);
    expect((allowed.json['data']! as Map)['value'], contains('BEGIN KEY'));
  });

  test('secret keypass 读取次数上限', () async {
    final share = keyShare();
    final secret = await keypasses.issue(
      label: 'secret',
      ttl: const Duration(minutes: 30),
      allowSecret: true,
      shares: <VaultShare>[share],
    );
    for (var index = 0; index < vaultSecretReadLimit; index++) {
      final result = await request(
        'POST',
        '/v1/options/read',
        token: secret.plaintext,
        body: <String, Object?>{'shareId': share.id},
      );
      expect(result.status, 200);
    }
    final over = await request(
      'POST',
      '/v1/options/read',
      token: secret.plaintext,
      body: <String, Object?>{'shareId': share.id},
    );
    expect(over.status, 403);
    expect((over.json['error']! as Map)['code'], 'secret_limit_reached');
  });

  test('撤销、锁箱、鉴权与 Host 校验', () async {
    final issued = await keypasses.issue(
      label: '普通',
      ttl: const Duration(minutes: 30),
      allowSecret: false,
      shares: <VaultShare>[apiShare()],
    );
    await keypasses.revoke(issued.record.id);
    final revoked = await request(
      'GET',
      '/v1/options',
      token: issued.plaintext,
    );
    expect(revoked.status, 401);
    expect((revoked.json['error']! as Map)['code'], 'keypass_revoked');

    final missing = await request('GET', '/v1/options');
    expect(missing.status, 401);
    expect((missing.json['error']! as Map)['code'], 'keypass_missing');

    final protocol = await request(
      'GET',
      '/v1/options',
      token: 'dbvk_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      protocol: '1',
    );
    expect(protocol.status, 400);
    expect((protocol.json['error']! as Map)['code'], 'protocol_mismatch');

    final host = await request('GET', '/v1/health', host: 'evil.example.com');
    expect(host.status, 403);
    expect((host.json['error']! as Map)['code'], 'host_forbidden');

    final second = await keypasses.issue(
      label: '普通2',
      ttl: const Duration(minutes: 30),
      allowSecret: false,
      shares: <VaultShare>[apiShare()],
    );
    repositoryForServer = null;
    final locked = await request('GET', '/v1/options', token: second.plaintext);
    expect(locked.status, 423);
    expect((locked.json['error']! as Map)['code'], 'vault_locked');
  });

  test('keypass 文件只存哈希，不含明文', () async {
    final issued = await keypasses.issue(
      label: '普通',
      ttl: const Duration(minutes: 30),
      allowSecret: false,
      shares: <VaultShare>[apiShare()],
    );
    final raw = await keypasses.file!.readAsString();
    expect(raw, isNot(contains(issued.plaintext)));
    expect(raw, contains('"hash"'));
    expect(raw, isNot(contains('dbvk_')));
  });

  test('审计只记元数据，不记值', () async {
    final share = apiShare();
    final issued = await keypasses.issue(
      label: '普通',
      ttl: const Duration(minutes: 30),
      allowSecret: false,
      shares: <VaultShare>[share],
    );
    await request(
      'POST',
      '/v1/options/read',
      token: issued.plaintext,
      body: <String, Object?>{'shareId': share.id},
    );
    final joined = audit.join('\n');
    expect(joined, contains('share=${share.id}'));
    expect(joined, contains('result=ok'));
    expect(joined, isNot(contains('tok-1')));
  });
}

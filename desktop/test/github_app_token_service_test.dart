import 'dart:convert';

import 'package:dobuilder_app_kit/data/app_database.dart';
import 'package:dobuilder_app_kit/data/password_repository.dart';
import 'package:dobuilder_app_kit/models/password_entry.dart';
import 'package:dobuilder_app_kit/services/github_app_token_service.dart';
import 'package:dobuilder_app_kit/services/vault/vault_credential_scope.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/github_app_test_key.dart';

/// 保险箱里的 GitHub App 配置 → 1 小时安装令牌：缓存、刷新、失败降级。
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  final t0 = DateTime.utc(2026, 12, 13, 12);
  late DateTime now;
  late List<http.Request> requests;
  late int tokenRequests;
  late http.Client client;

  setUp(() {
    now = t0;
    requests = <http.Request>[];
    tokenRequests = 0;
  });

  tearDown(() => VaultCredentialScope.instance.detach());

  /// 默认的假 GitHub：一次安装、发一枚 1 小时有效的令牌。
  MockClient okClient({List<Map<String, Object?>>? installations}) {
    return MockClient((request) async {
      requests.add(request);
      final path = request.url.path;
      if (path == '/app/installations') {
        final list =
            installations ??
            <Map<String, Object?>>[
              <String, Object?>{'id': 42},
            ];
        return http.Response(jsonEncode(list), 200);
      }
      if (path == '/app/installations/42/access_tokens') {
        tokenRequests++;
        return http.Response(
          jsonEncode(<String, Object?>{
            'token': 'ghs_test_$tokenRequests',
            'expires_at': now.add(const Duration(hours: 1)).toIso8601String(),
          }),
          200,
        );
      }
      return http.Response('{"message":"Not Found"}', 404);
    });
  }

  Future<PasswordRepository> vault({
    String appId = '123456',
    String installationId = '42',
    bool withSecret = true,
  }) async {
    final db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await AppDatabase.createSchema(db);
    final repository = PasswordRepository(db);
    await repository.insert(
      PasswordEntry(
        title: 'GitHub App',
        username: 'DoBuilder2',
        password: '',
        notes: '',
        options: <PasswordOption>[
          if (appId.isNotEmpty) PasswordOption(key: 'app_id', value: appId),
          if (installationId.isNotEmpty)
            PasswordOption(key: 'installation_id', value: installationId),
          if (withSecret)
            PasswordOption(
              key: 'private_key',
              value: pkcs1TestKey,
              secret: true,
            ),
        ],
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      ),
    );
    return repository;
  }

  test('从保险箱读出 App 配置：app_id + installation_id + 密钥项', () async {
    final repository = await vault();
    final credential = await loadGitHubAppCredential(repository);

    expect(credential, isNotNull);
    expect(credential!.appId, '123456');
    expect(credential.installationId, '42');
    expect(credential.privateKeyPem, contains('BEGIN RSA PRIVATE KEY'));
  });

  test('没有 app_id 或没有密钥项的凭据会被跳过', () async {
    expect(
      await loadGitHubAppCredential(await vault(appId: '')),
      isNull,
      reason: '只有私钥没有 App ID，无法签 JWT',
    );
    expect(
      await loadGitHubAppCredential(await vault(withSecret: false)),
      isNull,
    );
  });

  test('换到的令牌会缓存，第二次调用不再请求 GitHub', () async {
    client = okClient();
    final repository = await vault();
    VaultCredentialScope.instance.attach(repository);
    final service = GitHubAppTokenService(client: client, clock: () => now);

    final first = await service.tryToken();
    expect(first, isNotNull);
    expect(first!.token, 'ghs_test_1');
    expect(first.installationId, '42');
    expect(tokenRequests, 1);

    // 请求带的是 JWT（eyJ 开头），不是 PAT。
    final path = requests.single.url.path;
    expect(path, '/app/installations/42/access_tokens');
    expect(requests.single.headers['authorization'], startsWith('Bearer eyJ'));

    // 半小时后再取，命中缓存。
    now = now.add(const Duration(minutes: 30));
    final second = await service.tryToken();
    expect(second!.token, 'ghs_test_1');
    expect(tokenRequests, 1);
  });

  test('临近过期（剩 5 分钟内）自动换新令牌', () async {
    client = okClient();
    VaultCredentialScope.instance.attach(await vault());
    final service = GitHubAppTokenService(client: client, clock: () => now);

    await service.tryToken();
    expect(tokenRequests, 1);

    now = now.add(const Duration(minutes: 56));
    final refreshed = await service.tryToken();
    expect(refreshed!.token, 'ghs_test_2');
    expect(tokenRequests, 2);
  });

  test('凭据里没填 installation_id 时自动查安装列表', () async {
    client = okClient();
    VaultCredentialScope.instance.attach(await vault(installationId: ''));
    final service = GitHubAppTokenService(client: client, clock: () => now);

    final token = await service.tryToken();
    expect(token, isNotNull);
    expect(token!.installationId, '42');
    expect(
      requests.map((request) => request.url.path),
      contains('/app/installations'),
    );
  });

  test('装了多个账号又没填 installation_id 时报错降级为 null', () async {
    client = okClient(
      installations: <Map<String, Object?>>[
        <String, Object?>{'id': 1},
        <String, Object?>{'id': 2},
      ],
    );
    VaultCredentialScope.instance.attach(await vault(installationId: ''));
    final service = GitHubAppTokenService(client: client, clock: () => now);

    expect(await service.tryToken(), isNull);
    expect(tokenRequests, 0);
  });

  test('GitHub 返回 401 时返回 null，不抛给调用方', () async {
    client = MockClient((request) async {
      return http.Response('{"message":"Bad credentials"}', 401);
    });
    VaultCredentialScope.instance.attach(await vault());
    final service = GitHubAppTokenService(client: client, clock: () => now);

    expect(await service.tryToken(), isNull);
  });

  test('保险箱锁着时不读凭据，直接返回 null', () async {
    client = okClient();
    // 不 attach：模拟锁箱。
    final service = GitHubAppTokenService(client: client, clock: () => now);

    expect(await service.tryToken(), isNull);
    expect(tokenRequests, 0);
    expect(requests, isEmpty);
  });
}

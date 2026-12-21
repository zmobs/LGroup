import 'dart:convert';

import 'package:dobuilder_app_kit/data/app_database.dart';
import 'package:dobuilder_app_kit/data/password_repository.dart';
import 'package:dobuilder_app_kit/models/password_entry.dart';
import 'package:dobuilder_app_kit/services/github_app_token_service.dart';
import 'package:dobuilder_app_kit/services/github_repo_service.dart';
import 'package:dobuilder_app_kit/services/vault/vault_credential_scope.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/github_app_test_key.dart';

/// 建仓库：组织走安装令牌，个人账号走保险箱里的个人令牌（user_token）。
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  tearDown(() => VaultCredentialScope.instance.detach());

  Future<void> attachVault({String? userToken}) async {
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
          const PasswordOption(key: 'app_id', value: '123456'),
          const PasswordOption(key: 'installation_id', value: '42'),
          const PasswordOption(
            key: 'private_key',
            value: pkcs1TestKey,
            secret: true,
          ),
          if (userToken != null)
            PasswordOption(key: 'user_token', value: userToken, secret: true),
        ],
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      ),
    );
    VaultCredentialScope.instance.attach(repository);
  }

  MockClient clientWith(
    http.Response Function(http.Request request) handler, {
    List<Map<String, Object?>> installations = const <Map<String, Object?>>[],
  }) {
    return MockClient((request) async {
      if (request.url.path == '/app/installations') {
        return http.Response(jsonEncode(installations), 200);
      }
      if (request.url.path == '/app/installations/42/access_tokens') {
        return http.Response(
          '{"token":"ghs_install","expires_at":"2027-01-01T00:00:00Z"}',
          200,
        );
      }
      return handler(request);
    });
  }

  group('组织仓库（App 安装令牌）', () {
    test('建仓成功，默认私有且初始化 README', () async {
      await attachVault();
      Map<String, dynamic>? body;
      final client = clientWith((request) {
        body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(request.headers['authorization'], 'Bearer ghs_install');
        return http.Response(
          '{"full_name":"acme/tools","html_url":"https://github.com/acme/tools",'
          '"private":true}',
          201,
        );
      });
      final service = GitHubRepoService(
        client: client,
        tokens: GitHubAppTokenService(client: client),
      );

      final repo = await service.create(owner: 'acme', name: 'tools');

      expect(repo.fullName, 'acme/tools');
      expect(repo.htmlUrl, 'https://github.com/acme/tools');
      expect(repo.privateRepo, isTrue);
      expect(body!['name'], 'tools');
      expect(body!['private'], isTrue);
      expect(body!['auto_init'], isTrue);
    });

    test('404 时说清楚安装令牌只能建组织仓库', () async {
      await attachVault();
      final client = clientWith(
        (request) => http.Response('{"message":"Not Found"}', 404),
      );
      final service = GitHubRepoService(
        client: client,
        tokens: GitHubAppTokenService(client: client),
      );

      await expectLater(
        service.create(owner: 'acme', name: 'tools'),
        throwsA(
          isA<GitHubRepoException>().having(
            (error) => error.message,
            'message',
            allOf(contains('组织'), contains('user/repos')),
          ),
        ),
      );
    });

    test('403 时指向 Administration 权限与重新接受权限', () async {
      await attachVault();
      final client = clientWith(
        (request) => http.Response('{"message":"Forbidden"}', 403),
      );
      final service = GitHubRepoService(
        client: client,
        tokens: GitHubAppTokenService(client: client),
      );

      await expectLater(
        service.create(owner: 'acme', name: 'tools'),
        throwsA(
          isA<GitHubRepoException>().having(
            (error) => error.message,
            'message',
            allOf(contains('Administration'), contains('接受新权限')),
          ),
        ),
      );
    });
  });

  group('个人账号仓库（user_token）', () {
    test('owner 与安装账号一致时走 /user/repos，用个人令牌', () async {
      await attachVault(userToken: 'github_pat_personal');
      String? authorization;
      String? path;
      final client = clientWith(
        (request) {
          path = request.url.path;
          authorization = request.headers['authorization'];
          return http.Response(
            '{"full_name":"alice/tools",'
            '"html_url":"https://github.com/alice/tools","private":true}',
            201,
          );
        },
        installations: <Map<String, Object?>>[
          <String, Object?>{
            'id': 42,
            'account': <String, Object?>{'login': 'Alice'},
          },
        ],
      );
      final service = GitHubRepoService(
        client: client,
        tokens: GitHubAppTokenService(client: client),
      );

      final repo = await service.create(owner: 'alice', name: 'tools');

      expect(repo.fullName, 'alice/tools');
      expect(path, '/user/repos');
      // 账号名大小写不敏感，但凭据必须是个人令牌。
      expect(authorization, 'Bearer github_pat_personal');
    });

    test('没有 user_token 时给出可照做的报错，不发请求', () async {
      await attachVault();
      var posts = 0;
      final client = clientWith(
        (request) {
          posts++;
          return http.Response('{}', 201);
        },
        installations: <Map<String, Object?>>[
          <String, Object?>{
            'id': 42,
            'account': <String, Object?>{'login': 'Alice'},
          },
        ],
      );
      final service = GitHubRepoService(
        client: client,
        tokens: GitHubAppTokenService(client: client),
      );

      await expectLater(
        service.create(owner: 'alice', name: 'tools'),
        throwsA(
          isA<GitHubRepoException>().having(
            (error) => error.message,
            'message',
            allOf(contains('个人账号'), contains('user_token')),
          ),
        ),
      );
      expect(posts, 0);
    });

    test('403 时提示个人令牌要 Administration + All repositories', () async {
      await attachVault(userToken: 'github_pat_personal');
      final client = clientWith(
        (request) => http.Response('{"message":"Forbidden"}', 403),
        installations: <Map<String, Object?>>[
          <String, Object?>{
            'id': 42,
            'account': <String, Object?>{'login': 'Alice'},
          },
        ],
      );
      final service = GitHubRepoService(
        client: client,
        tokens: GitHubAppTokenService(client: client),
      );

      await expectLater(
        service.create(owner: 'alice', name: 'tools'),
        throwsA(
          isA<GitHubRepoException>().having(
            (error) => error.message,
            'message',
            allOf(contains('All repositories'), contains('Administration')),
          ),
        ),
      );
    });

    test('确认前能说明这次会用哪把凭据', () async {
      await attachVault(userToken: 'github_pat_personal');
      final client = clientWith(
        (request) => http.Response('{}', 201),
        installations: <Map<String, Object?>>[
          <String, Object?>{
            'id': 42,
            'account': <String, Object?>{'login': 'Alice'},
          },
        ],
      );
      final service = GitHubRepoService(
        client: client,
        tokens: GitHubAppTokenService(client: client),
      );

      expect(await service.describeCredential('alice'), '保险箱个人令牌');
      expect(await service.describeCredential('acme'), '保险箱 GitHub App 安装令牌');
    });
  });

  group('参数与兜底', () {
    test('保险箱里什么都没有时直接拒绝，不发请求', () async {
      var calls = 0;
      final service = GitHubRepoService(
        client: MockClient((request) async {
          calls++;
          return http.Response('{}', 201);
        }),
      );

      await expectLater(
        service.create(owner: 'acme', name: 'tools'),
        throwsA(
          isA<GitHubRepoException>().having(
            (error) => error.message,
            'message',
            contains('保险箱'),
          ),
        ),
      );
      expect(calls, 0);
    });

    test('参数不合规时在发请求前就拦下', () {
      expect(
        GitHubRepoService.describeProblem(owner: '', name: 'x'),
        contains('owner'),
      );
      expect(
        GitHubRepoService.describeProblem(owner: 'a/b', name: 'x'),
        contains('不能带斜杠'),
      );
      expect(
        GitHubRepoService.describeProblem(owner: 'acme', name: ''),
        contains('仓库名'),
      );
      expect(
        GitHubRepoService.describeProblem(owner: 'acme', name: 'bad name'),
        contains('不合法'),
      );
      expect(
        GitHubRepoService.describeProblem(owner: 'acme', name: 'x' * 101),
        contains('100'),
      );
      expect(
        GitHubRepoService.describeProblem(
          owner: 'acme',
          name: 'tools',
          description: 'x' * 351,
        ),
        contains('350'),
      );
      expect(
        GitHubRepoService.describeProblem(owner: 'acme', name: 'tools'),
        isNull,
      );
    });
  });
}

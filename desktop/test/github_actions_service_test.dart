import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dobuilder_app_kit/data/app_database.dart';
import 'package:dobuilder_app_kit/data/password_repository.dart';
import 'package:dobuilder_app_kit/models/password_entry.dart';
import 'package:dobuilder_app_kit/models/project_capability.dart';
import 'package:dobuilder_app_kit/services/github_actions_service.dart';
import 'package:dobuilder_app_kit/services/github_app_token_service.dart';
import 'package:dobuilder_app_kit/services/git_status_service.dart';
import 'package:dobuilder_app_kit/services/vault/vault_credential_scope.dart';

import 'support/github_app_test_key.dart';

class _FakeGit implements GitProcessRunner {
  _FakeGit(this.results);
  final Map<String, GitProcessResult> results;

  @override
  Future<GitProcessResult> run(
    List<String> arguments, {
    String? workingDirectory,
    Duration timeout = const Duration(seconds: 10),
    Map<String, String>? environment,
    void Function(String chunk)? onOutput,
  }) async {
    final key = arguments.join(' ');
    return results[key] ??
        GitProcessResult(exitCode: 1, stdout: '', stderr: 'not found: $key');
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  tearDown(() => VaultCredentialScope.instance.detach());

  group('GitHubActionsService.evidence', () {
    test('相同 commit + inputs 得到相同依据，inputs 顺序无关', () {
      final a = const GitHubBuildConfig(
        workflow: 'build.yml',
        artifact: 'app',
        inputs: {'a': '1', 'b': '2'},
      );
      final b = const GitHubBuildConfig(
        workflow: 'build.yml',
        artifact: 'app',
        inputs: {'b': '2', 'a': '1'},
      );
      expect(
        GitHubActionsService.evidence('ABC123', a),
        GitHubActionsService.evidence('abc123', b),
      );
    });

    test('inputs 变化导致依据变化', () {
      final a = const GitHubBuildConfig(
        workflow: 'build.yml',
        artifact: 'app',
        inputs: {'flavor': 'release'},
      );
      final b = const GitHubBuildConfig(
        workflow: 'build.yml',
        artifact: 'app',
        inputs: {'flavor': 'debug'},
      );
      expect(
        GitHubActionsService.evidence('abc', a),
        isNot(GitHubActionsService.evidence('abc', b)),
      );
    });
  });

  group('resolveRepo', () {
    test('优先使用显式 repo，并去掉 .git 后缀', () async {
      final service = GitHubActionsService(
        git: _FakeGit({}),
        environment: const {},
        homeDirectory: Directory.systemTemp,
      );
      expect(
        await service.resolveRepo('/tmp/x', 'owner/repo.git'),
        'owner/repo',
      );
    });

    test('https origin 解析为 owner/repo', () async {
      final service = GitHubActionsService(
        git: _FakeGit({
          '-C /tmp/x remote get-url origin': const GitProcessResult(
            exitCode: 0,
            stdout: 'https://github.com/owner/repo.git\n',
            stderr: '',
          ),
        }),
        environment: const {},
        homeDirectory: Directory.systemTemp,
      );
      expect(await service.resolveRepo('/tmp/x', ''), 'owner/repo');
    });

    test('ssh origin 解析为 owner/repo', () async {
      final service = GitHubActionsService(
        git: _FakeGit({
          '-C /tmp/x remote get-url origin': const GitProcessResult(
            exitCode: 0,
            stdout: 'git@github.com:owner/repo.git\n',
            stderr: '',
          ),
        }),
        environment: const {},
        homeDirectory: Directory.systemTemp,
      );
      expect(await service.resolveRepo('/tmp/x', ''), 'owner/repo');
    });
  });

  group('保险箱里的 GitHub App 参与凭据链', () {
    Future<PasswordRepository> vaultWithApp() async {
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
          options: const <PasswordOption>[
            PasswordOption(key: 'app_id', value: '123456'),
            PasswordOption(key: 'installation_id', value: '42'),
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

    test('远程操作用的是安装令牌，不是本机 PAT 文件', () async {
      VaultCredentialScope.instance.attach(await vaultWithApp());
      String? authorization;
      final client = MockClient((request) async {
        if (request.url.path == '/app/installations/42/access_tokens') {
          return http.Response(
            '{"token":"ghs_from_vault","expires_at":"2027-01-01T00:00:00Z"}',
            200,
          );
        }
        authorization = request.headers['authorization'];
        return http.Response('', 204);
      });
      final service = GitHubActionsService(
        client: client,
        appTokens: GitHubAppTokenService(client: client),
        git: _FakeGit({}),
        environment: const {},
        homeDirectory: Directory.systemTemp,
      );

      await service.cancelRemoteRun(repo: 'owner/repo', runId: '7');

      expect(authorization, 'Bearer ghs_from_vault');
    });

    test('显式环境变量优先于保险箱 App', () async {
      VaultCredentialScope.instance.attach(await vaultWithApp());
      String? authorization;
      final client = MockClient((request) async {
        authorization = request.headers['authorization'];
        return http.Response('', 204);
      });
      final service = GitHubActionsService(
        client: client,
        appTokens: GitHubAppTokenService(client: client),
        git: _FakeGit({}),
        environment: const {'DOBUILDER_GITHUB_TOKEN': 'ghp_env_token'},
        homeDirectory: Directory.systemTemp,
      );

      await service.cancelRemoteRun(repo: 'owner/repo', runId: '7');

      expect(authorization, 'Bearer ghp_env_token');
    });
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/models/project_artifact_status.dart';
import 'package:dobuilder_app_kit/models/project_capability.dart';
import 'package:dobuilder_app_kit/services/github_access.dart';
import 'package:dobuilder_app_kit/services/git_status_service.dart';
import 'package:dobuilder_app_kit/services/remote_artifact_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const String _projectPath = '/repo';
const String _head = '0123456789abcdef0123456789abcdef01234567';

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

_FakeGit _git({String? head = _head}) {
  return _FakeGit({
    '-C $_projectPath rev-parse --verify HEAD': GitProcessResult(
      exitCode: head == null ? 1 : 0,
      stdout: head == null ? '' : '$head\n',
      stderr: '',
    ),
  });
}

http.Response _json(Map<String, Object?> body) {
  return http.Response(
    jsonEncode(body),
    200,
    headers: const {'content-type': 'application/json'},
  );
}

ArtifactsLifecycle _source({
  String ref = '',
  List<ArtifactTarget> targets = const [
    ArtifactTarget(platform: 'windows', artifact: 'agent-windows'),
    ArtifactTarget(platform: 'macos', artifact: 'agent-macos'),
  ],
}) {
  return ArtifactsLifecycle(
    repo: 'owner/repo',
    ref: ref,
    workflow: 'build.yml',
    targets: targets,
  );
}

RemoteArtifactService _service(MockClient client, {GitProcessRunner? git}) {
  return RemoteArtifactService(
    client: client,
    git: git ?? _git(),
    credentials: GitHubCredentialResolver(
      environment: const {'DOBUILDER_GITHUB_TOKEN': 'ghp_test_token'},
      homeDirectory: Directory.systemTemp,
    ),
  );
}

Map<String, Object?> _run({
  Object id = 123,
  String status = 'completed',
  String? conclusion = 'success',
  String sha = _head,
  String branch = 'main',
  String createdAt = '2026-12-16T10:00:00Z',
}) {
  return {
    'id': id,
    'html_url': 'https://github.com/owner/repo/actions/runs/$id',
    'status': status,
    'conclusion': conclusion,
    'event': 'push',
    'head_branch': branch,
    'head_sha': sha,
    'created_at': createdAt,
  };
}

Map<String, Object?> _artifact(
  String name, {
  bool expired = false,
  int size = 1024,
}) {
  return {
    'name': name,
    'expired': expired,
    'size_in_bytes': size,
    'created_at': '2026-12-16T10:05:00Z',
  };
}

http.Response _notFound() => http.Response('not found', 404);

void main() {
  test('本地 HEAD 的 workflow 运行与多平台 artifact 齐全时返回 ready', () async {
    String? headSha;
    var artifactRequests = 0;
    final client = MockClient((request) async {
      expect(request.headers['authorization'], 'Bearer ghp_test_token');
      if (request.url.path ==
          '/repos/owner/repo/actions/workflows/build.yml/runs') {
        headSha = request.url.queryParameters['head_sha'];
        return _json({
          'workflow_runs': [_run()],
        });
      }
      if (request.url.path == '/repos/owner/repo/actions/runs/123/artifacts') {
        artifactRequests++;
        return _json({
          'total_count': 2,
          'artifacts': [_artifact('agent-windows'), _artifact('agent-macos')],
        });
      }
      return _notFound();
    });

    final source = _source();
    final check = await _service(client).check(_projectPath, source);

    expect(headSha, _head);
    expect(check.succeeded, isTrue);
    expect(check.sourceKey, source.cacheKey);
    expect(check.headCommit, _head);
    expect(check.repo, 'owner/repo');
    expect(check.workflow, 'build.yml');
    expect(check.state, RemoteArtifactState.ready);
    expect(check.readyCount, 2);
    expect(check.run?.id, '123');
    expect(check.run?.statusLabel, '成功');
    expect(
      check.targets.map((target) => target.state),
      everyElement(RemoteArtifactTargetState.ready),
    );
    expect(artifactRequests, 1);
  });

  test('运行进行中时各平台标为构建中，不查询产物', () async {
    var artifactRequests = 0;
    final client = MockClient((request) async {
      if (request.url.path ==
          '/repos/owner/repo/actions/workflows/build.yml/runs') {
        return _json({
          'workflow_runs': [_run(status: 'in_progress', conclusion: null)],
        });
      }
      if (request.url.path.contains('/artifacts')) {
        artifactRequests++;
      }
      return _notFound();
    });

    final check = await _service(client).check(_projectPath, _source());

    expect(check.state, RemoteArtifactState.building);
    expect(
      check.targets.map((target) => target.state),
      everyElement(RemoteArtifactTargetState.building),
    );
    expect(artifactRequests, 0);
  });

  test('同一提交有多次运行时以最新一次为准，最新失败即失败', () async {
    final client = MockClient((request) async {
      if (request.url.path ==
          '/repos/owner/repo/actions/workflows/build.yml/runs') {
        return _json({
          'workflow_runs': [
            _run(
              id: 200,
              status: 'completed',
              conclusion: 'failure',
              createdAt: '2026-12-16T11:00:00Z',
            ),
            _run(
              id: 100,
              status: 'completed',
              conclusion: 'success',
              createdAt: '2026-12-16T10:00:00Z',
            ),
          ],
        });
      }
      return _notFound();
    });

    final check = await _service(client).check(_projectPath, _source());

    expect(check.run?.id, '200');
    expect(check.state, RemoteArtifactState.failed);
    expect(check.run?.statusLabel, '失败');
    expect(
      check.targets.map((target) => target.state),
      everyElement(RemoteArtifactTargetState.failed),
    );
  });

  test('最新运行成功但部分产物缺失或过期时返回 partial 并标出原因', () async {
    final client = MockClient((request) async {
      if (request.url.path ==
          '/repos/owner/repo/actions/workflows/build.yml/runs') {
        return _json({
          'workflow_runs': [_run()],
        });
      }
      if (request.url.path == '/repos/owner/repo/actions/runs/123/artifacts') {
        return _json({
          'total_count': 2,
          'artifacts': [
            _artifact('agent-windows'),
            _artifact('agent-macos', expired: true),
          ],
        });
      }
      return _notFound();
    });

    final check = await _service(client).check(
      _projectPath,
      _source(
        targets: const [
          ArtifactTarget(platform: 'windows', artifact: 'agent-windows'),
          ArtifactTarget(platform: 'macos', artifact: 'agent-macos'),
          ArtifactTarget(platform: 'linux', artifact: 'agent-linux'),
        ],
      ),
    );

    expect(check.state, RemoteArtifactState.partial);
    expect(check.readyCount, 1);
    expect(check.targets[0].state, RemoteArtifactTargetState.ready);
    expect(check.targets[0].sizeBytes, 1024);
    expect(check.targets[1].state, RemoteArtifactTargetState.expired);
    expect(check.targets[2].state, RemoteArtifactTargetState.missing);
  });

  test('没有匹配的提交运行（或分支不匹配）时返回未构建', () async {
    final client = MockClient((request) async {
      if (request.url.path ==
          '/repos/owner/repo/actions/workflows/build.yml/runs') {
        return _json({
          'workflow_runs': [
            _run(sha: 'ffffffffffffffffffffffffffffffffffffffff'),
            _run(id: 124, branch: 'feature'),
          ],
        });
      }
      return _notFound();
    });

    final check = await _service(client)
        .check(_projectPath, _source(ref: 'main'));

    expect(check.run, isNull);
    expect(check.state, RemoteArtifactState.missing);
    expect(
      check.targets.map((target) => target.state),
      everyElement(RemoteArtifactTargetState.noRun),
    );
  });

  test('接口鉴权失败时返回检查失败，错误信息不泄露令牌', () async {
    final client = MockClient((request) async {
      return http.Response(
        jsonEncode({'message': 'Bad credentials ghp_secret_token'}),
        401,
        headers: const {'content-type': 'application/json'},
      );
    });

    final check = await _service(client).check(_projectPath, _source());

    expect(check.succeeded, isFalse);
    expect(check.state, RemoteArtifactState.unavailable);
    expect(check.error, contains('GitHub 令牌无效或已过期'));
    expect(check.error, contains('[redacted]'));
    expect(check.error, isNot(contains('ghp_secret_token')));
  });

  test('本地没有提交时不发起 GitHub 请求', () async {
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return _notFound();
    });

    final check = await _service(
      client,
      git: _git(head: null),
    ).check(_projectPath, _source());

    expect(check.succeeded, isFalse);
    expect(check.state, RemoteArtifactState.unavailable);
    expect(check.error, contains('无法检查 GitHub 产物'));
    expect(requests, 0);
  });
}

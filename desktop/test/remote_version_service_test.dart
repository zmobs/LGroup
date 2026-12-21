import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:dobuilder_app_kit/models/project_capability.dart';
import 'package:dobuilder_app_kit/services/git_status_service.dart';
import 'package:dobuilder_app_kit/services/remote_version_service.dart';

/// 按子命令返回固定输出的假 Git runner，测试不依赖真实仓库。
class _FakeRunner implements GitProcessRunner {
  _FakeRunner({
    required this.localCommit,
    this.resolvable = true,
    this.counts = '0\t0',
    this.dirty = false,
    this.revParseOk = true,
  });

  final String localCommit;
  final bool resolvable;
  final String counts;
  final bool dirty;
  final bool revParseOk;

  @override
  Future<GitProcessResult> run(
    List<String> arguments, {
    String? workingDirectory,
    Duration timeout = const Duration(seconds: 10),
    Map<String, String>? environment,
    void Function(String chunk)? onOutput,
  }) async {
    final args = List<String>.from(arguments);
    if (args.length >= 2 && args[0] == '-C') {
      args.removeRange(0, 2);
    }
    final command = args.isEmpty ? '' : args.first;
    return switch (command) {
      'rev-parse' =>
        revParseOk
            ? GitProcessResult(
                exitCode: 0,
                stdout: '$localCommit\n',
                stderr: '',
              )
            : const GitProcessResult(exitCode: 1, stdout: '', stderr: 'no'),
      'status' => GitProcessResult(
        exitCode: 0,
        stdout: dirty ? ' M lib/main.dart\n' : '',
        stderr: '',
      ),
      'cat-file' => GitProcessResult(
        exitCode: resolvable ? 0 : 1,
        stdout: '',
        stderr: '',
      ),
      'rev-list' => GitProcessResult(exitCode: 0, stdout: counts, stderr: ''),
      _ => const GitProcessResult(exitCode: 1, stdout: '', stderr: ''),
    };
  }
}

const String _local = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'; // 本地 HEAD
const String _remote = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'; // 远端部署

RemoteVersion _source({String field = 'commit'}) => RemoteVersion(
  scheme: RemoteVersionScheme.file,
  url: 'https://example.com/version.json',
  commitField: field,
);

MockClient _clientReturning(Object body, {int status = 200}) => MockClient(
  (_) async => http.Response(
    jsonEncode(body),
    status,
    headers: const {'content-type': 'application/json'},
  ),
);

void main() {
  group('commitMatches', () {
    test('完整相等与短前缀都算匹配', () {
      expect(commitMatches(_local, _local), isTrue);
      expect(commitMatches('abcdef1234567890', 'abcdef1'), isTrue);
      expect(commitMatches(_local.toUpperCase(), _local), isTrue);
    });
    test('过短或空不匹配', () {
      expect(commitMatches('abc', 'abc'), isFalse);
      expect(commitMatches('', _local), isFalse);
      expect(commitMatches(_local, _remote), isFalse);
    });
  });

  group('resolveVersionStatus', () {
    test('commit 相等 → synced', () {
      expect(
        resolveVersionStatus(
          commitsEqual: true,
          remoteResolvable: true,
          remoteOnly: 0,
          localOnly: 0,
        ),
        VersionStatus.synced,
      );
    });
    test('不相等且远端不在本地 → remoteNotInLocal', () {
      expect(
        resolveVersionStatus(
          commitsEqual: false,
          remoteResolvable: false,
          remoteOnly: 0,
          localOnly: 0,
        ),
        VersionStatus.remoteNotInLocal,
      );
    });
    test('远端独有 → 本地落后', () {
      expect(
        resolveVersionStatus(
          commitsEqual: false,
          remoteResolvable: true,
          remoteOnly: 2,
          localOnly: 0,
        ),
        VersionStatus.localBehind,
      );
    });
    test('本地独有 → 本地超前', () {
      expect(
        resolveVersionStatus(
          commitsEqual: false,
          remoteResolvable: true,
          remoteOnly: 0,
          localOnly: 3,
        ),
        VersionStatus.localAhead,
      );
    });
    test('双方都有 → 分叉', () {
      expect(
        resolveVersionStatus(
          commitsEqual: false,
          remoteResolvable: true,
          remoteOnly: 1,
          localOnly: 4,
        ),
        VersionStatus.diverged,
      );
    });
  });

  group('RemoteVersionService.check', () {
    test('本地非 Git 仓库 → 失败并给出原因', () async {
      final service = RemoteVersionService(
        runner: _FakeRunner(localCommit: _local, revParseOk: false),
        client: _clientReturning({'commit': _remote}),
      );
      final result = await service.check('C:\\anywhere', _source());
      expect(result.succeeded, isFalse);
      expect(result.error, contains('Git'));
    });

    test('commit 对齐 → synced，且不读计数', () async {
      final service = RemoteVersionService(
        runner: _FakeRunner(localCommit: _remote),
        client: _clientReturning({'commit': _remote}),
      );
      final result = await service.check('C:\\anywhere', _source());
      expect(result.succeeded, isTrue);
      expect(result.status, VersionStatus.synced);
      expect(result.remoteOnly, 0);
      expect(result.localOnly, 0);
      expect(result.countSummary, isEmpty);
    });

    test('本地超前：远端可解析，计数 0/3', () async {
      final service = RemoteVersionService(
        runner: _FakeRunner(
          localCommit: _local,
          resolvable: true,
          counts: '0\t3',
        ),
        client: _clientReturning({'commit': _remote, 'branch': 'main'}),
      );
      final result = await service.check('C:\\anywhere', _source());
      expect(result.status, VersionStatus.localAhead);
      expect(result.remoteOnly, 0);
      expect(result.localOnly, 3);
      expect(result.branch, 'main');
      expect(result.countSummary, '远端独有 0 · 本地独有 3');
    });

    test('远端 commit 不在本地 → remoteNotInLocal', () async {
      final service = RemoteVersionService(
        runner: _FakeRunner(localCommit: _local, resolvable: false),
        client: _clientReturning({'commit': _remote}),
      );
      final result = await service.check('C:\\anywhere', _source());
      expect(result.status, VersionStatus.remoteNotInLocal);
    });

    test('synced 但本地脏 → 标记 localDirty', () async {
      final service = RemoteVersionService(
        runner: _FakeRunner(localCommit: _remote, dirty: true),
        client: _clientReturning({'commit': _remote}),
      );
      final result = await service.check('C:\\anywhere', _source());
      expect(result.status, VersionStatus.synced);
      expect(result.localDirty, isTrue);
    });

    test('远端非 2xx → 失败并含状态码', () async {
      final service = RemoteVersionService(
        runner: _FakeRunner(localCommit: _local),
        client: _clientReturning({'error': 'nope'}, status: 500),
      );
      final result = await service.check('C:\\anywhere', _source());
      expect(result.succeeded, isFalse);
      expect(result.error, contains('500'));
      // 500 是服务端出错，不是「没部署」。
      expect(result.notDeployed, isFalse);
    });

    test('远端 404 → 按未部署处理', () async {
      final service = RemoteVersionService(
        runner: _FakeRunner(localCommit: _local),
        client: _clientReturning({'error': 'not found'}, status: 404),
      );
      final result = await service.check('C:\\anywhere', _source());
      expect(result.succeeded, isFalse);
      expect(result.notDeployed, isTrue);
      expect(resolveRemoteDeployState(result), RemoteDeployState.notDeployed);
    });

    test('远端缺少 commit 字段 → 失败并提示字段名', () async {
      final service = RemoteVersionService(
        runner: _FakeRunner(localCommit: _local),
        client: _clientReturning({'version': 'x'}),
      );
      final result = await service.check('C:\\anywhere', _source());
      expect(result.succeeded, isFalse);
      expect(result.error, contains('commit'));
    });

    test('自定义 commitField 生效', () async {
      final service = RemoteVersionService(
        runner: _FakeRunner(localCommit: _local),
        client: _clientReturning({'sha': _remote}),
      );
      final result = await service.check('C:\\anywhere', _source(field: 'sha'));
      expect(result.succeeded, isTrue);
      expect(result.remoteCommit, _remote);
    });

    test('网络异常被转为失败而非抛出', () async {
      final service = RemoteVersionService(
        runner: _FakeRunner(localCommit: _local),
        client: MockClient((_) async => throw http.ClientException('boom')),
      );
      final result = await service.check('C:\\anywhere', _source());
      expect(result.succeeded, isFalse);
    });
  });

  group('RemoteVersionService.fetchRemote 嵌套取值', () {
    test(
      'InputStoryServer /apiv2 形态：build.commit 取值 + build.dirty 同层命中',
      () async {
        final service = RemoteVersionService(
          runner: _FakeRunner(localCommit: _local),
          client: _clientReturning({
            'configName': 'prod',
            'versions': {'story': 12},
            'build': {'commit': _remote, 'dirty': true, 'service': '1.2.3'},
          }),
        );
        final info = await service.fetchRemote(_source(field: 'build.commit'));
        expect(info.commit, _remote);
        expect(info.dirty, isTrue); // 来自 build.dirty
        expect(info.branch, isNull); // /apiv2 没有 branch
      },
    );

    test('同层缺失时回退顶层 dirty', () async {
      final service = RemoteVersionService(
        runner: _FakeRunner(localCommit: _local),
        client: _clientReturning({
          'dirty': false,
          'build': {'commit': _remote},
        }),
      );
      final info = await service.fetchRemote(_source(field: 'build.commit'));
      expect(info.commit, _remote);
      expect(info.dirty, isFalse); // 回退到顶层 dirty
    });

    test('嵌套路径取不到 commit → 抛字段缺失异常', () async {
      final service = RemoteVersionService(
        runner: _FakeRunner(localCommit: _local),
        client: _clientReturning({
          'build': {'service': '1.2.3'},
        }),
      );
      await expectLater(
        service.fetchRemote(_source(field: 'build.commit')),
        throwsA(
          isA<RemoteVersionFetchException>().having(
            (e) => e.message,
            'message',
            contains('build.commit'),
          ),
        ),
      );
    });
  });

  group('lookupJsonField', () {
    const root = {
      'commit': 'top',
      'build': {'commit': 'nested', 'dirty': true},
    };
    test('嵌套路径逐层取值', () {
      expect(lookupJsonField(root, 'build.commit'), 'nested');
      expect(lookupJsonField(root, 'build.dirty'), isTrue);
      expect(lookupJsonField(root, 'build'), isA<Map>());
    });
    test('单层键等价顶层取值', () {
      expect(lookupJsonField(root, 'commit'), 'top');
    });
    test('缺失、空段、中途非对象都返回 null', () {
      expect(lookupJsonField(root, 'build.missing'), isNull);
      expect(lookupJsonField(root, 'commit.x'), isNull); // commit 是字符串
      expect(lookupJsonField(root, ''), isNull);
      expect(lookupJsonField(root, 'build..commit'), isNull);
    });
  });

  group('RemoteVersion 模型', () {
    test('合法 file 配置解析成功，默认 commitField 为 commit', () {
      final remote = RemoteVersion.fromJson({
        'scheme': 'file',
        'url': 'https://x.pages.dev/version.json',
      });
      expect(remote, isNotNull);
      expect(remote!.scheme, RemoteVersionScheme.file);
      expect(remote.commitField, 'commit');
    });

    test('非法 scheme 被拒绝', () {
      expect(
        RemoteVersion.fromJson({'scheme': 'ftp', 'url': 'https://x/a.json'}),
        isNull,
      );
    });

    test('非 https 且非本机 http 被拒绝', () {
      expect(
        RemoteVersion.fromJson({'scheme': 'file', 'url': 'http://1.2.3.4/x'}),
        isNull,
      );
      // 本机 http 允许
      expect(
        RemoteVersion.fromJson({
          'scheme': 'file',
          'url': 'http://127.0.0.1:8787/version.json',
        }),
        isNotNull,
      );
    });

    test('headers 仅保留非空字符串键值', () {
      final remote = RemoteVersion.fromJson({
        'scheme': 'endpoint',
        'url': 'https://api.example.com/version',
        'headers': {'x-token': 'abc', 'empty': '  ', 3: 'skip'},
      });
      expect(remote, isNotNull);
      expect(remote!.headers, {'x-token': 'abc'});
    });
  });
}

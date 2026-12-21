import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/models/git_status.dart';
import 'package:dobuilder_app_kit/services/git_status_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeGitRunner implements GitProcessRunner {
  _FakeGitRunner({
    this.versionAvailable = true,
    this.isRepository = true,
    this.statusOutput = '',
    this.historyOutput = '',
    this.historySucceeded = true,
    this.commitFilesOutput = '',
    this.diffOutput = '',
    this.remoteUrl,
    this.pushSucceeds = true,
    this.pushStderr = '',
    this.pushProgress = '',
    this.fetchSucceeds = true,
    this.fetchStderr = '',
    this.pushSequence = const <bool>[],
  });

  final bool versionAvailable;
  final bool isRepository;
  final String statusOutput;
  final String historyOutput;
  final bool historySucceeded;
  final String commitFilesOutput;
  final String diffOutput;
  final String? remoteUrl;
  final bool pushSucceeds;
  final String pushStderr;
  final String pushProgress;
  final bool fetchSucceeds;
  final String fetchStderr;

  /// 逐次覆盖 push 的结果（用完后回落到 [pushSucceeds]）。
  final List<bool> pushSequence;
  int pushCount = 0;
  final List<List<String>> calls = [];
  final List<Map<String, String>?> environments = [];
  Map<String, String>? lastEnvironment;
  Duration? lastTimeout;

  @override
  Future<GitProcessResult> run(
    List<String> arguments, {
    String? workingDirectory,
    Duration timeout = const Duration(seconds: 10),
    Map<String, String>? environment,
    void Function(String chunk)? onOutput,
  }) async {
    calls.add(arguments);
    environments.add(environment);
    lastTimeout = timeout;
    lastEnvironment = environment;
    if (arguments.length == 1 && arguments.first == '--version') {
      return GitProcessResult(
        exitCode: versionAvailable ? 0 : 1,
        stdout: versionAvailable ? 'git version 2.43.0' : '',
        stderr: '',
      );
    }
    if (arguments.contains('--show-toplevel')) {
      return GitProcessResult(
        exitCode: isRepository ? 0 : 128,
        stdout: isRepository ? r'C:\repo' : '',
        stderr: '',
      );
    }
    if (arguments.contains('remote') && arguments.contains('get-url')) {
      final url = remoteUrl;
      return GitProcessResult(
        exitCode: url != null && url.isNotEmpty ? 0 : 2,
        stdout: url ?? '',
        stderr: url == null || url.isEmpty
            ? "error: No such remote 'origin'"
            : '',
      );
    }
    if (arguments.contains('remote') &&
        (arguments.contains('add') || arguments.contains('set-url'))) {
      return const GitProcessResult(exitCode: 0, stdout: '', stderr: '');
    }
    if (arguments.contains('push')) {
      pushCount++;
      final succeeded = pushSequence.length >= pushCount
          ? pushSequence[pushCount - 1]
          : pushSucceeds;
      if (pushProgress.isNotEmpty) {
        // 模拟 Git 分块输出，进度行之间用 \r 分隔。
        for (final chunk in pushProgress.split('\u0000')) {
          onOutput?.call(chunk);
        }
      }
      return GitProcessResult(
        exitCode: succeeded ? 0 : 1,
        stdout: '',
        stderr: pushStderr,
      );
    }
    if (arguments.contains('fetch')) {
      return GitProcessResult(
        exitCode: fetchSucceeds ? 0 : 1,
        stdout: '',
        stderr: fetchStderr,
      );
    }
    if (arguments.contains('status')) {
      return GitProcessResult(exitCode: 0, stdout: statusOutput, stderr: '');
    }
    if (arguments.contains('log')) {
      return GitProcessResult(
        exitCode: historySucceeded ? 0 : 128,
        stdout: historyOutput,
        stderr: historySucceeded
            ? ''
            : 'fatal: your current branch has no commits',
      );
    }
    if (arguments.contains('diff')) {
      return GitProcessResult(exitCode: 0, stdout: diffOutput, stderr: '');
    }
    if (arguments.contains('show')) {
      return GitProcessResult(
        exitCode: 0,
        stdout: arguments.contains('--name-status')
            ? commitFilesOutput
            : diffOutput,
        stderr: '',
      );
    }
    return const GitProcessResult(exitCode: 1, stdout: '', stderr: '');
  }
}

const _statusOutput =
    '# branch.oid abc123\u0000'
    '# branch.head feature/x\u0000'
    '# branch.upstream origin/feature/x\u0000'
    '# branch.ab +2 -1\u0000'
    '1 .M N... 100644 100644 100644 aaa bbb src/main.dart\u0000'
    '1 A. N... 000000 100644 100644 000 ccc docs/new.md\u0000'
    '1 .D N... 100644 100644 100644 ddd eee old.txt\u0000'
    '2 R. N... 100644 100644 100644 fff ggg R100 new/name.ts\u0000'
    'old/name.ts\u0000'
    'u UU N... 100644 100644 100644 100644 h1 h2 h3 conflict.txt\u0000'
    '? untracked dir/\u0000';

const _statusWithoutUpstream =
    '# branch.oid abc123\u0000'
    '# branch.head feature/x\u0000'
    '1 .M N... 100644 100644 100644 aaa bbb src/main.dart\u0000';

const _statusSynced =
    '# branch.oid abc123\u0000'
    '# branch.head main\u0000'
    '# branch.upstream origin/main\u0000'
    '# branch.ab +0 -0\u0000';

const _detachedStatus =
    '# branch.oid abc123\u0000'
    '# branch.head (detached)\u0000';

const _initialStatus =
    '# branch.oid (initial)\u0000'
    '# branch.head main\u0000';

const _historyOutput =
    'abc123def456\u001fabc123d\u001fAlice\u001falice@example.com'
    '\u001f2026-10-29T10:00:00+08:00\u001fparent1 parent2'
    '\u001ffeat: add history\u001fBody line 1\nBody line 2\u001e\n'
    'def456abc789\u001fdef456a\u001fBob\u001fbob@example.com'
    '\u001f2026-10-28T09:30:00+08:00\u001f\u001ffix: typo\u001f\u001e';

const _commitFilesOutput =
    'M\u0000lib/a.dart\u0000'
    'A\u0000lib/b.dart\u0000'
    'R100\u0000old/name.ts\u0000new/name.ts\u0000'
    'D\u0000lib/old.dart\u0000';

const _diffOutput =
    'diff --git a/lib/a.dart b/lib/a.dart\n'
    'index 1111111..2222222 100644\n'
    '--- a/lib/a.dart\n'
    '+++ b/lib/a.dart\n'
    '@@ -1,2 +1,2 @@\n'
    '-old line\n'
    '+new line\n';

void main() {
  group('parseStatus', () {
    test('parses branch headers and file states', () {
      final status = GitStatusService.parseStatus(_statusOutput, r'C:\repo');

      expect(status.branch, 'feature/x');
      expect(status.branchLabel, 'feature/x');
      expect(status.detached, isFalse);
      expect(status.hasCommits, isTrue);
      expect(status.upstream, 'origin/feature/x');
      expect(status.ahead, 2);
      expect(status.behind, 1);
      expect(status.changedCount, 6);
      expect(status.untrackedCount, 1);
      expect(status.conflictedCount, 1);

      expect(status.fileStatus(r'src\main.dart')?.state, GitFileState.modified);
      expect(status.fileStatus('docs/new.md')?.state, GitFileState.added);
      expect(status.fileStatus('old.txt')?.state, GitFileState.deleted);
      expect(status.fileStatus('new/name.ts')?.state, GitFileState.renamed);
      expect(status.fileStatus('new/name.ts')?.originalPath, 'old/name.ts');
      expect(status.fileStatus('conflict.txt')?.state, GitFileState.conflicted);
    });

    test('rolls changes up into directories', () {
      final status = GitStatusService.parseStatus(_statusOutput, r'C:\repo');

      expect(status.directoryHasChanges(''), isTrue);
      expect(status.directoryHasChanges('src'), isTrue);
      expect(status.directoryHasChanges('src/'), isTrue);
      expect(status.directoryHasChanges('docs'), isTrue);
      expect(status.directoryHasChanges('untracked dir'), isTrue);
      expect(status.directoryHasChanges('missing'), isFalse);
    });

    test('marks detached HEAD and initial repositories', () {
      final status = GitStatusService.parseStatus(
        '# branch.oid (initial)\u0000# branch.head (detached)\u0000',
        r'C:\repo',
      );

      expect(status.detached, isTrue);
      expect(status.branchLabel, 'HEAD（分离）');
      expect(status.hasCommits, isFalse);
      expect(status.isDirty, isFalse);
      expect(status.canPush, isFalse);
    });

    test('only allows pushing when there are commits to send', () {
      expect(
        GitStatusService.parseStatus(_statusOutput, r'C:\repo').canPush,
        isTrue,
      );
      expect(
        GitStatusService.parseStatus(_statusSynced, r'C:\repo').canPush,
        isFalse,
      );
      expect(
        GitStatusService.parseStatus(_detachedStatus, r'C:\repo').canPush,
        isFalse,
      );
      expect(
        GitStatusService.parseStatus(_initialStatus, r'C:\repo').canPush,
        isFalse,
      );
      // 没有上游时无法判断领先数量，保留推送入口以支持首次推送。
      expect(
        GitStatusService.parseStatus(
          _statusWithoutUpstream,
          r'C:\repo',
        ).canPush,
        isTrue,
      );
    });
  });

  group('parseHistory', () {
    test('parses commits, merge parents and message bodies', () {
      final commits = GitStatusService.parseHistory(_historyOutput);

      expect(commits, hasLength(2));

      final first = commits.first;
      expect(first.hash, 'abc123def456');
      expect(first.shortHash, 'abc123d');
      expect(first.authorName, 'Alice');
      expect(first.authorEmail, 'alice@example.com');
      expect(first.authoredAt, DateTime.parse('2026-10-29T10:00:00+08:00'));
      expect(first.parents, ['parent1', 'parent2']);
      expect(first.isMerge, isTrue);
      expect(first.subject, 'feat: add history');
      expect(first.body.trim(), 'Body line 1\nBody line 2');

      final second = commits.last;
      expect(second.shortHash, 'def456a');
      expect(second.parents, isEmpty);
      expect(second.isMerge, isFalse);
      expect(second.body.trim(), isEmpty);
      expect(second.fullMessage, 'fix: typo');
    });

    test('ignores empty records', () {
      expect(GitStatusService.parseHistory('\u001e\n\u001e'), isEmpty);
    });
  });

  group('parseCommitFiles', () {
    test('parses statuses and renames', () {
      final files = GitStatusService.parseCommitFiles(_commitFilesOutput);

      expect(files, hasLength(4));
      expect(files[0].path, 'lib/a.dart');
      expect(files[0].state, GitFileState.modified);
      expect(files[1].state, GitFileState.added);
      expect(files[2].state, GitFileState.renamed);
      expect(files[2].path, 'new/name.ts');
      expect(files[2].originalPath, 'old/name.ts');
      expect(files[3].state, GitFileState.deleted);
    });
  });

  group('GitStatusService', () {
    test('reads status through the git command runner', () async {
      final runner = _FakeGitRunner(statusOutput: _statusOutput);
      final service = GitStatusService(runner: runner);

      final status = await service.read(r'C:\repo');

      expect(status, isNotNull);
      expect(status!.branch, 'feature/x');
      expect(status.changedCount, 6);
      expect(
        runner.calls.any((call) => call.contains('--show-toplevel')),
        isTrue,
      );
      expect(runner.calls.any((call) => call.contains('status')), isTrue);
    });

    test('returns null when git is not installed', () async {
      final runner = _FakeGitRunner(versionAvailable: false);
      final service = GitStatusService(runner: runner);

      expect(await service.isAvailable(), isFalse);
      expect(await service.read(r'C:\repo'), isNull);
      expect(runner.calls, hasLength(1));
    });

    test('returns null for directories that are not repositories', () async {
      final runner = _FakeGitRunner(isRepository: false);
      final service = GitStatusService(runner: runner);

      expect(await service.read(r'C:\repo'), isNull);
    });

    test('reads history and commit files through the git runner', () async {
      final runner = _FakeGitRunner(
        historyOutput: _historyOutput,
        commitFilesOutput: _commitFilesOutput,
      );
      final service = GitStatusService(runner: runner);

      final history = await service.readHistory(r'C:\repo');
      expect(history, isNotNull);
      expect(history!.commits, hasLength(2));
      expect(history.commits.first.subject, 'feat: add history');

      final files = await service.readCommitFiles(r'C:\repo', 'abc123def456');
      expect(files, hasLength(4));
      expect(files!.last.path, 'lib/old.dart');

      final rootCalls = runner.calls.where(
        (call) => call.contains('--show-toplevel'),
      );
      expect(rootCalls, hasLength(1));
    });

    test('returns empty history when the repository has no commits', () async {
      final runner = _FakeGitRunner(historySucceeded: false);
      final service = GitStatusService(runner: runner);

      final history = await service.readHistory(r'C:\repo');

      expect(history, isNotNull);
      expect(history!.commits, isEmpty);
    });

    test('returns null history when git is unavailable', () async {
      final runner = _FakeGitRunner(versionAvailable: false);
      final service = GitStatusService(runner: runner);

      expect(await service.readHistory(r'C:\repo'), isNull);
      expect(await service.readCommitFiles(r'C:\repo', 'abc123def456'), isNull);
    });

    test('reads working and commit diffs through the git runner', () async {
      final runner = _FakeGitRunner(diffOutput: _diffOutput);
      final service = GitStatusService(runner: runner);

      final working = await service.readWorkingDiff(
        r'C:\repo',
        r'C:\repo\lib\a.dart',
      );
      expect(working, contains('+new line'));
      expect(runner.calls.last, contains('lib/a.dart'));

      await service.readWorkingDiff(
        r'C:\repo',
        r'C:\repo\lib\a.dart',
        staged: true,
      );
      expect(runner.calls.last, contains('--cached'));

      final commitDiff = await service.readCommitDiff(
        r'C:\repo',
        'abc123def456',
        'lib/a.dart',
      );
      expect(commitDiff, contains('-old line'));
    }, skip: !Platform.isWindows);

    test('reads single file history with rename following', () async {
      final runner = _FakeGitRunner(historyOutput: _historyOutput);
      final service = GitStatusService(runner: runner);

      final history = await service.readFileHistory(
        r'C:\repo',
        r'C:\repo\lib\a.dart',
      );

      expect(history, isNotNull);
      expect(history!.commits, hasLength(2));
      expect(runner.calls.last, contains('--follow'));
      expect(runner.calls.last, contains('lib/a.dart'));
    }, skip: !Platform.isWindows);
  });

  group('GitStatusService remote', () {
    test('reads the origin remote url', () async {
      final runner = _FakeGitRunner(remoteUrl: 'https://example.com/repo.git');
      final service = GitStatusService(runner: runner);

      expect(
        await service.readRemoteUrl(r'C:\repo'),
        'https://example.com/repo.git',
      );
      expect(runner.calls.last, contains('get-url'));
      expect(runner.calls.last, contains('origin'));
    });

    test('returns null when origin is not configured', () async {
      final runner = _FakeGitRunner();
      final service = GitStatusService(runner: runner);

      expect(await service.readRemoteUrl(r'C:\repo'), isNull);
    });

    test('adds origin when it does not exist yet', () async {
      final runner = _FakeGitRunner();
      final service = GitStatusService(runner: runner);

      final result = await service.setRemoteUrl(
        r'C:\repo',
        ' https://example.com/repo.git ',
      );

      expect(result.succeeded, isTrue);
      expect(result.message, contains('已保存'));
      expect(runner.calls.last, contains('add'));
      expect(runner.calls.last, contains('origin'));
      expect(runner.calls.last, contains('https://example.com/repo.git'));
    });

    test('updates origin when it already exists', () async {
      final runner = _FakeGitRunner(remoteUrl: 'https://old.example.com/a.git');
      final service = GitStatusService(runner: runner);

      final result = await service.setRemoteUrl(
        r'C:\repo',
        'git@example.com:team/repo.git',
      );

      expect(result.succeeded, isTrue);
      expect(runner.calls.last, contains('set-url'));
      expect(runner.calls.last, contains('git@example.com:team/repo.git'));
    });

    test('rejects invalid remote urls', () async {
      final runner = _FakeGitRunner();
      final service = GitStatusService(runner: runner);

      expect(
        (await service.setRemoteUrl(r'C:\repo', '   ')).succeeded,
        isFalse,
      );
      expect(
        (await service.setRemoteUrl(
          r'C:\repo',
          '--upload-pack=evil',
        )).succeeded,
        isFalse,
      );
      expect(
        (await service.setRemoteUrl(
          r'C:\repo',
          'https://a.b/c\u0000d',
        )).succeeded,
        isFalse,
      );
      expect(runner.calls, hasLength(1));
    });

    test('fails when git is unavailable', () async {
      final runner = _FakeGitRunner(versionAvailable: false);
      final service = GitStatusService(runner: runner);

      expect(await service.readRemoteUrl(r'C:\repo'), isNull);
      expect(
        (await service.setRemoteUrl(
          r'C:\repo',
          'https://example.com/a.git',
        )).succeeded,
        isFalse,
      );
      expect((await service.push(r'C:\repo')).succeeded, isFalse);
    });
  });

  group('GitStatusService push', () {
    test('pushes the current branch when it has an upstream', () async {
      final runner = _FakeGitRunner(
        statusOutput: _statusOutput,
        remoteUrl: 'https://example.com/repo.git',
      );
      final service = GitStatusService(runner: runner);

      final result = await service.push(r'C:\repo');

      expect(result.succeeded, isTrue);
      expect(result.message, '已推送到 origin/feature/x。');
      expect(runner.calls.last, contains('push'));
      expect(runner.calls.last, contains('--progress'));
      expect(runner.calls.last, isNot(contains('--set-upstream')));
      expect(runner.lastEnvironment, {'GIT_TERMINAL_PROMPT': '0'});
      expect(runner.lastTimeout, const Duration(minutes: 2));
    });

    test('GitHub HTTPS 远程：令牌走 GIT_CONFIG_* 环境变量，不进命令行', () async {
      final runner = _FakeGitRunner(
        statusOutput: _statusOutput,
        remoteUrl: 'https://github.com/acme/tools.git',
      );
      final service = GitStatusService(
        runner: runner,
        githubTokenProvider: () async => 'ghs_tok',
      );

      final result = await service.push(r'C:\repo');

      expect(result.succeeded, isTrue);
      final env = runner.lastEnvironment!;
      expect(env['GIT_TERMINAL_PROMPT'], '0');
      expect(env['GIT_CONFIG_COUNT'], '1');
      expect(env['GIT_CONFIG_KEY_0'], 'http.https://github.com/.extraheader');
      final basic = base64Encode(utf8.encode('x-access-token:ghs_tok'));
      expect(env['GIT_CONFIG_VALUE_0'], 'Authorization: Basic $basic');
      // 令牌只在环境里：命令行与返回消息都不应出现。
      expect(runner.calls.last.join(' '), isNot(contains('ghs_tok')));
      expect(result.message, isNot(contains('ghs_tok')));
    });

    test('SSH 远程或没有令牌时不注入', () async {
      final ssh = _FakeGitRunner(
        statusOutput: _statusOutput,
        remoteUrl: 'git@github.com:acme/tools.git',
      );
      await GitStatusService(
        runner: ssh,
        githubTokenProvider: () async => 'ghs_tok',
      ).push(r'C:\repo');
      expect(ssh.lastEnvironment, {'GIT_TERMINAL_PROMPT': '0'});

      final noToken = _FakeGitRunner(
        statusOutput: _statusOutput,
        remoteUrl: 'https://github.com/acme/tools.git',
      );
      await GitStatusService(
        runner: noToken,
        githubTokenProvider: () async => null,
      ).push(r'C:\repo');
      expect(noToken.lastEnvironment, {'GIT_TERMINAL_PROMPT': '0'});
    });

    test('令牌推送认证失败时退回系统凭据重试', () async {
      final runner = _FakeGitRunner(
        statusOutput: _statusOutput,
        remoteUrl: 'https://github.com/acme/tools.git',
        pushSequence: const [false, true],
        pushStderr:
            'fatal: Authentication failed for '
            "'https://github.com/acme/tools.git/'",
      );
      final service = GitStatusService(
        runner: runner,
        githubTokenProvider: () async => 'ghs_tok',
      );

      final result = await service.push(r'C:\repo');

      expect(result.succeeded, isTrue);
      expect(runner.pushCount, 2);
      final pushEnvironments = <Map<String, String>?>[
        for (var index = 0; index < runner.calls.length; index++)
          if (runner.calls[index].contains('push')) runner.environments[index],
      ];
      expect(pushEnvironments, hasLength(2));
      expect(pushEnvironments.first?['GIT_CONFIG_COUNT'], '1');
      expect(pushEnvironments.last, {'GIT_TERMINAL_PROMPT': '0'});
    });

    test('reports push progress while git is running', () async {
      final runner = _FakeGitRunner(
        statusOutput: _statusOutput,
        remoteUrl: 'https://example.com/repo.git',
        pushProgress: [
          'Enumerating objects: 8, done.\r\n',
          'Counting objects: 100% (8/8), done.\r\n',
          'Writing objects:  40% (2/5), 1.00 KiB | 1.00 MiB/s\r',
          'Writing objects: 100% (5/5), 2.00 KiB | 1.00 MiB/s, done.\r\n',
          'To https://example.com/repo.git\r\n',
        ].join('\u0000'),
      );
      final service = GitStatusService(runner: runner);
      final progress = <GitPushProgress>[];

      await service.push(
        r'C:\repo',
        onProgress: (value) => progress.add(value),
      );

      expect(progress, isNotEmpty);
      expect(progress.map((item) => item.stage), contains('正在上传对象'));
      expect(
        progress.any((item) => item.stage == '正在上传对象' && item.percent == 0.4),
        isTrue,
      );
      expect(progress.last.stage, '推送完成');
      expect(progress.last.percent, 1);
    });

    test('sets the upstream when the branch has none', () async {
      final runner = _FakeGitRunner(
        statusOutput: _statusWithoutUpstream,
        remoteUrl: 'https://example.com/repo.git',
      );
      final service = GitStatusService(runner: runner);

      final result = await service.push(r'C:\repo');

      expect(result.succeeded, isTrue);
      expect(result.message, '已推送到 origin/feature/x。');
      expect(runner.calls.last, contains('--set-upstream'));
      expect(runner.calls.last, contains('origin'));
      expect(runner.calls.last, contains('feature/x'));
    });

    test('fails when no remote is configured', () async {
      final runner = _FakeGitRunner(statusOutput: _statusOutput);
      final service = GitStatusService(runner: runner);

      final result = await service.push(r'C:\repo');

      expect(result.succeeded, isFalse);
      expect(result.message, contains('尚未设置远程仓库'));
      expect(runner.calls.any((call) => call.contains('push')), isFalse);
    });

    test('fails in a detached head', () async {
      final runner = _FakeGitRunner(
        statusOutput: _detachedStatus,
        remoteUrl: 'https://example.com/repo.git',
      );
      final service = GitStatusService(runner: runner);

      final result = await service.push(r'C:\repo');

      expect(result.succeeded, isFalse);
      expect(result.message, contains('分离 HEAD'));
      expect(runner.calls.any((call) => call.contains('push')), isFalse);
    });

    test('fails when the branch has no commits', () async {
      final runner = _FakeGitRunner(
        statusOutput: _initialStatus,
        remoteUrl: 'https://example.com/repo.git',
      );
      final service = GitStatusService(runner: runner);

      final result = await service.push(r'C:\repo');

      expect(result.succeeded, isFalse);
      expect(result.message, contains('没有任何提交'));
    });

    test('maps authentication failures to a friendly message', () async {
      final runner = _FakeGitRunner(
        statusOutput: _statusOutput,
        remoteUrl: 'https://example.com/repo.git',
        pushSucceeds: false,
        pushStderr:
            'fatal: Authentication failed for '
            "'https://example.com/repo.git/'",
      );
      final service = GitStatusService(runner: runner);

      final result = await service.push(r'C:\repo');

      expect(result.succeeded, isFalse);
      expect(result.message, contains('认证未通过'));
    });

    test('maps rejected non-fast-forward pushes', () async {
      final runner = _FakeGitRunner(
        statusOutput: _statusOutput,
        remoteUrl: 'https://example.com/repo.git',
        pushSucceeds: false,
        pushStderr: '! [rejected]        main -> main (non-fast-forward)',
      );
      final service = GitStatusService(runner: runner);

      final result = await service.push(r'C:\repo');

      expect(result.succeeded, isFalse);
      expect(result.message, contains('先拉取合并'));
    });

    test('maps unreachable remotes', () async {
      final runner = _FakeGitRunner(
        statusOutput: _statusOutput,
        remoteUrl: 'https://example.com/repo.git',
        pushSucceeds: false,
        pushStderr:
            'fatal: unable to access: Could not resolve host: '
            'example.com',
      );
      final service = GitStatusService(runner: runner);

      final result = await service.push(r'C:\repo');

      expect(result.succeeded, isFalse);
      expect(result.message, contains('无法连接'));
    });
  });

  group('GitStatusService fetch', () {
    test('fetches origin without touching the working tree', () async {
      final runner = _FakeGitRunner(
        statusOutput: _statusOutput,
        remoteUrl: 'https://example.com/repo.git',
      );
      final service = GitStatusService(runner: runner);

      final result = await service.fetch(r'C:\repo');

      expect(result.succeeded, isTrue);
      expect(result.message, '已获取远端更新。');
      expect(runner.calls.last, contains('fetch'));
      expect(runner.calls.last, contains('origin'));
      // 只获取引用，绝不合并 / 拉取。
      expect(runner.calls.any((call) => call.contains('pull')), isFalse);
      expect(runner.lastEnvironment, {'GIT_TERMINAL_PROMPT': '0'});
      expect(runner.lastTimeout, const Duration(minutes: 2));
    });

    test('fails when the directory is not a git repository', () async {
      final runner = _FakeGitRunner(isRepository: false);
      final service = GitStatusService(runner: runner);

      final result = await service.fetch(r'C:\repo');

      expect(result.succeeded, isFalse);
      expect(result.message, contains('不是 Git 仓库'));
      expect(runner.calls.any((call) => call.contains('fetch')), isFalse);
    });

    test('fails when no remote is configured', () async {
      final runner = _FakeGitRunner();
      final service = GitStatusService(runner: runner);

      final result = await service.fetch(r'C:\repo');

      expect(result.succeeded, isFalse);
      expect(result.message, contains('尚未设置远程仓库'));
      expect(runner.calls.any((call) => call.contains('fetch')), isFalse);
    });

    test('maps authentication failures to a friendly message', () async {
      final runner = _FakeGitRunner(
        remoteUrl: 'https://example.com/repo.git',
        fetchSucceeds: false,
        fetchStderr:
            'fatal: could not read Username for '
            "'https://example.com': terminal prompts disabled",
      );
      final service = GitStatusService(runner: runner);

      final result = await service.fetch(r'C:\repo');

      expect(result.succeeded, isFalse);
      expect(result.message, startsWith('获取失败'));
      expect(result.message, contains('认证未通过'));
    });

    test('invalidates the cached status', () async {
      final runner = _FakeGitRunner(
        statusOutput: _statusOutput,
        remoteUrl: 'https://example.com/repo.git',
      );
      final service = GitStatusService(
        runner: runner,
        cacheTtl: const Duration(minutes: 5),
      );

      await service.read(r'C:\repo');
      final before = runner.calls
          .where((call) => call.contains('status'))
          .length;

      await service.fetch(r'C:\repo');
      await service.read(r'C:\repo');

      expect(
        runner.calls.where((call) => call.contains('status')).length,
        before + 1,
      );
    });
  });
}

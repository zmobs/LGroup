import 'dart:io';

import 'package:dobuilder_plugin_publish_core/dobuilder_plugin_publish_core.dart';
import 'package:test/test.dart';

import 'fakes.dart';

void main() {
  late Directory plugin;
  late FakeGit git;

  setUp(() {
    plugin = writeDemoPlugin();
    git = FakeGit();
    addTearDown(() => plugin.deleteSync(recursive: true));
  });

  test('push 新目录时初始化并推送', () async {
    git
      ..repository = false
      ..originUrl = null
      ..changes = true;

    final outcome = await pushPluginDirectory(
      directory: plugin,
      gitFactory: (_) => git,
      repo: 'acme/demo',
      message: '初始化演示插件',
    );
    expect(outcome.initialized, isTrue);
    expect(git.initialized, isTrue);
    expect(git.originUrl, 'https://github.com/acme/demo.git');
    expect(git.lastCommitMessage, '初始化演示插件');
    expect(git.pushedBranch, isTrue);
    expect(outcome.repo, 'acme/demo');
    expect(outcome.branch, 'main');
  });

  test('已有 origin 与 --repo 不一致时拒绝', () async {
    git
      ..repository = true
      ..originUrl = 'https://github.com/other/repo.git';

    await expectLater(
      pushPluginDirectory(
        directory: plugin,
        gitFactory: (_) => git,
        repo: 'acme/demo',
      ),
      throwsA(
        isA<PluginPublishException>().having(
          (error) => error.code,
          'code',
          'repo_mismatch',
        ),
      ),
    );
    expect(git.pushedBranch, isFalse);
  });

  test('没有 origin 也没有 --repo 时拒绝', () async {
    git
      ..repository = true
      ..originUrl = null;
    await expectLater(
      pushPluginDirectory(directory: plugin, gitFactory: (_) => git),
      throwsA(
        isA<PluginPublishException>().having(
          (error) => error.code,
          'code',
          'usage',
        ),
      ),
    );
  });

  test('没有改动时跳过提交但仍推送', () async {
    git
      ..repository = true
      ..originUrl = 'https://github.com/acme/demo.git'
      ..changes = false;
    final outcome = await pushPluginDirectory(
      directory: plugin,
      gitFactory: (_) => git,
    );
    expect(git.lastCommitMessage, isEmpty);
    expect(git.pushedBranch, isTrue);
    expect(outcome.commit, git.head);
  });
}

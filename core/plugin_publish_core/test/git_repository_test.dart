import 'dart:io';

import 'package:dobuilder_plugin_publish_core/dobuilder_plugin_publish_core.dart';
import 'package:test/test.dart';

import 'fakes.dart';

Future<bool> _gitAvailable() async {
  try {
    final result = await Process.run('git', <String>['--version']);
    return result.exitCode == 0;
  } on Object {
    return false;
  }
}

Future<void> _git(Directory directory, List<String> args) async {
  final result = await Process.run('git', <String>[
    '-C',
    directory.path,
    ...args,
  ]);
  if (result.exitCode != 0) {
    fail('git ${args.join(' ')} 失败：${result.stderr}');
  }
}

void main() {
  test('parseRepoFromRemote 支持 HTTPS / ssh / scp', () {
    expect(
      GitRepository.parseRepoFromRemote('https://github.com/acme/demo.git'),
      'acme/demo',
    );
    expect(
      GitRepository.parseRepoFromRemote('git@github.com:acme/demo.git'),
      'acme/demo',
    );
    expect(
      GitRepository.parseRepoFromRemote('ssh://git@github.com/acme/demo'),
      'acme/demo',
    );
    expect(GitRepository.parseRepoFromRemote('gitlab.com/acme/demo'), isNull);
    expect(GitRepository.parseRepoFromRemote(''), isNull);
  });

  test('读写本地仓库状态与 tag', () async {
    if (!await _gitAvailable()) {
      markTestSkipped('本机没有 git');
      return;
    }
    final directory = tempDir('git_repo');
    addTearDown(() => directory.deleteSync(recursive: true));
    await _git(directory, <String>['init']);
    await _git(directory, <String>['config', 'user.email', 'test@example.com']);
    await _git(directory, <String>['config', 'user.name', 'Test']);
    File('${directory.path}/manifest.json').writeAsStringSync('{}');
    await _git(directory, <String>['add', '.']);
    await _git(directory, <String>['commit', '-m', 'init']);
    await _git(directory, <String>[
      'remote',
      'add',
      'origin',
      'https://github.com/acme/demo.git',
    ]);

    final repo = GitRepository(directory);
    expect(await repo.isRepository(), isTrue);
    expect(await repo.isClean(), isTrue);
    expect((await repo.headSha()).length, 40);
    expect(await repo.remoteRepo(), 'acme/demo');
    expect(await repo.tagCommit('v1.0.0'), isNull);

    await repo.createAnnotatedTag('v1.0.0', message: 'demo 1.0.0');
    expect(await repo.tagCommit('v1.0.0'), await repo.headSha());

    File('${directory.path}/dirty.txt').writeAsStringSync('x');
    expect(await repo.isClean(), isFalse);
  });

  test('init / commit / push / clone 到本地 bare 仓库', () async {
    if (!await _gitAvailable()) {
      markTestSkipped('本机没有 git');
      return;
    }
    final root = tempDir('git_flow');
    addTearDown(() => root.deleteSync(recursive: true));
    final bare = Directory('${root.path}/origin.git');
    await _git(root, <String>['init', '--bare', bare.path]);

    final work = Directory('${root.path}/work');
    await work.create();
    final repo = GitRepository(work);
    expect(await repo.isRepository(), isFalse);
    await repo.init(branch: 'main');
    await _git(work, <String>['config', 'user.email', 'test@example.com']);
    await _git(work, <String>['config', 'user.name', 'Test']);
    File('${work.path}/manifest.json').writeAsStringSync('{}');
    await repo.addAll();
    expect(await repo.hasChanges(), isTrue);
    await repo.commit('init');
    expect(await repo.hasChanges(), isFalse);
    expect(await repo.currentBranch(), 'main');
    await repo.setRemote('origin', bare.path);
    await repo.pushBranch('main');
    await _git(root, <String>[
      '--git-dir',
      bare.path,
      'symbolic-ref',
      'HEAD',
      'refs/heads/main',
    ]);

    final clone = Directory('${root.path}/clone');
    await GitRepository.clone(bare.path, clone);
    expect(File('${clone.path}/manifest.json').existsSync(), isTrue);
  });
}

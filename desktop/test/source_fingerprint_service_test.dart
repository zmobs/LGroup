import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dobuilder_app_kit/services/git_status_service.dart';
import 'package:dobuilder_app_kit/services/source_fingerprint_service.dart';

/// 可配置的假 Git：只回放固定输出，避免测试依赖真实仓库。
class _FakeGitRunner implements GitProcessRunner {
  _FakeGitRunner({
    this.commit = 'commit1aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    this.tree = 'tree1bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    this.untracked = const <String>[],
  });

  final String commit;
  final String tree;
  final List<String> untracked;

  @override
  Future<GitProcessResult> run(
    List<String> arguments, {
    String? workingDirectory,
    Duration timeout = const Duration(seconds: 10),
    Map<String, String>? environment,
    void Function(String chunk)? onOutput,
  }) async {
    final command = arguments.isEmpty ? '' : arguments.first;
    return switch (command) {
      'rev-parse' => GitProcessResult(
        exitCode: 0,
        stdout: '$commit\n$tree\n',
        stderr: '',
      ),
      'status' => const GitProcessResult(exitCode: 0, stdout: '', stderr: ''),
      'diff' => const GitProcessResult(exitCode: 0, stdout: '', stderr: ''),
      'ls-files' => GitProcessResult(
        exitCode: 0,
        stdout: untracked.map((path) => '$path\u0000').join(),
        stderr: '',
      ),
      _ => const GitProcessResult(exitCode: 1, stdout: '', stderr: ''),
    };
  }
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('dobuilder_fingerprint_');
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('只改提交信息（tree 不变）不改变指纹', () async {
    final first = SourceFingerprintService(
      runner: _FakeGitRunner(
        commit: 'commit1111111111111111111111111111111111',
        tree: 'tree111111111111111111111111111111111111',
      ),
    );
    final second = SourceFingerprintService(
      runner: _FakeGitRunner(
        commit: 'commit2222222222222222222222222222222222',
        tree: 'tree111111111111111111111111111111111111',
      ),
    );

    final before = await first.read(root.path);
    final after = await second.read(root.path);
    expect(after.value, before.value);
    expect(after.headCommit, isNot(before.headCommit));
  });

  test('未跟踪文件内容变化会改变指纹', () async {
    final file = File(p.join(root.path, 'new_file.txt'));
    await file.writeAsString('version 1');
    final service = SourceFingerprintService(
      runner: _FakeGitRunner(untracked: ['new_file.txt']),
    );

    final before = await service.read(root.path);
    await file.writeAsString('version 2');
    final after = await service.read(root.path);

    expect(after.value, isNot(before.value));
  });

  test('产物目录被排除后，产物改动不再影响指纹', () async {
    final artifactDir = Directory(p.join(root.path, 'dist'));
    await artifactDir.create(recursive: true);
    final artifact = File(p.join(artifactDir.path, 'app.exe'));
    await artifact.writeAsString('build 1');
    final service = SourceFingerprintService(
      runner: _FakeGitRunner(untracked: ['dist/app.exe']),
    );

    final before = await service.read(
      root.path,
      excludePrefixes: [artifactDir.path],
    );
    await artifact.writeAsString('build 2（重新构建）');
    final after = await service.read(
      root.path,
      excludePrefixes: [artifactDir.path],
    );

    expect(after.value, before.value);
  });

  test('未排除时同一产物改动会改变指纹', () async {
    final artifactDir = Directory(p.join(root.path, 'dist'));
    await artifactDir.create(recursive: true);
    final artifact = File(p.join(artifactDir.path, 'app.exe'));
    await artifact.writeAsString('build 1');
    final service = SourceFingerprintService(
      runner: _FakeGitRunner(untracked: ['dist/app.exe']),
    );

    final before = await service.read(root.path);
    await artifact.writeAsString('build 2（重新构建）');
    final after = await service.read(root.path);

    expect(after.value, isNot(before.value));
  });
}

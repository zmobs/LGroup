import 'dart:io';

import 'package:dobuilder_app_kit/data/project_repository.dart';
import 'package:dobuilder_app_kit/models/project_capability.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempDirectory;
  late ProjectRepository repository;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp(
      'do_builder_projects_',
    );
    repository = ProjectRepository(
      Directory(p.join(tempDirectory.path, 'data')),
    );
  });

  tearDown(() async {
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  test('adds and deduplicates recent projects', () async {
    final first = Directory(p.join(tempDirectory.path, 'alpha'));
    final second = Directory(p.join(tempDirectory.path, 'beta'));
    await first.create();
    await second.create();

    await repository.touch(first.path);
    await repository.touch(second.path);
    var records = await repository.load();
    expect(records.map((record) => record.name), ['beta', 'alpha']);

    await repository.touch(first.path);
    records = await repository.load();
    expect(records, hasLength(2));
    expect(records.first.name, 'alpha');

    await repository.remove(first.path);
    records = await repository.load();
    expect(records.map((record) => record.name), ['beta']);
  });

  test('keeps the alias across reopen and clearing', () async {
    final project = Directory(p.join(tempDirectory.path, 'alpha'));
    await project.create();

    await repository.touch(project.path);
    var records = await repository.setAlias(project.path, '  别名  ');
    expect(records.first.alias, '别名');
    expect(records.first.displayName, '别名');

    // 别名会落盘，重新打开工程也不会丢。
    records = await repository.load();
    expect(records.first.alias, '别名');

    records = await repository.touch(project.path);
    expect(records.first.alias, '别名');

    // 清空别名后回落到目录名。
    records = await repository.setAlias(project.path, '  ');
    expect(records.first.alias, '');
    expect(records.first.displayName, 'alpha');
  });

  test('并发写回不同能力状态不会互相覆盖', () async {
    final project = Directory(p.join(tempDirectory.path, 'alpha'));
    await project.create();
    await repository.touch(project.path);

    await Future.wait([
      repository.updateCapabilityState(
        project.path,
        'build.debug',
        const CapabilityState(fingerprint: 'fp-debug', completedAt: 1),
      ),
      repository.updateCapabilityState(
        project.path,
        'build.release',
        const CapabilityState(fingerprint: 'fp-release', completedAt: 2),
      ),
    ]);

    final records = await repository.load();
    expect(
      records.single.capabilityStates['build.debug']?.fingerprint,
      'fp-debug',
    );
    expect(
      records.single.capabilityStates['build.release']?.fingerprint,
      'fp-release',
    );
  });

  test('绑定账号工程时沿用别名与分组，并保留能力状态', () async {
    final project = Directory(p.join(tempDirectory.path, 'alpha'));
    await project.create();
    await repository.touch(project.path);
    await repository.updateCapabilityState(
      project.path,
      'build.debug',
      const CapabilityState(fingerprint: 'fp-debug', completedAt: 1),
    );

    final records = await repository.bind(
      path: project.path,
      name: '账号里的名字',
      group: 'Story',
      alias: '别名',
    );

    expect(records.single.path, p.normalize(p.absolute(project.path)));
    expect(records.single.name, '账号里的名字');
    expect(records.single.group, 'Story');
    expect(records.single.alias, '别名');
    expect(records.single.displayName, '别名');
    // 重新绑定不该丢掉构建基线。
    expect(
      records.single.capabilityStates['build.debug']?.fingerprint,
      'fp-debug',
    );

    // 名称为空时回退到目录名，分组可为空（未分组）。
    final again = await repository.bind(path: project.path, name: '  ');
    expect(again.single.name, 'alpha');
    expect(again.single.group, '');
  });
}

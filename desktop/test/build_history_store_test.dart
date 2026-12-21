import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:dobuilder_app_kit/data/build_history_store.dart';
import 'package:dobuilder_app_kit/models/build_record.dart';

BuildRecord _record({
  required int finishedAt,
  String capabilityId = 'build.debug',
  String projectPath = 'D:/p/demo',
  List<BuildArtifact> artifacts = const <BuildArtifact>[],
}) {
  return BuildRecord(
    projectPath: projectPath,
    capabilityId: capabilityId,
    finishedAt: finishedAt,
    fingerprint: 'fp-$finishedAt',
    fingerprintVersion: 2,
    buildSignature: 'sig',
    commit: 'abc1234',
    tree: 'tree1234',
    dirty: true,
    artifacts: artifacts,
  );
}

void main() {
  late Directory dataDirectory;
  late BuildHistoryStore store;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('dobuilder_build_');
    store = BuildHistoryStore(dataDirectory);
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  test('追加后按完成时间从新到旧读取', () async {
    await store.append(_record(finishedAt: 1));
    await store.append(_record(finishedAt: 3));
    await store.append(_record(finishedAt: 2));

    final records = await store.load();
    expect(records.map((record) => record.finishedAt), [3, 2, 1]);
  });

  test('latest 只返回有产物的最近记录', () async {
    await store.append(_record(finishedAt: 1));
    await store.append(
      _record(
        finishedAt: 2,
        artifacts: const [BuildArtifact(path: 'D:/p/demo/dist/app.exe')],
      ),
    );

    final latest = await store.latest('D:/p/demo', 'build.debug');
    expect(latest?.finishedAt, 2);
    expect(latest?.artifacts.single.path, 'D:/p/demo/dist/app.exe');
  });

  test('每个工程每个环境按保留条数裁剪', () async {
    final limited = BuildHistoryStore(dataDirectory, maxPerCapability: 2);
    for (var index = 1; index <= 4; index++) {
      await limited.append(_record(finishedAt: index));
    }
    await limited.append(_record(finishedAt: 9, capabilityId: 'build.release'));

    final debug = await limited.history('D:/p/demo', 'build.debug');
    expect(debug.map((record) => record.finishedAt), [4, 3]);
    expect(
      debug.every((record) => record.capabilityId == 'build.debug'),
      isTrue,
    );
    final release = await limited.history('D:/p/demo', 'build.release');
    expect(release.single.finishedAt, 9);
  });

  test('清单损坏时按空历史处理', () async {
    await File(store.file.path).writeAsString('{not json');
    expect(await store.load(), isEmpty);
  });
}

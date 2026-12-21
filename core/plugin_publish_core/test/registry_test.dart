import 'dart:io';

import 'package:dobuilder_plugin_publish_core/dobuilder_plugin_publish_core.dart';
import 'package:test/test.dart';

import 'fakes.dart';

void main() {
  test('upsert / load / remove 往返', () async {
    final directory = tempDir('registry');
    addTearDown(() => directory.deleteSync(recursive: true));
    final registry = PluginRepoRegistry(
      File('${directory.path}/plugin_repos.json'),
    );
    expect(await registry.load(), isEmpty);

    await registry.upsert(
      const PluginRepoRecord(
        id: 'com.example.demo',
        repo: 'acme/demo',
        name: '演示插件',
        latestTag: 'v1.0.0',
        marketStatus: 'released',
      ),
    );
    final loaded = await registry.find('com.example.demo');
    expect(loaded?.repo, 'acme/demo');
    expect(loaded?.latestTag, 'v1.0.0');
    expect(loaded?.updatedAt, isNotEmpty);

    await registry.upsert(
      loaded!.copyWith(marketVersion: '1.0.0', marketStatus: 'published'),
    );
    final updated = await registry.find('com.example.demo');
    expect(updated?.marketVersion, '1.0.0');
    expect(updated?.marketStatus, 'published');
    expect(updated?.name, '演示插件');

    await registry.remove('com.example.demo');
    expect(await registry.load(), isEmpty);
  });

  test('没有 GitHub 仓库也能保存本地发布台账', () async {
    final directory = tempDir('registry_local');
    addTearDown(() => directory.deleteSync(recursive: true));
    final registry = PluginRepoRegistry(
      File('${directory.path}/plugin_repos.json'),
    );
    await registry.upsert(
      const PluginRepoRecord(
        id: 'com.example.demo',
        name: '演示插件',
        latestTag: 'local',
        marketVersion: '1.0.0',
        marketStatus: 'published',
      ),
    );
    final loaded = await registry.find('com.example.demo');
    expect(loaded, isNotNull);
    expect(loaded!.repo, isEmpty);
    expect(loaded.marketVersion, '1.0.0');
  });

  test('文件损坏时报错，不静默清空', () async {
    final directory = tempDir('registry_bad');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/plugin_repos.json')
      ..writeAsStringSync('{not json');
    final registry = PluginRepoRegistry(file);
    await expectLater(
      registry.load(),
      throwsA(
        isA<PluginPublishException>().having(
          (error) => error.code,
          'code',
          'registry_corrupt',
        ),
      ),
    );
  });
}

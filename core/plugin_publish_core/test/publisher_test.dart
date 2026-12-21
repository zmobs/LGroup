import 'dart:io';

import 'package:dobuilder_plugin_publish_core/dobuilder_plugin_publish_core.dart';
import 'package:test/test.dart';

import 'fakes.dart';

void main() {
  late Directory data;
  late Directory pluginDir;
  late FakeGitHub github;
  late FakeMarket market;
  late FakeGit git;
  late PluginRepoRegistry registry;
  late PluginPublisher publisher;

  setUp(() {
    data = tempDir('publisher_data');
    pluginDir = writeDemoPlugin();
    github = FakeGitHub();
    github.release = demoRelease();
    github.assets.addAll(releaseAssetBytes(github.release!));
    github.runs = <WorkflowRunInfo>[
      const WorkflowRunInfo(
        id: 7,
        name: 'release-plugin',
        status: 'completed',
        conclusion: 'success',
        headBranch: 'com.example.demo-v1.0.0',
        headSha: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        htmlUrl: 'https://github.com/acme/demo/actions/runs/7',
      ),
    ];
    market = FakeMarket();
    git = FakeGit();
    registry = PluginRepoRegistry(File('${data.path}/plugin_repos.json'));
    publisher = PluginPublisher(
      github: github,
      market: market,
      registry: registry,
      config: testConfig(data),
      gitFactory: (_) => git,
      sleeper: (_) async {},
    );
    addTearDown(() {
      data.deleteSync(recursive: true);
      pluginDir.deleteSync(recursive: true);
    });
  });

  test('release：建 tag → 等 run → 校验 Release → 写台账', () async {
    final outcome = await publisher.release(
      directory: pluginDir.path,
      version: '1.0.0',
    );
    expect(outcome.tag, 'com.example.demo-v1.0.0');
    expect(outcome.repo, 'acme/demo');
    expect(outcome.verification.ok, isTrue);
    expect(outcome.run?.id, 7);
    expect(git.createdTag, isTrue);
    expect(git.pushed, isTrue);
    expect(github.runFetches, 1);

    final record = await registry.find('com.example.demo');
    expect(record?.latestTag, 'com.example.demo-v1.0.0');
    expect(record?.marketStatus, 'released');
  });

  test('release：tag 指向别的提交时拒绝', () async {
    git.tags['com.example.demo-v1.0.0'] = 'other';
    await expectLater(
      publisher.release(directory: pluginDir.path, version: '1.0.0'),
      throwsA(
        isA<PluginPublishException>().having(
          (error) => error.code,
          'code',
          'tag_conflict',
        ),
      ),
    );
    expect(await registry.find('com.example.demo'), isNull);
  });

  test('release：工作区脏时拒绝', () async {
    git.clean = false;
    await expectLater(
      publisher.release(directory: pluginDir.path, version: '1.0.0'),
      throwsA(
        isA<PluginPublishException>().having(
          (error) => error.code,
          'code',
          'dirty_tree',
        ),
      ),
    );
  });

  test('release：Release 资产不合格时不上账', () async {
    github.release = demoRelease(includeSidecars: false);
    github.assets
      ..clear()
      ..addAll(releaseAssetBytes(github.release!));
    await expectLater(
      publisher.release(directory: pluginDir.path, version: '1.0.0'),
      throwsA(
        isA<PluginPublishException>().having(
          (error) => error.code,
          'code',
          'release_invalid',
        ),
      ),
    );
    expect(await registry.find('com.example.demo'), isNull);
  });

  test('publish：register → sync → publish → 写台账', () async {
    await registry.upsert(
      const PluginRepoRecord(
        id: 'com.example.demo',
        repo: 'acme/demo',
        name: '演示插件',
      ),
    );
    market.resolveResult = MarketResolveInfo(
      pluginId: 'com.example.demo',
      version: '1.0.0',
      artifact: MarketArtifactInfo(
        platform: 'windows',
        arch: 'x64',
        sha256: 'a' * 64,
        size: 16,
      ),
    );
    final outcome = await publisher.publish(
      pluginId: 'com.example.demo',
      version: '1.0.0',
    );
    expect(outcome.registered, isTrue);
    expect(outcome.sync.artifacts, isNotEmpty);
    expect(
      market.calls,
      contains('sync:com.example.demo:com.example.demo-v1.0.0'),
    );
    expect(market.calls, contains('publish:com.example.demo:1.0.0'));
    final record = await registry.find('com.example.demo');
    expect(record?.marketVersion, '1.0.0');
    expect(record?.marketStatus, 'published');
  });

  test('publish：没有仓库但有本地目录时走本地直传，不碰 GitHub', () async {
    final outcome = await publisher.publish(
      pluginId: 'com.example.demo',
      version: '1.0.0',
      directory: pluginDir.path,
    );
    expect(outcome.tag, 'local');
    expect(outcome.repo, isEmpty);
    expect(market.calls, contains('putVersion:com.example.demo:1.0.0'));
    expect(
      market.calls,
      contains('putArtifact:com.example.demo:1.0.0:universal'),
    );
    expect(market.calls, contains('publish:com.example.demo:1.0.0'));
    final record = await registry.find('com.example.demo');
    expect(record?.latestTag, 'local');
    expect(record?.marketVersion, '1.0.0');
  });

  test('publish：既没有仓库也没有目录时报参数错误', () async {
    await expectLater(
      publisher.publish(pluginId: 'com.example.demo', version: '1.0.0'),
      throwsA(
        isA<PluginPublishException>().having(
          (error) => error.code,
          'code',
          'usage',
        ),
      ),
    );
  });

  test('release：tag 带插件 id，同一仓库可放多个插件', () async {
    final other = writeDemoPlugin(id: 'com.example.other', name: '另一个插件');
    addTearDown(() => other.deleteSync(recursive: true));
    final first = await publisher.release(
      directory: pluginDir.path,
      version: '1.0.0',
    );
    github.release = demoRelease(id: 'com.example.other');
    github.assets
      ..clear()
      ..addAll(
        releaseAssetBytes(
          github.release!,
          manifest: demoManifest(id: 'com.example.other'),
        ),
      );
    final second = await publisher.release(
      directory: other.path,
      version: '1.0.0',
    );
    expect(first.tag, 'com.example.demo-v1.0.0');
    expect(second.tag, 'com.example.other-v1.0.0');
    expect(first.tag, isNot(second.tag));
  });

  test('shipLocal：本地打包 universal zip、直传市场并写台账', () async {
    final outcome = await publisher.shipLocal(
      directory: pluginDir.path,
      version: '1.0.0',
    );
    expect(outcome.pluginId, 'com.example.demo');
    expect(outcome.target, 'universal');
    expect(outcome.fileName, 'com.example.demo-1.0.0-universal.zip');
    expect(outcome.sha256, hasLength(64));
    expect(outcome.size, greaterThan(0));
    expect(market.calls, contains('register:com.example.demo:'));
    expect(market.calls, contains('putVersion:com.example.demo:1.0.0'));
    expect(
      market.calls,
      contains('putArtifact:com.example.demo:1.0.0:universal'),
    );
    expect(market.calls, contains('publish:com.example.demo:1.0.0'));
    final record = await registry.find('com.example.demo');
    expect(record?.repo, isEmpty);
    expect(record?.marketVersion, '1.0.0');
    expect(record?.marketStatus, 'published');
    expect(record?.latestTag, 'local');
  });

  test('ship：release + publish 一条龙', () async {
    final outcome = await publisher.ship(
      directory: pluginDir.path,
      version: '1.0.0',
    );
    expect(outcome.release.verification.ok, isTrue);
    expect(outcome.publish.sync.version, '1.0.0');
    expect(market.calls, contains('publish:com.example.demo:1.0.0'));
  });

  test('status：合并台账、Release、市场与本机安装态', () async {
    await registry.upsert(
      const PluginRepoRecord(
        id: 'com.example.demo',
        repo: 'acme/demo',
        latestTag: 'com.example.demo-v1.0.0',
        marketStatus: 'released',
      ),
    );
    market.detailResult = MarketPluginDetail(
      id: 'com.example.demo',
      name: '演示插件',
      repo: 'acme/demo',
      version: '1.0.0',
      hostApiVersion: 1,
      uiSchemaVersion: 1,
      publishedAt: 1,
      artifacts: <MarketArtifactInfo>[
        MarketArtifactInfo(
          platform: 'windows',
          arch: 'x64',
          sha256: 'a' * 64,
          size: 16,
        ),
      ],
    );
    Directory('${data.path}/plugins').createSync(recursive: true);
    File('${data.path}/plugins/installed.json').writeAsStringSync(
      '{"plugins":{"com.example.demo":{"version":"1.0.0","enabled":true}}}',
    );

    final statuses = await publisher.status(pluginId: 'com.example.demo');
    expect(statuses, hasLength(1));
    final status = statuses.single;
    expect(status.releaseAssets, greaterThan(0));
    expect(status.marketVersion, '1.0.0');
    expect(status.marketStatus, 'published');
    expect(status.localInstalledVersion, '1.0.0');
    expect(status.localEnabled, isTrue);
  });

  test('status：台账里没有时报 not_found', () async {
    await expectLater(
      publisher.status(pluginId: 'com.example.missing'),
      throwsA(
        isA<PluginPublishException>().having(
          (error) => error.code,
          'code',
          'not_found',
        ),
      ),
    );
  });
}

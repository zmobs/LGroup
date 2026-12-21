import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_plugin_publish_core/dobuilder_plugin_publish_core.dart';
import 'package:test/test.dart';

import 'fakes.dart';

void main() {
  late Directory data;
  late FakeGitHub github;
  late FakeMarket market;
  late FakeGit git;
  late PublishConfig config;

  setUp(() {
    data = tempDir('cli_data');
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
    config = testConfig(data);
    addTearDown(() => data.deleteSync(recursive: true));
  });

  Future<(int, String, String)> run(
    List<String> argv, {
    StringSink? out,
  }) async {
    final stdoutBuffer = out ?? StringBuffer();
    final stderrBuffer = StringBuffer();
    final code = await runPluginPublishCli(
      argv,
      out: stdoutBuffer,
      err: stderrBuffer,
      config: config,
      github: github,
      market: market,
      gitFactory: (_) => git,
      sleeper: (_) async {},
    );
    return (code, '$stdoutBuffer', '$stderrBuffer');
  }

  test('validate 输出 JSON 信封', () async {
    final plugin = writeDemoPlugin();
    addTearDown(() => plugin.deleteSync(recursive: true));
    final (code, out, err) = await run(<String>[
      'validate',
      plugin.path,
      '--json',
    ]);
    expect(code, exitOk, reason: err);
    final decoded = jsonDecode(out) as Map<String, Object?>;
    expect(decoded['ok'], isTrue);
    final data = decoded['data'] as Map<String, Object?>;
    final pluginMap = data['plugin'] as Map<String, Object?>;
    expect(pluginMap['id'], 'com.example.demo');
  });

  test('release 一条命令写台账', () async {
    final plugin = writeDemoPlugin();
    addTearDown(() => plugin.deleteSync(recursive: true));
    final (code, out, err) = await run(<String>[
      'release',
      plugin.path,
      '--version',
      '1.0.0',
      '--json',
    ]);
    expect(code, exitOk, reason: err);
    final decoded = jsonDecode(out) as Map<String, Object?>;
    expect(decoded['ok'], isTrue);
    final registry = PluginRepoRegistry(config.registryFile);
    expect(
      (await registry.find('com.example.demo'))?.latestTag,
      'com.example.demo-v1.0.0',
    );
  });

  test('pack 本地生成 universal zip 与纯 SHA256 旁路', () async {
    final plugin = writeDemoPlugin();
    final out = Directory('${data.path}/pack-out');
    addTearDown(() => plugin.deleteSync(recursive: true));
    final (code, outText, err) = await run(<String>[
      'pack',
      plugin.path,
      '--version',
      '1.0.0',
      '--out',
      out.path,
      '--json',
    ]);
    expect(code, exitOk, reason: err);
    final decoded = jsonDecode(outText) as Map<String, Object?>;
    final payload = decoded['data'] as Map<String, Object?>;
    final zip = File(payload['zip'] as String);
    final sha = File(payload['sha256File'] as String);
    expect(zip.existsSync(), isTrue);
    expect(zip.path, endsWith('com.example.demo-1.0.0-universal.zip'));
    expect(sha.readAsStringSync().trim(), payload['sha256']);
    expect(zipFileNames(zip.readAsBytesSync()), contains('manifest.json'));
  });

  test('ship 默认本地直传，不需要 GitHub 仓库', () async {
    final plugin = writeDemoPlugin();
    addTearDown(() => plugin.deleteSync(recursive: true));
    final (code, outText, err) = await run(<String>[
      'ship',
      plugin.path,
      '--version',
      '1.0.0',
      '--json',
    ]);
    expect(code, exitOk, reason: err);
    final decoded = jsonDecode(outText) as Map<String, Object?>;
    final payload = decoded['data'] as Map<String, Object?>;
    expect(payload['mode'], 'local');
    expect(payload['target'], 'universal');
    expect(market.calls, contains('publish:com.example.demo:1.0.0'));
    expect(market.calls, isNot(contains(startsWith('sync:'))));
  });

  test('repo create 用模板并写台账', () async {
    final (code, out, err) = await run(<String>[
      'repo',
      'create',
      'com.example.demo',
      '--owner',
      'acme',
      '--template',
      'acme/dobuilder-plugin-template',
      '--json',
    ]);
    expect(code, exitOk, reason: err);
    expect(github.createdTemplate, 'acme/dobuilder-plugin-template');
    final decoded = jsonDecode(out) as Map<String, Object?>;
    final data = decoded['data'] as Map<String, Object?>;
    expect(data['repo'], 'acme/demo');
    final registry = PluginRepoRegistry(config.registryFile);
    expect((await registry.find('com.example.demo'))?.repo, 'acme/demo');
  });

  test('status 合并台账与市场', () async {
    final registry = PluginRepoRegistry(config.registryFile);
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
      artifacts: <MarketArtifactInfo>[],
    );
    final (code, out, err) = await run(<String>['status', '--json']);
    expect(code, exitOk, reason: err);
    final decoded = jsonDecode(out) as Map<String, Object?>;
    final data = decoded['data'] as Map<String, Object?>;
    final plugins = data['plugins'] as List<Object?>;
    final first = plugins.single as Map<String, Object?>;
    expect(first['marketVersion'], '1.0.0');
  });

  test('init 用本地模板生成新插件目录', () async {
    final template = writeDemoPlugin(name: '模板插件');
    final target = '${data.path}/plugins/com.example.demo';
    addTearDown(() => template.deleteSync(recursive: true));

    final (code, out, err) = await run(<String>[
      'init',
      'com.example.demo',
      '--dir',
      target,
      '--from',
      template.path,
      '--name',
      '演示插件',
      '--json',
    ]);
    expect(code, exitOk, reason: err);
    final decoded = jsonDecode(out) as Map<String, Object?>;
    expect(decoded['ok'], isTrue);
    final map = jsonDecode(
      File('$target/manifest.json').readAsStringSync(),
    ) as Map<String, Object?>;
    expect(map['id'], 'com.example.demo');
    expect(map['name'], '演示插件');
  });

  test('push 走注入的 git 实现', () async {
    final plugin = writeDemoPlugin();
    addTearDown(() => plugin.deleteSync(recursive: true));
    git
      ..repository = false
      ..originUrl = null
      ..changes = true;

    final (code, out, err) = await run(<String>[
      'push',
      plugin.path,
      '--repo',
      'acme/demo',
      '--json',
    ]);
    expect(code, exitOk, reason: err);
    expect(git.pushedBranch, isTrue);
    final decoded = jsonDecode(out) as Map<String, Object?>;
    final map = decoded['data'] as Map<String, Object?>;
    expect(map['repo'], 'acme/demo');
  });

  test('未知命令返回 2 与 JSON 错误', () async {
    final (code, out, err) = await run(<String>['nope', '--json']);
    expect(code, exitUsage);
    final decoded = jsonDecode(out) as Map<String, Object?>;
    expect(decoded['ok'], isFalse);
    expect(decoded['code'], 'usage');
    expect(err, isEmpty);
  });

  test('help 返回 0', () async {
    final (code, out, _) = await run(<String>['help']);
    expect(code, exitOk);
    expect(out, contains('pluginctl'));
  });
}

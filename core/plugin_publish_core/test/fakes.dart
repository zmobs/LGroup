import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_plugin_publish_core/dobuilder_plugin_publish_core.dart';

/// 测试用的临时目录；调用方负责在 tearDown 里删除。
Directory tempDir(String name) {
  return Directory.systemTemp.createTempSync('dobuilder_${name}_');
}

Map<String, Object?> demoManifest({
  String id = 'com.example.demo',
  String name = '演示插件',
  String version = '1.0.0',
  List<String> uses = const <String>[],
}) {
  return <String, Object?>{
    'schemaVersion': 1,
    'apiVersion': 1,
    'id': id,
    'name': name,
    'version': version,
    'description': '演示插件',
    'minAppVersion': '1.0.0',
    'ui': 'ui.json',
    'uses': uses,
  };
}

Map<String, Object?> demoUi({String text = '来自测试'}) {
  return <String, Object?>{
    'schemaVersion': 1,
    'title': '演示',
    'root': <String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': text},
      ],
    },
  };
}

/// 写一个通过 `plugin_core` 校验的本地插件目录。
Directory writeDemoPlugin({
  String id = 'com.example.demo',
  String name = '演示插件',
  String version = '1.0.0',
  List<String> uses = const <String>[],
  Map<String, Object?>? ui,
}) {
  final directory = tempDir('plugin');
  File('${directory.path}/manifest.json').writeAsStringSync(
    jsonEncode(demoManifest(id: id, name: name, version: version, uses: uses)),
  );
  File('${directory.path}/ui.json')
      .writeAsStringSync(jsonEncode(ui ?? demoUi()));
  return directory;
}

/// 造一个满足市场契约的 Release；zip 内容只需占位字节。
GitHubReleaseInfo demoRelease({
  String id = 'com.example.demo',
  String version = '1.0.0',
  String tag = 'v1.0.0',
  Map<String, Object?>? manifest,
  Map<String, Object?>? ui,
  List<String> targets = const <String>['windows-x64'],
  Map<String, String> digests = const <String, String>{},
  bool includeManifest = true,
  bool includeUi = true,
  bool includeSidecars = true,
}) {
  final assets = <ReleaseAssetInfo>[];
  if (includeManifest) {
    assets.add(
      _asset(
        'manifest.json',
        jsonEncode(manifest ?? demoManifest(id: id, version: version)),
      ),
    );
  }
  if (includeUi) {
    assets.add(_asset('ui.json', jsonEncode(ui ?? demoUi())));
  }
  for (final target in targets) {
    final name = '$id-$version-$target.zip';
    assets.add(_asset(name, 'zip-$target', size: 16));
    if (includeSidecars) {
      final digest = digests[target] ?? 'a' * 64;
      assets.add(_asset('$name.sha256', digest));
    }
  }
  return GitHubReleaseInfo(
    tagName: tag,
    htmlUrl: 'https://github.com/acme/demo/releases/tag/$tag',
    assets: assets,
  );
}

ReleaseAssetInfo _asset(String name, String body, {int? size}) {
  return ReleaseAssetInfo(
    name: name,
    size: size ?? body.length,
    apiUrl: 'https://api.github.com/assets/$name',
    browserUrl: 'https://github.com/acme/demo/releases/download/$name',
  );
}

/// Release 资产的内存实现：测试里把 `downloadAsset` 指向它就够了。
Map<String, List<int>> releaseAssetBytes(
  GitHubReleaseInfo release, {
  bool mutateZip = false,
  Map<String, Object?>? manifest,
  Map<String, Object?>? ui,
}) {
  final result = <String, List<int>>{};
  for (final asset in release.assets) {
    if (asset.name == 'manifest.json') {
      result[asset.name] = utf8.encode(jsonEncode(manifest ?? demoManifest()));
    } else if (asset.name == 'ui.json' || asset.name == 'UI.json') {
      result[asset.name] = utf8.encode(jsonEncode(ui ?? demoUi()));
    } else if (asset.name.endsWith('.zip')) {
      result[asset.name] = utf8.encode(
        mutateZip ? 'tampered-${asset.name}' : 'zip-${asset.name}',
      );
    } else if (asset.name.endsWith('.sha256')) {
      result[asset.name] = utf8.encode('a' * 64);
    } else {
      result[asset.name] = utf8.encode('{}');
    }
  }
  return result;
}

class FakeGit implements GitApi {
  FakeGit({this.repo = 'acme/demo'});

  final String repo;
  bool repository = true;
  bool clean = true;
  String head = 'a' * 40;
  String? remote = 'acme/demo';
  final Map<String, String> tags = <String, String>{};
  bool pushed = false;
  bool createdTag = false;
  bool failPush = false;
  String? originUrl = 'https://github.com/acme/demo.git';
  bool initialized = false;
  bool changes = true;
  String branch = 'main';
  bool pushedBranch = false;
  String lastCommitMessage = '';

  @override
  Future<bool> isRepository() async => repository;

  @override
  Future<bool> isClean() async => clean;

  @override
  Future<String> headSha() async => head;

  @override
  Future<String?> remoteUrl({String remote = 'origin'}) async => originUrl;

  @override
  Future<String?> remoteRepo() async => remote;

  @override
  Future<String?> tagCommit(String tag) async => tags[tag];

  @override
  Future<void> createAnnotatedTag(String tag, {required String message}) async {
    createdTag = true;
    tags[tag] = head;
  }

  @override
  Future<void> pushTag(String tag, {String remote = 'origin'}) async {
    if (failPush) {
      throw const GitException('推送失败：凭据不可用');
    }
    pushed = true;
  }

  @override
  Future<void> init({String branch = 'main'}) async {
    initialized = true;
    repository = true;
    this.branch = branch;
  }

  @override
  Future<void> addAll() async {}

  @override
  Future<bool> hasChanges() async => changes;

  @override
  Future<void> commit(String message) async {
    lastCommitMessage = message;
    changes = false;
    head = 'b' * 40;
  }

  @override
  Future<void> setRemote(String name, String url) async {
    originUrl = url;
  }

  @override
  Future<String> currentBranch() async => branch;

  @override
  Future<void> pushBranch(
    String branch, {
    String remote = 'origin',
    bool setUpstream = true,
  }) async {
    pushedBranch = true;
    pushed = true;
    this.branch = branch;
  }
}

class FakeGitHub implements GitHubApi {
  GitHubRepoInfo? repoInfo = const GitHubRepoInfo(
    fullName: 'acme/demo',
    htmlUrl: 'https://github.com/acme/demo',
    defaultBranch: 'main',
    private: true,
  );
  GitHubReleaseInfo? release;
  List<WorkflowRunInfo> runs = <WorkflowRunInfo>[];
  final Map<String, List<int>> assets = <String, List<int>>{};
  int runFetches = 0;
  String createdTemplate = '';

  @override
  Future<GitHubRepoInfo?> getRepo(String repo) async => repoInfo;

  @override
  Future<GitHubRepoInfo> createFromTemplate({
    required String owner,
    required String name,
    required String templateRepo,
    bool privateRepo = true,
    String description = '',
  }) async {
    createdTemplate = templateRepo;
    return repoInfo ??
        GitHubRepoInfo(
          fullName: '$owner/$name',
          htmlUrl: 'https://github.com/$owner/$name',
          defaultBranch: 'main',
          private: privateRepo,
        );
  }

  @override
  Future<List<WorkflowRunInfo>> listRunsForTag(
    String repo,
    String tag, {
    String? headSha,
    int perPage = 50,
  }) async => runs;

  @override
  Future<WorkflowRunInfo> getRun(String repo, int runId) async {
    runFetches++;
    for (final run in runs) {
      if (run.id == runId) {
        return run;
      }
    }
    throw GitHubException('run $runId 不存在');
  }

  @override
  Future<GitHubReleaseInfo?> getReleaseByTag(String repo, String tag) async =>
      release;

  @override
  Future<List<int>> downloadAsset(
    ReleaseAssetInfo asset, {
    int maxBytes = 2 * 1024 * 1024,
  }) async {
    final bytes = assets[asset.name];
    if (bytes == null) {
      throw GitHubException('资产 ${asset.name} 不存在');
    }
    return bytes;
  }

  @override
  Future<String> currentUserLogin() async => 'tester';
}

class FakeMarket implements MarketApi {
  bool registerReturns = true;
  MarketSyncInfo? syncResult;
  MarketPluginDetail? detailResult;
  MarketResolveInfo? resolveResult;
  final List<String> calls = <String>[];

  @override
  Future<List<MarketPluginSummary>> list({
    String query = '',
    int limit = 50,
  }) async => const <MarketPluginSummary>[];

  @override
  Future<MarketPluginDetail?> detail(String id) async => detailResult;

  @override
  Future<MarketResolveInfo?> resolve(
    String id, {
    required String platform,
    required String arch,
  }) async => resolveResult;

  @override
  Future<bool> register({
    required String id,
    required String name,
    required String description,
    required String repo,
  }) async {
    calls.add('register:$id:$repo');
    return registerReturns;
  }

  @override
  Future<MarketSyncInfo> sync({
    required String id,
    required String tag,
    String? runId,
  }) async {
    calls.add('sync:$id:$tag');
    return syncResult ??
        MarketSyncInfo(
          pluginId: id,
          version:
              (RegExp(r'(\d+\.\d+\.\d+)$').firstMatch(tag)?.group(0) ??
              tag.replaceFirst('v', '')),
          tag: tag,
          status: 'draft',
          artifacts: <MarketArtifactInfo>[
            MarketArtifactInfo(
              platform: 'windows',
              arch: 'x64',
              sha256: 'a' * 64,
              size: 16,
            ),
          ],
        );
  }

  @override
  Future<void> putVersion({
    required String id,
    required String version,
    required Map<String, Object?> manifest,
    required Map<String, Object?> ui,
  }) async {
    calls.add('putVersion:$id:$version');
  }

  @override
  Future<MarketArtifactInfo> putArtifact({
    required String id,
    required String version,
    required String target,
    required String sha256,
    required List<int> bytes,
  }) async {
    calls.add('putArtifact:$id:$version:$target');
    return MarketArtifactInfo(
      platform: target == 'universal' ? 'universal' : target.split('-').first,
      arch: target == 'universal' ? 'any' : target.split('-').last,
      sha256: sha256,
      size: bytes.length,
    );
  }

  @override
  Future<void> publish({required String id, required String version}) async {
    calls.add('publish:$id:$version');
  }

  @override
  Future<void> unpublish({required String id, required String version}) async {
    calls.add('unpublish:$id:$version');
  }

  @override
  Future<void> revoke({
    required String id,
    required String version,
    String reason = '',
  }) async {
    calls.add('revoke:$id:$version');
  }

  @override
  Future<void> adminState() async {
    calls.add('adminState');
  }
}

PublishConfig testConfig(Directory dataDirectory) {
  return PublishConfig(
    dataDirectory: dataDirectory,
    marketServerUrl: 'https://market.test',
    githubApiBase: 'https://api.github.test',
    githubToken: 'ghp_test',
    marketAdminToken: 'admin-test',
    pollInterval: const Duration(milliseconds: 1),
    buildTimeout: const Duration(seconds: 5),
  );
}

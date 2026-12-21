import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dobuilder_plugin_publish_core/dobuilder_plugin_publish_core.dart';
import 'package:test/test.dart';

import 'fakes.dart';

void main() {
  test('完整的 Release 通过校验', () async {
    final zipBytes = utf8.encode('zip-content');
    final digest = sha256.convert(zipBytes).toString();
    final release = _release(digest: digest, zipBytes: zipBytes);
    final result = await verifyRelease(
      release: release,
      fetch: _fetcher(release, digest: digest, zipBytes: zipBytes),
      pluginId: 'com.example.demo',
      version: '1.0.0',
      expectedTargets: const <String>{'windows-x64'},
    );
    expect(result.ok, isTrue, reason: result.issues.join('；'));
    expect(result.targets, <String>['windows-x64']);
    expect(result.manifestId, 'com.example.demo');
    expect(result.uiValid, isTrue);
  });

  test('缺少 .sha256 或摘要格式不对会失败', () async {
    final zipBytes = utf8.encode('zip-content');
    final release = _release(digest: 'not-a-digest', zipBytes: zipBytes);
    final result = await verifyRelease(
      release: release,
      fetch: _fetcher(release, digest: 'not-a-digest', zipBytes: zipBytes),
      pluginId: 'com.example.demo',
      version: '1.0.0',
    );
    expect(result.ok, isFalse);
    expect(result.issues.join(), contains('64 位十六进制'));

    final missingSidecar = _release(
      digest: 'a' * 64,
      zipBytes: zipBytes,
      includeSidecar: false,
    );
    final missing = await verifyRelease(
      release: missingSidecar,
      fetch: _fetcher(missingSidecar, digest: 'a' * 64, zipBytes: zipBytes),
      pluginId: 'com.example.demo',
      version: '1.0.0',
    );
    expect(missing.issues.join(), contains('缺少'));
  });

  test('manifest 版本与 tag 不一致会失败', () async {
    final zipBytes = utf8.encode('zip-content');
    final digest = sha256.convert(zipBytes).toString();
    final release = _release(
      digest: digest,
      zipBytes: zipBytes,
      manifest: demoManifest(version: '1.0.1'),
    );
    final result = await verifyRelease(
      release: release,
      fetch: _fetcher(
        release,
        digest: digest,
        zipBytes: zipBytes,
        manifest: demoManifest(version: '1.0.1'),
      ),
      pluginId: 'com.example.demo',
      version: '1.0.0',
    );
    expect(result.ok, isFalse);
    expect(result.issues.join(), contains('与 tag 版本 1.0.0 不一致'));
  });

  test('期望平台缺失会失败', () async {
    final zipBytes = utf8.encode('zip-content');
    final digest = sha256.convert(zipBytes).toString();
    final release = _release(digest: digest, zipBytes: zipBytes);
    final result = await verifyRelease(
      release: release,
      fetch: _fetcher(release, digest: digest, zipBytes: zipBytes),
      pluginId: 'com.example.demo',
      version: '1.0.0',
      expectedTargets: const <String>{'macos-arm64'},
    );
    expect(result.ok, isFalse);
    expect(result.issues.join(), contains('缺少期望平台产物 macos-arm64'));
  });

  test('verifyBytes 会复核 zip 实际摘要', () async {
    final zipBytes = utf8.encode('zip-content');
    final digest = sha256.convert(zipBytes).toString();
    final release = _release(digest: digest, zipBytes: zipBytes);
    final ok = await verifyRelease(
      release: release,
      fetch: _fetcher(release, digest: digest, zipBytes: zipBytes),
      pluginId: 'com.example.demo',
      version: '1.0.0',
      verifyBytes: true,
    );
    expect(ok.ok, isTrue, reason: ok.issues.join('；'));

    final tampered = await verifyRelease(
      release: release,
      fetch: _fetcher(
        release,
        digest: digest,
        zipBytes: utf8.encode('tampered'),
      ),
      pluginId: 'com.example.demo',
      version: '1.0.0',
      verifyBytes: true,
    );
    expect(tampered.ok, isFalse);
    expect(tampered.issues.join(), contains('实际 SHA256'));
  });
}

GitHubReleaseInfo _release({
  required String digest,
  required List<int> zipBytes,
  Map<String, Object?>? manifest,
  bool includeSidecar = true,
}) {
  final zipName = 'com.example.demo-1.0.0-windows-x64.zip';
  final assets = <ReleaseAssetInfo>[
    _asset('manifest.json', jsonEncode(manifest ?? demoManifest())),
    _asset('ui.json', jsonEncode(demoUi())),
    ReleaseAssetInfo(
      name: zipName,
      size: zipBytes.length,
      apiUrl: 'https://api.test/assets/$zipName',
      browserUrl: '',
    ),
    if (includeSidecar) _asset('$zipName.sha256', digest),
  ];
  return GitHubReleaseInfo(
    tagName: 'v1.0.0',
    htmlUrl: 'https://github.com/acme/demo/releases/tag/v1.0.0',
    assets: assets,
  );
}

ReleaseAssetInfo _asset(String name, String body) {
  return ReleaseAssetInfo(
    name: name,
    size: body.length,
    apiUrl: 'https://api.test/assets/$name',
    browserUrl: '',
  );
}

AssetFetcher _fetcher(
  GitHubReleaseInfo release, {
  required String digest,
  required List<int> zipBytes,
  Map<String, Object?>? manifest,
  Map<String, Object?>? ui,
}) {
  final bytes = <String, List<int>>{
    'manifest.json': utf8.encode(jsonEncode(manifest ?? demoManifest())),
    if (release.asset('ui.json') != null || release.asset('UI.json') != null)
      'ui.json': utf8.encode(jsonEncode(ui ?? demoUi())),
  };
  for (final asset in release.assets) {
    if (asset.name.endsWith('.zip')) {
      bytes[asset.name] = zipBytes;
    } else if (asset.name.endsWith('.sha256')) {
      bytes[asset.name] = utf8.encode(digest);
    }
  }
  return (asset, {int maxBytes = 2 * 1024 * 1024}) async {
    final value = bytes[asset.name];
    if (value == null) {
      throw GitHubException('资产 ${asset.name} 不存在');
    }
    return value;
  };
}

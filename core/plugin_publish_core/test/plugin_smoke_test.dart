import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lgroup_plugin_publish_core/lgroup_plugin_publish_core.dart';
import 'package:test/test.dart';

import 'fakes.dart';

void main() {
  List<int> buildZip({bool includeTests = false}) {
    final manifest = demoManifest(id: 'com.example.demo', version: '1.0.0');
    final ui = demoUi();
    return encodePluginZip(<String, String>{
      'manifest.json': jsonEncode(manifest),
      'ui.json': jsonEncode(ui),
      if (includeTests) 'tests/smoke.test.mjs': '// test\n',
    });
  }

  MarketResolveInfo resolveFor(List<int> bytes, {String? sha}) {
    return MarketResolveInfo(
      pluginId: 'com.example.demo',
      version: '1.0.0',
      artifact: MarketArtifactInfo(
        platform: 'universal',
        arch: 'universal',
        sha256: sha ?? sha256.convert(bytes).toString(),
        size: bytes.length,
      ),
    );
  }

  test('smoke 下载市场包并完成校验与解包校验', () async {
    final zip = buildZip();
    final market = FakeMarket()..resolveResult = resolveFor(zip);
    Uri? requested;
    final client = MockClient((request) async {
      requested = request.url;
      return http.Response.bytes(zip, 200);
    });
    final result = await runMarketSmoke(
      market: market,
      serverUrl: 'https://market.example',
      pluginId: 'com.example.demo',
      expectedVersion: '1.0.0',
      target: 'windows-x64',
      client: client,
    );
    expect(result['pluginId'], 'com.example.demo');
    expect(result['version'], '1.0.0');
    expect(result['packageValid'], isTrue);
    expect(result['files'], contains('manifest.json'));
    expect(result['files'], contains('ui.json'));
    expect(requested?.host, 'market.example');
    expect(requested?.path, '/api/market/download');
    expect(requested?.queryParameters['platform'], 'universal');
  });

  test('smoke 版本不符 / 摘要不符 / 测试文件进包都会失败', () async {
    final zip = buildZip();
    final market = FakeMarket()..resolveResult = resolveFor(zip);
    await expectLater(
      runMarketSmoke(
        market: market,
        serverUrl: 'https://market.example',
        pluginId: 'com.example.demo',
        expectedVersion: '1.0.1',
        client: MockClient((_) async => http.Response.bytes(zip, 200)),
      ),
      throwsA(
        isA<PluginPublishException>().having(
          (error) => error.code,
          'code',
          'version_mismatch',
        ),
      ),
    );

    market.resolveResult = resolveFor(zip, sha: '0' * 64);
    await expectLater(
      runMarketSmoke(
        market: market,
        serverUrl: 'https://market.example',
        pluginId: 'com.example.demo',
        client: MockClient((_) async => http.Response.bytes(zip, 200)),
      ),
      throwsA(
        isA<PluginPublishException>().having(
          (error) => error.code,
          'code',
          'checksum_mismatch',
        ),
      ),
    );

    final badZip = buildZip(includeTests: true);
    market.resolveResult = resolveFor(badZip);
    await expectLater(
      runMarketSmoke(
        market: market,
        serverUrl: 'https://market.example',
        pluginId: 'com.example.demo',
        client: MockClient((_) async => http.Response.bytes(badZip, 200)),
      ),
      throwsA(
        isA<PluginPublishException>().having(
          (error) => error.code,
          'code',
          'pack_invalid',
        ),
      ),
    );
  });
}

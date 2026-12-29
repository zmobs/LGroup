import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:lgroup_app_core/app_core.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_market_service.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

Directory _temp(String name) {
  final directory = Directory.systemTemp.createTempSync('dobuilder_$name');
  addTearDown(() {
    if (directory.existsSync()) {
      directory.deleteSync(recursive: true);
    }
  });
  return directory;
}

({List<int> bytes, String sha256}) _artifactZip() {
  final archive = Archive()
    ..addFile(ArchiveFile('native/demo.bin', 13, utf8.encode('native-binary')))
    ..addFile(ArchiveFile('assets/readme.txt', 2, utf8.encode('ok')));
  final bytes = ZipEncoder().encode(archive);
  return (bytes: bytes, sha256: sha256.convert(bytes).toString());
}

Map<String, Object?> _resolveJson(String sha, int size) {
  return <String, Object?>{
    'pluginId': 'com.example.demo',
    'version': '1.0.0',
    'hostApiVersion': 1,
    'uiSchemaVersion': 1,
    'manifest': <String, Object?>{
      'id': 'com.example.demo',
      'name': '演示插件',
      'version': '1.0.0',
      'description': '市场测试插件',
      'hostApiVersion': 1,
      'uiSchemaVersion': 1,
      'compatibility': <String, Object?>{
        'roles': <Object?>[],
        'platforms': <Object?>[],
      },
    },
    'ui': <String, Object?>{
      'schemaVersion': 1,
      'root': <String, Object?>{
        'type': 'column',
        'children': <Object?>[
          <String, Object?>{'type': 'text', 'text': '来自市场'},
        ],
      },
    },
    'artifact': <String, Object?>{
      'platform': 'windows',
      'arch': 'x64',
      'fileName': 'demo.zip',
      'sha256': sha,
      'size': size,
      'url': '/api/market/download?plugin=com.example.demo',
    },
  };
}

Map<String, Object?> _scriptResolveJson(String sha, int size) {
  return <String, Object?>{
    'pluginId': 'com.example.demo',
    'version': '1.0.0',
    'hostApiVersion': 1,
    'uiSchemaVersion': 1,
    'manifest': <String, Object?>{
      'id': 'com.example.demo',
      'name': '脚本插件',
      'version': '1.0.0',
      'uiKind': 'script',
      'runtime': <String, Object?>{'entry': 'main.js'},
      'actions': <Object?>['start'],
      'uses': <Object?>[],
      'compatibility': <String, Object?>{
        'roles': <Object?>[],
        'platforms': <Object?>[],
      },
    },
    // 脚本插件没有声明式 UI，市场侧回空对象。
    'ui': <String, Object?>{},
    'artifact': <String, Object?>{
      'platform': 'universal',
      'arch': 'any',
      'fileName': 'demo.zip',
      'sha256': sha,
      'size': size,
      'url': '/api/market/download?plugin=com.example.demo',
    },
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('目录解析 snake_case 字段', () async {
    final client = MockClient((request) async {
      return http.Response(
        jsonEncode(<String, Object?>{
          'plugins': <Object?>[
            <String, Object?>{
              'id': 'com.example.demo',
              'name': '演示插件',
              'description': '市场测试插件',
              'repo': 'example/demo',
              'version': '1.0.0',
              'host_api_version': 1,
              'ui_schema_version': 1,
              'changelog': '新增更新日志展示',
              'published_at': 1700000000000,
            },
          ],
          'limit': 50,
          'offset': 0,
        }),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    });
    final service = PluginMarketService(
      dataDirectory: _temp('market_list'),
      client: client,
      baseUrl: 'https://market.test',
    );
    final plugins = await service.listPlugins();
    expect(plugins, hasLength(1));
    expect(plugins.single.name, '演示插件');
    expect(plugins.single.hostApiVersion, 1);
    expect(plugins.single.changelog, '新增更新日志展示');
    await service.close();
  });

  test('撤销列表按 since 拉取并过滤非法条目', () async {
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      return http.Response(
        jsonEncode(<String, Object?>{
          'revocations': <Object?>[
            <String, Object?>{
              'plugin_id': 'com.example.demo',
              'version': '1.0.0',
              'reason': '崩溃，请升级',
              'created_at': 10,
            },
            <String, Object?>{'plugin_id': 42, 'version': '1.0.0'},
          ],
          'serverTime': 11,
        }),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    });
    final service = PluginMarketService(
      dataDirectory: _temp('market_revocation'),
      client: client,
      baseUrl: 'https://market.test',
    );
    final items = await service.revocations(since: 5);
    expect(requests.single.path, '/api/market/revocations');
    expect(requests.single.queryParameters['since'], '5');
    expect(items, hasLength(1));
    expect(items.single.pluginId, 'com.example.demo');
    expect(items.single.version, '1.0.0');
    expect(items.single.reason, '崩溃，请升级');
    await service.close();
  });

  test('script 插件带空 ui 对象也能解析（不缺 schemaVersion 报错）', () async {
    final client = MockClient((request) async {
      return http.Response(
        jsonEncode(_scriptResolveJson('a' * 64, 1)),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    });
    final service = PluginMarketService(
      dataDirectory: _temp('market_script_resolve'),
      client: client,
      baseUrl: 'https://market.test',
    );
    final resolved = await service.resolve('com.example.demo');
    expect(resolved.manifest.render, PluginUiRender.script);
    expect(resolved.ui, isNull);
    await service.close();
  });

  test('解析 → 下载 → SHA256 校验 → 安装到宿主', () async {
    final zip = _artifactZip();
    final client = MockClient((request) async {
      if (request.url.path == '/api/market/plugins/com.example.demo/resolve') {
        return http.Response(
          jsonEncode(_resolveJson(zip.sha256, zip.bytes.length)),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/market/download') {
        return http.Response.bytes(zip.bytes, 200);
      }
      return http.Response('not found', 404);
    });
    final data = _temp('market_install');
    final service = PluginMarketService(
      dataDirectory: data,
      client: client,
      baseUrl: 'https://market.test',
    );

    final manifest = await service.install('com.example.demo');
    expect(manifest.id, 'com.example.demo');
    final installedIndex = jsonDecode(
      await File(p.join(data.path, 'plugins', 'installed.json')).readAsString(),
    ) as Map<String, Object?>;
    final installedRecord =
        (installedIndex['plugins']!
                as Map<Object?, Object?>)['com.example.demo']!
            as Map<Object?, Object?>;
    expect(installedRecord['source'], 'market');
    expect(installedRecord['sha256'], zip.sha256);
    expect(
      await File(
        p.join(
          data.path,
          'plugins',
          'com.example.demo',
          '1.0.0',
          'native',
          'demo.bin',
        ),
      ).exists(),
      isTrue,
    );

    final entries = await PluginHost.load(
      dataDirectory: data,
      registry: PluginUiActionRegistry.instance,
      role: PluginRole.primary,
      platformId: 'windows',
      appVersion: '1.2.0',
    );
    final demo = entries.firstWhere(
      (entry) => entry.manifest.id == 'com.example.demo',
    );
    expect(demo.source, PluginEntrySource.installed);
    expect(demo.usable, isTrue, reason: demo.disabledReason);
    expect(demo.document!.root.children.first.type, 'text');
  });

  test('SHA256 不匹配时拒绝安装', () async {
    final zip = _artifactZip();
    final client = MockClient((request) async {
      if (request.url.path == '/api/market/plugins/com.example.demo/resolve') {
        return http.Response(
          jsonEncode(_resolveJson('a' * 64, zip.bytes.length)),
          200,
        );
      }
      if (request.url.path == '/api/market/download') {
        return http.Response.bytes(zip.bytes, 200);
      }
      return http.Response('not found', 404);
    });
    final data = _temp('market_bad_sha');
    final service = PluginMarketService(
      dataDirectory: data,
      client: client,
      baseUrl: 'https://market.test',
    );
    await expectLater(
      service.install('com.example.demo'),
      throwsA(isA<PluginMarketException>()),
    );
    expect(
      Directory(p.join(data.path, 'plugins', 'com.example.demo')).existsSync(),
      isFalse,
    );
  });

  test('回退到旧版本后再次安装已下载版本只切指针，不重新下载', () async {
    final zip = _artifactZip();
    var downloads = 0;
    final client = MockClient((request) async {
      if (request.url.path == '/api/market/plugins/com.example.demo/resolve') {
        return http.Response(
          jsonEncode(_resolveJson(zip.sha256, zip.bytes.length)),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/market/download') {
        downloads++;
        return http.Response.bytes(zip.bytes, 200);
      }
      return http.Response('not found', 404);
    });
    final data = _temp('market_reinstall');
    final service = PluginMarketService(
      dataDirectory: data,
      client: client,
      baseUrl: 'https://market.test',
    );
    await service.install('com.example.demo');
    expect(downloads, 1);

    final index = File(p.join(data.path, 'plugins', 'installed.json'));
    final decoded =
        jsonDecode(await index.readAsString()) as Map<String, Object?>;
    final plugins = Map<String, Object?>.from(
      decoded['plugins']! as Map<Object?, Object?>,
    );
    plugins['com.example.demo'] = <String, Object?>{
      'version': '0.9.0',
      'enabled': true,
      'installedAt': '2026-01-01T00:00:00.000Z',
    };
    await index.writeAsString(
      jsonEncode(<String, Object?>{'schemaVersion': 1, 'plugins': plugins}),
    );

    final manifest = await service.install('com.example.demo');
    expect(manifest.version.toString(), '1.0.0');
    expect(downloads, 1, reason: '目标版本已在磁盘上，不应重新下载');
    final updated =
        jsonDecode(await index.readAsString()) as Map<String, Object?>;
    final record =
        (updated['plugins']! as Map<Object?, Object?>)['com.example.demo']!
            as Map<Object?, Object?>;
    expect(record['version'], '1.0.0');
  });

  test('撤销记录落盘后插件目录把已安装版本标成停用', () async {
    final zip = _artifactZip();
    final client = MockClient((request) async {
      if (request.url.path == '/api/market/plugins/com.example.demo/resolve') {
        return http.Response(
          jsonEncode(_resolveJson(zip.sha256, zip.bytes.length)),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/market/download') {
        return http.Response.bytes(zip.bytes, 200);
      }
      return http.Response('not found', 404);
    });
    final data = _temp('market_revoked_install');
    final service = PluginMarketService(
      dataDirectory: data,
      client: client,
      baseUrl: 'https://market.test',
    );
    await service.install('com.example.demo');

    final changed = await PluginRevocationStore(data)
        .merge(const <PluginRevocation>[
          PluginRevocation(
            pluginId: 'com.example.demo',
            version: '1.0.0',
            reason: '崩溃，请升级',
          ),
        ]);
    expect(changed, isTrue);

    final entries = await PluginHost.load(
      dataDirectory: data,
      registry: PluginUiActionRegistry.instance,
      role: PluginRole.primary,
      platformId: 'windows',
      appVersion: '1.2.0',
    );
    final demo = entries.firstWhere(
      (entry) => entry.manifest.id == 'com.example.demo',
    );
    expect(demo.usable, isFalse);
    expect(demo.disabledReason, contains('撤销'));
    expect(demo.disabledReason, contains('崩溃，请升级'));

    expect(
      await PluginRevocationStore(data).merge(const <PluginRevocation>[
        PluginRevocation(
          pluginId: 'com.example.demo',
          version: '1.0.0',
          reason: '崩溃，请升级',
        ),
      ]),
      isFalse,
      reason: '相同撤销记录不应重复落盘',
    );
  });

  test('原生插件 manifest 必须验签通过', () async {
    final pair = await Ed25519().newKeyPair();
    final publicKey = await pair.extractPublicKey();
    final publicKeyB64 = base64Url.encode(publicKey.bytes).replaceAll('=', '');
    final manifest = <String, Object?>{
      'schemaVersion': 1,
      'apiVersion': 1,
      'id': 'com.dobuilder.native_demo',
      'name': '原生演示',
      'version': '1.0.0',
      'uiKind': 'script',
      'runtime': <String, Object?>{'entry': 'main.js'},
      'actions': <Object?>['run'],
      'uses': <Object?>['native.start', 'native.call', 'native.stop'],
      'permissions': <Object?>['native'],
      'compatibility': <String, Object?>{
        'roles': <Object?>['primary'],
        'platforms': <Object?>['windows'],
      },
      'native': <String, Object?>{
        'kind': 'sidecar',
        'abiVersion': 1,
        'artifacts': <Object?>[
          <String, Object?>{
            'platform': 'windows',
            'arch': 'x64',
            'entry': 'native/win-x64/host.exe',
            'sha256': 'a' * 64,
          },
        ],
        'capabilities': <Object?>[],
      },
    };
    final signature = await Ed25519().sign(
      utf8.encode(canonicalAppJson(manifest)),
      keyPair: pair,
    );
    final signatureB64 = base64Url.encode(signature.bytes).replaceAll('=', '');
    Map<String, Object?> resolveBody(String sig) => <String, Object?>{
      'pluginId': 'com.dobuilder.native_demo',
      'version': '1.0.0',
      'hostApiVersion': 1,
      'uiSchemaVersion': 1,
      'manifest': manifest,
      'ui': <String, Object?>{},
      'signature': sig,
      'artifact': <String, Object?>{
        'platform': 'universal',
        'arch': 'any',
        'fileName': 'demo.zip',
        'sha256': 'b' * 64,
        'size': 1,
        'url': '/api/market/download?plugin=com.dobuilder.native_demo',
      },
    };

    final okService = PluginMarketService(
      dataDirectory: _temp('market_native_sig_ok'),
      client: MockClient(
        (request) async => http.Response(
          jsonEncode(resolveBody(signatureB64)),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        ),
      ),
      baseUrl: 'https://market.test',
      publicKey: publicKeyB64,
    );
    final resolved = await okService.resolve('com.dobuilder.native_demo');
    expect(resolved.manifest.native, isNotNull);
    await okService.close();

    final tampered = Map<String, Object?>.from(manifest)..['name'] = '被篡改';
    final badService = PluginMarketService(
      dataDirectory: _temp('market_native_sig_bad'),
      client: MockClient(
        (request) async => http.Response(
          jsonEncode(<String, Object?>{
            ...resolveBody(signatureB64),
            'manifest': tampered,
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        ),
      ),
      baseUrl: 'https://market.test',
      publicKey: publicKeyB64,
    );
    await expectLater(
      badService.resolve('com.dobuilder.native_demo'),
      throwsA(isA<PluginMarketException>()),
    );
    await badService.close();
  });
}

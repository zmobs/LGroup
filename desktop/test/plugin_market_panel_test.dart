import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:dobuilder_app_kit/core/terminal_platforms.dart';
import 'package:dobuilder_app_kit/core/theme.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_host_policy.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_market_service.dart';
import 'package:dobuilder_app_kit/widgets/plugin_market_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

({List<int> bytes, String sha256}) _artifactZip() {
  final archive = Archive()
    ..addFile(ArchiveFile('native/demo.bin', 13, utf8.encode('native-binary')));
  final bytes = ZipEncoder().encode(archive);
  return (bytes: bytes, sha256: sha256.convert(bytes).toString());
}

Map<String, Object?> _manifestJson({String version = '1.0.0'}) {
  return <String, Object?>{
    'id': 'com.example.demo',
    'name': '演示插件',
    'version': version,
    'description': '市场测试插件',
    'hostApiVersion': 1,
    'uiSchemaVersion': 1,
    'compatibility': <String, Object?>{
      'roles': <Object?>[],
      'platforms': <Object?>[],
    },
  };
}

Map<String, Object?> _uiJson() {
  return <String, Object?>{
    'schemaVersion': 1,
    'root': <String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': '来自市场'},
      ],
    },
  };
}

Map<String, Object?> _resolveJson(String sha, int size) {
  return <String, Object?>{
    'pluginId': 'com.example.demo',
    'version': '1.0.0',
    'hostApiVersion': 1,
    'uiSchemaVersion': 1,
    'manifest': _manifestJson(),
    'ui': _uiJson(),
    'artifact': <String, Object?>{
      'platform': 'windows',
      'arch': 'x64',
      'fileName': 'demo.zip',
      'sha256': sha,
      'size': size,
      'url': 'https://market.test/api/market/download?plugin=com.example.demo',
    },
  };
}

http.Response _listResponse() {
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
        },
      ],
      'limit': 50,
      'offset': 0,
    }),
    200,
    headers: <String, String>{'content-type': 'application/json'},
  );
}

http.Response _emptyRevocations() {
  return http.Response(
    jsonEncode(<String, Object?>{'revocations': <Object?>[], 'serverTime': 0}),
    200,
    headers: <String, String>{'content-type': 'application/json'},
  );
}

/// 等真实文件 IO / 网络 mock 在 runAsync 里跑完，再刷新界面。
Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int attempts = 120,
}) async {
  for (var i = 0; i < attempts && !condition(); i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    });
    await tester.pump();
  }
  await tester.pump();
}

Widget _hostPanel(
  Directory data,
  PluginMarketService service, {
  bool allowInstall = true,
  PluginHostEligibility? eligibility,
}) {
  return MaterialApp(
    theme: buildAppTheme(Brightness.light),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: PluginMarketPanel(
          dataDirectoryPath: data.path,
          embedded: true,
          allowInstall: allowInstall,
          service: service,
          eligibility: eligibility,
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('桌面端插件市场可确认权限后下载安装插件', (tester) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final data = Directory.systemTemp.createTempSync('dobuilder_market_panel_');
    addTearDown(() => deleteTempDirectory(data));
    final zip = _artifactZip();
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/market/plugins') {
        return _listResponse();
      }
      if (path == '/api/market/revocations') {
        return _emptyRevocations();
      }
      if (path == '/api/market/plugins/com.example.demo/resolve') {
        return http.Response(
          jsonEncode(_resolveJson(zip.sha256, zip.bytes.length)),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      }
      if (path == '/api/market/download') {
        return http.Response.bytes(zip.bytes, 200);
      }
      return http.Response('not found', 404);
    });
    final service = PluginMarketService(
      dataDirectory: data,
      client: client,
      baseUrl: 'https://market.test',
    );
    addTearDown(service.close);

    await tester.runAsync(() async {
      await PluginCatalogService.instance.load(dataDirectory: data);
    });
    await tester.pumpWidget(_hostPanel(data, service));
    await _pumpUntil(
      tester,
      () =>
          find.text('演示插件').evaluate().isNotEmpty &&
          find.text('尚未安装').evaluate().isNotEmpty,
    );

    expect(find.text('官方插件市场'), findsOneWidget);
    expect(find.text('共 1 个插件'), findsOneWidget);
    expect(find.text('v1.0.0'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '安装'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '安装'));
    await _pumpUntil(tester, () => find.text('安装「演示插件」').evaluate().isNotEmpty);
    expect(find.text('安装「演示插件」'), findsOneWidget);
    expect(find.textContaining('版本 1.0.0'), findsOneWidget);
    expect(find.textContaining('权限：无'), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, '安装'),
      ),
    );
    await _pumpUntil(
      tester,
      () =>
          find.text('已安装 v1.0.0').evaluate().isNotEmpty &&
          find.text('正在下载并安装…').evaluate().isEmpty,
    );

    expect(find.text('已安装 v1.0.0'), findsOneWidget);
    expect(find.text('尚未安装'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, '已安装'), findsOneWidget);

    final installedIndex = jsonDecode(
      File(p.join(data.path, 'plugins', 'installed.json')).readAsStringSync(),
    ) as Map<String, Object?>;
    final installedPlugin =
        (installedIndex['plugins']!
                as Map<Object?, Object?>)['com.example.demo']!
            as Map<Object?, Object?>;
    expect(installedPlugin['source'], 'market');
    expect(installedPlugin['version'], '1.0.0');
    expect(
      File(p.join(data.path, 'plugins', 'com.example.demo', '1.0.0', 'ui.json'))
          .existsSync(),
      isTrue,
    );
    // 安装完成后的云端偏好同步是未 await 的后台任务，给它一点真实时间收尾。
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
  });

  testWidgets('已安装插件可回退到升级前保留的旧版本', (tester) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final data = Directory.systemTemp.createTempSync(
      'dobuilder_market_rollback_',
    );
    addTearDown(() => deleteTempDirectory(data));
    final client = MockClient((request) async {
      if (request.url.path == '/api/market/plugins') {
        return _listResponse();
      }
      if (request.url.path == '/api/market/revocations') {
        return _emptyRevocations();
      }
      return http.Response('not found', 404);
    });
    final service = PluginMarketService(
      dataDirectory: data,
      client: client,
      baseUrl: 'https://market.test',
    );
    addTearDown(service.close);

    // 预置：安装态指向 1.0.0，磁盘上同时保留一份 0.9.0 旧版目录。
    final pluginsDir = Directory(
      p.join(data.path, 'plugins', 'com.example.demo'),
    );
    for (final version in <String>['1.0.0', '0.9.0']) {
      final versionDir = Directory(p.join(pluginsDir.path, version))
        ..createSync(recursive: true);
      // 与市场安装链路落盘的 manifest 同构，避免 PluginHost 校验告警。
      File(p.join(versionDir.path, 'manifest.json')).writeAsStringSync(
        jsonEncode(<String, Object?>{
          ..._manifestJson(version: version),
          'schemaVersion': 1,
          'apiVersion': 1,
          'uses': <String>[],
          'ui': 'ui.json',
        }),
      );
      File(p.join(versionDir.path, 'ui.json'))
          .writeAsStringSync(jsonEncode(_uiJson()));
    }
    File(p.join(data.path, 'plugins', 'installed.json'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'plugins': <String, Object?>{
            'com.example.demo': <String, Object?>{
              'version': '1.0.0',
              'enabled': true,
              'source': 'market',
              'installedAt': 1700000000000,
              'sha256': _artifactZip().sha256,
            },
          },
        }),
      );

    await tester.runAsync(() async {
      await PluginCatalogService.instance.load(dataDirectory: data);
    });
    await tester.pumpWidget(_hostPanel(data, service));
    await _pumpUntil(
      tester,
      () => find
          .widgetWithText(OutlinedButton, '回退到 v0.9.0')
          .evaluate()
          .isNotEmpty,
    );
    expect(find.text('已安装 v1.0.0'), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, '回退到 v0.9.0'));
    await _pumpUntil(tester, () => find.text('回退「演示插件」').evaluate().isNotEmpty);
    expect(find.textContaining('回退到 v0.9.0'), findsWidgets);

    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, '回退'),
      ),
    );
    await _pumpUntil(
      tester,
      () =>
          find.widgetWithText(FilledButton, '更新到 v1.0.0').evaluate().isNotEmpty,
    );

    final installedIndex = jsonDecode(
      File(p.join(data.path, 'plugins', 'installed.json')).readAsStringSync(),
    ) as Map<String, Object?>;
    final installedPlugin =
        (installedIndex['plugins']!
                as Map<Object?, Object?>)['com.example.demo']!
            as Map<Object?, Object?>;
    expect(installedPlugin['version'], '0.9.0');
    expect(installedPlugin['source'], 'market');
    // 回退后没有更低版本，回退入口消失，市场提示可更新。
    expect(find.widgetWithText(OutlinedButton, '回退到 v0.9.0'), findsNothing);
    expect(find.widgetWithText(FilledButton, '更新到 v1.0.0'), findsOneWidget);
    // 安装完成后的云端偏好同步是未 await 的后台任务，给它一点真实时间收尾。
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
  });

  testWidgets('只读模式只浏览市场目录，不显示安装入口也不请求解析', (tester) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final data = Directory.systemTemp.createTempSync(
      'dobuilder_market_readonly_',
    );
    addTearDown(() => deleteTempDirectory(data));
    final requests = <String>[];
    final client = MockClient((request) async {
      requests.add(request.url.path);
      if (request.url.path == '/api/market/plugins') {
        return _listResponse();
      }
      if (request.url.path == '/api/market/revocations') {
        return _emptyRevocations();
      }
      return http.Response('not found', 404);
    });
    final service = PluginMarketService(
      dataDirectory: data,
      client: client,
      baseUrl: 'https://market.test',
    );
    addTearDown(service.close);

    await tester.pumpWidget(_hostPanel(data, service, allowInstall: false));
    await _pumpUntil(tester, () => find.text('演示插件').evaluate().isNotEmpty);

    expect(find.text('官方插件市场'), findsOneWidget);
    expect(find.text('仅浏览官方市场目录'), findsOneWidget);
    expect(find.text('演示插件'), findsOneWidget);
    expect(find.text('v1.0.0'), findsOneWidget);
    expect(find.textContaining('example/demo'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '安装'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, '安装'), findsNothing);
    expect(find.textContaining('已安装'), findsNothing);
    expect(requests, isNot(contains('/api/market/download')));
    expect(requests.where((path) => path.endsWith('/resolve')), isEmpty);
  });

  testWidgets('非宿主只读浏览市场，显示统一文案且不显示安装入口', (tester) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final data = Directory.systemTemp.createTempSync(
      'dobuilder_market_nonhost_',
    );
    addTearDown(() => deleteTempDirectory(data));
    final client = MockClient((request) async {
      if (request.url.path == '/api/market/plugins') {
        return _listResponse();
      }
      if (request.url.path == '/api/market/revocations') {
        return _emptyRevocations();
      }
      return http.Response('not found', 404);
    });
    final service = PluginMarketService(
      dataDirectory: data,
      client: client,
      baseUrl: 'https://market.test',
      eligibility: PluginHostEligibility.evaluate(
        role: TerminalRole.primary,
        platformId: 'harmonyos',
      ),
    );
    addTearDown(service.close);
    final eligibility = service.hostEligibility;

    await tester.pumpWidget(
      _hostPanel(data, service, eligibility: eligibility),
    );
    await _pumpUntil(tester, () => find.text('演示插件').evaluate().isNotEmpty);

    // 目录仍然可读；安装入口全部隐藏，并显示统一宿主说明。
    expect(find.text('官方插件市场'), findsOneWidget);
    expect(find.text('演示插件'), findsOneWidget);
    expect(find.text(kPluginHostUnavailableMessage), findsWidgets);
    expect(find.widgetWithText(FilledButton, '安装'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, '安装'), findsNothing);
  });
}

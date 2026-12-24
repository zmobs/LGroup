import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:lgroup_app_kit/core/terminal_platforms.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_host_policy.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_market_service.dart';
import 'package:lgroup_app_kit/widgets/plugin_manager_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

const String _pluginId = 'com.example.update_demo';

({List<int> bytes, String sha256}) _artifactZip() {
  final archive = Archive()
    ..addFile(ArchiveFile('README.txt', 5, utf8.encode('hello')));
  final bytes = ZipEncoder().encode(archive);
  return (bytes: bytes, sha256: sha256.convert(bytes).toString());
}

Map<String, Object?> _manifestJson(String version) {
  return <String, Object?>{
    'schemaVersion': 1,
    'apiVersion': 1,
    'id': _pluginId,
    'name': '更新示例',
    'version': version,
    'description': '验证插件管理里的市场更新入口',
    'minAppVersion': '1.0.0',
    'uiKind': 'declarative',
    'compatibility': <String, Object?>{
      'roles': <Object?>[],
      'platforms': <Object?>[],
    },
    'ui': 'ui.json',
    'uses': <Object?>['ui.close'],
  };
}

Map<String, Object?> _uiJson() {
  return <String, Object?>{
    'schemaVersion': 1,
    'root': <String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': '更新示例'},
      ],
    },
  };
}

http.Response _listResponse(String version) {
  return http.Response(
    jsonEncode(<String, Object?>{
      'plugins': <Object?>[
        <String, Object?>{
          'id': _pluginId,
          'name': '更新示例',
          'description': '验证插件管理里的市场更新入口',
          'repo': '',
          'version': version,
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

Map<String, Object?> _resolveJson(String version, String sha, int size) {
  return <String, Object?>{
    'pluginId': _pluginId,
    'version': version,
    'hostApiVersion': 1,
    'uiSchemaVersion': 1,
    'manifest': _manifestJson(version),
    'ui': _uiJson(),
    'artifact': <String, Object?>{
      'platform': 'windows',
      'arch': 'x64',
      'fileName': 'demo.zip',
      'sha256': sha,
      'size': size,
      'url': 'https://market.test/api/market/download?plugin=$_pluginId',
    },
  };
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

Future<void> _settle(WidgetTester tester, {int rounds = 12}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    });
    await tester.pump();
  }
}

Future<void> _installLocal(Directory data) async {
  final source = Directory.systemTemp.createTempSync('dobuilder_update_src_');
  File(p.join(source.path, 'manifest.json'))
      .writeAsStringSync(jsonEncode(_manifestJson('1.0.0')));
  File(p.join(source.path, 'ui.json')).writeAsStringSync(jsonEncode(_uiJson()));
  await PluginCatalogService.instance.load(dataDirectory: data);
  await PluginCatalogService.instance.installFromDirectory(source.path);
}

Widget _hostPanel(
  Directory data,
  PluginMarketService market,
  PluginHostEligibility eligibility,
) {
  return MaterialApp(
    theme: buildAppTheme(Brightness.light),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: PluginManagerPanel(
          dataDirectory: data,
          embedded: true,
          eligibility: eligibility,
          marketService: market,
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final eligibility = PluginHostEligibility.evaluate(
    role: TerminalRole.primary,
    platformId: 'windows',
  );

  testWidgets('市场有更高版本时展示更新按钮', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final data = Directory.systemTemp.createTempSync('dobuilder_update_yes_');
    addTearDown(() => deleteTempDirectory(data));
    await tester.runAsync(() => _installLocal(data));

    final market = PluginMarketService(
      dataDirectory: data,
      client: MockClient((request) async {
        if (request.url.path == '/api/market/plugins') {
          return _listResponse('1.1.0');
        }
        return http.Response('not found', 404);
      }),
      baseUrl: 'https://market.test',
    );
    addTearDown(market.close);

    await tester.pumpWidget(_hostPanel(data, market, eligibility));
    await _pumpUntil(
      tester,
      () => find.byTooltip('更新到 v1.1.0').evaluate().isNotEmpty,
    );

    expect(find.text('更新示例'), findsOneWidget);
    expect(find.textContaining('可更新 v1.1.0'), findsOneWidget);
    expect(find.byTooltip('更新到 v1.1.0'), findsOneWidget);
  });

  testWidgets('市场版本不高于已安装版本时不展示更新按钮', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final data = Directory.systemTemp.createTempSync('dobuilder_update_no_');
    addTearDown(() => deleteTempDirectory(data));
    await tester.runAsync(() => _installLocal(data));

    final market = PluginMarketService(
      dataDirectory: data,
      client: MockClient((request) async {
        if (request.url.path == '/api/market/plugins') {
          return _listResponse('1.0.0');
        }
        return http.Response('not found', 404);
      }),
      baseUrl: 'https://market.test',
    );
    addTearDown(market.close);

    await tester.pumpWidget(_hostPanel(data, market, eligibility));
    await _pumpUntil(tester, () => find.text('更新示例').evaluate().isNotEmpty);
    await _settle(tester);

    expect(find.byIcon(Icons.system_update_alt_rounded), findsNothing);
    expect(find.textContaining('可更新'), findsNothing);
  });

  testWidgets('点更新按市场版本重新安装并保留旧版本', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final data = Directory.systemTemp.createTempSync('dobuilder_update_do_');
    addTearDown(() => deleteTempDirectory(data));
    await tester.runAsync(() => _installLocal(data));

    final zip = _artifactZip();
    final market = PluginMarketService(
      dataDirectory: data,
      client: MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/market/plugins') {
          return _listResponse('1.1.0');
        }
        if (path == '/api/market/plugins/$_pluginId/resolve') {
          return http.Response(
            jsonEncode(_resolveJson('1.1.0', zip.sha256, zip.bytes.length)),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }
        if (path == '/api/market/download') {
          return http.Response.bytes(zip.bytes, 200);
        }
        return http.Response('not found', 404);
      }),
      baseUrl: 'https://market.test',
    );
    addTearDown(market.close);

    await tester.pumpWidget(_hostPanel(data, market, eligibility));
    await _pumpUntil(
      tester,
      () => find.byTooltip('更新到 v1.1.0').evaluate().isNotEmpty,
    );

    await tester.tap(find.byTooltip('更新到 v1.1.0'));
    await _pumpUntil(tester, () => find.text('更新「更新示例」').evaluate().isNotEmpty);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, '更新'),
      ),
    );
    await _pumpUntil(
      tester,
      () =>
          find.text('v1.1.0').evaluate().isNotEmpty &&
          find.byTooltip('更新到 v1.1.0').evaluate().isEmpty,
    );

    // 旧版本目录保留，回退入口仍在。
    expect(
      Directory(p.join(data.path, 'plugins', _pluginId, '1.0.0')).existsSync(),
      isTrue,
    );
    expect(
      Directory(p.join(data.path, 'plugins', _pluginId, '1.1.0')).existsSync(),
      isTrue,
    );
    expect(find.byTooltip('回退到 v1.0.0'), findsOneWidget);
  });
}

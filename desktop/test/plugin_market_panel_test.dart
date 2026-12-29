import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:lgroup_platform_core/platform_core.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_market_service.dart';
import 'package:lgroup_app_kit/widgets/app_skeleton.dart';
import 'package:lgroup_app_kit/widgets/plugin_market_dialog.dart';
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
    'changelog': '修复若干问题',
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

http.Response _listResponse({List<String> platforms = const <String>[]}) {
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
          'changelog': '修复若干问题',
          'platforms': platforms,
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
        return _listResponse(platforms: const <String>['windows']);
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
    expect(find.text('支持平台：Windows'), findsOneWidget);
    expect(find.text('更新日志：修复若干问题'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '安装'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '安装'));
    await _pumpUntil(tester, () => find.text('安装「演示插件」').evaluate().isNotEmpty);
    expect(find.text('安装「演示插件」'), findsOneWidget);
    expect(find.textContaining('版本 1.0.0'), findsOneWidget);
    expect(find.text('更新日志'), findsOneWidget);
    expect(find.text('修复若干问题'), findsOneWidget);
    expect(find.textContaining('权限：无'), findsOneWidget);
    expect(find.text('同意并安装'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '同意并安装'));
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

  testWidgets('加载骨架按市场两列网格铺满，与真实卡片布局一致', (tester) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final data = Directory.systemTemp.createTempSync(
      'dobuilder_market_skeleton_',
    );
    addTearDown(() => deleteTempDirectory(data));
    final client = MockClient((request) async {
      if (request.url.path == '/api/market/plugins') {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        return _listResponse(platforms: const <String>['windows']);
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

    await tester.runAsync(() async {
      await PluginCatalogService.instance.load(dataDirectory: data);
    });
    await tester.pumpWidget(_hostPanel(data, service));
    await tester.pump();

    expect(find.byType(AppSkeletonGrid), findsOneWidget);
    final skeletonDelegate =
        tester
                .widget<AppSkeletonGrid>(find.byType(AppSkeletonGrid))
                .gridDelegate
            as SliverGridDelegateWithFixedCrossAxisCount;
    final skeletonCards = find.byType(AppSkeletonCard);
    expect(skeletonCards, findsNWidgets(4));
    final first = tester.getRect(skeletonCards.at(0));
    final second = tester.getRect(skeletonCards.at(1));
    final contentWidth = tester.getSize(find.byType(GridView)).width;
    expect(second.top, closeTo(first.top, 1));
    expect(
      first.width,
      closeTo((contentWidth - skeletonDelegate.crossAxisSpacing) / 2, 1),
    );
    expect(second.right, closeTo(first.left + contentWidth, 1));

    await tester.pump(const Duration(milliseconds: 300));
    await _pumpUntil(tester, () => find.text('演示插件').evaluate().isNotEmpty);
    final listDelegate =
        tester
                .widget<GridView>(
                  find.ancestor(
                    of: find.text('演示插件'),
                    matching: find.byType(GridView),
                  ),
                )
                .gridDelegate
            as SliverGridDelegateWithFixedCrossAxisCount;
    expect(listDelegate.crossAxisCount, skeletonDelegate.crossAxisCount);
    expect(listDelegate.mainAxisExtent, skeletonDelegate.mainAxisExtent);
    expect(listDelegate.mainAxisSpacing, skeletonDelegate.mainAxisSpacing);
    expect(listDelegate.crossAxisSpacing, skeletonDelegate.crossAxisSpacing);

    await tester.pumpWidget(const SizedBox.shrink());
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

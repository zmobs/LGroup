import 'dart:convert';
import 'dart:io';

import 'package:lgroup/screens/tools_page.dart';
import 'package:lgroup_platform_core/platform_core.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/temp_dir.dart';
import 'support/plugin_source.dart';

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    // rootBundle 会把 loadString 的 Future 缓存在首次使用的 zone 里；上一个
    // widget 用例的 fake-async zone 已经结束，下个用例在 runAsync 里 await 它
    // 会一直等不到回调，所以每个用例前清掉缓存。
    rootBundle.clear();
  });

  testWidgets('插件页在副屏窄栏（360/420/460）无溢出且入口可达', (tester) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final data = Directory.systemTemp.createTempSync('dobuilder_tools_side_');
    addTearDown(() => deleteTempDirectory(data));
    await tester.runAsync(() async {
      await PluginCatalogService.instance.load(dataDirectory: data);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PaneViewport(
            paneRole: PaneRole.side,
            child: ToolsPage(dataDirectory: data),
          ),
        ),
      ),
    );
    for (var i = 0; i < 20 && find.text('加载中…').evaluate().isNotEmpty; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.text('插件'), findsOneWidget);
    expect(find.text('插件市场'), findsWidgets);
    expect(find.text('插件管理'), findsWidgets);
    expect(tester.takeException(), isNull);

    for (final width in <double>[420, 460]) {
      tester.view.physicalSize = Size(width, 720);
      await tester.pump();
      expect(tester.takeException(), isNull, reason: '副屏宽度 $width 下出现布局异常');
    }
  });

  testWidgets('非宿主不显示插件市场 / 管理入口，显示统一说明', (tester) async {
    final data = Directory.systemTemp.createTempSync(
      'dobuilder_tools_nonhost_',
    );
    addTearDown(() => deleteTempDirectory(data));
    final eligibility = PluginHostEligibility.evaluate(
      role: TerminalRole.primary,
      platformId: 'harmonyos',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ToolsPage(dataDirectory: data, eligibility: eligibility),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(kPluginHostUnavailableMessage), findsOneWidget);
    expect(find.text('插件市场'), findsNothing);
    expect(find.text('插件管理'), findsNothing);
    expect(find.text('打开插件市场'), findsNothing);
    expect(find.text('安装本地插件'), findsNothing);
  });

  testWidgets('分身不显示插件市场 / 管理入口', (tester) async {
    final data = Directory.systemTemp.createTempSync('dobuilder_tools_sat_');
    addTearDown(() => deleteTempDirectory(data));
    final eligibility = PluginHostEligibility.evaluate(
      role: TerminalRole.satellite,
      platformId: 'windows',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ToolsPage(dataDirectory: data, eligibility: eligibility),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(kPluginHostUnavailableMessage), findsOneWidget);
    expect(find.text('插件管理'), findsNothing);
  });

  testWidgets('插件页列出内置声明式插件', (tester) async {
    // 插件页是网格：窗口太小时靠后的卡片不会构建，先把测试视口放大。
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final data = Directory.systemTemp.createTempSync(
      'dobuilder_tools_cleaner_',
    );
    addTearDown(() => deleteTempDirectory(data));
    await tester.runAsync(() async {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: data);
      await catalog.installFromDirectory(
        '$pluginSourceRoot/com.dobuilder.cleaner',
        allowReservedIds: true,
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ToolsPage(dataDirectory: data)),
      ),
    );
    await tester.pump();
    // 插件目录要读安装态、bundle 索引与 rootBundle：都是真实异步，且分多轮
    // 完成，widget 测试里要让事件循环反复跑起来。等目录加载结束再断言，避免
    // 命中加载前的 `PluginCatalog` 占位卡片而把在途加载留给下一个用例。
    for (var i = 0; i < 20 && find.text('加载中…').evaluate().isNotEmpty; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.text('加载中…'), findsNothing);
    expect(find.text('C 盘清理'), findsOneWidget);
    expect(find.text('系统信息'), findsNothing);
    // 主程序插件页保留「插件市场 / 插件管理」入口：前者下载安装插件，
    // 后者安装本地插件包并启停、回退、卸载。
    expect(find.text('插件管理'), findsOneWidget);
    expect(find.text('插件市场'), findsOneWidget);
  });

  testWidgets('插件页的插件管理入口可打开本地插件安装面板', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final data = Directory.systemTemp.createTempSync(
      'dobuilder_tools_manager_',
    );
    addTearDown(() => deleteTempDirectory(data));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ToolsPage(dataDirectory: data)),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 20 && find.text('加载中…').evaluate().isNotEmpty; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
    }
    await tester.pumpAndSettle();
    await tester.tap(find.text('插件管理'));
    await tester.pumpAndSettle();
    expect(find.text('安装本地插件…'), findsOneWidget);
    expect(find.text('插件管理'), findsNWidgets(2));
  });

  testWidgets('没有安装插件时插件页给出市场与本地安装入口', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final data = Directory.systemTemp.createTempSync('dobuilder_tools_empty_');
    addTearDown(() => deleteTempDirectory(data));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ToolsPage(dataDirectory: data)),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 20 && find.text('加载中…').evaluate().isNotEmpty; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.text('还没有安装插件'), findsOneWidget);
    expect(find.text('打开插件市场'), findsOneWidget);
    expect(find.text('安装本地插件'), findsOneWidget);
  });

  testWidgets('插件页挂载前收到的打开请求会在目录加载后补开声明式插件', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final data = Directory.systemTemp.createTempSync('dobuilder_tools_qr_');
    addTearDown(() => deleteTempDirectory(data));
    await tester.runAsync(() async {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: data);
      await catalog.installFromDirectory(
        '$pluginSourceRoot/com.dobuilder.qr_code',
        allowReservedIds: true,
      );
    });

    // 快捷入口在分区还没建好时就发请求：不能丢；旧短 id 别名也要能定位到
    // 随包分发的 com.dobuilder.qr_code。
    final controller = ToolsPageController()..openPlugin('qr_code');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ToolsPage(dataDirectory: data, controller: controller),
        ),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 20 && find.text('二维码生成').evaluate().isEmpty; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(find.text('二维码生成'), findsOneWidget);
    expect(find.text('生成二维码'), findsOneWidget);
  });

  testWidgets('声明式插件页把包内图片交给资源解析器', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final data = Directory.systemTemp.createTempSync('dobuilder_tools_image_');
    final source = Directory.systemTemp.createTempSync('dobuilder_image_src_');
    addTearDown(() async {
      await deleteTempDirectory(data);
      await deleteTempDirectory(source);
    });
    await tester.runAsync(() async {
      await File('${source.path}/manifest.json').writeAsString(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'apiVersion': 1,
          'id': 'com.example.image_demo',
          'name': '图片示例',
          'version': '1.0.0',
          'description': '验证插件页传递包内图片资源',
          'minAppVersion': '1.0.0',
          'uiKind': 'declarative',
          'compatibility': <String, Object?>{
            'roles': <Object?>[],
            'platforms': <Object?>[],
          },
          'ui': 'ui.json',
          'uses': <Object?>['ui.close'],
        }),
      );
      await File('${source.path}/ui.json').writeAsString(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'root': <String, Object?>{
            'type': 'column',
            'children': <Object?>[
              <String, Object?>{
                'type': 'image',
                'src': 'logo.png',
                'height': 'sm',
              },
            ],
          },
        }),
      );
      await File('${source.path}/logo.png').writeAsBytes(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
          '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
        ),
      );
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: data);
      await catalog.installFromDirectory(source.path);
    });

    final controller = ToolsPageController()
      ..openPlugin('com.example.image_demo');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ToolsPage(dataDirectory: data, controller: controller),
        ),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 20 && find.byType(Image).evaluate().isEmpty; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
    }
    await tester.pumpAndSettle();

    final image = tester.widget<Image>(find.byType(Image));
    final provider = image.image;
    expect(provider, isA<FileImage>());
    final file = (provider as FileImage).file.path.replaceAll('\\', '/');
    expect(file, contains('com.example.image_demo'));
    expect(file, endsWith('/logo.png'));
    await tester.runAsync(() async {
      await PluginCatalogService.instance.uninstall('com.example.image_demo');
    });
  });
}

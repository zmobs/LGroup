import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/services/apps/app_catalog_store.dart';
import 'package:lgroup_app_kit/services/apps/app_launch_service.dart';
import 'package:lgroup_app_kit/services/apps/app_manager_service.dart';
import 'package:lgroup_app_kit/widgets/app_skeleton.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';
import 'package:lgroup_app_kit/widgets/apps/app_advanced_settings_panel.dart';
import 'package:lgroup/screens/apps/app_detail_dialog.dart';
import 'package:lgroup/screens/apps_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/app_catalog_fixture.dart';

bool _detectionWarmed = false;

/// 弹窗里会读本机安装包配置（真实 IO），用有上限的 pump 代替
/// `pumpAndSettle`，避免真实异步未完成时一直等待。
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// 应用页的网格形态：公共库全部应用入库，灰色表示未订阅 / 未安装，
/// 点图标打开详情弹窗（订阅、安装、打开、高级设置）。
void main() {
  testWidgets('网格展示公共库全部应用，未订阅灰显，点开弹窗可订阅', (tester) async {
    final host = _AppTestHost.create();
    addTearDown(host.dispose);
    final definitions = loadTestDefinitions();
    expect(definitions, isNotEmpty);
    // 只有 CLI 的智能应用归到「智能体」、可选组件归到「可选组件」，都不进应用网格。
    final gridDefinitions = definitions
        .where(
          (definition) => !definition.isAgentOnly && !definition.isComponent,
        )
        .toList();
    expect(gridDefinitions, isNotEmpty);

    await host.pump(tester);

    for (final definition in gridDefinitions) {
      expect(find.text(definition.name), findsOneWidget);
    }
    expect(find.text('智能体'), findsOneWidget);
    expect(find.text('未订阅'), findsWidgets);

    final first = gridDefinitions.first;
    await tester.tap(find.text(first.name));
    await _settle(tester);

    // 点图标打开详情弹窗；管理类设置已移到「LGroup 管理台」，这里只有使用面。
    expect(find.byType(AppDetailDialog), findsOneWidget);
    expect(find.text('高级设置'), findsNothing);
  });

  testWidgets('应用页在副屏窄栏（360/420/460）无溢出且主操作可见', (tester) async {
    final host = _AppTestHost.create(definitions: loadTestDefinitions());
    addTearDown(host.dispose);

    await host.pump(
      tester,
      size: const Size(360, 720),
      paneRole: PaneRole.side,
    );
    expect(find.text('应用'), findsOneWidget);
    expect(find.text('重建环境'), findsOneWidget);
    expect(tester.takeException(), isNull);

    for (final width in <double>[420, 460]) {
      tester.view.physicalSize = Size(width, 720);
      await tester.pump();
      expect(tester.takeException(), isNull, reason: '副屏宽度 $width 下出现布局异常');
    }
  });

  testWidgets('未订阅且未安装的应用，未登录时给出「登录后订阅」', (tester) async {
    final demo = AppDefinition(
      id: 'demo',
      version: '1.0.0',
      name: '演示应用',
      description: '',
      source: AppSource.builtin,
    );
    final host = _AppTestHost.create(definitions: <AppDefinition>[demo]);
    addTearDown(host.dispose);

    await host.pump(tester);
    await tester.tap(find.text('演示应用'));
    await _settle(tester);

    expect(find.text('登录后订阅'), findsOneWidget);
    expect(find.text('未订阅'), findsWidgets);
  });

  testWidgets('已订阅且已安装的可启动应用可以直接打开', (tester) async {
    final jadx = loadTestDefinitions().firstWhere(
      (definition) => definition.id == 'jadx',
    );
    final host = _AppTestHost.create(
      subscribed: <AppDefinition>[jadx],
      installed: <AppDefinition>[jadx],
    );
    addTearDown(host.dispose);

    await host.pump(tester);

    expect(find.text('已安装'), findsOneWidget);
    await tester.tap(find.text(jadx.name));
    await _settle(tester);

    expect(find.text('打开'), findsOneWidget);
    await tester.tap(find.text('打开'));
    await _settle(tester);

    expect(host.launcher.opened, contains('jadx'));
  });

  testWidgets('只有 CLI 的智能应用归到智能体部分', (tester) async {
    final agentApp = AppDefinition(
      id: 'demo-agent',
      version: '1.0.0',
      name: '演示智能体',
      description: '',
      source: AppSource.builtin,
      kind: AppKind.smart,
      capabilityPack: 'demo',
    );
    final host = _AppTestHost.create(definitions: <AppDefinition>[agentApp]);
    addTearDown(host.dispose);

    await host.pump(tester);

    expect(find.text('智能体'), findsOneWidget);
    expect(find.text('演示智能体 智能体'), findsOneWidget);
    expect(find.text('未安装'), findsWidgets);
  });

  testWidgets('高级设置面板（管理台）保留安装包与在线安装区块', (tester) async {
    final git = loadTestDefinitions().firstWhere(
      (definition) => definition.id == 'git',
    );
    final host = _AppTestHost.create(subscribed: <AppDefinition>[git]);
    addTearDown(host.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: AppAdvancedSettingsPanel(
            definition: git,
            service: AppManagerService(host.dataDirectory),
            onChanged: () async {},
          ),
        ),
      ),
    );
    await _settle(tester);

    expect(find.text('${git.name} · 高级设置'), findsOneWidget);
    expect(find.text('静默参数'), findsOneWidget);
    expect(find.text('winget 安装'), findsWidgets);
  });

  testWidgets('可选组件不进应用网格，单独列出安装入口', (tester) async {
    final ffmpeg = AppDefinition(
      id: 'ffmpeg',
      version: '7.1.0',
      name: 'FFmpeg',
      description: '',
      source: AppSource.adminPublic,
      launchable: false,
      surfaces: const <AppSurface>[AppSurface.component],
      artifacts: const <AppArtifact>[
        AppArtifact(
          platform: AppArtifactTargets.windows,
          arch: AppArtifactTargets.x64,
          source: ArtifactSource.external,
          url: 'https://example.test/ffmpeg.zip',
          sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          size: 2048,
          format: ArtifactFormat.zip,
          unpackRoot: '',
          executable: 'bin/ffmpeg.exe',
        ),
      ],
    );
    final host = _AppTestHost.create(definitions: <AppDefinition>[ffmpeg]);
    addTearDown(host.dispose);

    await host.pump(tester);

    // 组件段出现，且没有落到「普通应用」网格里。
    expect(find.text('可选组件'), findsOneWidget);
    expect(find.text('FFmpeg'), findsOneWidget);
    expect(find.text('普通应用'), findsNothing);
    expect(find.text('安装 · 2 KB'), findsOneWidget);
  });
}

class _AppTestHost {
  _AppTestHost._({
    required this.dataDirectory,
    required this.store,
    required this.launcher,
  });

  final Directory dataDirectory;
  final AppCatalogStore store;
  final _FakeLaunchService launcher;

  static _AppTestHost create({
    List<AppDefinition> subscribed = const <AppDefinition>[],
    List<AppDefinition> installed = const <AppDefinition>[],
    List<AppDefinition>? definitions,
  }) {
    // 测试体跑在 FakeAsync 里，真实 IO 必须同步完成，否则 await 会一直挂住。
    final dataDirectory = Directory.systemTemp.createTempSync(
      'dobuilder_apps_page_',
    );
    final manifestFile = File(
      p.join(dataDirectory.path, 'apps', 'manifest.json'),
    );
    manifestFile.parent.createSync(recursive: true);
    manifestFile.writeAsStringSync(
      jsonEncode(<String, dynamic>{
        'revision': 1,
        'entries': <Map<String, dynamic>>[
          for (final definition in subscribed)
            <String, dynamic>{
              'appId': definition.id,
              'version': definition.version,
              'policy': 'pinned',
              'overrides': <String, dynamic>{},
            },
        ],
        'personalDefinitions': <dynamic>[],
        'lock': <String, dynamic>{},
      }),
      flush: true,
    );
    for (final definition in installed) {
      final installDir = p.join(
        dataDirectory.path,
        'apps',
        'store',
        definition.id,
        definition.version,
      );
      final marker = File(p.join(installDir, '.dobuilder-install.json'));
      marker.parent.createSync(recursive: true);
      marker.writeAsStringSync(
        jsonEncode(
          InstallState(
            appId: definition.id,
            version: definition.version,
            installDir: installDir,
          ).toJson(),
        ),
        flush: true,
      );
    }

    final store = AppCatalogStore(
      dataDirectory: dataDirectory,
      loadSnapshot: () {
        if (definitions == null) {
          return File('assets/apps/snapshot.json').readAsString();
        }
        return Future<String>.value(
          jsonEncode(<String, dynamic>{
            'revision': 1,
            'apps': <Map<String, dynamic>>[
              for (final definition in definitions) definition.toJson(),
            ],
          }),
        );
      },
    );
    return _AppTestHost._(
      dataDirectory: dataDirectory,
      store: store,
      launcher: _FakeLaunchService(store: store),
    );
  }

  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(1400, 1000),
    PaneRole? paneRole,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(store.load);
    // 应用探测会查 PATH 与 Windows 注册表（真实系统进程）；先在真实异步区
    // 预热整份目录，避免首帧并发探测落在测试假时钟里等待子进程。
    await tester.runAsync(() async {
      if (!_detectionWarmed) {
        final service = AppManagerService(dataDirectory);
        for (final app in testCatalog()) {
          await service.detect(app);
        }
        _detectionWarmed = true;
      }
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: paneRole == null
              ? AppsPage(
                  service: AppManagerService(dataDirectory),
                  appCatalog: store,
                  launchService: launcher,
                )
              : PaneViewport(
                  paneRole: paneRole,
                  child: AppsPage(
                    service: AppManagerService(dataDirectory),
                    appCatalog: store,
                    launchService: launcher,
                  ),
                ),
        ),
      ),
    );
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (find.byType(AppSkeleton).evaluate().isEmpty) {
        break;
      }
    }
    expect(find.byType(AppSkeleton), findsNothing);
  }

  void dispose() {
    store.dispose();
    if (dataDirectory.existsSync()) {
      dataDirectory.deleteSync(recursive: true);
    }
  }
}

class _FakeLaunchService extends AppLaunchService {
  _FakeLaunchService({required super.store});

  final List<String> opened = <String>[];

  @override
  Future<AppOpenResult> open(AppDefinition definition) async {
    opened.add(definition.id);
    return const AppOpenResult(ok: true, message: '已启动');
  }
}

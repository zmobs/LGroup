import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup/screens/terminal_satellite_apps_tab.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';

import 'support/app_catalog_host.dart';

const ChatDeviceStatus _device = ChatDeviceStatus(
  terminalId: 'term_mac',
  botId: 'bot_mac',
  name: 'Mac mini',
  platform: 'windows',
  online: true,
  capabilities: <String>['app.install', 'app.update', 'app.uninstall'],
  apps: <ChatAppStatus>[ChatAppStatus(appId: 'git', installed: false)],
);

void main() {
  late TestAppCatalogHost catalog;
  setUpAll(() async {
    catalog = await TestAppCatalogHost.create(
      subscribedAppIds: <String>['git'],
    );
  });
  tearDownAll(() => catalog.dispose());

  Widget wrap(
    ChatDeviceStatus device, {
    String platform = 'windows',
    Future<String?> Function(String actionId, Map<String, dynamic> args)?
    onDispatch,
  }) {
    return MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: Scaffold(
        body: catalog.wrap(
          Builder(
            builder: (context) => SatelliteAppsTab(
              device: device,
              platform: platform,
              onDispatch: onDispatch ?? (actionId, args) async => null,
            ),
          ),
        ),
      ),
    );
  }

  Map<String, dynamic> spec(String actionId, List<String> channels) =>
      <String, dynamic>{
        'id': actionId,
        'parameters': <String, dynamic>{
          'properties': <String, dynamic>{
            'channel': <String, dynamic>{'enum': channels},
          },
        },
      };

  testWidgets('应用标签页展示安装入口，确认框给出完整命令', (tester) async {
    await tester.pumpWidget(wrap(_device));
    await tester.pumpAndSettle();

    expect(find.text('Git'), findsOneWidget);
    expect(find.text('安装'), findsOneWidget);

    await tester.tap(find.text('安装'));
    await tester.pumpAndSettle();

    expect(find.textContaining('winget install --id Git.Git'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  testWidgets('分身离线时给出说明，不显示操作按钮', (tester) async {
    await tester.pumpWidget(
      wrap(
        const ChatDeviceStatus(
          terminalId: 'term_mac',
          botId: 'bot_mac',
          name: 'Mac mini',
          platform: 'windows',
          online: false,
          apps: <ChatAppStatus>[ChatAppStatus(appId: 'git', installed: false)],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('分身当前离线'), findsOneWidget);
    expect(find.text('安装'), findsNothing);
  });

  testWidgets('macOS 平台大小写/别名仍能命中 Deskflow 的官方 dmg 来源', (tester) async {
    for (final rawPlatform in <String>['macOS', 'darwin']) {
      final device = ChatDeviceStatus.tryParse(<String, dynamic>{
        'terminalId': 'term_mac',
        'botId': 'bot_mac',
        'name': 'Mac mini',
        'platform': rawPlatform,
        'online': true,
        'capabilities': <String>['app.install'],
        'capabilitySpecs': <dynamic>[
          spec('app.install', <String>['archive|macos|x64|dmg']),
        ],
        'apps': <dynamic>[
          <String, dynamic>{'id': 'deskflow', 'installed': false},
        ],
      });
      expect(device, isNotNull);
      await tester.pumpWidget(wrap(device!, platform: device.platform));
      await tester.pumpAndSettle();

      expect(find.text('Deskflow'), findsOneWidget);
      expect(find.text('没有在线渠道，需要安装包'), findsNothing);
      expect(find.textContaining('未安装 · 下载安装（Intel）'), findsOneWidget);
      expect(find.text('安装'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  });

  testWidgets('确认框展示 dmg 下载地址与 sha256，派发只传来源标识', (tester) async {
    final dispatched = <Map<String, Object?>>[];
    final device = ChatDeviceStatus.tryParse(<String, dynamic>{
      'terminalId': 'term_mac',
      'botId': 'bot_mac',
      'name': 'Mac mini',
      'platform': 'macos',
      'online': true,
      'capabilities': <String>['app.install', 'app.update'],
      'capabilitySpecs': <dynamic>[
        spec('app.install', <String>['archive|macos|x64|dmg']),
        spec('app.update', <String>['archive|macos|x64|dmg']),
      ],
      'apps': <dynamic>[
        <String, dynamic>{'id': 'deskflow', 'installed': false},
      ],
    });
    expect(device, isNotNull);
    await tester.pumpWidget(
      wrap(
        device!,
        platform: device.platform,
        onDispatch: (actionId, args) async {
          dispatched.add(<String, Object?>{'actionId': actionId, ...args});
          return null;
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('安装').first);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('deskflow-1.27.0-macos-x86_64.dmg'),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        '8aca3c77a1b16b9a3d6b8a380e5e38a0e6abf6d241bb32dcf3cf8b67abbff5d8',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('安装').last);
    await tester.pumpAndSettle();

    expect(dispatched, hasLength(1));
    expect(dispatched.single['actionId'], 'app.install');
    expect(dispatched.single['app'], 'deskflow');
    expect(dispatched.single['channel'], 'archive|macos|x64|dmg');
  });

  testWidgets('弹窗路由里由页面注入目录，仍能命中 dmg 在线来源', (tester) async {
    final device = ChatDeviceStatus.tryParse(<String, dynamic>{
      'terminalId': 'term_mac',
      'botId': 'bot_mac',
      'name': 'Mac mini',
      'platform': 'macos',
      'online': true,
      'capabilities': <String>['app.install'],
      'capabilitySpecs': <dynamic>[
        spec('app.install', <String>['archive|macos|x64|dmg']),
      ],
      'apps': <dynamic>[
        <String, dynamic>{'id': 'deskflow', 'installed': false},
      ],
    });
    expect(device, isNotNull);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: catalog.wrap(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () {
                  showDialog<void>(
                    context: context,
                    builder: (_) => SatelliteAppsTab(
                      device: device!,
                      platform: device.platform,
                      catalog: catalog.store,
                      onDispatch: (actionId, args) async => null,
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('没有在线渠道，需要安装包'), findsNothing);
    expect(find.textContaining('未安装 · 下载安装（Intel）'), findsOneWidget);
    expect(find.text('安装'), findsOneWidget);
  });

  testWidgets('旧分身没有声明 dmg 来源时不误派发', (tester) async {
    final device = ChatDeviceStatus.tryParse(<String, dynamic>{
      'terminalId': 'term_mac',
      'botId': 'bot_mac',
      'name': 'Mac mini',
      'platform': 'macos',
      'online': true,
      'capabilities': <String>['app.install'],
      'apps': <dynamic>[
        <String, dynamic>{'id': 'deskflow', 'installed': false},
      ],
    });
    expect(device, isNotNull);
    await tester.pumpWidget(wrap(device!, platform: device.platform));
    await tester.pumpAndSettle();

    expect(find.textContaining('需在本机安装（暂无远程在线渠道）'), findsOneWidget);
    expect(find.text('安装'), findsNothing);
  });
}

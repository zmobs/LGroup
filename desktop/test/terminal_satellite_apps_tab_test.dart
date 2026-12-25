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

  Widget wrap(ChatDeviceStatus device, {String platform = 'windows'}) {
    return MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: Scaffold(
        body: catalog.wrap(
          Builder(
            builder: (context) => SatelliteAppsTab(
              device: device,
              platform: platform,
              onDispatch: (actionId, args) async => null,
            ),
          ),
        ),
      ),
    );
  }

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

  testWidgets('macOS 平台大小写/别名仍能命中 Deskflow 的 brew 在线渠道', (tester) async {
    for (final rawPlatform in <String>['macOS', 'darwin']) {
      final device = ChatDeviceStatus.tryParse(<String, dynamic>{
        'terminalId': 'term_mac',
        'botId': 'bot_mac',
        'name': 'Mac mini',
        'platform': rawPlatform,
        'online': true,
        'capabilities': <String>['app.install'],
        'apps': <dynamic>[
          <String, dynamic>{'id': 'deskflow', 'installed': false},
        ],
      });
      expect(device, isNotNull);
      await tester.pumpWidget(wrap(device!, platform: device.platform));
      await tester.pumpAndSettle();

      expect(find.text('Deskflow'), findsOneWidget);
      expect(find.text('没有在线渠道，需要安装包'), findsNothing);
      expect(find.textContaining('未安装 · brew'), findsOneWidget);
      expect(find.text('安装'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  });

  testWidgets('弹窗路由里由页面注入目录，仍能命中 brew 在线渠道', (tester) async {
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
    expect(find.textContaining('未安装 · brew'), findsOneWidget);
    expect(find.text('安装'), findsOneWidget);
  });
}

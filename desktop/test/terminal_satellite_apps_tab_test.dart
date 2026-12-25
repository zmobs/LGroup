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
  apps: <ChatAppStatus>[
    ChatAppStatus(appId: 'git', installed: false),
  ],
);

void main() {
  late TestAppCatalogHost catalog;
  setUpAll(() async {
    catalog = await TestAppCatalogHost.create(subscribedAppIds: <String>['git']);
  });
  tearDownAll(() => catalog.dispose());

  Widget wrap(ChatDeviceStatus device) {
    return MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: Scaffold(
        body: catalog.wrap(
          Builder(
            builder: (context) => SatelliteAppsTab(
              device: device,
              platform: 'windows',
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

    expect(
      find.textContaining('winget install --id Git.Git'),
      findsOneWidget,
    );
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
          apps: <ChatAppStatus>[
            ChatAppStatus(appId: 'git', installed: false),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('分身当前离线'), findsOneWidget);
    expect(find.text('安装'), findsNothing);
  });
}

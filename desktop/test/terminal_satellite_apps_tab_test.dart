import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup/screens/terminal_satellite_apps_tab.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_app_kit/services/chat/chat_controller.dart';
import 'package:lgroup_app_kit/services/chat/daemon_chat_controller.dart';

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
    ChatController? chat,
  }) {
    return MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: Scaffold(
        body: catalog.wrap(
          Builder(
            builder: (context) => SatelliteAppsTab(
              device: device,
              platform: platform,
              chat: chat,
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

  Future<void> openAddDialog(WidgetTester tester) async {
    await tester.tap(find.text('新增应用'));
    await tester.pumpAndSettle();
  }

  testWidgets('应用区块以网格只展示已安装应用，新增应用列出未安装应用', (tester) async {
    const device = ChatDeviceStatus(
      terminalId: 'term_mac',
      botId: 'bot_mac',
      name: 'Mac mini',
      platform: 'windows',
      online: true,
      capabilities: <String>['app.install', 'app.update', 'app.uninstall'],
      apps: <ChatAppStatus>[
        ChatAppStatus(appId: 'git', installed: true),
        ChatAppStatus(appId: 'deskflow', installed: false),
      ],
    );
    await tester.pumpWidget(wrap(device));
    await tester.pumpAndSettle();

    expect(find.byType(GridView), findsOneWidget);
    expect(find.text('Git'), findsOneWidget);
    expect(find.text('已安装'), findsOneWidget);
    expect(find.text('Deskflow'), findsNothing);

    await openAddDialog(tester);
    final dialog = find.byType(Dialog);
    expect(
      find.descendant(of: dialog, matching: find.text('Git')),
      findsNothing,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('Deskflow')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('安装')),
      findsOneWidget,
    );
  });

  testWidgets('新增应用弹窗展示安装入口，确认框给出完整命令', (tester) async {
    await tester.pumpWidget(wrap(_device));
    await tester.pumpAndSettle();

    expect(find.byType(GridView), findsNothing);
    expect(find.text('Git'), findsNothing);

    await openAddDialog(tester);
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
    await tester.tap(find.text('新增应用'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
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
      await openAddDialog(tester);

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
    await openAddDialog(tester);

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
    await openAddDialog(tester);

    expect(find.text('没有在线渠道，需要安装包'), findsNothing);
    expect(find.textContaining('未安装 · 下载安装（Intel）'), findsOneWidget);
    expect(find.text('安装'), findsOneWidget);
  });

  testWidgets('重新打开/重建应用页时从聊天任务缓存恢复进度并禁用重复安装', (tester) async {
    const device = ChatDeviceStatus(
      terminalId: 'term_mac',
      botId: 'bot_mac',
      name: 'Mac mini',
      platform: 'windows',
      online: true,
      capabilities: <String>['app.install', 'app.update', 'app.uninstall'],
      apps: <ChatAppStatus>[ChatAppStatus(appId: 'git', installed: true)],
    );
    final now = DateTime.now().millisecondsSinceEpoch;
    final transport = _TaskListTransport(<Map<String, dynamic>>[
      <String, dynamic>{
        'taskId': 'tsk_git_1',
        'botId': 'bot_mac',
        'actionId': 'app.install',
        'app': 'git',
        'status': 'running',
        'note': 'Git 安装：下载 5/10 MB (50%)',
        'at': now,
      },
    ]);
    final chat = DaemonChatController(transport: transport);
    addTearDown(chat.dispose);
    await chat.connect();
    expect(chat.isConnected, isTrue);

    await tester.pumpWidget(wrap(device, chat: chat));
    await tester.pump();
    expect(find.textContaining('下载 5/10 MB'), findsOneWidget);
    expect(find.text('卸载'), findsNothing);
    expect(find.text('更新'), findsNothing);

    // 模拟弹窗关闭后重新打开：整棵应用页重建，状态从 ChatController 恢复。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(wrap(device, chat: chat));
    await tester.pump();
    expect(find.textContaining('下载 5/10 MB'), findsOneWidget);
    expect(find.text('卸载'), findsNothing);
    expect(find.text('更新'), findsNothing);
    expect(
      transport.requests.where((r) => r['cmd'] == 'chat.task.list'),
      isNotEmpty,
    );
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
    await openAddDialog(tester);

    expect(find.textContaining('需在本机安装（暂无远程在线渠道）'), findsOneWidget);
    expect(find.text('安装'), findsNothing);
  });

  testWidgets('本机工具区块展示发现结果，扫描按钮派发 device.tools.discover', (tester) async {
    const device = ChatDeviceStatus(
      terminalId: 'term_linux',
      botId: 'bot_linux',
      name: 'Linux 分身',
      platform: 'linux',
      online: true,
      capabilities: <String>['device.tools.discover'],
      tools: <ChatDiscoveredTool>[
        ChatDiscoveredTool(name: 'rsync', version: '3.2.7', appId: 'rsync'),
        ChatDiscoveredTool(name: 'tar', version: '1.35'),
      ],
    );
    final dispatched = <String>[];
    await tester.pumpWidget(
      wrap(
        device,
        platform: 'linux',
        onDispatch: (actionId, args) async {
          dispatched.add(actionId);
          return null;
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('本机工具'), findsOneWidget);
    expect(find.text('rsync'), findsOneWidget);
    expect(find.text('3.2.7'), findsOneWidget);
    expect(find.text('tar'), findsOneWidget);
    expect(find.text('受管应用'), findsOneWidget);

    await tester.tap(find.text('扫描本机工具'));
    await tester.pumpAndSettle();
    expect(dispatched, <String>['device.tools.discover']);
  });

  testWidgets('旧分身不支持工具扫描时按钮禁用并给出提示', (tester) async {
    await tester.pumpWidget(wrap(_device));
    await tester.pumpAndSettle();

    final button = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text('扫描本机工具'),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton),
      ),
    );
    expect(button.onPressed, isNull);
    expect(find.textContaining('这台分身版本较旧或当前离线'), findsOneWidget);
  });
}

class _TaskListTransport implements ChatControlTransport {
  _TaskListTransport(this.tasks);

  final List<Map<String, dynamic>> tasks;
  final List<Map<String, dynamic>> requests = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> send(Map<String, dynamic> request) async {
    requests.add(request);
    switch (request['cmd']) {
      case 'chat.status':
        return <String, dynamic>{
          'ok': true,
          'data': <String, dynamic>{
            'terminalId': 't1',
            'hasCredentials': true,
            'displayName': '主终端',
            'room': 'lobby',
            'state': 'connected',
          },
        };
      case 'chat.task.list':
        return <String, dynamic>{
          'ok': true,
          'data': <String, dynamic>{'tasks': tasks},
        };
      default:
        return <String, dynamic>{'ok': true, 'data': <String, dynamic>{}};
    }
  }

  @override
  Future<ChatControlEvents> subscribe() async => _EmptyEvents();
}

class _EmptyEvents implements ChatControlEvents {
  @override
  Stream<Map<String, dynamic>> get events =>
      const Stream<Map<String, dynamic>>.empty();

  @override
  Future<void> close() async {}
}

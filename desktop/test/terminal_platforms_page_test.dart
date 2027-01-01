import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';
import 'package:lgroup/screens/hub_install_code_client.dart';
import 'package:lgroup/screens/terminal_platforms_page.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/chat/account_service.dart';
import 'package:lgroup_app_kit/services/chat/terminal_provision_service.dart';
import 'package:lgroup_app_kit/services/chat/chat_credentials_store.dart';
import 'package:lgroup_app_kit/services/chat/chat_service.dart';
import 'package:lgroup_app_kit/services/chat/enroll_service.dart';
import 'package:lgroup_app_kit/services/chat/lan_direct_status.dart';
import 'package:lgroup_app_kit/services/chat/pairing_service.dart';
import 'package:lgroup_app_kit/services/chat/chat_controller.dart';
import 'package:lgroup_app_kit/services/chat/ssh_maintenance_key.dart';
import 'package:lgroup_app_kit/services/hub/hub_chat_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/app_catalog_host.dart';
import 'support/temp_dir.dart';

/// 「终端平台」页是终端的唯一入口：每个平台下面列出它的全部实例（名额），
/// 未接入的也要在，并且就地给配对码和「下一步」。
///
/// 这里用假名额接口守住四件事：未接入的名额不再凭空消失、待配对的码直接显示在
/// 实例行下面、已绑定但从没上线的「幽灵设备」能被认出来、点详情能看身份信息。
void main() {
  late Directory dataDirectory;

  late TestAppCatalogHost catalog;
  setUpAll(() async {
    catalog = await TestAppCatalogHost.create();
  });
  tearDownAll(() => catalog.dispose());

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp(
      'dobuilder_terminal_platforms_',
    );
  });

  tearDown(() async {
    await deleteTempDirectory(dataDirectory);
  });

  Widget buildPage(
    PairingService service, {
    EnrollService? enrollService,
    ChatController? chatService,
    ValueChanged<String>? onOpenComplexTask,
    String userId = '',
    VoidCallback? onOpenAccount,
    ArtifactIndexService? artifactsService,
    AccountController? account,
    HubInstallCodeClient? installCodeClient,
  }) {
    return MaterialApp(
      theme: buildAppTheme(Brightness.light),
      // 页面本身只返回 Padding（Scaffold 由主壳提供），但提示条要靠
      // ScaffoldMessenger 找到 Scaffold，测试里补一个，和主壳行为一致。
      home: Scaffold(
        body: TerminalPlatformsPage(
          dataDirectory: dataDirectory,
          service: service,
          enrollService: enrollService,
          chatService: chatService,
          account: account,
          installCodeClient: installCodeClient,
          onOpenComplexTask: onOpenComplexTask,
          onOpenAccount: onOpenAccount,
          artifactsService: artifactsService,
          credentialsLoader: () async => ChatCredentialsRead(
            fileExists: true,
            credentials: ChatCredentials(
              serverUrl: 'https://chat.test.dev',
              terminalId: 'term_primary',
              token: 'primary-token',
              userId: userId,
            ),
          ),
        ),
      ),
    );
  }

  PairingService slotsService(
    List<Map<String, dynamic>> slots, {
    Map<String, dynamic>? limits,
  }) {
    return PairingService(
      client: MockClient(
        (_) async => http.Response(
          jsonEncode(<String, dynamic>{
            'room': 'lobby',
            'slots': slots,
            'limits': ?limits,
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        ),
      ),
    );
  }

  http.Response jsonResponse(Object body) {
    return http.Response(
      jsonEncode(body),
      200,
      headers: <String, String>{'content-type': 'application/json'},
    );
  }

  ArtifactIndexService artifactsService(List<Map<String, dynamic>> artifacts) {
    return ArtifactIndexService(
      client: MockClient((request) async {
        if (request.method == 'GET' &&
            request.url.path == '/api/artifacts/latest') {
          return jsonResponse(<String, dynamic>{'artifacts': artifacts});
        }
        return http.Response('not found', 404);
      }),
    );
  }

  // 页面每 20 秒轮询一次在线实例，pumpAndSettle 会一直有新帧而超时；
  // 只推几帧固定时间，让首屏与弹窗动画落定。
  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
  }

  /// 大屏：一页要放下五块平台卡片和配对面板。
  void useLargeSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(1280, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('不可见时不读取名额，变为可见后才加载', (tester) async {
    var loads = 0;
    Widget page(bool active) {
      return MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: TerminalPlatformsPage(
          dataDirectory: dataDirectory,
          isActive: active,
          service: slotsService(<Map<String, dynamic>>[]),
          credentialsLoader: () async {
            loads++;
            return const ChatCredentialsRead(fileExists: false);
          },
        ),
      );
    }

    await tester.pumpWidget(page(false));
    await tester.pump();
    expect(loads, 0);

    await tester.pumpWidget(page(true));
    await tester.pump();
    expect(loads, 1);
  });

  testWidgets('页头的「能力手册」按钮整页打开能力手册', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: TerminalPlatformsPage(
            dataDirectory: dataDirectory,
            isActive: false,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('能力手册'), findsOneWidget);

    await tester.tap(find.text('能力手册'));
    await tester.pumpAndSettle();
    expect(find.text('还没有能力目录'), findsOneWidget);
    expect(find.byTooltip('返回'), findsOneWidget);

    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('还没有能力目录'), findsNothing);
  });

  testWidgets('未接入的实例也列在对应平台下面，点卡片弹出安装入口', (tester) async {
    useLargeSurface(tester);
    await tester.pumpWidget(
      buildPage(
        slotsService(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'slot_primary',
            'label': '主力端 PC',
            'platform': 'windows',
            'isPrimary': true,
            'terminalId': 'term_primary',
            'status': 'online',
            'hostname': 'DESKTOP-01',
            'ip': '192.168.1.2',
            'version': '1.2.3',
          },
          <String, dynamic>{
            'id': 'slot_linux_a',
            'label': '云服务器',
            'platform': 'linux',
            'terminalId': 'term_linux_a',
            'status': 'online',
            'hostname': 'debian-box',
            'ip': '192.168.1.8',
          },
          // 刚装好还没配对的那台：以前会被过滤掉，只剩聊天室弹窗一个入口。
          <String, dynamic>{
            'id': 'slot_mac',
            'label': 'Mac mini',
            'platform': 'macos',
            'status': 'unclaimed',
          },
        ]),
      ),
    );
    await pumpPage(tester);

    // 缩略态：名称与状态一直在；主机名、提示与操作要展开才出现。
    expect(find.text('云服务器'), findsOneWidget);
    expect(find.text('Mac mini'), findsOneWidget);
    expect(find.text('未接入'), findsOneWidget);
    expect(find.text('主力端 PC'), findsOneWidget);
    // 本机那一行按凭据里的 terminalId 认，而不是按平台猜。
    expect(find.text('本机'), findsOneWidget);
    expect(find.textContaining('debian-box'), findsNothing);

    await tester.tap(find.text('云服务器'), warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.textContaining('debian-box'),
      findsNothing,
      reason: '主机名等身份信息只在「详情」弹窗里，不进弹窗摘要',
    );
    expect(find.text('关闭'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.text('Mac mini'), warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('一键安装'), findsOneWidget);
    expect(find.text('生成一键安装命令'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('待配对的实例点开后用一键安装命令展示有效码', (tester) async {
    useLargeSurface(tester);
    final expiresAt = DateTime.now().add(const Duration(minutes: 4));
    await tester.pumpWidget(
      buildPage(
        slotsService(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'slot_mac',
            'label': 'Mac mini',
            'platform': 'macos',
            'status': 'pairing',
            'codeExpiresAt': expiresAt.millisecondsSinceEpoch,
            'pairingCode': '428137',
          },
        ]),
      ),
    );
    await pumpPage(tester);

    expect(find.text('待配对'), findsOneWidget);

    await tester.tap(find.text('Mac mini'), warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 配对码内嵌在一键安装命令里；手动配对面板折叠保留。
    expect(find.textContaining('428137'), findsOneWidget);
    expect(find.text('复制安装命令'), findsOneWidget);
    expect(find.text('换一条'), findsOneWidget);

    // 换码等低频操作收进「更多」菜单，不再平铺成一排按钮。
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('换一条码'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.text('手动配对（没有一键安装时）'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // 6 位码分三组显示，与服务端回读的码一致。
    expect(find.text('428 137'), findsOneWidget);
    expect(find.text('复制配对串'), findsOneWidget);

    // 收起页面，让倒计时定时器随控件一起销毁。
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('已绑定但从未上线的设备给出「重新配对」而不是干等', (tester) async {
    useLargeSurface(tester);
    await tester.pumpWidget(
      buildPage(
        slotsService(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'slot_mac',
            'label': 'Mac mini',
            'platform': 'macos',
            'terminalId': 'term_mac',
            'status': 'offline',
            'lastSeenAt': null,
          },
        ]),
      ),
    );
    await pumpPage(tester);

    expect(find.text('已绑定 · 从未上线'), findsOneWidget);
    // 缩略态只有状态词，下一步与按钮在展开区。
    expect(find.text('重新配对'), findsNothing);

    await tester.tap(find.text('Mac mini'), warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 重新配对收进「更多」菜单，先展开菜单再断言。
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('重新配对'), findsOneWidget);
    expect(find.textContaining('凭据没存下来'), findsWidgets);
  });

  testWidgets('点详情打开设备信息弹窗', (tester) async {
    useLargeSurface(tester);
    await tester.pumpWidget(
      buildPage(
        slotsService(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'slot_linux_a',
            'label': '云服务器',
            'platform': 'linux',
            'terminalId': 'term_linux_a',
            'status': 'online',
            'hostname': 'debian-box',
            'ip': '192.168.1.8',
            'remoteIp': '203.0.113.9',
            'version': '1.2.3',
          },
        ]),
      ),
    );
    await pumpPage(tester);

    // 「详情」在展开区，先点行展开。
    await tester.tap(find.text('云服务器'));
    await tester.pump();
    await tester.tap(find.text('详情'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('主机名'), findsOneWidget);
    expect(find.text('debian-box'), findsOneWidget);
    expect(find.text('本机 192.168.1.8 · 公网 203.0.113.9'), findsOneWidget);
    expect(find.text('v1.2.3'), findsWidgets);
    expect(find.text('term_linux_a'), findsOneWidget);
  });

  testWidgets('分身网格上方展示最新产物与版本分布（含构建日期）', (tester) async {
    useLargeSurface(tester);
    final builtAt = DateTime(2026, 12, 13, 8, 30).millisecondsSinceEpoch;
    await tester.pumpWidget(
      buildPage(
        slotsService(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'slot_linux_a',
            'label': '云服务器',
            'platform': 'linux',
            'terminalId': 'term_linux_a',
            'status': 'online',
            'version': '0.1.0+abc1234.20261213',
          },
          <String, dynamic>{
            'id': 'slot_linux_b',
            'label': '旧分身',
            'platform': 'linux',
            'terminalId': 'term_linux_b',
            'status': 'online',
            'version': '0.1.0+def5678.20261101',
          },
        ]),
        artifactsService: artifactsService(<Map<String, dynamic>>[
          <String, dynamic>{
            'platform': 'linux',
            'arch': 'x64',
            'kind': 'agent',
            'sha': 'abc1234deadbeef',
            'file': 'agent.tar.gz',
            'size': 1024,
            'sha256': 'a' * 64,
            'builtAt': builtAt,
            'runner': 'ubuntu-22.04',
          },
        ]),
      ),
    );
    await pumpPage(tester);

    expect(find.text('分身版本'), findsOneWidget);
    // 最新产物带构建日期（MM-dd HH:mm，本地时区）。
    expect(find.textContaining('最新 abc1234'), findsOneWidget);
    expect(find.textContaining('构建 12-13'), findsOneWidget);
    // 一台一致、一台待升级：版本条与顶部徽标都会出现这句。
    expect(find.textContaining('1 台一致'), findsOneWidget);
    expect(find.textContaining('1 台待升级'), findsWidgets);
    expect(find.textContaining('运行 1×abc1234 / 1×def5678'), findsOneWidget);
  });

  testWidgets('分身卡片只显示摘要，点开弹窗看操作，关闭后回到网格', (tester) async {
    useLargeSurface(tester);
    await tester.pumpWidget(
      buildPage(
        slotsService(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'slot_linux_a',
            'label': '云服务器',
            'platform': 'linux',
            'terminalId': 'term_linux_a',
            'status': 'online',
            'hostname': 'debian-box',
            'ip': '192.168.1.8',
            'version': '1.2.3',
          },
        ]),
      ),
    );
    await pumpPage(tester);

    // 卡片只展示摘要：主机名、操作都不占地方，也没有内联展开箭头。
    expect(find.text('云服务器'), findsOneWidget);
    expect(find.text('在线'), findsOneWidget);
    expect(find.textContaining('debian-box'), findsNothing);
    expect(find.text('详情'), findsNothing);
    expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);

    await tester.tap(find.text('云服务器'), warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 点卡片弹窗：操作都在弹窗里；主机名等身份信息仍在详情弹窗里。
    expect(find.textContaining('debian-box'), findsNothing);
    expect(find.text('详情'), findsOneWidget);
    expect(find.text('派发'), findsNothing);
    expect(find.text('关闭'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('debian-box'), findsNothing);
    expect(find.text('详情'), findsNothing);
    expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
  });

  testWidgets('分身网格展示云端 / 局域网直连 / SSH 三条通道状态', (tester) async {
    useLargeSurface(tester);
    final service = slotsService(<Map<String, dynamic>>[
      <String, dynamic>{
        'id': 'slot_mac',
        'label': 'Mac mini',
        'platform': 'macos',
        'terminalId': 'term_mac',
        'status': 'online',
        'online': true,
        'ip': '192.168.1.9',
        'ssh': <String, dynamic>{
          'status': 'ready',
          'user': 'mac',
          'port': 22,
          'fingerprint': 'SHA256:abc',
          'note': '',
        },
      },
      <String, dynamic>{
        'id': 'slot_linux',
        'label': '云服务器',
        'platform': 'linux',
        'terminalId': 'term_linux',
        'status': 'offline',
        'ssh': <String, dynamic>{'status': 'unavailable', 'port': 22},
      },
    ]);
    final chat = _FakeChatService(
      const <ChatDeviceStatus>[],
      lanDirect: const LanDirectSnapshot(
        discoveredTerminalIds: <String>{'term_mac'},
      ),
    );
    await tester.pumpWidget(buildPage(service, chatService: chat));
    await pumpPage(tester);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();

    expect(find.text('云端 在线'), findsOneWidget);
    expect(find.text('直连 已发现'), findsOneWidget);
    expect(find.text('SSH 已开启'), findsOneWidget);
    expect(find.text('云端 离线'), findsOneWidget);
    expect(find.text('直连 不可用'), findsOneWidget);
    expect(find.text('SSH 未就绪'), findsOneWidget);

    // 直连建链后卡片同步更新为「已直连」，不改写云端在线判定。
    chat.setLanDirect(
      const LanDirectSnapshot(
        discoveredTerminalIds: <String>{'term_mac'},
        connectedTerminalId: 'term_mac',
      ),
    );
    await tester.pump();
    expect(find.text('直连 已直连'), findsOneWidget);
    expect(find.text('云端 在线'), findsOneWidget);
  });

  testWidgets('详情弹窗不再重复展示分身上报的应用状态快照', (tester) async {
    useLargeSurface(tester);
    final service = slotsService(<Map<String, dynamic>>[
      <String, dynamic>{
        'id': 'slot_mac',
        'label': 'Mac mini',
        'platform': 'macos',
        'terminalId': 'term_mac',
        'status': 'online',
        'online': true,
        'lastSeenAt': DateTime.now().millisecondsSinceEpoch,
      },
    ]);
    final chat = _FakeChatService(<ChatDeviceStatus>[
      const ChatDeviceStatus(
        terminalId: 'term_mac',
        botId: 'bot_slot_mac',
        slotId: 'slot_mac',
        name: 'Mac mini',
        online: true,
        ready: true,
        capabilities: <String>['app.status'],
        apps: <ChatAppStatus>[
          ChatAppStatus(appId: 'workbuddy', installed: true),
          ChatAppStatus(appId: 'opencode', installed: false),
        ],
      ),
    ]);
    await tester.pumpWidget(
      catalog.wrap(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: TerminalPlatformsPage(
              dataDirectory: dataDirectory,
              service: service,
              chatService: chat,
              credentialsLoader: () async => const ChatCredentialsRead(
                fileExists: true,
                credentials: ChatCredentials(
                  serverUrl: 'https://chat.test.dev',
                  terminalId: 'term_primary',
                  token: 'primary-token',
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await pumpPage(tester);
    await tester.tap(find.text('Mac mini'));
    await pumpPage(tester);
    await tester.tap(find.text('详情'));
    await pumpPage(tester);

    expect(find.text('本机应用'), findsNothing);
    expect(find.text('WorkBuddy · 已安装'), findsNothing);
    expect(find.text('OpenCode · 未安装'), findsNothing);
    // 卫星应用页发起任务查询带 5s 超时，推进假时钟让超时定时器落盘。
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('房间推送设备上线后立刻补拉名额，不等 20 秒轮询', (tester) async {
    useLargeSurface(tester);
    // 用列表当计数器：MockClient 的闭包里要改它，final 局部变量才能过 lint。
    final requests = <int>[];
    // 第一次读还是旧状态（设备刚上线，服务端 D1 的 online 还没写完），
    // 补拉那一次才是 online——正是真实时序。
    final service = PairingService(
      client: MockClient((_) async {
        requests.add(1);
        return http.Response(
          jsonEncode(<String, dynamic>{
            'room': 'lobby',
            'slots': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'slot_mac',
                'label': 'Mac mini',
                'platform': 'macos',
                'terminalId': 'term_mac',
                'status': requests.length == 1 ? 'offline' : 'online',
                'lastSeenAt': DateTime.now().millisecondsSinceEpoch,
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      }),
    );
    final chat = _FakeChatService(<ChatDeviceStatus>[
      const ChatDeviceStatus(
        terminalId: 'term_mac',
        botId: 'bot_slot_mac',
        slotId: 'slot_mac',
        name: 'Mac mini',
        online: false,
      ),
    ]);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: TerminalPlatformsPage(
          dataDirectory: dataDirectory,
          service: service,
          chatService: chat,
          credentialsLoader: () async => const ChatCredentialsRead(
            fileExists: true,
            credentials: ChatCredentials(
              serverUrl: 'https://chat.test.dev',
              terminalId: 'term_primary',
              token: 'primary-token',
            ),
          ),
        ),
      ),
    );
    await pumpPage(tester);
    expect(requests, hasLength(1));
    expect(find.text('离线'), findsOneWidget);

    // 房间推送：值守的无头 Agent 连上来了。
    chat.setDevices(<ChatDeviceStatus>[
      const ChatDeviceStatus(
        terminalId: 'term_mac',
        botId: 'bot_slot_mac',
        slotId: 'slot_mac',
        name: 'Mac mini',
        online: true,
      ),
    ]);
    await tester.pump();
    // 补拉留了 1 秒余量：服务端先广播 device_status，后写 D1 的名额状态。
    await tester.pump(const Duration(milliseconds: 1100));
    await tester.pump(const Duration(milliseconds: 200));

    expect(requests, hasLength(2), reason: '上下线推送应触发一次即时补拉');
    expect(find.text('在线'), findsWidgets);

    // 收起页面，让轮询定时器随控件一起销毁。
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('已登记设备号的实例显示连接入口，点注册信息可整体提交 extra', (tester) async {
    useLargeSurface(tester);
    final bodies = <Map<String, dynamic>>[];
    final service = PairingService(
      client: MockClient((request) async {
        if (request.url.path.endsWith('/update')) {
          bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
          return http.Response(
            jsonEncode(<String, dynamic>{'ok': true}),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }
        return http.Response(
          jsonEncode(<String, dynamic>{
            'room': 'lobby',
            'slots': <dynamic>[
              <String, dynamic>{
                'id': 'slot_mac',
                'label': 'Mac mini',
                'platform': 'macos',
                'terminalId': 'term_mac',
                'status': 'online',
                'online': true,
                'extra': <String, String>{'rustdesk.id': '123456789'},
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      }),
    );

    await tester.pumpWidget(buildPage(service));
    await pumpPage(tester);

    // 展开实例才能看到操作区。
    await tester.tap(find.text('Mac mini'));
    await pumpPage(tester);

    // 连接与注册信息收进「更多」菜单，先展开菜单。
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await pumpPage(tester);
    expect(find.text('RustDesk 连接'), findsOneWidget);

    await tester.tap(find.text('注册信息'));
    await pumpPage(tester);
    expect(find.text('RustDesk 设备号'), findsOneWidget);
    expect(find.text('Deskflow 主控地址'), findsNothing);
    await tester.enterText(find.byType(TextField).first, '987654321');
    await tester.tap(find.text('保存'));
    await pumpPage(tester);

    expect(bodies, hasLength(1));
    expect(bodies.first['extra'], <String, String>{'rustdesk.id': '987654321'});

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('在线但不可执行复杂任务的分身要标出原因，复杂任务挂在实例下可点开', (tester) async {
    useLargeSurface(tester);
    final now = DateTime.now().millisecondsSinceEpoch;
    final opened = <String>[];
    final chat = _FakeChatService(
      <ChatDeviceStatus>[
        ChatDeviceStatus(
          terminalId: 'term_mac',
          botId: 'bot_slot_mac',
          slotId: 'slot_mac',
          name: 'Mac mini',
          kind: ChatDeviceKind.satellite,
          online: true,
          ready: true,
          capabilities: const <String>['tasks.list'],
          version: '0.1.0+15d3123.20261214',
        ),
      ],
      topics: <ChatTopic>[
        ChatTopic(
          id: 'top_complex',
          name: 'WorkBuddy · DoBuilder',
          nameSource: 'auto',
          origin: 'manual',
          appId: 'workbuddy',
          kind: ChatTopicKind.complex,
          actionId: 'workbuddy.run',
          projectId: 'proj_1',
          participants: const <String>['term_mac'],
          status: 'open',
          createdBy: 'term_primary',
          createdAt: now,
          lastActiveAt: now,
        ),
      ],
    );

    await tester.pumpWidget(
      buildPage(
        slotsService(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'slot_mac',
            'label': 'Mac mini',
            'platform': 'macos',
            'terminalId': 'term_mac',
            'status': 'online',
            'online': true,
          },
        ]),
        chatService: chat,
        onOpenComplexTask: opened.add,
      ),
    );
    await pumpPage(tester);

    // 在线与「能执行复杂任务」分开说：无头 Agent 没有 app.invoke。
    expect(find.text('未开放「调用应用」'), findsOneWidget);

    await tester.tap(find.text('Mac mini'));
    await pumpPage(tester);

    expect(find.text('远程应用会话'), findsOneWidget);
    expect(find.text('WorkBuddy · DoBuilder'), findsOneWidget);

    await tester.tap(find.text('WorkBuddy · DoBuilder'));
    expect(opened, <String>['top_complex']);

    // 卫星应用页发起任务查询带 5s 超时，推进假时钟让超时定时器落盘。
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('主终端两个槽位占一行，分身按 4 列网格展示', (tester) async {
    useLargeSurface(tester);
    await tester.pumpWidget(
      buildPage(
        slotsService(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'slot_primary',
            'label': '主力端 PC',
            'platform': 'windows',
            'isPrimary': true,
            'primaryKind': 'desktop',
            'terminalId': 'term_primary',
            'status': 'online',
            'hostname': 'DESKTOP-01',
          },
        ]),
      ),
    );
    await pumpPage(tester);

    // 主终端两个槽位固定占一行：桌面 + 移动；未登录的一侧只显示空槽位。
    expect(find.text('主终端席位'), findsOneWidget);
    expect(find.text('桌面主终端'), findsOneWidget);
    expect(find.text('移动主终端'), findsOneWidget);
    expect(find.text('主力端 PC'), findsOneWidget);
    expect(find.textContaining('这个槽位还没有终端接入'), findsOneWidget);
    // 桌面槽位显示实际平台，移动槽位未接入时不显示在线状态。
    expect(find.text('Windows'), findsOneWidget);

    // 分身去掉平台分组，直接网格展示 4 个空席位。
    expect(find.text('分身网格'), findsOneWidget);
    expect(find.text('Mac mini'), findsNothing);
    expect(find.text('空席位'), findsNWidgets(4));
    expect(find.text('添加分身'), findsNWidgets(4));

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('页面只展示主终端席位与分身网格，不再展示限额', (tester) async {
    useLargeSurface(tester);
    final chat = _FakeChatService(
      <ChatDeviceStatus>[
        const ChatDeviceStatus(
          terminalId: 'term_primary',
          botId: 'bot_primary',
          name: '主力端 PC',
          kind: ChatDeviceKind.primary,
          online: true,
          ready: true,
        ),
        const ChatDeviceStatus(
          terminalId: 'term_harmony',
          botId: 'bot_harmony',
          name: '鸿蒙手机',
          kind: ChatDeviceKind.primary,
          online: true,
          ready: true,
        ),
      ],
      self: const ChatMember(id: 'term_primary', name: '主力端 PC'),
      control: const ChatControlLease(
        holderTerminalId: 'term_primary',
        holderOnline: true,
        epoch: 2,
        deviceLabel: '主力端 PC',
      ),
      holdsControl: true,
    );
    await tester.pumpWidget(
      buildPage(
        slotsService(
          <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'slot_primary',
              'label': '主力端 PC',
              'platform': 'windows',
              'isPrimary': true,
              'terminalId': 'term_primary',
              'status': 'online',
            },
            <String, dynamic>{
              'id': 'slot_harmony',
              'label': '鸿蒙手机',
              'platform': 'harmonyos',
              'isPrimary': true,
              'terminalId': 'term_harmony',
              'status': 'online',
            },
            <String, dynamic>{
              'id': 'slot_mac',
              'label': 'Mac mini',
              'platform': 'macos',
              'terminalId': 'term_mac',
              'status': 'online',
            },
            <String, dynamic>{
              'id': 'slot_linux',
              'label': '云服务器',
              'platform': 'linux',
              'status': 'unclaimed',
            },
          ],
          limits: <String, dynamic>{
            'satellites': 4,
            'used': 2,
            'remaining': 2,
            'primaries': 2,
            'primaryUsed': 2,
            'primaryRemaining': 0,
          },
        ),
        chatService: chat,
      ),
    );
    await pumpPage(tester);

    expect(find.text('主终端席位'), findsOneWidget);
    expect(find.text('分身网格'), findsOneWidget);
    // 顶部限额卡已移除：不再出现账号资源、配额与激活摘要。
    expect(find.text('当前账号'), findsNothing);
    expect(find.text('主终端实例'), findsNothing);
    expect(find.text('分身实例'), findsNothing);
    // 主终端实例行：激活者标「激活」，另一台在线主终端标「待机」。
    expect(find.text('激活'), findsOneWidget);
    expect(find.text('待机'), findsOneWidget);
    // 账号资源卡的说明文字随卡一起移除。
    expect(find.textContaining('账号拥有全部终端实例'), findsNothing);
    expect(find.text('主终端席位'), findsOneWidget);
    expect(find.text('桌面主终端'), findsOneWidget);
    expect(find.text('移动主终端'), findsOneWidget);
    expect(find.text('分身网格'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('账号资源卡已移除：不再展示账号标识与账号页入口', (tester) async {
    useLargeSurface(tester);
    await tester.pumpWidget(
      buildPage(
        slotsService(<Map<String, dynamic>>[]),
        userId: 'usr_owner',
        onOpenAccount: () {},
      ),
    );
    await pumpPage(tester);

    expect(find.text('当前账号'), findsNothing);
    expect(find.text('usr_owner'), findsNothing);
    expect(find.text('账号页'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('页头显示平台与账号范围说明', (tester) async {
    useLargeSurface(tester);
    await tester.pumpWidget(
      buildPage(
        slotsService(
          <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'slot_a',
              'label': 'Mac mini',
              'platform': 'macos',
              'terminalId': null,
              'status': 'unclaimed',
            },
            <String, dynamic>{
              'id': 'slot_b',
              'label': '云服务器',
              'platform': 'linux',
              'terminalId': null,
              'status': 'unclaimed',
            },
          ],
          limits: <String, dynamic>{'satellites': 4, 'used': 2, 'remaining': 2},
        ),
      ),
    );
    await pumpPage(tester);

    expect(find.textContaining('账号下的分身实例：选择实现、分配平台、下发安装'), findsOneWidget);
    expect(find.text('2 / 4'), findsNothing);
    expect(find.textContaining('已满'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('实例已满时「新增分身」置灰，不打开表单', (tester) async {
    useLargeSurface(tester);
    await tester.pumpWidget(
      buildPage(
        slotsService(
          <Map<String, dynamic>>[
            for (final entry in <(String, String)>[
              ('Mac mini', 'macos'),
              ('云服务器', 'linux'),
              ('客厅平板', 'macos'),
              ('备用机', 'linux'),
            ])
              <String, dynamic>{
                'id': 'slot_${entry.$1}',
                'label': entry.$1,
                'platform': entry.$2,
                'terminalId': null,
                'status': 'unclaimed',
              },
          ],
          limits: <String, dynamic>{'satellites': 4, 'used': 4, 'remaining': 0},
        ),
      ),
    );
    await pumpPage(tester);

    // 满额时按钮置灰：不再展示 4/4 限额，也不弹表单。
    expect(find.text('4 / 4'), findsNothing);
    final addButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '新增分身'),
    );
    expect(addButton.onPressed, isNull);
    await tester.tap(find.text('新增分身'));
    await tester.pump();
    expect(find.text('新增分身实例'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('激活主终端可指定在线继任移交控制权', (tester) async {
    useLargeSurface(tester);
    final chat = _FakeChatService(
      <ChatDeviceStatus>[
        const ChatDeviceStatus(
          terminalId: 'term_primary',
          botId: 'bot_primary',
          name: '主力端 PC',
          kind: ChatDeviceKind.primary,
          online: true,
          ready: true,
        ),
        const ChatDeviceStatus(
          terminalId: 'term_harmony',
          botId: 'bot_harmony',
          name: '鸿蒙手机',
          kind: ChatDeviceKind.primary,
          online: true,
          ready: true,
        ),
      ],
      self: const ChatMember(id: 'term_primary', name: '主力端 PC'),
      control: const ChatControlLease(
        holderTerminalId: 'term_primary',
        holderOnline: true,
        epoch: 2,
        deviceLabel: '主力端 PC',
      ),
      holdsControl: true,
    );
    await tester.pumpWidget(
      buildPage(
        slotsService(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'slot_primary',
            'label': '主力端 PC',
            'platform': 'windows',
            'isPrimary': true,
            'terminalId': 'term_primary',
            'status': 'online',
            'hostname': 'DESKTOP-01',
          },
        ]),
        chatService: chat,
      ),
    );
    await pumpPage(tester);

    expect(find.textContaining('本机是当前控制器'), findsOneWidget);
    expect(find.text('移交控制权'), findsNothing);
    expect(find.text('让出控制权'), findsNothing);
    expect(find.text('接管控制权'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('激活主终端在线时待机端不显示接管入口', (tester) async {
    useLargeSurface(tester);
    final chat = _FakeChatService(
      <ChatDeviceStatus>[
        const ChatDeviceStatus(
          terminalId: 'term_primary',
          botId: 'bot_primary',
          name: '主力端 PC',
          kind: ChatDeviceKind.primary,
          online: true,
          ready: true,
        ),
        const ChatDeviceStatus(
          terminalId: 'term_harmony',
          botId: 'bot_harmony',
          name: '鸿蒙手机',
          kind: ChatDeviceKind.primary,
          online: true,
          ready: true,
        ),
      ],
      self: const ChatMember(id: 'term_primary', name: '主力端 PC'),
      control: const ChatControlLease(
        holderTerminalId: 'term_harmony',
        holderOnline: true,
        epoch: 2,
        deviceLabel: '鸿蒙手机',
      ),
    );
    await tester.pumpWidget(
      buildPage(
        slotsService(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'slot_primary',
            'label': '主力端 PC',
            'platform': 'windows',
            'isPrimary': true,
            'terminalId': 'term_primary',
            'status': 'online',
            'hostname': 'DESKTOP-01',
          },
        ]),
        chatService: chat,
      ),
    );
    await pumpPage(tester);

    expect(find.textContaining('「鸿蒙手机」正在控制（移动主终端固定为控制器）'), findsOneWidget);
    expect(find.text('接管控制权'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('激活主终端离线后待机端可以接管', (tester) async {
    useLargeSurface(tester);
    final chat = _FakeChatService(
      <ChatDeviceStatus>[
        const ChatDeviceStatus(
          terminalId: 'term_primary',
          botId: 'bot_primary',
          name: '主力端 PC',
          kind: ChatDeviceKind.primary,
          online: true,
          ready: true,
        ),
        const ChatDeviceStatus(
          terminalId: 'term_harmony',
          botId: 'bot_harmony',
          name: '鸿蒙手机',
          kind: ChatDeviceKind.primary,
          online: false,
        ),
      ],
      self: const ChatMember(id: 'term_primary', name: '主力端 PC'),
      control: const ChatControlLease(
        holderTerminalId: 'term_harmony',
        holderOnline: false,
        epoch: 2,
        deviceLabel: '鸿蒙手机',
      ),
    );
    await tester.pumpWidget(
      buildPage(
        slotsService(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'slot_primary',
            'label': '主力端 PC',
            'platform': 'windows',
            'isPrimary': true,
            'terminalId': 'term_primary',
            'status': 'online',
            'hostname': 'DESKTOP-01',
          },
        ]),
        chatService: chat,
      ),
    );
    await pumpPage(tester);

    expect(
      find.textContaining('「鸿蒙手机」当前不在线；在线主终端按「移动优先、桌面其次」自动接管控制权'),
      findsOneWidget,
    );
    expect(find.text('接管控制权'), findsNothing);
    expect(find.text('移交控制权'), findsNothing);
    expect(find.text('让出控制权'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('新增分身实例选择实现，创建后自动生成一键安装命令', (tester) async {
    useLargeSurface(tester);
    const sha = 'abcdef1234567890abcdef1234567890abcdef12';
    final copied = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    final slots = <Map<String, dynamic>>[];
    final createdBodies = <Map<String, dynamic>>[];
    final offerBodies = <Map<String, dynamic>>[];
    final inviteBodies = <Map<String, dynamic>>[];
    final service = PairingService(
      client: MockClient((request) async {
        final path = request.url.path;
        if (request.method == 'GET' && path == '/api/terminals/slots') {
          return jsonResponse(<String, dynamic>{
            'room': 'lobby',
            'slots': slots,
            'limits': <String, dynamic>{
              'satellites': 4,
              'used': slots.length,
              'remaining': 4 - slots.length,
            },
          });
        }
        if (request.method == 'POST' && path == '/api/terminals/slots') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          createdBodies.add(body);
          slots.add(<String, dynamic>{
            'id': 'slot_new',
            'label': body['label'],
            'platform': body['platform'],
            'terminalId': null,
            'status': 'unclaimed',
            'extra': body['extra'],
          });
          return jsonResponse(<String, dynamic>{
            'ok': true,
            'id': 'slot_new',
            'botId': 'bot_slot_new',
          });
        }
        if (request.method == 'POST' && path == '/api/pair/offer') {
          offerBodies.add(jsonDecode(request.body) as Map<String, dynamic>);
          return jsonResponse(<String, dynamic>{
            'code': '654321',
            'room': 'lobby',
            'slotId': 'slot_new',
            'expiresAt': DateTime.now()
                .add(const Duration(minutes: 10))
                .millisecondsSinceEpoch,
          });
        }
        return http.Response('not found', 404);
      }),
    );
    final enrollService = EnrollService(
      client: MockClient((request) async {
        if (request.method == 'POST' &&
            request.url.path == '/api/enroll/invites') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          inviteBodies.add(body);
          return jsonResponse(<String, dynamic>{
            'code': 'k7m2x9abcd',
            'url': 'https://chat.test.dev/j/k7m2x9abcd',
            'expiresAt': DateTime.now()
                .add(const Duration(minutes: 30))
                .millisecondsSinceEpoch,
            'autoApprove': true,
            'sshEnabled': true,
            'slotId': body['slotId'],
          });
        }
        return http.Response('not found', 404);
      }),
    );
    final artifacts = artifactsService(<Map<String, dynamic>>[
      <String, dynamic>{
        'platform': 'macos',
        'arch': 'arm64',
        'kind': 'agent',
        'sha': sha,
        'file': 'LGroup-Agent-macos-headless-abcdef1.zip',
        'size': 1024,
        'sha256': 'aa',
        'builtAt': DateTime(2026, 12, 20, 10, 30).millisecondsSinceEpoch,
        'runner': 'macos-14',
      },
    ]);

    await tester.pumpWidget(
      buildPage(
        service,
        enrollService: enrollService,
        artifactsService: artifacts,
      ),
    );
    await pumpPage(tester);

    await tester.tap(find.text('添加分身').first);
    await pumpPage(tester);
    expect(find.text('新增分身实例'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '新 Mac');
    // 产物索引里该实现只有 macos/arm64 一个架构时弹窗不再渲染架构选择，
    // 保持默认「自动」：安装命令不带 --arch，由安装机自检后取对应产物。

    // 预先生成 SSH 维护密钥，页面走已有密钥的同步读取分支。
    await tester.runAsync(
      () => SshMaintenanceKeyStore.loadOrCreate(dataDirectory),
    );
    await tester.tap(find.text('保存'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(createdBodies, hasLength(1));
    expect(createdBodies.single['extra'], <String, String>{'impl': 'official'});
    // macOS / Linux 用短链安装替换原来的长安装命令：不再签发配对码。
    expect(offerBodies, isEmpty);
    expect(inviteBodies, hasLength(1));
    expect(inviteBodies.single['slotId'], 'slot_new');
    expect(inviteBodies.single['autoApprove'], isTrue);
    expect(inviteBodies.single['sshPublicKey'], startsWith('ssh-ed25519 '));
    expect(copied, hasLength(1));
    expect(copied.single, contains('curl -fsSL'));
    expect(copied.single, contains('/j/k7m2x9abcd'));
    expect(find.text('「新 Mac」一键安装'), findsOneWidget);
    expect(find.textContaining('/j/k7m2x9abcd'), findsWidgets);
    expect(find.text('复制安装命令'), findsOneWidget);
    expect(find.text('换一条'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('弹窗对预期产物与服务器最新不一致给出提示', (tester) async {
    useLargeSurface(tester);
    const oldSha = '1111111222222222222222222222222222222222';
    const latestSha = 'abcdef1234567890abcdef1234567890abcdef12';
    await tester.pumpWidget(
      buildPage(
        slotsService(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'slot_mac',
            'label': 'Mac mini',
            'platform': 'macos',
            'terminalId': 'term_mac',
            'status': 'offline',
            // 设备自报版本是 `0.1.0+<shortSha>.<date>` 形式，比对取 + 后的提交号。
            'version': '0.1.0+1111111.20261220',
            // 旧版预期产物字段保留：新界面应忽略它，只看设备上报版本。
            'extra': <String, String>{
              'artifact.platform': 'macos',
              'artifact.arch': 'arm64',
              'artifact.kind': 'agent',
              'artifact.sha': oldSha,
            },
          },
        ]),
        artifactsService: artifactsService(<Map<String, dynamic>>[
          <String, dynamic>{
            'platform': 'macos',
            'arch': 'arm64',
            'kind': 'agent',
            'sha': latestSha,
            'file': 'LGroup-Agent-macos-headless-abcdef1.zip',
            'size': 1024,
            'sha256': 'aa',
            'builtAt': DateTime(2026, 12, 20, 10, 30).millisecondsSinceEpoch,
            'runner': 'macos-14',
          },
        ]),
      ),
    );
    await pumpPage(tester);

    expect(find.text('版本落后'), findsOneWidget);

    await tester.tap(find.text('Mac mini'), warnIfMissed: false);
    await pumpPage(tester);
    // 实例不再记录预期产物 SHA：卡片与详情里不再出现「预期产物」。
    expect(find.textContaining('预期产物'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Hub 模式终端页展示唯一分身列表与其他终端折叠区', (tester) async {
    useLargeSurface(tester);
    final down = _FakeHubChatController(
      dataDirectory,
      connectedValue: false,
      peersValue: const <Map<String, dynamic>>[],
    );
    addTearDown(down.dispose);
    await tester.pumpWidget(
      buildPage(slotsService(<Map<String, dynamic>>[]), chatService: down),
    );
    await pumpPage(tester);
    expect(find.text('主终端服务未运行'), findsOneWidget);
    expect(find.text('已配对终端链路'), findsNothing);
    expect(find.text('设备名册'), findsNothing);
    expect(find.textContaining('云端 在线'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('hub-install-pair-guidance')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('hub-install-pair-command')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('hub-add-satellite')),
      findsOneWidget,
    );
    expect(find.textContaining('主终端服务未运行'), findsWidgets);
    expect(find.textContaining('还没有分身：'), findsOneWidget);

    final up = _FakeHubChatController(
      dataDirectory,
      connectedValue: true,
      peersValue: <Map<String, dynamic>>[
        <String, dynamic>{
          'peerId': 'dev_sat',
          'kind': 'satellite',
          'name': '旧链路分身',
          'platform': 'linux',
          'online': true,
          'transports': <String>['lan'],
        },
        <String, dynamic>{
          'peerId': 'dev_mob',
          'kind': 'mobile',
          'name': '手机',
          'platform': 'harmonyos',
          'online': false,
          'transports': <String>[],
        },
      ],
      satellitesValue: <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'sat_1',
          'label': '书房分身',
          'platform': 'linux',
          'arch': 'x64',
          'state': 'online',
          'online': true,
          'transports': <String>['lan', 'relay'],
          'version': '0.1.0+abc1234.20270101',
        },
        <String, dynamic>{
          'id': 'sat_2',
          'label': '客厅分身',
          'platform': 'windows',
          'arch': 'x64',
          'state': 'offline',
          'online': false,
          'transports': <String>[],
          'version': '',
        },
        <String, dynamic>{
          'id': 'sat_3',
          'label': '待装分身',
          'platform': 'macos',
          'arch': 'arm64',
          'state': 'pending_install',
          'online': false,
        },
        <String, dynamic>{
          'id': 'sat_4',
          'label': '已撤销分身',
          'platform': 'macos',
          'state': 'revoked',
          'revoked': true,
          'online': false,
        },
      ],
    );
    addTearDown(up.dispose);
    await tester.pumpWidget(
      buildPage(slotsService(<Map<String, dynamic>>[]), chatService: up),
    );
    await pumpPage(tester);
    expect(find.text('主终端服务运行中'), findsOneWidget);
    expect(find.text('书房分身'), findsOneWidget);
    expect(find.text('客厅分身'), findsOneWidget);
    expect(find.text('待装分身'), findsOneWidget);
    expect(find.text('已撤销分身'), findsOneWidget);
    expect(find.text('在线'), findsOneWidget);
    expect(find.text('离线'), findsOneWidget);
    expect(find.text('待安装'), findsOneWidget);
    expect(find.text('已撤销'), findsOneWidget);
    expect(find.textContaining('LAN / 中转'), findsOneWidget);
    expect(find.textContaining('版本：0.1.0+abc1234.20270101'), findsOneWidget);
    expect(find.textContaining('离线'), findsWidgets);
    expect(find.text('旧链路分身'), findsNothing);
    expect(find.text('手机'), findsNothing);
    expect(find.text('其他终端（UI / 手机 / CLI，1）'), findsOneWidget);
    await tester.tap(find.text('其他终端（UI / 手机 / CLI，1）'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('手机'), findsOneWidget);
    expect(find.text('旧链路分身'), findsNothing);

    expect(
      find.byKey(const ValueKey<String>('hub-install-pair-command')),
      findsNothing,
    );
    await tester.tap(find.text('手动配对（目标设备已装分身时）'));
    await tester.pump(const Duration(milliseconds: 400));
    final command = tester.widget<SelectableText>(
      find.byKey(const ValueKey<String>('hub-install-pair-command')),
    );
    expect(command.data, contains('hub pair'));
    expect(command.data, contains('--hub-id'));
    expect(command.data, contains('--hub-key'));
    expect(command.data, contains("--hub-key-id 'key_test'"));
  });

  testWidgets('Hub 模式「添加分身」创建本地分身并在未登录时提示先登录', (tester) async {
    useLargeSurface(tester);
    final hub = _FakeHubChatController(
      dataDirectory,
      connectedValue: true,
      peersValue: const <Map<String, dynamic>>[],
    );
    addTearDown(hub.dispose);
    await tester.pumpWidget(
      buildPage(slotsService(<Map<String, dynamic>>[]), chatService: hub),
    );
    await pumpPage(tester);
    await tester.tap(find.byKey(const ValueKey<String>('hub-add-satellite')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(
      find.byKey(const ValueKey<String>('hub-satellite-label')),
      '新分身',
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('hub-satellite-submit')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(hub.createCalls, hasLength(1));
    expect(hub.createCalls.single['label'], '新分身');
    expect(hub.createCalls.single['platform'], 'macos');
    expect(find.text('新分身'), findsOneWidget);
    expect(find.textContaining('需要先用左下角账号按钮登录'), findsOneWidget);
  });

  testWidgets('Hub 模式添加 macOS/Linux 分身时生成 /j/<code> 短链命令', (tester) async {
    useLargeSurface(tester);
    final hub = _FakeHubChatController(
      dataDirectory,
      connectedValue: true,
      peersValue: const <Map<String, dynamic>>[],
    );
    addTearDown(hub.dispose);
    final account = _SignedInAccountController(dataDirectory);
    addTearDown(account.dispose);
    http.Request? capturedLink;
    final linkClient = HubInstallCodeClient(
      client: MockClient((request) async {
        capturedLink = request;
        return http.Response(
          jsonEncode(<String, dynamic>{
            'code': 'ab12cd',
            'url': 'https://chat.test.dev/j/ab12cd',
            'platform': 'macos',
            'expiresAt': DateTime.now()
                .add(const Duration(minutes: 30))
                .millisecondsSinceEpoch,
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      }),
    );
    String? clipboardText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboardText = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(
      buildPage(
        slotsService(<Map<String, dynamic>>[]),
        chatService: hub,
        account: account,
        installCodeClient: linkClient,
      ),
    );
    await pumpPage(tester);
    await tester.tap(find.byKey(const ValueKey<String>('hub-add-satellite')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(
      find.byKey(const ValueKey<String>('hub-satellite-label')),
      '短链分身',
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('hub-satellite-submit')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    expect(hub.createCalls, hasLength(1));
    expect(
      capturedLink,
      isNotNull,
      reason: '应调用 /api/artifacts/hub-install-link',
    );
    final request = capturedLink!;
    expect(request.method, 'POST');
    expect(request.url.path, '/api/artifacts/hub-install-link');
    expect(request.headers['x-terminal-id'], 'term_primary');
    expect(request.headers['x-terminal-token'], 'primary-token');
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    expect(body['platform'], 'macos');
    expect(body['hubId'], 'hub_test');
    expect(body['hubKey'], base64Encode(List<int>.filled(32, 7)));
    expect(body['hubKeyId'], 'key_test');
    expect(body['hubJoinCode'], 'join_code_rotated');

    final command = tester.widget<SelectableText>(
      find.byKey(const ValueKey<String>('hub-satellite-command-sat_new')),
    );
    expect(command.data, "curl -fsSL 'https://chat.test.dev/j/ab12cd' | sh");
    expect(clipboardText, command.data);
  });
}

/// 只提供「房间里各设备在线快照」的聊天连接替身。
///
/// 终端平台页拿它判断要不要补拉名额，不拿它推导在线状态。
class _FakeChatService extends ChatService {
  _FakeChatService(
    this._devices, {
    this._topics = const <ChatTopic>[],
    this._self,
    this._control = ChatControlLease.none,
    this._holdsControl = false,
    this._lanDirect = LanDirectSnapshot.none,
  });

  List<ChatDeviceStatus> _devices;
  final List<ChatTopic> _topics;
  final ChatMember? _self;
  final ChatControlLease _control;
  final bool _holdsControl;
  LanDirectSnapshot _lanDirect;

  @override
  LanDirectSnapshot get lanDirect => _lanDirect;

  void setLanDirect(LanDirectSnapshot snapshot) {
    _lanDirect = snapshot;
    notifyListeners();
  }

  @override
  List<ChatDeviceStatus> get devices => _devices;

  @override
  List<ChatTopic> get topics => _topics;

  @override
  ChatMember? get self => _self;

  @override
  ChatControlLease get control => _control;

  @override
  bool get holdsControl => _holdsControl;

  @override
  bool get isConnected => true;

  void setDevices(List<ChatDeviceStatus> devices) {
    _devices = devices;
    notifyListeners();
  }
}

/// 只覆盖 Hub 模式终端页需要的服务 / peer Link / 分身列表状态的控制器替身。
class _FakeHubChatController extends HubChatController {
  _FakeHubChatController(
    Directory dir, {
    required this.connectedValue,
    required this.peersValue,
    List<Map<String, dynamic>> satellitesValue = const <Map<String, dynamic>>[],
  }) : satellites = <Map<String, dynamic>>[
         for (final item in satellitesValue) Map<String, dynamic>.from(item),
       ],
       super(dataDirectory: dir, autoLaunchHub: false);

  final bool connectedValue;
  final List<Map<String, dynamic>> peersValue;
  final List<Map<String, dynamic>> satellites;
  final List<Map<String, String>> createCalls = <Map<String, String>>[];

  @override
  bool get isConnected => connectedValue;

  @override
  String get hubId => 'hub_test';

  @override
  String get hubPublicKey => base64Encode(List<int>.filled(32, 7));

  @override
  String get hubKeyId => 'key_test';

  @override
  Map<String, dynamic>? get hubStatus => <String, dynamic>{
    'hubId': hubId,
    'hubKey': hubPublicKey,
    'hubKeyId': hubKeyId,
  };

  @override
  List<Map<String, dynamic>> get hubPeers => peersValue;

  @override
  bool get hubPeersLoaded => true;

  @override
  bool get hubPeersLoading => false;

  @override
  String? get hubPeersError => null;

  @override
  List<Map<String, dynamic>> get hubSatellites =>
      List<Map<String, dynamic>>.unmodifiable(satellites);

  @override
  bool get hubSatellitesLoaded => true;

  @override
  bool get hubSatellitesLoading => false;

  @override
  String? get hubSatellitesError => null;

  @override
  String? get hubSatelliteActionError => null;

  @override
  bool get hubDevicesLoaded => true;

  @override
  List<Map<String, dynamic>> get hubDevices => const <Map<String, dynamic>>[];

  @override
  Future<void> connect() async {}

  @override
  Future<void> refreshHubPeers({bool includeRevoked = false}) async {}

  @override
  Future<void> refreshHubSatellites({bool includeRevoked = false}) async {}

  @override
  Future<Map<String, dynamic>?> createHubSatellite({
    required String label,
    required String platform,
    String arch = '',
    String approvalMode = 'confirm',
    bool allowWriteAuto = false,
    bool allowMediumAuto = false,
  }) async {
    createCalls.add(<String, String>{
      'label': label,
      'platform': platform,
      'arch': arch,
    });
    final satellite = <String, dynamic>{
      'id': 'sat_new',
      'label': label,
      'platform': platform,
      'arch': arch,
      'state': 'pending_install',
      'online': false,
    };
    satellites.add(satellite);
    notifyListeners();
    return <String, dynamic>{
      'satellite': satellite,
      'joinCode': 'join_code_new',
      'joinExpiresAt': DateTime.now()
          .add(const Duration(minutes: 30))
          .millisecondsSinceEpoch,
    };
  }

  @override
  Future<Map<String, dynamic>?> rotateHubSatelliteJoinCode(String id) async {
    return <String, dynamic>{
      'id': id,
      'joinCode': 'join_code_rotated',
      'joinExpiresAt': DateTime.now()
          .add(const Duration(minutes: 30))
          .millisecondsSinceEpoch,
    };
  }

  @override
  Future<void> refreshHubDevices() async {}
}

/// 已登录且终端凭据就绪的账号替身：名额 / 产物接口都返回空列表，不联网。
class _SignedInAccountController extends AccountController {
  _SignedInAccountController(Directory dir)
    : super(
        dataDirectory: dir,
        pairingService: PairingService(
          client: MockClient(
            (_) async => http.Response(
              jsonEncode(<String, dynamic>{
                'room': 'lobby',
                'slots': <Map<String, dynamic>>[],
              }),
              200,
              headers: <String, String>{'content-type': 'application/json'},
            ),
          ),
        ),
        artifactService: ArtifactIndexService(
          client: MockClient(
            (_) async => http.Response(
              jsonEncode(<String, dynamic>{
                'artifacts': <Map<String, dynamic>>[],
              }),
              200,
              headers: <String, String>{'content-type': 'application/json'},
            ),
          ),
        ),
      );

  @override
  bool get signedIn => true;

  @override
  String get serverUrl => 'https://chat.test.dev';

  @override
  ChatCredentials? get terminal => const ChatCredentials(
    serverUrl: 'https://chat.test.dev',
    terminalId: 'term_primary',
    token: 'primary-token',
    userId: 'usr_owner',
  );
}

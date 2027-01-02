import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';
import 'package:lgroup/screens/hub_install_code_client.dart';
import 'package:lgroup/screens/terminal_platforms_page.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/chat/chat_controller.dart';
import 'package:lgroup_app_kit/services/hub/hub_chat_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/app_catalog_host.dart';
import 'support/temp_dir.dart';

/// 「终端（分身）」页中心化后只维护 Hub 本地分身：
/// 添加分身、生成一次性安装命令、展示 Hub 在线 / 版本 / 链路状态。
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

  Widget buildPage({
    ChatController? chatService,
    AccountController? account,
    HubInstallCodeClient? installCodeClient,
  }) {
    return MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: Scaffold(
        body: TerminalPlatformsPage(
          dataDirectory: dataDirectory,
          chatService: chatService,
          account: account,
          installCodeClient: installCodeClient,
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

  // 页面只做首屏刷新，不依赖轮询定时器。
  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
  }

  void useLargeSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(1280, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('主终端服务未就绪时展示引导而不是旧云端名额', (tester) async {
    useLargeSurface(tester);
    await tester.pumpWidget(buildPage());
    await pumpPage(tester);
    expect(find.text('分身'), findsOneWidget);
    expect(find.textContaining('主终端服务尚未就绪'), findsOneWidget);
    expect(find.textContaining('云端 在线'), findsNothing);
  });

  testWidgets('Hub 模式终端页展示唯一分身列表与链路状态', (tester) async {
    useLargeSurface(tester);
    final down = _FakeHubChatController(
      dataDirectory,
      connectedValue: false,
      peersValue: const <Map<String, dynamic>>[],
    );
    addTearDown(down.dispose);
    await tester.pumpWidget(buildPage(chatService: down));
    await pumpPage(tester);
    expect(find.text('主终端服务未运行'), findsOneWidget);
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
    await tester.pumpWidget(buildPage(chatService: up));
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
    expect(find.text('旧链路分身'), findsNothing);
    expect(find.text('手机'), findsNothing);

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
    await tester.pumpWidget(buildPage(chatService: hub));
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
        return jsonResponse(<String, dynamic>{
          'code': 'ab12cd',
          'url': 'https://chat.test.dev/j/ab12cd',
          'platform': 'macos',
          'expiresAt': DateTime.now()
              .add(const Duration(minutes: 30))
              .millisecondsSinceEpoch,
        });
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
      catalog.wrap(
        buildPage(
          chatService: hub,
          account: account,
          installCodeClient: linkClient,
        ),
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
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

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

    final pageLink = tester.widget<SelectableText>(
      find.byKey(const ValueKey<String>('hub-satellite-page-url-sat_new')),
    );
    expect(pageLink.data, 'https://chat.test.dev/i/ab12cd');
    expect(
      clipboardText,
      "curl -fsSL 'https://chat.test.dev/j/ab12cd' | sh",
    );
  });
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

/// 已登录且终端凭据就绪的账号替身：产物接口返回空列表，不联网。
class _SignedInAccountController extends AccountController {
  _SignedInAccountController(Directory dir)
    : super(
        dataDirectory: dir,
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

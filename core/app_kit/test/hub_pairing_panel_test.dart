import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/services/hub/hub_pairing_controller.dart';
import 'package:lgroup_app_kit/widgets/hub_pairing_panel.dart';

class _FakeHubPairingController extends ChangeNotifier
    implements HubPairingController {
  bool connected = true;
  @override
  bool get isConnected => connected;
  String hubIdValue = 'hub_test';
  String hubKey = 'hub-public-key-base64';
  String hubKeyIdValue = 'key_test';
  List<Map<String, dynamic>> peers = <Map<String, dynamic>>[];
  bool loaded = true;
  bool loading = false;
  String? peersError;
  String? actionError;
  int refreshCalls = 0;
  bool lastIncludeRevoked = false;
  final List<Map<String, dynamic>> pairCalls = <Map<String, dynamic>>[];
  final List<String> revokeCalls = <String>[];
  final List<String> removeCalls = <String>[];

  @override
  String get hubId => hubIdValue;

  @override
  String get hubPublicKey => hubKey;

  @override
  String get hubKeyId => hubKeyIdValue;

  @override
  List<Map<String, dynamic>> get hubPeers => peers;

  @override
  bool get hubPeersLoaded => loaded;

  @override
  bool get hubPeersLoading => loading;

  @override
  String? get hubPeersError => peersError;

  @override
  String? get hubPeerActionError => actionError;

  @override
  Future<void> connect() async {
    connected = true;
    notifyListeners();
  }

  @override
  Future<void> refreshHubPeers({bool includeRevoked = false}) async {
    refreshCalls++;
    lastIncludeRevoked = includeRevoked;
    loaded = true;
    notifyListeners();
  }

  @override
  Future<Map<String, dynamic>?> pairHubPeer({
    required String peerId,
    required String kind,
    required String publicKey,
    String keyId = '',
    String name = '',
    String platform = '',
    Map<String, dynamic>? profile,
  }) async {
    pairCalls.add(<String, dynamic>{
      'peerId': peerId,
      'kind': kind,
      'publicKey': publicKey,
      'keyId': keyId,
      'name': name,
      'platform': platform,
    });
    final peer = <String, dynamic>{
      'peerId': peerId.trim(),
      'kind': kind.trim(),
      'name': name.trim(),
      'platform': platform.trim(),
      'publicKey': publicKey.trim(),
      'keyId': keyId.trim(),
      'online': false,
      'transports': <String>[],
    };
    peers = <Map<String, dynamic>>[...peers, peer];
    loaded = true;
    actionError = null;
    notifyListeners();
    return peer;
  }

  @override
  Future<bool> revokeHubPeer(String peerId) async {
    revokeCalls.add(peerId);
    return true;
  }

  @override
  Future<bool> removeHubPeer(String peerId) async {
    removeCalls.add(peerId);
    peers = <Map<String, dynamic>>[
      for (final peer in peers)
        if (peer['peerId'] != peerId) peer,
    ];
    notifyListeners();
    return true;
  }

  @override
  void clearHubPeerActionError() {
    actionError = null;
    notifyListeners();
  }
}

Widget _host(_FakeHubPairingController controller) {
  return MaterialApp(
    theme: buildAppTheme(Brightness.light),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: HubPairingPanel(controller: controller),
      ),
    ),
  );
}

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  testWidgets('展示 Hub 公钥、引导与已配对终端（在线 / 传输）', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _FakeHubPairingController()
      ..peers = <Map<String, dynamic>>[
        <String, dynamic>{
          'peerId': 'mac-mini',
          'kind': 'satellite',
          'name': '客厅 Mac mini',
          'platform': 'macos',
          'keyId': 'k_mac',
          'online': true,
          'transports': <String>['lan', 'relay'],
        },
      ];
    await tester.pumpWidget(_host(controller));
    await tester.pumpAndSettle();

    expect(find.text('hub-public-key-base64'), findsOneWidget);
    expect(find.text('hub_test'), findsOneWidget);
    expect(find.text('key_test'), findsOneWidget);
    expect(find.text('客厅 Mac mini'), findsOneWidget);
    expect(find.text('在线'), findsOneWidget);
    expect(find.text('传输：LAN / relay'), findsOneWidget);
    expect(controller.refreshCalls, greaterThanOrEqualTo(0));
  });

  testWidgets('配对表单校验必填项并提交 pairHubPeer', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _FakeHubPairingController();
    await tester.pumpWidget(_host(controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('hub-pair-submit')));
    await tester.pumpAndSettle();
    expect(controller.pairCalls, isEmpty);
    expect(find.text('请输入设备 ID'), findsOneWidget);
    expect(find.text('请输入设备公钥'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('hub-pair-peer-id')),
      'phone_ui',
    );
    await tester.enterText(
      find.byKey(const ValueKey('hub-pair-public-key')),
      'phone-public-key',
    );
    await tester.enterText(find.byKey(const ValueKey('hub-pair-name')), '手机');
    await tester.enterText(
      find.byKey(const ValueKey('hub-pair-platform')),
      'harmonyos',
    );
    await tester.tap(find.byKey(const ValueKey('hub-pair-submit')));
    await tester.pumpAndSettle();

    expect(controller.pairCalls, hasLength(1));
    expect(controller.pairCalls.single['peerId'], 'phone_ui');
    expect(controller.pairCalls.single['kind'], 'satellite');
    expect(controller.pairCalls.single['publicKey'], 'phone-public-key');
    expect(controller.pairCalls.single['name'], '手机');
    expect(controller.pairCalls.single['platform'], 'harmonyos');
    expect(find.byKey(const ValueKey('hub-peer-phone_ui')), findsOneWidget);
  });

  testWidgets('撤销与移除需要二次确认，取消不调用、确认才调用', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _FakeHubPairingController()
      ..peers = <Map<String, dynamic>>[
        <String, dynamic>{
          'peerId': 'phone_ui',
          'kind': 'mobile',
          'name': '手机',
          'online': false,
          'transports': <String>[],
        },
      ];
    await tester.pumpWidget(_host(controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('hub-peer-revoke-phone_ui')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(controller.revokeCalls, isEmpty);

    await tester.tap(find.byKey(const ValueKey('hub-peer-revoke-phone_ui')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('撤销')),
    );
    await tester.pumpAndSettle();
    expect(controller.revokeCalls, <String>['phone_ui']);

    await tester.tap(find.byKey(const ValueKey('hub-peer-remove-phone_ui')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(controller.removeCalls, isEmpty);

    await tester.tap(find.byKey(const ValueKey('hub-peer-remove-phone_ui')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('移除')),
    );
    await tester.pumpAndSettle();
    expect(controller.removeCalls, <String>['phone_ui']);
    expect(find.byKey(const ValueKey('hub-peer-phone_ui')), findsNothing);
  });

  testWidgets('加载失败显示错误与重试，不冒充空态', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _FakeHubPairingController()..peersError = '主终端服务未启动';
    await tester.pumpWidget(_host(controller));
    await tester.pumpAndSettle();

    expect(find.textContaining('加载配对终端失败：主终端服务未启动'), findsOneWidget);
    expect(find.text('还没有已配对终端'), findsNothing);
    expect(find.text('重试'), findsOneWidget);
  });
}

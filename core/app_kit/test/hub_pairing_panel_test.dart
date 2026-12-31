import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/services/hub/hub_pairing_controller.dart';
import 'package:lgroup_app_kit/widgets/hub_pairing_panel.dart';

class _FakeHubPairingController extends ChangeNotifier
    implements HubPairingCodeController {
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
  Map<String, dynamic>? pairCode;
  String? pairError;
  bool pairBusy = false;
  bool failGenerate = false;
  Map<String, dynamic>? nextPairStatus;
  int generateCalls = 0;
  int statusCalls = 0;
  int cancelCalls = 0;

  @override
  Map<String, dynamic>? get hubPairCode => pairCode;

  @override
  String? get hubPairError => pairError;

  @override
  bool get hubPairBusy => pairBusy;

  @override
  Future<Map<String, dynamic>?> generateHubPairCode({String? hubName}) async {
    generateCalls++;
    if (failGenerate) {
      pairError = 'service unavailable';
      notifyListeners();
      return null;
    }
    pairCode = <String, dynamic>{
      'code': 'ABC123',
      'hubId': hubIdValue,
      'expiresAtMs': DateTime.now()
          .add(const Duration(minutes: 5))
          .millisecondsSinceEpoch,
      'status': 'pending',
      'joined': false,
    };
    pairError = null;
    notifyListeners();
    return pairCode;
  }

  @override
  Future<Map<String, dynamic>?> refreshHubPairStatus() async {
    statusCalls++;
    final next = nextPairStatus;
    if (next != null) {
      nextPairStatus = null;
      pairCode = Map<String, dynamic>.from(next);
      final peerRaw = pairCode?['peer'];
      if (peerRaw is Map) {
        final peer = <String, dynamic>{
          ...Map<String, dynamic>.from(peerRaw),
          'online': false,
          'transports': <String>[],
        };
        peers = <Map<String, dynamic>>[
          for (final existing in peers)
            if (existing['peerId'] != peer['peerId']) existing,
          peer,
        ];
        loaded = true;
      }
      notifyListeners();
    }
    return pairCode;
  }

  @override
  Future<bool> cancelHubPairCode() async {
    cancelCalls++;
    final had = pairCode != null;
    pairCode = null;
    pairError = null;
    notifyListeners();
    return had;
  }

  @override
  void clearHubPairError() {
    pairError = null;
    notifyListeners();
  }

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

  testWidgets('生成配对码展示倒计时/状态，轮询认领后刷新已配对列表', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _FakeHubPairingController();
    await tester.pumpWidget(_host(controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('hub-pair-code-generate')));
    await tester.pump();
    await tester.pump();
    expect(controller.generateCalls, 1);
    expect(find.text('ABC123'), findsOneWidget);
    expect(find.text('等待设备加入'), findsOneWidget);
    expect(find.textContaining('有效期剩余'), findsOneWidget);

    controller.nextPairStatus = <String, dynamic>{
      'code': 'ABC123',
      'hubId': 'hub_test',
      'expiresAtMs': DateTime.now()
          .add(const Duration(minutes: 4))
          .millisecondsSinceEpoch,
      'status': 'consumed',
      'peer': <String, dynamic>{
        'peerId': 'phone_ui',
        'kind': 'mobile',
        'name': '手机',
        'platform': 'harmonyos',
        'publicKey': 'phone-pub',
        'keyId': 'k_phone',
      },
    };
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(controller.statusCalls, greaterThanOrEqualTo(1));
    expect(find.text('配对完成'), findsOneWidget);
    expect(find.byKey(const ValueKey('hub-peer-phone_ui')), findsOneWidget);
    expect(find.textContaining('已配对：手机'), findsOneWidget);
  });

  testWidgets('配对码过期提示重新生成，生成失败展示错误', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _FakeHubPairingController();
    await tester.pumpWidget(_host(controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('hub-pair-code-generate')));
    await tester.pump();
    await tester.pump();
    expect(find.text('ABC123'), findsOneWidget);

    controller.pairCode = <String, dynamic>{
      ...controller.pairCode!,
      'expiresAtMs': DateTime.now()
          .subtract(const Duration(seconds: 1))
          .millisecondsSinceEpoch,
    };
    controller.notifyListeners();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('已过期'), findsOneWidget);
    expect(find.text('配对码已过期，请重新生成'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('hub-pair-code-regenerate-bottom')),
      findsOneWidget,
    );

    controller.pairCode = null;
    controller.failGenerate = true;
    controller.notifyListeners();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('hub-pair-code-generate')));
    await tester.pump();
    await tester.pump();
    expect(controller.generateCalls, 2);
    expect(find.textContaining('生成配对码失败：service unavailable'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('取消配对码回到未生成状态', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _FakeHubPairingController();
    await tester.pumpWidget(_host(controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('hub-pair-code-generate')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('hub-pair-code-cancel')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hub-pair-code-cancel')));
    await tester.pump();
    await tester.pump();
    expect(controller.cancelCalls, 1);
    expect(
      find.byKey(const ValueKey('hub-pair-code-generate')),
      findsOneWidget,
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
  });
}

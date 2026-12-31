import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/services/hub/hub_device_controller.dart';
import 'package:lgroup_app_kit/widgets/hub_device_panel.dart';

class _FakeHubDeviceController extends ChangeNotifier
    implements HubDeviceManagementController {
  bool connected = true;
  List<Map<String, dynamic>> devices = <Map<String, dynamic>>[];
  bool loaded = true;
  bool loading = false;
  String? devicesError;
  String? actionError;
  bool failUpdate = false;
  int refreshCalls = 0;
  final List<Map<String, dynamic>> updateCalls = <Map<String, dynamic>>[];
  final List<String> removeCalls = <String>[];

  @override
  bool get isConnected => connected;

  @override
  List<Map<String, dynamic>> get hubDevices => devices;

  @override
  bool get hubDevicesLoaded => loaded;

  @override
  bool get hubDevicesLoading => loading;

  @override
  String? get hubDevicesError => devicesError;

  @override
  String? get hubDeviceActionError => actionError;

  @override
  Future<void> refreshHubDevices() async {
    refreshCalls++;
    loaded = true;
    notifyListeners();
  }

  @override
  Future<Map<String, dynamic>?> updateHubDevicePolicy({
    required String botId,
    required String approvalMode,
    required bool allowWriteAuto,
    required bool allowMediumAuto,
  }) async {
    updateCalls.add(<String, dynamic>{
      'botId': botId,
      'approvalMode': approvalMode,
      'allowWriteAuto': allowWriteAuto,
      'allowMediumAuto': allowMediumAuto,
    });
    if (failUpdate) {
      actionError = '写入失败';
      notifyListeners();
      return null;
    }
    actionError = null;
    final updated = <String, dynamic>{
      ...devices.firstWhere((d) => d['botId'] == botId),
      'approvalMode': approvalMode,
      'allowWriteAuto': allowWriteAuto,
      'allowMediumAuto': allowMediumAuto,
    };
    devices = <Map<String, dynamic>>[
      for (final device in devices)
        if (device['botId'] == botId) updated else device,
    ];
    notifyListeners();
    return updated;
  }

  @override
  Future<bool> removeHubDevice(String botId) async {
    removeCalls.add(botId);
    devices = <Map<String, dynamic>>[
      for (final device in devices)
        if (device['botId'] != botId) device,
    ];
    notifyListeners();
    return true;
  }

  @override
  void clearHubDeviceActionError() {
    actionError = null;
    notifyListeners();
  }
}

Widget _host(_FakeHubDeviceController controller) {
  return MaterialApp(
    theme: buildAppTheme(Brightness.light),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: HubDevicePanel(controller: controller),
      ),
    ),
  );
}

Map<String, dynamic> _device() => <String, dynamic>{
  'botId': 'bot_dev_1',
  'terminalId': 'dev_1',
  'name': '书房分身',
  'platform': 'linux',
  'kind': 'satellite',
  'version': '0.3.0',
  'online': true,
  'transports': <String>['lan', 'relay'],
  'approvalMode': 'confirm',
  'allowWriteAuto': false,
  'allowMediumAuto': true,
};

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  testWidgets('展示设备名册（名称/平台/版本/在线/传输）并保存策略', (tester) async {
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _FakeHubDeviceController()
      ..devices = <Map<String, dynamic>>[_device()];
    await tester.pumpWidget(_host(controller));
    await tester.pumpAndSettle();

    expect(find.text('设备名册'), findsOneWidget);
    expect(find.text('书房分身'), findsOneWidget);
    expect(find.text('linux · v0.3.0 · satellite'), findsOneWidget);
    expect(find.text('在线'), findsOneWidget);
    expect(find.text('传输：LAN / relay'), findsOneWidget);
    expect(find.text('确认后执行（confirm）'), findsOneWidget);

    // 编辑审批模式与两个自动执行开关后保存。
    await tester.tap(
      find.byKey(const ValueKey('hub-device-approval-bot_dev_1')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('自动批准（auto）').last);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('hub-device-write-auto-bot_dev_1')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('hub-device-medium-auto-bot_dev_1')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('hub-device-save-bot_dev_1')));
    await tester.pumpAndSettle();

    expect(controller.updateCalls, hasLength(1));
    expect(controller.updateCalls.single, <String, dynamic>{
      'botId': 'bot_dev_1',
      'approvalMode': 'auto',
      'allowWriteAuto': true,
      'allowMediumAuto': false,
    });
    expect(find.textContaining('已保存'), findsOneWidget);
  });

  testWidgets('保存失败展示错误与可重试错误条', (tester) async {
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _FakeHubDeviceController()
      ..devices = <Map<String, dynamic>>[_device()]
      ..failUpdate = true;
    await tester.pumpWidget(_host(controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('hub-device-save-bot_dev_1')));
    await tester.pumpAndSettle();
    expect(controller.updateCalls, hasLength(1));
    expect(find.textContaining('设备操作失败：写入失败'), findsOneWidget);
    expect(find.textContaining('保存失败'), findsOneWidget);
  });

  testWidgets('移除设备需要二次确认，取消不调用、确认才调用', (tester) async {
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _FakeHubDeviceController()
      ..devices = <Map<String, dynamic>>[_device()];
    await tester.pumpWidget(_host(controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('hub-device-remove-bot_dev_1')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(controller.removeCalls, isEmpty);

    await tester.tap(find.byKey(const ValueKey('hub-device-remove-bot_dev_1')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('移除')),
    );
    await tester.pumpAndSettle();
    expect(controller.removeCalls, <String>['bot_dev_1']);
    expect(find.byKey(const ValueKey('hub-device-bot_dev_1')), findsNothing);
  });

  testWidgets('未连接与空名册展示明确状态', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final offline = _FakeHubDeviceController()
      ..connected = false
      ..devicesError = '未连接到主终端服务';
    await tester.pumpWidget(_host(offline));
    await tester.pumpAndSettle();
    expect(find.text('未连接到主终端服务'), findsOneWidget);

    final empty = _FakeHubDeviceController();
    await tester.pumpWidget(_host(empty));
    await tester.pumpAndSettle();
    expect(find.text('还没有设备'), findsOneWidget);
  });
}

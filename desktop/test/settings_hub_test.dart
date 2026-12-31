import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup/screens/settings_page.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/services/hub/hub_device_controller.dart';
import 'package:lgroup_app_kit/services/hub/hub_pairing_controller.dart';
import 'package:lgroup_app_kit/services/startup_service.dart';

class _FakeAppConfig extends AppConfig {
  _FakeAppConfig(Directory root, this.enabled) : super(rootDirectory: root);

  bool enabled;

  @override
  Future<bool> readHubEnabled() async => enabled;

  @override
  Future<void> writeHubEnabled(bool value) async {
    enabled = value;
  }
}

class _FakeStartupService extends StartupService {
  _FakeStartupService();

  @override
  Future<bool> isEnabled() async => false;

  @override
  Future<bool> setEnabled(bool value) async => true;
}

class _FakeHubController extends ChangeNotifier
    implements HubPairingController, HubDeviceManagementController {
  @override
  bool get isConnected => true;

  @override
  String get hubId => 'hub_settings';

  @override
  String get hubPublicKey => 'hub-settings-key';

  @override
  String get hubKeyId => 'key_settings';

  @override
  List<Map<String, dynamic>> get hubPeers => const <Map<String, dynamic>>[];

  @override
  bool get hubPeersLoaded => true;

  @override
  bool get hubPeersLoading => false;

  @override
  String? get hubPeersError => null;

  @override
  String? get hubPeerActionError => null;

  @override
  Future<void> connect() async {}

  @override
  Future<void> refreshHubPeers({bool includeRevoked = false}) async {}

  @override
  Future<Map<String, dynamic>?> pairHubPeer({
    required String peerId,
    required String kind,
    required String publicKey,
    String keyId = '',
    String name = '',
    String platform = '',
    Map<String, dynamic>? profile,
  }) async => null;

  @override
  Future<bool> revokeHubPeer(String peerId) async => false;

  @override
  Future<bool> removeHubPeer(String peerId) async => false;

  @override
  void clearHubPeerActionError() {}

  @override
  List<Map<String, dynamic>> get hubDevices => const <Map<String, dynamic>>[];

  @override
  bool get hubDevicesLoaded => true;

  @override
  bool get hubDevicesLoading => false;

  @override
  String? get hubDevicesError => null;

  @override
  String? get hubDeviceActionError => null;

  @override
  Future<void> refreshHubDevices() async {}

  @override
  Future<Map<String, dynamic>?> updateHubDevicePolicy({
    required String botId,
    required String approvalMode,
    required bool allowWriteAuto,
    required bool allowMediumAuto,
  }) async => null;

  @override
  Future<bool> removeHubDevice(String botId) async => false;

  @override
  void clearHubDeviceActionError() {}
}

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('settings_hub_');
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  testWidgets('Hub 模式设置页显示主终端配对入口与面板', (tester) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SettingsPage(
          themeMode: ThemeMode.system,
          dataDirectory: dataDirectory,
          startupService: _FakeStartupService(),
          hubEnabled: true,
          hubController: _FakeHubController(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('主终端配对'), findsOneWidget);
    await tester.tap(find.text('主终端配对'));
    await tester.pumpAndSettle();
    expect(find.text('主终端 Hub 身份'), findsOneWidget);
    expect(find.text('hub-settings-key'), findsOneWidget);
    expect(find.text('设备名册'), findsOneWidget);
  });

  testWidgets('设置页可切换 Hub 模式开关并提示重启生效', (tester) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final config = _FakeAppConfig(dataDirectory, true);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SettingsPage(
          themeMode: ThemeMode.system,
          dataDirectory: dataDirectory,
          startupService: _FakeStartupService(),
          hubEnabled: true,
          appConfig: config,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('启动与后台'));
    await tester.pumpAndSettle();
    final tile = find.byKey(const ValueKey('hub-enabled-switch'));
    expect(tile, findsOneWidget);
    expect(find.text('主终端 Hub 模式'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(config.enabled, isFalse);
    expect(await config.readHubEnabled(), isFalse);
    expect(find.text('已保存，重启应用后生效。'), findsOneWidget);
  });

  testWidgets('非 Hub 模式设置页不显示主终端配对入口', (tester) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SettingsPage(
          themeMode: ThemeMode.system,
          dataDirectory: dataDirectory,
          startupService: _FakeStartupService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('主终端配对'), findsNothing);
  });
}

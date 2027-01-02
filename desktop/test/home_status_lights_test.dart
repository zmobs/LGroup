import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/metrics/metric_descriptor.dart';
import 'package:lgroup_app_kit/core/metrics/metric_ids.dart';
import 'package:lgroup_app_kit/core/metrics/metric_registry.dart';
import 'package:lgroup_app_kit/core/metrics/metric_value.dart';
import 'package:lgroup_app_kit/services/hub/hub_pairing_controller.dart';
import 'package:lgroup_app_kit/widgets/status_light.dart';
import 'package:lgroup_app_kit/widgets/home_status_lights.dart';

class _FakeHubController extends ChangeNotifier
    implements HubPairingController {
  _FakeHubController({this.connected = true, this.peers = const []});

  final bool connected;
  final List<Map<String, dynamic>> peers;

  @override
  bool get isConnected => connected;
  @override
  String get hubId => 'hub_test';
  @override
  String get hubPublicKey => 'hub-key';
  @override
  String get hubKeyId => 'key_test';
  @override
  List<Map<String, dynamic>> get hubPeers => peers;
  @override
  Future<void> connect() async {}
}

void main() {
  late MetricRegistry registry;
  late ValueNotifier<bool> vaultUnlocked;
  late ValueNotifier<int> reminderPending;

  setUp(() {
    registry = MetricRegistry();
    vaultUnlocked = ValueNotifier<bool>(false);
    reminderPending = ValueNotifier<int>(0);
    registry.register(
      MetricRegistration(
        descriptor: const MetricDescriptor(
          id: MetricIds.vaultUnlocked,
          owner: 'vault',
          label: '保险箱已解锁',
          kind: MetricKind.boolean,
        ),
        read: () => MetricBool(vaultUnlocked.value),
        listenable: vaultUnlocked,
      ),
    );
    registry.register(
      MetricRegistration(
        descriptor: const MetricDescriptor(
          id: MetricIds.reminderPending,
          owner: 'reminder',
          label: '提醒待确认数',
          kind: MetricKind.integer,
        ),
        read: () => MetricInt(reminderPending.value),
        listenable: reminderPending,
      ),
    );
  });

  tearDown(() {
    registry.dispose();
    vaultUnlocked.dispose();
    reminderPending.dispose();
  });

  TopBarIndicatorGroups build() => buildHomeTopBarIndicators(
    onRequestUnlock: () async => true,
    onOpenSettings: () {},
    onOpenVault: () {},
    onOpenReminders: () {},
    onOpenTasks: () {},
    registry: registry,
  );

  testWidgets('保险箱灯跟随指标刷新', (tester) async {
    var groups = build();
    expect(groups.countIndicators.map((item) => item.id), [
      'reminders',
      'tasks',
    ]);
    expect(groups.statusIndicators.map((item) => item.id), [
      'llm',
      'vault',
      'hub',
    ]);
    final vault = groups.statusIndicators.firstWhere(
      (item) => item.id == 'vault',
    );
    expect(vault.status, TopBarStatus.warn);
    expect(vault.tooltip, '保险箱未解锁，点击输入主密码');

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: StatusIndicator(indicator: vault)),
      ),
    );
    expect(find.text('保险箱'), findsOneWidget);

    vaultUnlocked.value = true;
    groups = build();
    final unlocked = groups.statusIndicators.firstWhere(
      (item) => item.id == 'vault',
    );
    expect(unlocked.status, TopBarStatus.ok);
    expect(unlocked.tooltip, '保险箱已解锁，点击查看凭据');
  });

  testWidgets('提醒计数组跟随指标刷新并带徽标', (tester) async {
    reminderPending.value = 4;
    final groups = build();
    final reminders = groups.countIndicators.firstWhere(
      (item) => item.id == 'reminders',
    );
    expect(reminders.count, 4);
    expect(reminders.highlight, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: CountIndicator(indicator: reminders)),
      ),
    );
    expect(find.text('4'), findsOneWidget);
  });

  testWidgets('Hub 模式顶部灯只看主终端服务与 peer Link，不显示云端灯', (tester) async {
    var groups = buildHomeTopBarIndicators(
      onRequestUnlock: () async => true,
      onOpenSettings: () {},
      onOpenVault: () {},
      onOpenReminders: () {},
      onOpenTasks: () {},
      hubController: _FakeHubController(connected: false),
      registry: registry,
    );
    expect(groups.statusIndicators.map((item) => item.id), [
      'llm',
      'vault',
      'hub',
    ]);
    final down = groups.statusIndicators.firstWhere((item) => item.id == 'hub');
    expect(down.label, '主终端');
    expect(down.status, TopBarStatus.error);
    expect(down.tooltip, contains('主终端服务未运行'));

    groups = buildHomeTopBarIndicators(
      onRequestUnlock: () async => true,
      onOpenSettings: () {},
      onOpenVault: () {},
      onOpenReminders: () {},
      onOpenTasks: () {},
      hubController: _FakeHubController(
        connected: true,
        peers: <Map<String, dynamic>>[
          <String, dynamic>{
            'peerId': 'dev_1',
            'name': '书房分身',
            'online': true,
            'transports': <String>['lan', 'relay'],
          },
          <String, dynamic>{'peerId': 'dev_2', 'name': '客厅分身', 'online': false},
        ],
      ),
      registry: registry,
    );
    final up = groups.statusIndicators.firstWhere((item) => item.id == 'hub');
    expect(up.status, TopBarStatus.ok);
    expect(up.tooltip, contains('主终端服务运行中'));
    expect(up.tooltip, contains('书房分身 在线（LAN / 中转）'));
    expect(up.tooltip, contains('客厅分身 未连接主终端'));
  });

}

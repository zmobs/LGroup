import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/metrics/metric_descriptor.dart';
import 'package:lgroup_app_kit/core/metrics/metric_ids.dart';
import 'package:lgroup_app_kit/core/metrics/metric_registry.dart';
import 'package:lgroup_app_kit/core/metrics/metric_value.dart';
import 'package:lgroup_app_kit/core/vault_state.dart';
import 'package:lgroup_app_kit/widgets/home_status_lights.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  setUp(() {
    MetricRegistry.instance.register(
      MetricRegistration(
        descriptor: const MetricDescriptor(
          id: MetricIds.vaultUnlocked,
          owner: 'vault',
          label: '保险箱已解锁',
          kind: MetricKind.boolean,
        ),
        read: () => MetricBool(VaultState.instance.unlocked),
        listenable: VaultState.instance,
      ),
    );
  });

  tearDown(() {
    MetricRegistry.instance.unregisterOwner('vault');
    VaultState.instance.setUnlocked(false);
  });

  testWidgets('保险箱灯跟随指标刷新', (tester) async {
    VaultState.instance.setUnlocked(false);
    await tester.pumpWidget(
      wrap(
        Row(
          children: buildHomeStatusLights(
            onRequestUnlock: () async => true,
            onOpenSettings: () {},
            onOpenVault: () {},
            onOpenChat: () {},
          ),
        ),
      ),
    );
    expect(find.text('保险箱'), findsOneWidget);
    expect(_tooltip(tester), '保险箱未解锁，点击输入主密码');

    VaultState.instance.setUnlocked(true);
    await tester.pump();

    expect(_tooltip(tester), '保险箱已解锁，点击查看凭据');
  });
}

String? _tooltip(WidgetTester tester) {
  final tooltip = tester.widget<Tooltip>(
    find.ancestor(of: find.text('保险箱'), matching: find.byType(Tooltip)),
  );
  return tooltip.message;
}

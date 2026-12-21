import 'package:dobuilder_app_kit/core/vault_state.dart';
import 'package:dobuilder_app_kit/widgets/home_status_lights.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  tearDown(() => VaultState.instance.setUnlocked(false));

  testWidgets('保险箱灯跟随全局解锁状态刷新', (tester) async {
    VaultState.instance.setUnlocked(false);
    await tester.pumpWidget(
      wrap(
        Row(
          children: buildHomeStatusLights(
            chat: null,
            account: null,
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

import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/services/chat/bot_capability_catalog.dart';
import 'package:lgroup_app_kit/services/chat/bot_capability_settings.dart';
import 'package:lgroup_app_kit/widgets/bot_capability_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('隐私能力默认关闭，打开开关后立即生效', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final settings = BotCapabilitySettings();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () =>
                    showBotCapabilityDialog(context, settings: settings),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(find.text('本机能力范围'), findsOneWidget);
    for (final domain in BotCapabilityDomain.values) {
      expect(find.text(domain.label), findsOneWidget);
    }
    expect(find.text('隐私'), findsWidgets);
    expect(find.text('写操作'), findsWidgets);
    expect(settings.isEnabled('system.processes'), isFalse);

    final tile = find.widgetWithText(SwitchListTile, '进程列表');
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();

    expect(settings.isEnabled('system.processes'), isTrue);
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
  });

  testWidgets('恢复默认把开关拉回目录默认值', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final settings = BotCapabilitySettings();
    await settings.setEnabled('system.software', true);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () =>
                    showBotCapabilityDialog(context, settings: settings),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('恢复默认'));
    await tester.pumpAndSettle();

    expect(settings.isEnabled('system.software'), isFalse);
    expect(settings.isEnabled('device.info'), isTrue);
  });
}

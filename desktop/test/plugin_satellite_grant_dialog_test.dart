import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/widgets/plugin_satellite_grant_dialog.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';

PluginManifest _manifest({
  List<String> platforms = const <String>['linux'],
  List<String> capabilities = const <String>['systemd.units'],
  String privilege = 'root',
}) {
  return PluginManifest(
    schemaVersion: 1,
    apiVersion: 1,
    id: 'com.example.server',
    name: '服务器管理',
    version: PluginVersion.parse('1.0.0'),
    uses: const <String>['ui.close'],
    permissions: const <String>['satellite'],
    satellite: PluginSatelliteSpec(
      platforms: platforms,
      capabilities: capabilities,
      privilege: privilege,
    ),
  );
}

Future<List<PluginSatelliteSelection>?> _open(
  WidgetTester tester, {
  required PluginManifest manifest,
  required List<PluginSatelliteTarget> targets,
}) async {
  List<PluginSatelliteSelection>? result;
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await showPluginSatelliteGrantDialog(
                context,
                manifest: manifest,
                targets: targets,
              );
            },
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
  return result;
}

void main() {
  testWidgets('只列出匹配平台的分身，未勾选不能同意', (tester) async {
    await _open(
      tester,
      manifest: _manifest(platforms: const <String>['linux']),
      targets: const <PluginSatelliteTarget>[
        PluginSatelliteTarget(
          terminalId: 'term_linux',
          label: 'seoul-1',
          platform: 'linux',
          online: true,
        ),
        PluginSatelliteTarget(
          terminalId: 'term_mac',
          label: 'mac-mini',
          platform: 'macos',
        ),
      ],
    );

    expect(find.text('在分身上运行「服务器管理」'), findsOneWidget);
    expect(find.text('目标平台：Linux'), findsOneWidget);
    expect(find.textContaining('运行身份：root'), findsOneWidget);
    expect(find.textContaining('systemd.units'), findsOneWidget);
    expect(find.text('seoul-1'), findsOneWidget);
    expect(find.text('mac-mini'), findsNothing);

    final confirm = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '同意并授权'),
    );
    expect(confirm.onPressed, isNull);
  });

  testWidgets('逐台勾选并返回所选分身与平台', (tester) async {
    List<PluginSatelliteSelection>? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showPluginSatelliteGrantDialog(
                  context,
                  manifest: _manifest(
                    platforms: const <String>['linux', 'macos'],
                  ),
                  targets: const <PluginSatelliteTarget>[
                    PluginSatelliteTarget(
                      terminalId: 'term_linux_a',
                      label: 'linux-a',
                      platform: 'linux',
                    ),
                    PluginSatelliteTarget(
                      terminalId: 'term_linux_b',
                      label: 'linux-b',
                      platform: 'linux',
                    ),
                  ],
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('linux-a'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '同意并授权'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.map((item) => item.terminalId), ['term_linux_a']);
    expect(result!.single.platform, 'linux');
  });

  testWidgets('没有匹配分身时不能授权并提示先安装分身', (tester) async {
    await _open(
      tester,
      manifest: _manifest(),
      targets: const <PluginSatelliteTarget>[
        PluginSatelliteTarget(
          terminalId: 'term_win',
          label: 'windows-box',
          platform: 'windows',
        ),
      ],
    );

    expect(find.textContaining('当前没有匹配该平台的分身'), findsOneWidget);
    final confirm = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '同意并授权'),
    );
    expect(confirm.onPressed, isNull);
  });
}

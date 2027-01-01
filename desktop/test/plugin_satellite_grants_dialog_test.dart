import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_satellite_grants.dart';
import 'package:lgroup_app_kit/widgets/plugin_satellite_grants_dialog.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';

PluginManifest _manifest() {
  return PluginManifest(
    schemaVersion: 1,
    apiVersion: 1,
    id: 'com.example.server',
    name: '服务器管理',
    version: PluginVersion.parse('1.0.0'),
    uses: const <String>['ui.close'],
    permissions: const <String>['satellite'],
    satellite: const PluginSatelliteSpec(
      platforms: <String>['linux'],
      capabilities: <String>['systemd.units', 'apps.deploy'],
      privilege: 'root',
    ),
  );
}

class _MemoryStore extends PluginSatelliteGrantStore {
  _MemoryStore(super.dataDirectory);

  final List<PluginSatelliteGrant> _grants = <PluginSatelliteGrant>[];

  void seed(PluginSatelliteGrant grant) => _grants.add(grant);

  @override
  Future<List<PluginSatelliteGrant>> grantsFor(String pluginId) async =>
      <PluginSatelliteGrant>[
        for (final grant in _grants)
          if (grant.pluginId == pluginId) grant,
      ];

  @override
  Future<bool> revoke({
    required String pluginId,
    required String terminalId,
  }) async {
    final before = _grants.length;
    _grants.removeWhere(
      (grant) =>
          grant.pluginId == pluginId && grant.terminalId == terminalId,
    );
    return _grants.length != before;
  }
}

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lgroup_grants_ui_');
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  testWidgets('列出已授权分身并支持逐台撤销', (tester) async {
    final store = _MemoryStore(directory)
      ..seed(
        PluginSatelliteGrant(
          pluginId: 'com.example.server',
          terminalId: 'term_seoul',
          platform: 'linux',
          capabilities: const <String>['systemd.units', 'apps.deploy'],
          privilege: 'root',
          grantedAt: DateTime.now(),
        ),
      );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () {
                showPluginSatelliteGrantsDialog(
                  context,
                  manifest: _manifest(),
                  dataDirectory: directory,
                  store: store,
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

    expect(find.text('「服务器管理」分身授权'), findsOneWidget);
    expect(find.text('term_seoul'), findsOneWidget);
    expect(find.textContaining('linux · root'), findsOneWidget);
    expect(find.textContaining('systemd.units、apps.deploy'), findsOneWidget);

    await tester.tap(find.byTooltip('撤销该分身授权'));
    await tester.pumpAndSettle();
    expect(find.text('term_seoul'), findsNothing);
    expect(find.textContaining('尚未授权任何分身运行'), findsOneWidget);
    expect(await store.grantsFor('com.example.server'), isEmpty);
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/widgets/plugin_install_consent_dialog.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';

PluginManifest _manifest({
  List<String> permissions = const <String>[],
  List<String> networkHosts = const <String>[],
  String changelog = '',
  PluginSatelliteSpec? satellite,
}) {
  return PluginManifest(
    schemaVersion: 1,
    apiVersion: 1,
    id: 'com.example.demo',
    name: '演示插件',
    version: PluginVersion.parse('1.0.1'),
    uses: const <String>['ui.close'],
    permissions: permissions,
    networkHosts: networkHosts,
    changelog: changelog,
    satellite: satellite,
  );
}

Future<void> _openDialog(
  WidgetTester tester, {
  required PluginManifest manifest,
  PluginManifest? previous,
  required bool isUpdate,
  required void Function(bool? result) onResult,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final result = await showPluginInstallConsentDialog(
                context,
                manifest: manifest,
                previousManifest: previous,
                isUpdate: isUpdate,
              );
              onResult(result);
            },
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('安装确认框逐项列出权限说明并要求明确同意', (tester) async {
    bool? result;
    await _openDialog(
      tester,
      manifest: _manifest(
        permissions: const <String>['library', 'network'],
        networkHosts: const <String>['api.example.com'],
      ),
      isUpdate: false,
      onResult: (value) => result = value,
    );

    expect(find.text('安装「演示插件」'), findsOneWidget);
    expect(find.text('插件私有文件空间'), findsOneWidget);
    expect(find.text('网络访问'), findsOneWidget);
    expect(find.textContaining('白名单'), findsOneWidget);
    expect(find.textContaining('api.example.com'), findsOneWidget);
    expect(find.text('同意并安装'), findsOneWidget);
    expect(result, isNull);

    await tester.tap(find.text('同意并安装'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('更新新增权限时高亮新增项并需重新确认', (tester) async {
    bool? result;
    await _openDialog(
      tester,
      manifest: _manifest(
        permissions: const <String>['library', 'library.shared'],
        networkHosts: const <String>['api.example.com'],
      ),
      previous: _manifest(permissions: const <String>['library']),
      isUpdate: true,
      onResult: (value) => result = value,
    );

    expect(find.text('更新「演示插件」'), findsOneWidget);
    expect(find.textContaining('本次更新将扩大授权范围'), findsOneWidget);
    expect(find.textContaining('新增权限：用户共享的资料库'), findsOneWidget);
    expect(find.textContaining('新增可访问域名：api.example.com'), findsOneWidget);
    expect(find.text('新增'), findsOneWidget);
    expect(find.text('同意并更新'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isFalse);
  });

  testWidgets('需要分身运行且以 root 运行时安装确认框明确告警', (tester) async {
    bool? result;
    await _openDialog(
      tester,
      manifest: _manifest(
        permissions: const <String>['satellite'],
        satellite: const PluginSatelliteSpec(
          platforms: <String>['linux'],
          capabilities: <String>['systemd.units', 'apps.deploy'],
          privilege: 'root',
          reason: '部署并管理服务器上的 Go 应用',
        ),
      ),
      isUpdate: false,
      onResult: (value) => result = value,
    );

    expect(find.text('需要分身运行'), findsOneWidget);
    expect(find.text('分身运行'), findsOneWidget);
    expect(find.text('目标平台：Linux'), findsOneWidget);
    expect(find.textContaining('运行身份：root'), findsOneWidget);
    expect(find.textContaining('systemd.units、apps.deploy'), findsOneWidget);
    expect(find.textContaining('部署并管理服务器上的 Go 应用'), findsOneWidget);
    expect(find.textContaining('明确同意'), findsWidgets);
    expect(result, isNull);

    await tester.tap(find.text('同意并安装'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('更新新增分身平台或提升为 root 时需重新确认', (tester) async {
    bool? result;
    await _openDialog(
      tester,
      manifest: _manifest(
        permissions: const <String>['satellite'],
        satellite: const PluginSatelliteSpec(
          platforms: <String>['linux', 'macos'],
          capabilities: <String>['systemd.units', 'apps.deploy'],
          privilege: 'root',
        ),
      ),
      previous: _manifest(
        permissions: const <String>['satellite'],
        satellite: const PluginSatelliteSpec(
          platforms: <String>['linux'],
          capabilities: <String>['systemd.units'],
        ),
      ),
      isUpdate: true,
      onResult: (value) => result = value,
    );

    expect(find.textContaining('本次更新将扩大授权范围'), findsOneWidget);
    expect(find.textContaining('新增分身运行授权'), findsOneWidget);
    expect(find.textContaining('Linux、macOS'), findsWidgets);
    expect(find.textContaining('以 root 运行'), findsOneWidget);
    expect(find.text('新增'), findsOneWidget);

    await tester.tap(find.text('同意并更新'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('更新确认框展示 manifest.changelog', (tester) async {
    await _openDialog(
      tester,
      manifest: _manifest(changelog: '修复崩溃\n新增到期时间'),
      previous: _manifest(),
      isUpdate: true,
      onResult: (_) {},
    );

    expect(find.text('更新日志'), findsOneWidget);
    expect(find.textContaining('修复崩溃'), findsOneWidget);
    expect(find.textContaining('新增到期时间'), findsOneWidget);
  });
}

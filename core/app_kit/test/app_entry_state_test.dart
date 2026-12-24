import 'package:lgroup_app_core/app_core.dart';
import 'package:lgroup_app_kit/services/apps/app_entry_state.dart';
import 'package:flutter_test/flutter_test.dart';

AppDefinition _definition({
  String id = 'demo',
  bool launchable = false,
  String capabilityPack = '',
}) => AppDefinition(
  id: id,
  version: '1.0.0',
  name: id,
  description: '',
  source: AppSource.builtin,
  launchable: launchable,
  capabilityPack: capabilityPack,
);

void main() {
  test('已订阅且便携包装好时为已安装，图标不灰', () {
    final state = AppEntryState.resolve(
      definition: _definition(),
      subscribed: true,
      portableInstalled: true,
      portableSupported: true,
    );

    expect(state.availability, AppEntryAvailability.installed);
    expect(state.dimmed, isFalse);
    expect(state.statusLabel, '已安装');
  });

  test('有便携产物但没装时是未安装，可继续安装', () {
    final state = AppEntryState.resolve(
      definition: _definition(),
      subscribed: true,
      portableInstalled: false,
      portableSupported: true,
      legacyStatus: const AppInstallStatus(installed: false, unsupported: true),
    );

    expect(state.availability, AppEntryAvailability.notInstalled);
    expect(state.hostSupported, isTrue);
    expect(state.dimmed, isTrue);
  });

  test('系统安装的应用按旧检测算已安装', () {
    final state = AppEntryState.resolve(
      definition: _definition(id: 'wechat'),
      subscribed: true,
      portableInstalled: false,
      portableSupported: false,
      legacyStatus: const AppInstallStatus(
        installed: true,
        location: 'C:/WeChat/WeChat.exe',
      ),
    );

    expect(state.availability, AppEntryAvailability.installed);
  });

  test('没有产物且旧检测不兼容时标本机不兼容', () {
    final state = AppEntryState.resolve(
      definition: _definition(id: 'server_manager'),
      subscribed: true,
      portableInstalled: false,
      portableSupported: false,
      legacyStatus: const AppInstallStatus(installed: false, unsupported: true),
    );

    expect(state.availability, AppEntryAvailability.unsupported);
    expect(state.statusLabel, '本机不兼容');
  });

  test('未订阅但本机已装：如实显示「已安装 · 未订阅」，仍灰显', () {
    final state = AppEntryState.resolve(
      definition: _definition(),
      subscribed: false,
      portableInstalled: true,
      portableSupported: true,
    );

    expect(state.availability, AppEntryAvailability.installedUnsubscribed);
    expect(state.dimmed, isTrue);
    expect(state.statusLabel, '已安装 · 未订阅');
  });

  test('未订阅且本机没装时是未订阅', () {
    final state = AppEntryState.resolve(
      definition: _definition(),
      subscribed: false,
      portableInstalled: false,
      portableSupported: true,
      legacyStatus: const AppInstallStatus(installed: false),
    );

    expect(state.availability, AppEntryAvailability.unsubscribed);
    expect(state.dimmed, isTrue);
    expect(state.statusLabel, '未订阅');
  });
}

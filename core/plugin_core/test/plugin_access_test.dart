import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:test/test.dart';

PluginPrincipal _principal({
  String pluginId = 'com.dobuilder.startup',
  PluginTrust trust = PluginTrust.market,
  Set<String> capabilities = const <String>{'process'},
}) {
  return PluginPrincipal(
    pluginId: pluginId,
    trust: trust,
    publisherId: pluginPublisherIdOf(pluginId),
    capabilities: capabilities,
  );
}

void main() {
  test('发布者与信任级别共同决定系统动作', () {
    final access = kOfficialPluginActionAccess;
    final allowed = evaluatePluginActionAccess(
      access: access,
      principal: _principal(),
      exposure: PluginExposure.ui,
      actionId: 'startup.load',
    );
    expect(allowed.allowed, isTrue);

    final local = evaluatePluginActionAccess(
      access: access,
      principal: _principal(trust: PluginTrust.local),
      exposure: PluginExposure.ui,
      actionId: 'startup.load',
    );
    expect(local.allowed, isFalse);
    expect(local.code, 'trust_too_low');

    final thirdParty = evaluatePluginActionAccess(
      access: access,
      principal: _principal(pluginId: 'com.example.startup'),
      exposure: PluginExposure.ui,
      actionId: 'startup.load',
    );
    expect(thirdParty.allowed, isFalse);
    expect(thirdParty.code, 'forbidden');
  });

  test('精确插件 id 通道替代 callerPluginId', () {
    const access = PluginActionAccess(
      pluginIds: <String>{'com.dqq.server_manager'},
    );
    final allowed = evaluatePluginActionAccess(
      access: access,
      principal: _principal(
        pluginId: 'com.dqq.server_manager',
        trust: PluginTrust.local,
      ),
      exposure: PluginExposure.ui,
    );
    expect(allowed.allowed, isTrue);

    final denied = evaluatePluginActionAccess(
      access: access,
      principal: _principal(pluginId: 'com.dobuilder.other'),
      exposure: PluginExposure.ui,
    );
    expect(denied.allowed, isFalse);
    expect(denied.code, 'forbidden');
  });

  test('入口、权限与能力分别校验', () {
    const access = PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui},
      capabilities: <String>{'system.startup.manage'},
    );
    final script = evaluatePluginActionAccess(
      access: access,
      principal: _principal(capabilities: <String>{'system.startup.manage'}),
      exposure: PluginExposure.script,
    );
    expect(script.allowed, isFalse);
    expect(script.code, 'exposure_forbidden');

    final missingCapability = evaluatePluginActionAccess(
      access: access,
      principal: _principal(capabilities: const <String>{}),
      exposure: PluginExposure.ui,
    );
    expect(missingCapability.allowed, isFalse);
    expect(missingCapability.code, 'capability_missing');

    final missingPermission = evaluatePluginActionAccess(
      access: access,
      principal: _principal(capabilities: <String>{'system.startup.manage'}),
      exposure: PluginExposure.ui,
      requiredPermissions: const <String>{'process'},
    );
    expect(missingPermission.allowed, isFalse);
    expect(missingPermission.code, 'permission_missing');
  });

  test('键盘捕获动作允许脚本 UI 入口', () {
    for (final action in <String>[
      'input.keyboard.start',
      'input.keyboard.stop',
      'input.keyboard.diagnostics',
    ]) {
      final spec = pluginHostActionById(action);
      expect(spec, isNotNull, reason: action);
      expect(spec!.access.exposures, contains(PluginExposure.script));
    }
  });

  test('需要二次确认时仍然放行但带确认标记', () {
    const access = PluginActionAccess(requiresConfirmation: true);
    final decision = evaluatePluginActionAccess(
      access: access,
      principal: _principal(),
      exposure: PluginExposure.ui,
    );
    expect(decision.allowed, isTrue);
    expect(decision.requiresConfirmation, isTrue);
  });
}

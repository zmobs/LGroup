import 'dart:io';

import 'package:dobuilder_app_kit/services/chat/bot_capability_catalog.dart';
import 'package:dobuilder_app_kit/services/chat/bot_capability_settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dataDirectory;
  late BotCapabilitySettings settings;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp(
      'dobuilder_cap_settings_',
    );
    settings = BotCapabilitySettings();
    await settings.init(dataDirectory);
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  test('基础能力与写操作默认开启，隐私能力默认关闭', () {
    expect(settings.isEnabled('device.info'), isTrue);
    expect(settings.isEnabled('system.metrics'), isTrue);
    expect(settings.isEnabled('diary.read'), isTrue);
    expect(settings.isEnabled('automation.run'), isTrue);
    expect(settings.isEnabled('system.processes'), isFalse);
    expect(settings.isEnabled('network.info'), isFalse);
    expect(settings.isEnabled('system.software'), isFalse);
  });

  test('forceAll 只放行普通能力，敏感能力仍默认关闭', () {
    final forced = BotCapabilitySettings(forceAll: true);
    expect(forced.isEnabled('device.info'), isTrue);
    expect(forced.isEnabled('system.metrics'), isTrue);
    expect(forced.isEnabled('system.processes'), isFalse);
    expect(forced.isEnabled('network.info'), isFalse);
    expect(forced.isEnabled('system.software'), isFalse);
  });

  test('修改后落盘，重新加载仍然生效', () async {
    await settings.setEnabled('system.processes', true);
    await settings.setEnabled('device.info', false);

    final reloaded = BotCapabilitySettings();
    await reloaded.init(dataDirectory);

    expect(reloaded.isEnabled('system.processes'), isTrue);
    expect(reloaded.isEnabled('device.info'), isFalse);
    // 没动过的项仍按默认值走，不受已保存的覆盖项影响。
    expect(reloaded.isEnabled('system.metrics'), isTrue);
    expect(reloaded.isEnabled('network.info'), isFalse);
  });

  test('改回默认值会清掉覆盖项，配置文件保持最小', () async {
    await settings.setEnabled('device.info', false);
    expect(settings.isOverridden('device.info'), isTrue);

    await settings.setEnabled('device.info', true);
    expect(settings.isOverridden('device.info'), isFalse);
  });

  test('恢复默认后所有能力回到目录默认值', () async {
    await settings.setEnabled('system.processes', true);
    await settings.setEnabled('device.info', false);

    await settings.resetToDefaults();

    final expected = kBotCapabilityCatalog
        .where((info) => info.enabledByDefault)
        .length;
    expect(settings.enabledCount, expected);
    expect(settings.isEnabled('system.processes'), isFalse);
    expect(settings.isEnabled('device.info'), isTrue);
    expect(settings.file, isNotNull);
  });

  test('损坏的配置文件按默认值处理，不影响启动', () async {
    final file = File(
      '${dataDirectory.path}${Platform.pathSeparator}chat'
      '${Platform.pathSeparator}bot_capabilities.json',
    );
    await file.parent.create(recursive: true);
    await file.writeAsString('{不是合法 JSON');

    final reloaded = BotCapabilitySettings();
    await reloaded.init(dataDirectory);

    expect(reloaded.isEnabled('device.info'), isTrue);
    expect(reloaded.isEnabled('system.processes'), isFalse);
  });
}

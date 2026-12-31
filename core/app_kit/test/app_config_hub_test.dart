import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:path/path.dart' as p;

void main() {
  test('hub.enabled 缺省开启，显式 false 保留为旧云端模式回退开关', () async {
    final root = await Directory.systemTemp.createTemp('lg_app_config_hub_');
    addTearDown(() => root.delete(recursive: true));
    final config = AppConfig(rootDirectory: root);

    expect(await config.readHubEnabled(), isTrue);

    // 其他配置项写入不受影响。
    await config.writeThemeMode('dark');
    await config.writeHubEnabled(false);
    expect(await config.readHubEnabled(), isFalse);

    final raw = jsonDecode(await config.configFile.readAsString()) as Map;
    expect((raw['hub'] as Map)['enabled'], isFalse);
    expect(raw['themeMode'], 'dark');

    // 写入时保留 hub 已有扩展字段。
    await config.configFile.writeAsString(
      jsonEncode(<String, dynamic>{
        ...raw.cast<String, dynamic>(),
        'hub': <String, dynamic>{'enabled': false, 'futureFlag': 'keep'},
      }),
    );
    await config.writeHubEnabled(true);
    expect(await config.readHubEnabled(), isTrue);
    final after = jsonDecode(await config.configFile.readAsString()) as Map;
    expect(after['hub'], <String, dynamic>{
      'enabled': true,
      'futureFlag': 'keep',
    });
    expect(after['themeMode'], 'dark');
  });

  test('hub 字段类型异常时按默认开启处理且可修复', () async {
    final root = await Directory.systemTemp.createTemp('lg_app_config_hub_');
    addTearDown(() => root.delete(recursive: true));
    final config = AppConfig(rootDirectory: root);

    await File(p.join(root.path, AppConfig.configFileName))
        .writeAsString(jsonEncode(<String, dynamic>{'hub': 'broken'}));
    expect(await config.readHubEnabled(), isTrue);

    await config.writeHubEnabled(false);
    expect(await config.readHubEnabled(), isFalse);
  });

  test('配置损坏读取失败时按默认开启处理并标记读取失败', () async {
    final root = await Directory.systemTemp.createTemp('lg_app_config_hub_');
    addTearDown(() => root.delete(recursive: true));
    final config = AppConfig(rootDirectory: root);

    await File(p.join(root.path, AppConfig.configFileName))
        .writeAsString('{broken json');
    expect(await config.readHubEnabled(), isTrue);
    expect(config.lastReadFailed, isTrue);
    expect(config.lastReadError, isNotNull);
  });

  test('旧配置首次迁移显式写入 hub.enabled=true，不覆盖已有显式值', () async {
    final root = await Directory.systemTemp.createTemp('lg_app_config_hub_');
    addTearDown(() => root.delete(recursive: true));
    final config = AppConfig(rootDirectory: root);

    await File(p.join(root.path, AppConfig.configFileName))
        .writeAsString(jsonEncode(<String, dynamic>{'themeMode': 'dark'}));
    expect(await config.ensureHubEnabledMigrated(), isTrue);
    expect(await config.readHubEnabled(), isTrue);
    final migrated = jsonDecode(await config.configFile.readAsString()) as Map;
    expect(migrated['hub'], <String, dynamic>{'enabled': true});
    expect(migrated['themeMode'], 'dark');

    expect(await config.ensureHubEnabledMigrated(), isFalse);

    await config.writeHubEnabled(false);
    expect(await config.ensureHubEnabledMigrated(), isFalse);
    expect(await config.readHubEnabled(), isFalse);
  });
}

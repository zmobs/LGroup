import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:path/path.dart' as p;

void main() {
  test('hub.enabled 缺省关闭，读写往返且保留 hub 其他字段', () async {
    final root = await Directory.systemTemp.createTemp('lg_app_config_hub_');
    addTearDown(() => root.delete(recursive: true));
    final config = AppConfig(rootDirectory: root);

    expect(await config.readHubEnabled(), isFalse);

    // 其他配置项写入不受影响。
    await config.writeThemeMode('dark');
    await config.writeHubEnabled(true);
    expect(await config.readHubEnabled(), isTrue);

    final raw = jsonDecode(await config.configFile.readAsString()) as Map;
    expect((raw['hub'] as Map)['enabled'], isTrue);
    expect(raw['themeMode'], 'dark');

    // 写入时保留 hub 已有扩展字段。
    await config.configFile.writeAsString(
      jsonEncode(<String, dynamic>{
        ...raw.cast<String, dynamic>(),
        'hub': <String, dynamic>{'enabled': true, 'futureFlag': 'keep'},
      }),
    );
    await config.writeHubEnabled(false);
    expect(await config.readHubEnabled(), isFalse);
    final after = jsonDecode(await config.configFile.readAsString()) as Map;
    expect(after['hub'], <String, dynamic>{
      'enabled': false,
      'futureFlag': 'keep',
    });
    expect(after['themeMode'], 'dark');
  });

  test('hub 字段类型异常时按关闭处理且可修复', () async {
    final root = await Directory.systemTemp.createTemp('lg_app_config_hub_');
    addTearDown(() => root.delete(recursive: true));
    final config = AppConfig(rootDirectory: root);

    await File(p.join(root.path, AppConfig.configFileName))
        .writeAsString(jsonEncode(<String, dynamic>{'hub': 'broken'}));
    expect(await config.readHubEnabled(), isFalse);

    await config.writeHubEnabled(true);
    expect(await config.readHubEnabled(), isTrue);
  });
}

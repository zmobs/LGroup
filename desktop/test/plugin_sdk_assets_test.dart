import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../tool/generate_plugin_sdk.dart';

/// 守 `plugin-template/schema`、`plugin.d.ts`、Host API 文档与代码同源：
/// 改了 manifest / ui_schema / host_api 后必须重新跑生成器。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('插件 SDK 资产与生成器输出一致', () async {
    final repo = Directory.current;
    final temp = await Directory.systemTemp.createTemp('dobuilder_sdk_');
    addTearDown(() async {
      if (await temp.exists()) {
        await temp.delete(recursive: true);
      }
    });
    await generatePluginSdk(temp);

    final relativeFiles = <String>[
      'plugin-template/schema/manifest.schema.json',
      'plugin-template/schema/ui.schema.json',
      'plugin-template/schema/host-actions.json',
      'plugin-template/plugin.d.ts',
      'plugin-template/docs/host-actions.md',
      'doc/plugin-host-api.generated.md',
    ];
    for (final relative in relativeFiles) {
      final committed = File(p.join(repo.path, relative));
      final generated = File(p.join(temp.path, relative));
      expect(committed.existsSync(), isTrue, reason: '缺少 $relative');
      expect(
        generated.readAsStringSync(),
        committed.readAsStringSync(),
        reason: '$relative 已漂移，请运行 dart run tool/generate_plugin_sdk.dart',
      );
    }
  });

  test('生成的 schema 结构与关键字段可解析', () {
    final repo = Directory.current;
    Map<String, Object?> load(String relative) {
      return jsonDecode(File(p.join(repo.path, relative)).readAsStringSync())
          as Map<String, Object?>;
    }

    final manifest = load('plugin-template/schema/manifest.schema.json');
    final properties = manifest['properties']! as Map<String, Object?>;
    expect(properties, contains('id'));
    expect(properties, contains('uses'));
    expect(properties, contains('permissions'));
    expect(properties, contains('dashboard'));
    final uiKind = properties['uiKind']! as Map<String, Object?>;
    expect(uiKind['enum'], contains('script'));

    final ui = load('plugin-template/schema/ui.schema.json');
    final defs = ui[r'$defs']! as Map<String, Object?>;
    final node = defs['node']! as Map<String, Object?>;
    final variants = node['oneOf']! as List<Object?>;
    final types = <String>{
      for (final variant in variants)
        if (variant is Map)
          ((variant['properties'] as Map<String, Object?>)['type']!
                  as Map<String, Object?>)['const']!
              as String,
    };
    expect(
      types,
      containsAll(<String>['column', 'text', 'button', 'dataGrid']),
    );

    final host = load('plugin-template/schema/host-actions.json');
    final actions = host['actions']! as List<Object?>;
    final ids = <String>{
      for (final action in actions)
        if (action is Map) action['id']! as String,
    };
    expect(
      ids,
      containsAll(<String>['ui.close', 'sqlite.open', 'server_manager.env']),
    );

    final dts = File(p.join(repo.path, 'plugin-template/plugin.d.ts'))
        .readAsStringSync();
    expect(dts, contains('export interface PluginHostActionParams'));
    expect(dts, contains('"ui.pick_file"'));
    expect(dts, contains('export interface PluginUiApi'));
    expect(dts, contains('var pluginUi: PluginUiDefinition'));
    expect(dts, contains('declare global'));
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:do_builder/composition/plugin_registry.dart';
import 'package:dobuilder_app_kit/core/terminal_platforms.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_actions.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_descriptor.dart';
import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/plugin_source.dart';

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  group('插件终端兼容性', () {
    test('未声明的插件默认在所有终端与平台可用', () {
      const plugin = PluginDescriptor(
        id: 'demo',
        title: '演示插件',
        description: '未声明兼容性',
      );
      expect(plugin.supports(TerminalRole.primary, 'windows'), isTrue);
      expect(plugin.supports(TerminalRole.satellite, 'macos'), isTrue);
    });

    test('启动项管理包只允许 Windows，不限制终端角色', () {
      final parsed = parsePluginManifest(
        jsonDecode(
          File('$pluginSourceRoot/com.dobuilder.startup/manifest.json')
              .readAsStringSync(),
        ),
      );
      final plugin = parsed.value;
      expect(plugin, isNotNull, reason: parsed.issues.join('；'));
      expect(
        plugin!.compatibility.supports(
          role: PluginRole.primary,
          platformId: 'windows',
        ),
        isTrue,
      );
      expect(
        plugin.compatibility.supports(
          role: PluginRole.satellite,
          platformId: 'windows',
        ),
        isTrue,
      );
      expect(
        plugin.compatibility.supports(
          role: PluginRole.primary,
          platformId: 'macos',
        ),
        isFalse,
      );
      expect(
        plugin.compatibility.supports(
          role: PluginRole.satellite,
          platformId: 'linux',
        ),
        isFalse,
      );
    });

    test('音乐键盘包只允许主终端 Windows', () {
      final parsed = parsePluginManifest(
        jsonDecode(
          File('$pluginSourceRoot/com.dobuilder.keyboard_music/manifest.json')
              .readAsStringSync(),
        ),
      );
      final plugin = parsed.value;
      expect(plugin, isNotNull, reason: parsed.issues.join('；'));
      expect(
        plugin!.compatibility.supports(
          role: PluginRole.primary,
          platformId: 'windows',
        ),
        isTrue,
      );
      expect(
        plugin.compatibility.supports(
          role: PluginRole.primary,
          platformId: 'macos',
        ),
        isFalse,
      );
      expect(
        plugin.compatibility.supports(
          role: PluginRole.satellite,
          platformId: 'windows',
        ),
        isFalse,
      );
    });

    test('所有声明的平台 id 都在终端平台目录里', () {
      final known = kTerminalPlatforms.map((platform) => platform.id).toSet();
      for (final plugin in PluginRegistry.all) {
        expect(
          plugin.compatibility.platforms.difference(known),
          isEmpty,
          reason: '${plugin.id} 声明了未知平台',
        );
      }
    });
  });

  group('插件动作终端兼容性', () {
    PluginActionSpec tail() => PluginActionSpec(
      pluginId: 'logs',
      actionId: 'tail',
      label: '读取日志',
      description: '只读',
      parameters: const <String, dynamic>{'type': 'object'},
      execute: (args) async => '{"ok":true}',
      compatibility: const TerminalCompatibility(
        platforms: <String>{'windows'},
      ),
    );

    test('describe 只列出当前终端可执行的动作', () {
      final registry = PluginActionRegistry(
        actions: <PluginActionSpec>[tail()],
      );
      expect(
        registry.describe(role: TerminalRole.primary, platformId: 'windows'),
        contains('logs / tail'),
      );
      expect(
        registry.describe(role: TerminalRole.primary, platformId: 'macos'),
        isNot(contains('logs / tail')),
      );
    });

    test('findAvailable 对不匹配的终端返回 null', () {
      final registry = PluginActionRegistry(
        actions: <PluginActionSpec>[tail()],
      );
      expect(
        registry.findAvailable('logs', 'tail', TerminalRole.primary, 'windows'),
        isNotNull,
      );
      expect(
        registry.findAvailable('logs', 'tail', TerminalRole.primary, 'macos'),
        isNull,
      );
    });
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/plugin_source.dart';

/// 守 Host API 目录与宿主实现的一致性：
///
/// - 每个已注册动作都必须有 spec，反向也不能多；
/// - 权限、官方专属、超时必须与 handler 实现一致；
/// - 官方插件与模板里 `uses` 的动作都必须在目录里。
void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  TestWidgetsFlutterBinding.ensureInitialized();

  final registry = PluginUiActionRegistry.instance;
  final builtinUiActions = <String>{
    PluginUiActionRegistry.closeActionId,
    PluginUiActionRegistry.cancelActionId,
    PluginUiActionRegistry.setFormActionId,
    PluginUiActionRegistry.setBusyActionId,
    PluginUiActionRegistry.reloadActionId,
    PluginUiActionRegistry.navigateActionId,
    PluginUiActionRegistry.backActionId,
  };
  final registered = <String>{...registry.actionIds, ...builtinUiActions};
  final declared = <String>{for (final spec in kPluginHostActions) spec.id};

  test('目录与注册表动作集合一致', () {
    expect(
      declared.difference(registered),
      isEmpty,
      reason: '这些动作有 spec 但没有实现',
    );
    expect(
      registered.difference(declared),
      isEmpty,
      reason: '这些动作已注册但缺少 Host API spec',
    );
    expect(declared, hasLength(kPluginHostActions.length), reason: '动作 id 重复');
  });

  test('权限 / 超时与实现一致', () {
    for (final spec in kPluginHostActions) {
      expect(isValidActionId(spec.id), isTrue, reason: '动作 id 不合法：${spec.id}');
      final required = registry.permissionsFor(spec.id);
      expect(required, spec.permissions, reason: '${spec.id} 的权限与 handler 不一致');
      final timeout = registry.timeoutFor(spec.id)?.inSeconds;
      expect(
        timeout,
        spec.timeoutSeconds,
        reason: '${spec.id} 的超时与 handler 不一致',
      );
      expect(spec.summary.trim(), isNotEmpty, reason: '${spec.id} 缺少说明');
      expect(spec.group.trim(), isNotEmpty, reason: '${spec.id} 缺少分组');
    }
  });

  test('官方插件与模板声明的 uses 都在目录里', () {
    final missing = <String>[];
    final roots = <String>['plugin-template', pluginSourceRoot];
    for (final root in roots) {
      final index = File(p.join(root, 'index.json'));
      final directories = <Directory>[];
      if (index.existsSync()) {
        final decoded =
            jsonDecode(index.readAsStringSync()) as Map<String, Object?>;
        final plugins = decoded['plugins'];
        if (plugins is List) {
          for (final raw in plugins) {
            final id = raw is Map ? raw['path'] : raw;
            if (id is String && id.trim().isNotEmpty) {
              directories.add(Directory(p.join(root, id.trim())));
            }
          }
        }
      } else {
        directories.add(Directory(root));
      }
      for (final directory in directories) {
        final manifestFile = File(p.join(directory.path, 'manifest.json'));
        if (!manifestFile.existsSync()) {
          continue;
        }
        final parsed = parsePluginManifest(
          jsonDecode(manifestFile.readAsStringSync()),
        );
        expect(
          parsed.value,
          isNotNull,
          reason: '${manifestFile.path} 解析失败：${parsed.issues.join('；')}',
        );
        for (final action in parsed.value!.uses) {
          if (!declared.contains(action)) {
            missing.add('${manifestFile.path}: $action');
          }
        }
      }
    }
    expect(missing, isEmpty, reason: '以下 uses 没有 Host API 文档：$missing');
  });
}

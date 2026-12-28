import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';

import '../../models/startup_item.dart';
import '../../services/startup_item_service.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

/// 启动项动作的公共基类：系统调用都走 [service]，测试可注入假实现。
abstract class StartupActionHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  const StartupActionHandler({this.service});

  @override
  Set<String> get requiredPermissions => const <String>{'process'};

  /// 启动项服务；为空时用真实实现（读注册表 / 启动文件夹）。
  final StartupItemService? service;

  StartupItemService get _service => service ?? const StartupItemService();
}

/// 读启动项：列出注册表 Run 与启动文件夹里的全部登录启动项。
final class StartupLoadHandler extends StartupActionHandler {
  const StartupLoadHandler({super.service});

  @override
  String get id => 'startup.load';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    try {
      final items = await _service.listItems();
      return PluginActionResult(state: _itemsState(items), toast: '已刷新启动项');
    } on StartupItemException catch (error) {
      return PluginActionResult.failure(error.message, code: 'startup_failed');
    } catch (error) {
      return PluginActionResult.failure(
        '读取启动项失败：$error',
        code: 'startup_failed',
      );
    }
  }
}

/// 启用 / 停用某个启动项。
final class StartupSetEnabledHandler extends StartupActionHandler {
  const StartupSetEnabledHandler({super.service});

  @override
  String get id => 'startup.set_enabled';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final item = _itemFromParams(params);
    if (item == null) {
      return const PluginActionResult.failure('启动项参数不合法', code: 'bad_params');
    }
    final enabled = params['enabled'] == true;
    try {
      await _service.setEnabled(item, enabled);
      final items = await _service.listItems();
      return PluginActionResult(
        state: _itemsState(items),
        toast: '${item.name} 已${enabled ? '启用' : '停用'}',
      );
    } on StartupItemException catch (error) {
      return PluginActionResult.failure(error.message, code: 'startup_failed');
    } catch (error) {
      return PluginActionResult.failure(
        '修改启动项状态失败：$error',
        code: 'startup_failed',
      );
    }
  }
}

/// 删除某个启动项。
final class StartupDeleteHandler extends StartupActionHandler {
  const StartupDeleteHandler({super.service});

  @override
  String get id => 'startup.delete';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final item = _itemFromParams(params);
    if (item == null) {
      return const PluginActionResult.failure('启动项参数不合法', code: 'bad_params');
    }
    try {
      await _service.deleteItem(item);
      final items = await _service.listItems();
      return PluginActionResult(
        state: _itemsState(items),
        toast: '${item.name} 已删除',
      );
    } on StartupItemException catch (error) {
      return PluginActionResult.failure(error.message, code: 'startup_failed');
    } catch (error) {
      return PluginActionResult.failure(
        '删除启动项失败：$error',
        code: 'startup_failed',
      );
    }
  }
}

/// 新增一个启动项。
final class StartupAddHandler extends StartupActionHandler {
  const StartupAddHandler({super.service});

  @override
  String get id => 'startup.add';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final name = params['name'];
    final command = params['command'];
    final scope = params['scope'];
    final trimmedName = name is String ? name.trim() : '';
    final trimmedCommand = command is String ? command.trim() : '';
    if (trimmedName.isEmpty || trimmedCommand.isEmpty) {
      return const PluginActionResult.failure(
        '名称与启动命令都不能为空',
        code: 'bad_params',
      );
    }
    final draft = StartupItemDraft(
      name: trimmedName,
      command: trimmedCommand,
      scope: scope == 'allUsers'
          ? StartupItemScope.allUsers
          : StartupItemScope.currentUser,
    );
    try {
      final existing = await _service.listItems();
      final duplicate = existing.any(
        (item) =>
            item.isRegistry &&
            item.scope == draft.scope &&
            item.name.toLowerCase() == draft.name.toLowerCase(),
      );
      if (duplicate) {
        return const PluginActionResult.failure('已存在同名启动项', code: 'duplicate');
      }
      await _service.addItem(draft);
      final items = await _service.listItems();
      return PluginActionResult(
        state: _itemsState(items),
        form: const <String, Object?>{'addOpen': false},
        toast: '${draft.name} 已新增',
      );
    } on StartupItemException catch (error) {
      return PluginActionResult.failure(error.message, code: 'startup_failed');
    } catch (error) {
      return PluginActionResult.failure(
        '新增启动项失败：$error',
        code: 'startup_failed',
      );
    }
  }
}

/// 复制某个启动项的启动命令；与内置 Dart 页面同义。
final class StartupCopyCommandHandler extends StartupActionHandler {
  const StartupCopyCommandHandler({super.service, this.copy});

  /// 测试注入的剪贴板写入；为空时用系统剪贴板。
  final Future<void> Function(String text)? copy;

  @override
  String get id => 'startup.copy_command';

  @override
  Set<String> get requiredPermissions => const <String>{'clipboard'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final item = _itemFromParams(params);
    if (item == null) {
      return const PluginActionResult.failure('启动项参数不合法', code: 'bad_params');
    }
    try {
      final text = item.displayCommand;
      final writer = copy;
      if (writer != null) {
        await writer(text);
      } else {
        await Clipboard.setData(ClipboardData(text: text));
      }
      return const PluginActionResult(toast: '启动命令已复制');
    } catch (error) {
      return PluginActionResult.failure(
        '复制启动命令失败：$error',
        code: 'startup_failed',
      );
    }
  }
}

/// 把当前启动项导出成文本文件；与内置 Dart 页面同义。
final class StartupExportHandler extends StartupActionHandler
    implements PluginActionTimeoutAware {
  const StartupExportHandler({super.service, this.pickPath});

  /// 测试注入的保存路径选择；为空时弹出系统保存对话框。
  final Future<String?> Function()? pickPath;

  @override
  String get id => 'startup.export';

  @override
  Set<String> get requiredPermissions => const <String>{'files'};

  /// 系统保存对话框需要等用户操作，放宽超时。
  @override
  Duration get timeout => const Duration(minutes: 10);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    try {
      final items = await _service.listItems();
      if (items.isEmpty) {
        return const PluginActionResult(toast: '没有可导出的启动项');
      }
      final picker = pickPath;
      final path = picker != null
          ? await picker()
          : await FilePicker.platform.saveFile(
              dialogTitle: '导出启动项',
              fileName: 'startup_items.txt',
              type: FileType.custom,
              allowedExtensions: const <String>['txt'],
            );
      if (path == null || path.trim().isEmpty) {
        return const PluginActionResult();
      }
      await File(path).writeAsString(_exportText(items), flush: true);
      return PluginActionResult(toast: '已导出到 $path');
    } on StartupItemException catch (error) {
      return PluginActionResult.failure(error.message, code: 'startup_failed');
    } catch (error) {
      return PluginActionResult.failure(
        '导出启动项失败：$error',
        code: 'startup_failed',
      );
    }
  }
}

String _exportText(List<StartupItem> items) {
  final buffer = StringBuffer();
  buffer.writeln('启动项导出 - ${DateTime.now()}');
  buffer.writeln(
    '总数: ${items.length}，已启用: ${items.where((item) => item.enabled).length}',
  );
  buffer.writeln('');
  for (final item in items) {
    buffer.writeln('名称: ${item.name}');
    buffer.writeln('类型: ${item.kindLabel}');
    buffer.writeln('范围: ${item.isUserLevel ? '当前用户' : '所有用户'}');
    buffer.writeln('状态: ${item.enabled ? '已启用' : '已停用'}');
    buffer.writeln('命令: ${item.displayCommand}');
    buffer.writeln('位置: ${item.location}');
    buffer.writeln('---');
  }
  return buffer.toString();
}

/// 把插件传来的条目还原成 [StartupItem]，并校验它落在白名单位置里。
///
/// 插件页把表格行原样回传：这里只认注册表 Run 键与启动文件夹白名单，
/// 避免插件把任意注册表路径塞进来当成删除目标。
StartupItem? _itemFromParams(Map<String, Object?> params) {
  final raw = params['item'];
  if (raw is! Map) {
    return null;
  }
  final map = <String, Object?>{};
  for (final entry in raw.entries) {
    if (entry.key is String) {
      map[entry.key as String] = entry.value;
    }
  }
  final item = StartupItem.fromMap(map);
  if (!StartupItemService.isTrustedItem(item)) {
    return null;
  }
  return item;
}

/// 页面状态：条目列表与统计。
Map<String, Object?> _itemsState(List<StartupItem> items) {
  return <String, Object?>{
    'items': <Map<String, Object?>>[
      for (final item in items)
        <String, Object?>{
          'id': item.id,
          'name': item.name,
          'command': item.command,
          'kind': item.kind.name,
          'scope': item.scope.name,
          'location': item.location,
          'approvedLocation': item.approvedLocation,
          'filePath': item.filePath,
          'enabled': item.enabled,
          'kindLabel': item.kindLabel,
          'scopeLabel': item.scopeLabel,
          'sourceLabel': item.sourceLabel,
          'enabledLabel': item.enabled ? '已启用' : '已停用',
          'displayCommand': item.displayCommand,
        },
    ],
    'count': items.length,
    'enabledCount': items.where((item) => item.enabled).length,
  };
}

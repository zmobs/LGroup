import 'dart:io';
import 'dart:isolate';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/formatters.dart';
import '../../data/app_config.dart';
import '../trace_cleaner_service.dart';
import 'opencode_quota_service.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

/// 官方插件可复用的「应用痕迹清理」宿主动作。
///
/// 具体清理哪些目录由调用方插件包内的 `manifest.cleanup` 规则文件声明；宿主
/// 只提供扫描、删除、结束进程、重装命令的通用实现，不内置任何具体应用的
/// 路径。规则在宿主加载插件时解析并校验，动作执行时直接使用当前插件自己的
/// [PluginInvocationContext.cleanup]，不接受动作参数传入目标路径。
///
/// 调用方策略在 Host API spec 里声明为官方发布者 + 市场/内置来源；删除与
/// 重装这类危险操作仍要求插件界面的二次确认触发。

List<String> _parseCustomPaths(Object? raw) {
  final Iterable<String> rawItems;
  if (raw is String) {
    rawItems = raw.split(RegExp(r'\r?\n'));
  } else if (raw is List) {
    rawItems = raw.whereType<String>();
  } else {
    return const <String>[];
  }
  final result = <String>[];
  for (final item in rawItems) {
    final trimmed = item.trim();
    if (trimmed.isEmpty) {
      continue;
    }
    try {
      final normalized = p.normalize(p.absolute(trimmed));
      if (!TraceCleanerService.isSafeCustomPath(normalized)) {
        continue;
      }
      if (!result.contains(normalized)) {
        result.add(normalized);
      }
    } catch (_) {
      // 非法路径直接忽略，由调用方按当前安全目录继续。
    }
  }
  return result;
}

Future<Map<String, Object?>> _scanInBackground(
  PluginCleanupSpec spec,
  List<String> customPaths,
) async {
  final specJson = spec.toJson();
  try {
    return await Isolate.run(() {
      final parsed = parsePluginCleanupSpec(specJson).value;
      if (parsed == null) {
        throw StateError('清理规则无法序列化');
      }
      return TraceCleanerService.scan(parsed, customPaths: customPaths);
    });
  } catch (error, stackTrace) {
    AppLogger.instance.warn(
      'AppTraces',
      '扫描 ${spec.name} 的 isolate 执行失败，回退主线程',
      error: error,
      stackTrace: stackTrace,
    );
    return TraceCleanerService.scan(spec, customPaths: customPaths);
  }
}

Future<Map<String, Object?>> _cleanInBackground(
  PluginCleanupSpec spec,
  List<String> paths,
  List<String> customPaths,
) async {
  final specJson = spec.toJson();
  try {
    return await Isolate.run(() {
      final parsed = parsePluginCleanupSpec(specJson).value;
      if (parsed == null) {
        throw StateError('清理规则无法序列化');
      }
      return TraceCleanerService.clean(parsed, paths, customPaths: customPaths);
    });
  } catch (error, stackTrace) {
    AppLogger.instance.warn(
      'AppTraces',
      '清理 ${spec.name} 的 isolate 执行失败，回退主线程',
      error: error,
      stackTrace: stackTrace,
    );
    return TraceCleanerService.clean(spec, paths, customPaths: customPaths);
  }
}

Future<Map<String, Object?>> _killInBackground(PluginCleanupSpec spec) async {
  final specJson = spec.toJson();
  try {
    return await Isolate.run(() {
      final parsed = parsePluginCleanupSpec(specJson).value;
      if (parsed == null) {
        throw StateError('清理规则无法序列化');
      }
      return TraceCleanerService.killProcesses(parsed);
    });
  } catch (error, stackTrace) {
    AppLogger.instance.warn(
      'AppTraces',
      '结束 ${spec.name} 进程的 isolate 执行失败，回退主线程',
      error: error,
      stackTrace: stackTrace,
    );
    return TraceCleanerService.killProcesses(spec);
  }
}

Future<Map<String, Object?>> _reinstallInBackground(String command) async {
  try {
    return await Isolate.run(
      () => TraceCleanerService.runReinstallCommand(command),
    );
  } catch (error, stackTrace) {
    AppLogger.instance.warn(
      'AppTraces',
      '重装命令的 isolate 执行失败，回退主线程',
      error: error,
      stackTrace: stackTrace,
    );
    return TraceCleanerService.runReinstallCommand(command);
  }
}

String _configKey(PluginInvocationContext context, PluginCleanupSpec spec) {
  return spec.appId.isNotEmpty ? spec.appId : context.pluginId;
}

String _displayName(PluginInvocationContext context, PluginCleanupSpec spec) {
  return spec.name.isNotEmpty ? spec.name : context.pluginId;
}

PluginActionResult _missingRules() {
  return const PluginActionResult.failure(
    '插件包没有声明清理规则（manifest.cleanup）',
    code: 'cleanup_rules_missing',
  );
}

Future<({List<String> customPaths, String reinstallCommand})> _readSettings(
  PluginInvocationContext context,
  PluginCleanupSpec spec,
) async {
  final key = _configKey(context, spec);
  final config = AppConfig.instance;
  var customPaths = const <String>[];
  String? storedCommand;
  try {
    customPaths = await config.readTraceDataDirectories(key);
  } catch (error) {
    AppLogger.instance.warn('AppTraces', '读取 $key 自定义目录失败：$error');
  }
  try {
    storedCommand = await config.readTraceReinstallCommand(key);
  } catch (error) {
    AppLogger.instance.warn('AppTraces', '读取 $key 重装命令失败：$error');
  }
  final defaultCommand = spec.reinstallCommand;
  final command = (storedCommand == null || storedCommand.trim().isEmpty)
      ? defaultCommand
      : storedCommand.trim();
  return (customPaths: customPaths, reinstallCommand: command);
}

/// 把扫描结果整理成 DSL 可选合法的 `list` 数据与汇总字段。
Map<String, Object?> _scanState(
  PluginInvocationContext context,
  PluginCleanupSpec spec,
  Map<String, Object?> result, {
  String? summary,
}) {
  final rawLocations = result['locations'];
  final locations = rawLocations is List
      ? rawLocations.whereType<Map>().map(Map<String, Object?>.from).toList()
      : <Map<String, Object?>>[];
  final existing = locations
      .where((location) => location['exists'] == true)
      .toList();
  // 数据在前，程序安装/快捷方式在后，方便用户分清「只清数据」与「连软件卸载」。
  final data = existing
      .where((location) => location['level'] != PluginCleanupLevel.program.wire)
      .toList();
  final program = existing
      .where((location) => location['level'] == PluginCleanupLevel.program.wire)
      .toList();
  final ordered = <Map<String, Object?>>[...data, ...program];
  final items = <Map<String, Object?>>[
    for (final location in ordered)
      <String, Object?>{
        'path': location['path'] ?? '',
        'label': location['label'] ?? '',
        'group': location['group'] ?? '',
        'level': location['level'] ?? '',
        'note': location['note'] ?? '',
        'bytes': location['bytes'] is int ? location['bytes'] : 0,
        'fileCount': location['fileCount'] is int ? location['fileCount'] : 0,
      },
  ];
  final dataBytes = data.fold<int>(
    0,
    (sum, location) =>
        sum + (location['bytes'] is int ? location['bytes'] as int : 0),
  );
  final programBytes = program.fold<int>(
    0,
    (sum, location) =>
        sum + (location['bytes'] is int ? location['bytes'] as int : 0),
  );
  final running = result['running'] == true;
  final name = _displayName(context, spec);
  final computedSummary =
      '发现 ${items.length} 项：数据 ${formatBytes(dataBytes)}，'
      '程序安装 ${formatBytes(programBytes)}'
      '${running ? '（$name 正在运行）' : ''}';
  return <String, Object?>{
    'appId': _configKey(context, spec),
    'appName': name,
    'locations': items,
    'existsCount': items.length,
    'totalBytes': dataBytes + programBytes,
    'dataBytes': dataBytes,
    'programBytes': programBytes,
    'running': running,
    'summary': summary ?? computedSummary,
  };
}

final class OpenCodeToolLoadHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  @override
  String get id => 'opencode_tool.load';

  @override
  Set<String> get requiredPermissions => const <String>{'files'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final spec = context.cleanup;
    if (spec == null) {
      return _missingRules();
    }
    final service = OpencodeQuotaService.instance;
    await service.loadConfig();
    final settings = await _readSettings(context, spec);
    final name = _displayName(context, spec);
    return PluginActionResult(
      form: <String, Object?>{
        'apiKey': service.apiKey,
        'hasApiKey': service.hasApiKey,
        'uninstall': false,
        'customPaths': settings.customPaths.join('\n'),
        'reinstallCommand': settings.reinstallCommand,
      },
      state: <String, Object?>{
        'appId': _configKey(context, spec),
        'appName': name,
        'locations': const <Object?>[],
        'existsCount': 0,
        'totalBytes': 0,
        'running': false,
        'summary': '点击「扫描」查看可清理的 $name 数据。',
      },
    );
  }
}

/// 读取当前插件清理规则的已保存设置；`customPaths` 与 `reinstallCommand` 回填表单。
final class AppTracesLoadHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  @override
  String get id => 'app_traces.load';

  @override
  Set<String> get requiredPermissions => const <String>{'files'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final spec = context.cleanup;
    if (spec == null) {
      return _missingRules();
    }
    final settings = await _readSettings(context, spec);
    return PluginActionResult(
      form: <String, Object?>{
        'uninstall': false,
        'customPaths': settings.customPaths.join('\n'),
        'reinstallCommand': settings.reinstallCommand,
      },
      state: <String, Object?>{
        'appId': _configKey(context, spec),
        'appName': _displayName(context, spec),
      },
    );
  }
}

/// 保存自定义清理目录与重装命令。
final class AppTracesSaveSettingsHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  @override
  String get id => 'app_traces.save_settings';

  @override
  Set<String> get requiredPermissions => const <String>{'files'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final spec = context.cleanup;
    if (spec == null) {
      return _missingRules();
    }
    final rawPaths = params['customPaths'];
    final Iterable<String> rawPathItems;
    if (rawPaths is String) {
      rawPathItems = rawPaths.split(RegExp(r'\r?\n'));
    } else if (rawPaths is List) {
      rawPathItems = rawPaths.whereType<String>();
    } else {
      rawPathItems = const <String>[];
    }
    final customPaths = <String>[];
    for (final item in rawPathItems) {
      final trimmed = item.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      String normalized;
      try {
        normalized = p.normalize(p.absolute(trimmed));
      } catch (_) {
        return PluginActionResult.failure(
          '自定义目录路径不合法：$trimmed',
          code: 'unsafe_path',
        );
      }
      if (!TraceCleanerService.isSafeCustomPath(normalized)) {
        return PluginActionResult.failure(
          '该目录是磁盘根目录或系统目录，不能用于清理：$normalized',
          code: 'unsafe_path',
        );
      }
      if (!Directory(normalized).existsSync()) {
        return PluginActionResult.failure(
          '自定义目录不存在：$normalized',
          code: 'missing_path',
        );
      }
      if (!customPaths.contains(normalized)) {
        customPaths.add(normalized);
      }
    }

    final rawCommand = params['reinstallCommand'];
    final command = rawCommand is String ? rawCommand.trim() : '';
    final defaultCommand = spec.reinstallCommand;
    final storedCommand = command.isEmpty || command == defaultCommand
        ? ''
        : command;
    final key = _configKey(context, spec);
    try {
      final config = AppConfig.instance;
      await config.writeTraceDataDirectories(key, customPaths);
      await config.writeTraceReinstallCommand(key, storedCommand);
    } catch (error) {
      return PluginActionResult.failure('保存清理设置失败：$error', code: 'save_failed');
    }
    return PluginActionResult(
      form: <String, Object?>{
        'customPaths': customPaths.join('\n'),
        'reinstallCommand': storedCommand.isEmpty
            ? defaultCommand
            : storedCommand,
      },
      toast: '已保存清理设置',
    );
  }
}

/// 扫描当前插件规则会命中的目录与占用，返回列表给声明式页面展示。
final class AppTracesScanHandler
    implements
        PluginActionHandler,
        PluginActionTimeoutAware,
        PluginActionPermissionAware {
  @override
  String get id => 'app_traces.scan';

  @override
  Set<String> get requiredPermissions => const <String>{'files'};

  @override
  Duration get timeout => const Duration(minutes: 5);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final spec = context.cleanup;
    if (spec == null) {
      return _missingRules();
    }
    final customPaths = _parseCustomPaths(params['customPaths']);
    try {
      final result = await _scanInBackground(spec, customPaths);
      return PluginActionResult(state: _scanState(context, spec, result));
    } catch (error) {
      return PluginActionResult.failure(
        '扫描 ${_displayName(context, spec)} 痕迹失败：$error',
        code: 'scan_failed',
      );
    }
  }
}

/// 清理扫描到的数据；未开启卸载时跳过程序安装类路径。
final class AppTracesCleanHandler
    implements
        PluginActionHandler,
        PluginActionTimeoutAware,
        PluginActionPermissionAware {
  @override
  String get id => 'app_traces.clean';

  @override
  Set<String> get requiredPermissions => const <String>{'files'};

  @override
  Duration get timeout => const Duration(minutes: 10);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final spec = context.cleanup;
    if (spec == null) {
      return _missingRules();
    }
    final customPaths = _parseCustomPaths(params['customPaths']);
    final uninstall = params['uninstall'] == true;
    final name = _displayName(context, spec);
    AppLogger.instance.info(
      'AppTraces',
      '插件 ${context.pluginId} 开始清理 $name（uninstall=$uninstall）',
    );
    try {
      final scan = await _scanInBackground(spec, customPaths);
      final rawLocations = scan['locations'];
      final existing = rawLocations is List
          ? rawLocations
                .whereType<Map>()
                .where((item) => item['exists'] == true)
                .toList()
          : const <Map>[];
      final targets = uninstall
          ? existing
          : existing
                .where(
                  (item) => item['level'] != PluginCleanupLevel.program.wire,
                )
                .toList();
      final paths = <String>[
        for (final item in targets)
          if (item['path'] is String) item['path'] as String,
      ];
      var result = const <String, Object?>{
        'freedBytes': 0,
        'removed': 0,
        'failed': 0,
        'skipped': 0,
      };
      if (paths.isNotEmpty) {
        result = await _cleanInBackground(spec, paths, customPaths);
      }
      final refreshed = await _scanInBackground(spec, customPaths);
      final removed = result['removed'] is int ? result['removed'] as int : 0;
      final failed = result['failed'] is int ? result['failed'] as int : 0;
      final freed = result['freedBytes'] is int
          ? result['freedBytes'] as int
          : 0;
      final toast = paths.isEmpty
          ? '没有可清理的数据'
          : '已清除 $removed 项，释放 ${formatBytes(freed)}'
                '${failed > 0 ? '，$failed 项被占用或权限不足' : ''}';
      AppLogger.instance.info(
        'AppTraces',
        '插件清理 $name 完成：移除 $removed 项，释放 $freed 字节，失败 $failed 项',
      );
      return PluginActionResult(
        state: _scanState(context, spec, refreshed),
        toast: toast,
      );
    } catch (error) {
      AppLogger.instance.error('AppTraces', '插件清理 $name 失败', error: error);
      return PluginActionResult.failure(
        '清除 $name 数据失败：$error',
        code: 'clean_failed',
      );
    }
  }
}

/// 结束当前插件规则声明的应用进程。
final class AppTracesKillProcessesHandler
    implements
        PluginActionHandler,
        PluginActionTimeoutAware,
        PluginActionPermissionAware {
  @override
  String get id => 'app_traces.kill_processes';

  @override
  Set<String> get requiredPermissions => const <String>{'process'};

  @override
  Duration get timeout => const Duration(minutes: 2);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final spec = context.cleanup;
    if (spec == null) {
      return _missingRules();
    }
    final name = _displayName(context, spec);
    try {
      final result = await _killInBackground(spec);
      final killed = result['killed'] is int ? result['killed'] as int : 0;
      final failed = result['failed'] is int ? result['failed'] as int : 0;
      final running = result['running'] == true;
      final toast = failed > 0
          ? '已结束 $killed 个进程，$failed 个进程无法结束，请尝试以管理员身份运行'
          : killed == 0
          ? running
                ? '未找到可结束的进程，请手动退出程序'
                : '未发现正在运行的进程'
          : running
          ? '已结束 $killed 个进程，但仍有相关进程在运行'
          : '已结束 $killed 个进程';
      return PluginActionResult(
        state: <String, Object?>{'running': running, 'appName': name},
        toast: toast,
      );
    } catch (error) {
      return PluginActionResult.failure(
        '结束 $name 进程失败：$error',
        code: 'kill_failed',
      );
    }
  }
}

/// 一键重装：结束进程 → 删除全部数据与程序安装 → 执行重装命令。
final class AppTracesReinstallHandler
    implements
        PluginActionHandler,
        PluginActionTimeoutAware,
        PluginActionPermissionAware {
  @override
  String get id => 'app_traces.reinstall';

  @override
  Set<String> get requiredPermissions => const <String>{'process'};

  @override
  Duration get timeout => const Duration(minutes: 16);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final spec = context.cleanup;
    if (spec == null) {
      return _missingRules();
    }
    final name = _displayName(context, spec);
    final defaultCommand = spec.reinstallCommand;
    final rawCommand = params['reinstallCommand'];
    final command = rawCommand is String && rawCommand.trim().isNotEmpty
        ? rawCommand.trim()
        : defaultCommand;
    if (command.trim().isEmpty) {
      return const PluginActionResult.failure(
        '插件没有配置重装命令',
        code: 'reinstall_command_missing',
      );
    }
    final customPaths = _parseCustomPaths(params['customPaths']);
    AppLogger.instance.info(
      'AppTraces',
      '插件 ${context.pluginId} 开始一键重装 $name，命令：$command',
    );
    try {
      try {
        final killResult = await _killInBackground(spec);
        AppLogger.instance.info(
          'AppTraces',
          '一键重装前结束进程：成功 ${killResult['killed']}，失败 ${killResult['failed']}',
        );
      } catch (error) {
        AppLogger.instance.warn('AppTraces', '一键重装前结束 $name 进程失败：$error');
      }
      final scan = await _scanInBackground(spec, customPaths);
      final rawLocations = scan['locations'];
      final existing = rawLocations is List
          ? rawLocations
                .whereType<Map>()
                .where((item) => item['exists'] == true)
                .toList()
          : const <Map>[];
      final paths = <String>[
        for (final item in existing)
          if (item['path'] is String) item['path'] as String,
      ];
      var cleanResult = const <String, Object?>{
        'freedBytes': 0,
        'removed': 0,
        'failed': 0,
        'skipped': 0,
      };
      if (paths.isNotEmpty) {
        cleanResult = await _cleanInBackground(spec, paths, customPaths);
      }
      final removed = cleanResult['removed'] is int
          ? cleanResult['removed'] as int
          : 0;
      final failed = cleanResult['failed'] is int
          ? cleanResult['failed'] as int
          : 0;
      final freed = cleanResult['freedBytes'] is int
          ? cleanResult['freedBytes'] as int
          : 0;
      final installResult = await _reinstallInBackground(command);
      final success = installResult['success'] == true;
      final refreshed = await _scanInBackground(spec, customPaths);
      final state = _scanState(context, spec, refreshed);
      if (success) {
        AppLogger.instance.info(
          'AppTraces',
          '一键重装 $name 完成：清理 $removed 项，释放 $freed 字节，失败 $failed 项',
        );
        return PluginActionResult(
          state: state,
          toast: failed > 0
              ? '已重装 $name，但有 $failed 项未能删除，请检查日志'
              : '已重装 $name，请重新登录或配置',
        );
      }
      final errorText =
          installResult['error'] is String &&
              (installResult['error'] as String).trim().isNotEmpty
          ? installResult['error'] as String
          : '未知错误';
      AppLogger.instance.error('AppTraces', '一键重装 $name 失败：$errorText');
      return PluginActionResult(
        ok: false,
        code: 'reinstall_failed',
        message: '一键重装 $name 失败：$errorText',
        state: state,
      );
    } catch (error) {
      AppLogger.instance.error('AppTraces', '一键重装 $name 异常', error: error);
      return PluginActionResult.failure(
        '一键重装 $name 失败：$error',
        code: 'reinstall_failed',
      );
    }
  }
}

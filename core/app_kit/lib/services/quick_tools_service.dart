import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/app_logger.dart';
import '../core/artifact_resolver.dart';
import '../core/quick_tool_logs.dart';
import '../data/app_config.dart';
import '../models/quick_tool.dart';

import 'package:lgroup_task_core/lgroup_task_core.dart';

import '../models/task_record.dart';
import '../modules/task/runtime/task_context.dart';
import '../modules/task/runtime/task_manager.dart';
import '../modules/task/runtime/task_submission.dart';
import 'plugins/plugin_account_inventory.dart';
import 'plugins/plugin_catalog_service.dart';
import 'quick_tool_providers.dart';
import 'quick_tool_registry.dart';
import 'script_runner.dart';

/// 快捷入口注册表。
///
/// 内置入口由 [QuickToolRegistry] 的 provider 注册，用户可在「管理快捷入口」里
/// 打开或关闭；脚本入口保存在 config.json 中，运行记录只保留在内存里。
class QuickToolsService extends ChangeNotifier {
  QuickToolsService({
    AppConfig? config,
    ScriptRunner? runner,
    TaskManager? taskCenter,
    TaskManager? taskManager,
  }) : _config = config ?? AppConfig.instance,
       _runner = runner ?? const ScriptRunner(),
       _taskCenter = taskManager ?? taskCenter ?? TaskManager.instance {
    QuickToolRegistry.instance.registerAll(kBuiltInQuickToolProviders);
  }

  static final QuickToolsService instance = QuickToolsService();

  static const String jsConsoleToolId = jsConsoleQuickToolId;
  static const String consoleToolId = jsConsoleQuickToolId;
  static const String jsConsolePluginId = jsConsoleQuickToolPluginId;
  static const String dualScreenToolId = dualScreenQuickToolId;
  static const String filesToolId = filesQuickToolId;
  static const String screenshotToolId = screenshotQuickToolId;
  static const String opencodeCleanerToolId = opencodeCleanerQuickToolId;
  static const String qrCodeToolId = qrCodeQuickToolId;
  static const String qrCodePluginId = qrCodeQuickToolPluginId;
  static const String bookmarksPluginId = bookmarksQuickToolPluginId;
  static const String musicPlayerToolId = musicPlayerQuickToolId;
  static const String keyboardMusicToolId = keyboardMusicQuickToolId;
  static const String bookmarksToolId = bookmarksQuickToolId;
  static const int _maxRuns = 12;

  final AppConfig _config;
  final ScriptRunner _runner;

  /// 任务记录归属。分身端注入指向 agent 目录的实例，避免工程能力执行记录
  /// 落进主力端的数据目录；默认沿用全局单例保持主力端行为不变。
  final TaskManager _taskCenter;

  final List<QuickTool> _customTools = [];
  final List<ScriptRun> _runs = [];
  // 运行 id -> 日志文件路径，供「任务」页与完成提示直接打开。
  final Map<String, String> _runLogPaths = <String, String>{};

  /// 用户显式配置过的启用态；null 表示按 provider 的默认值。
  Set<String>? _enabledIds;

  bool _loaded = false;
  bool _loading = false;

  /// 一次运行彻底结束（状态与日志都落定）后的回调。
  ///
  /// 界面用它弹完成提示：日志是异步写的，等在这里才能把「查看日志」一起给出去。
  void Function(ScriptRun run, String? logPath)? onRunFinalized;

  bool get loaded => _loaded;

  /// 固定入口（[QuickTool.pinned]）恒排在最前，其后是其它已启用的内置入口与脚本。
  ///
  /// 插件类入口跟随账号插件清单：账号已启用但本机未安装、本机停用或不兼容时
  /// 仍然保留在栏里，但 `available` 为 false 并带上原因（界面置灰不可点）。
  List<QuickTool> get tools {
    final pinned = <QuickTool>[];
    final regular = <QuickTool>[];
    for (final provider in QuickToolRegistry.instance.providers) {
      final availability = _resolveAvailability(provider);
      if (!availability.listed) {
        continue;
      }
      final tool = provider.tool.copyWith(
        available: availability.available,
        unavailableReason: availability.reason,
      );
      if (tool.pinned) {
        pinned.add(tool);
        continue;
      }
      if (isBuiltInEnabled(tool.id)) {
        regular.add(tool);
      }
    }
    return [...pinned, ...regular, ..._customTools];
  }

  /// 解析一个入口是否出现在快捷栏以及当前是否可用。
  ///
  /// - 非插件入口：沿用 provider 的 `available`（不可用直接不列出）。
  /// - 插件入口：本机安装态与账号插件清单共同决定；本机已装可用=正常，
  ///   账号已启用但本机未安装 / 本机停用 / 不兼容=列出但置灰，两边都没有则不列出。
  _QuickToolAvailability _resolveAvailability(QuickToolProvider provider) {
    final tool = provider.tool;
    final pluginId = tool.pluginId;
    if (pluginId == null || pluginId.isEmpty) {
      return provider.available
          ? const _QuickToolAvailability.listed()
          : const _QuickToolAvailability.hidden();
    }
    final local = PluginCatalogService.instance.entryFor(pluginId);
    final cloud = PluginAccountInventory.instance.pluginFor(pluginId);
    if (cloud != null) {
      if (!cloud.enabled) {
        if (local == null) {
          return const _QuickToolAvailability.hidden();
        }
        return const _QuickToolAvailability.disabled('账号已停用该插件');
      }
      if (local == null) {
        return const _QuickToolAvailability.disabled('本机未安装，请在插件市场安装后使用');
      }
      if (!local.usable) {
        final reason = local.disabledReason.trim();
        return _QuickToolAvailability.disabled(
          reason.isEmpty ? '插件当前不可用' : reason,
        );
      }
      return const _QuickToolAvailability.listed();
    }
    if (local == null) {
      return const _QuickToolAvailability.hidden();
    }
    if (!local.usable) {
      final reason = local.disabledReason.trim();
      return _QuickToolAvailability.disabled(
        reason.isEmpty ? '插件当前不可用' : reason,
      );
    }
    return const _QuickToolAvailability.listed();
  }

  /// 已启用、但当前不可用（如二维码插件未安装）的 provider 也返回 false。
  ///
  /// 固定入口不看用户配置，恒为启用（旧配置里禁用过也强制恢复显示）。
  bool isBuiltInEnabled(String id) {
    final provider = QuickToolRegistry.instance.byId(id);
    if (provider == null) {
      return false;
    }
    if (provider.tool.pinned) {
      return true;
    }
    final enabled = _enabledIds;
    return enabled == null ? provider.defaultEnabled : enabled.contains(id);
  }

  /// 入口是否固定（不可禁用/编辑/移除）。
  bool isPinnedTool(String id) =>
      QuickToolRegistry.instance.byId(id)?.tool.pinned ?? false;

  /// 还没加入顶部、但可以添加的内置入口；固定入口不进候选列表。
  ///
  /// 账号已启用但本机未安装的插件入口也算候选：加进来后先置灰，装好即亮。
  List<QuickToolProvider> get availableProviders => [
    for (final provider in QuickToolRegistry.instance.providers)
      if (_resolveAvailability(provider).listed &&
          !provider.tool.pinned &&
          !isBuiltInEnabled(provider.tool.id))
        provider,
  ];

  List<ScriptRun> get runs => List.unmodifiable(_runs);

  int get runningCount => _runs.where((run) => run.isRunning).length;

  static String newToolId() => 'tool_${DateTime.now().microsecondsSinceEpoch}';

  /// 重新从配置加载脚本入口。应用功能迁移旧打包快捷入口后需要调用，
  /// 否则本服务内存里还留着已经被移除的两条入口。
  Future<void> reload() async {
    _loaded = false;
    _customTools.clear();
    _enabledIds = null;
    await load();
  }

  Future<void> load() async {
    if (_loaded || _loading) {
      return;
    }
    _loading = true;
    try {
      _enabledIds = await _config.readQuickToolEnabledIds();
      final stored = await _config.readQuickTools();
      if (stored == null) {
        await _persist();
      } else {
        _customTools
          ..clear()
          ..addAll(
            stored
                .map(QuickTool.fromJson)
                .where((tool) => tool.kind == QuickToolKind.script),
          );
      }
      _loaded = true;
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<void> addTool(QuickTool tool) async {
    if (QuickToolRegistry.instance.byId(tool.id) != null) {
      await setBuiltInEnabled(tool.id, true);
      return;
    }
    _customTools.add(tool);
    await _persist();
    notifyListeners();
  }

  /// 打开/关闭一个已注册的内置入口；脚本入口不经过这里。
  ///
  /// 固定入口恒为启用，禁用请求直接忽略。
  Future<void> setBuiltInEnabled(String id, bool enabled) async {
    final provider = QuickToolRegistry.instance.byId(id);
    if (provider == null || provider.tool.pinned) {
      return;
    }
    final current = <String>{
      for (final item in QuickToolRegistry.instance.providers)
        if (isBuiltInEnabled(item.tool.id)) item.tool.id,
    };
    if (enabled) {
      current.add(id);
    } else {
      current.remove(id);
    }
    _enabledIds = current;
    // 先刷新界面再落盘：磁盘写入慢时不能让用户点了「移除」却看不到变化。
    notifyListeners();
    await _config.writeQuickToolEnabledIds(current);
  }

  Future<void> updateTool(QuickTool tool) async {
    final index = _customTools.indexWhere((item) => item.id == tool.id);
    if (index < 0) {
      return;
    }
    _customTools[index] = tool;
    await _persist();
    notifyListeners();
  }

  Future<void> removeTool(String id) async {
    final provider = QuickToolRegistry.instance.byId(id);
    if (provider != null) {
      if (provider.tool.pinned) {
        return;
      }
      await setBuiltInEnabled(id, false);
      return;
    }
    _customTools.removeWhere((tool) => tool.id == id);
    await _persist();
    notifyListeners();
  }

  Future<ScriptRun> runScript(
    QuickTool tool, {
    TaskRecordSource source = TaskRecordSource.quickTool,
    String? projectRoot,
    TaskAudit? audit,
    void Function(ScriptRun run)? onFinished,
  }) async {
    final started = Completer<ScriptRun>();
    ScriptRun? currentRun;
    final handle = await _taskCenter.submit(
      TaskSubmission(
        spec: TaskSpec(
          label: tool.label,
          sourceId: source.id,
          sourceLabel: source.label,
          definitionId: tool.id,
          detail: tool.scriptPath,
          priority: TaskPriority.normal,
          lane: 'process',
          timeout: const Duration(hours: 2),
          cancelable: true,
          queuePolicy: TaskQueuePolicy.queue,
        ),
        onCancel: () async {
          final current = currentRun;
          if (current != null) {
            await _runner.cancel(current);
          }
        },
        work: (context) async {
          if (audit != null) {
            context.attachAudit(
              fingerprint: audit.fingerprint,
              commit: audit.commit,
              dirty: audit.dirty,
            );
          }
          final ScriptRun run;
          try {
            run = await _runner.start(
              toolId: tool.id,
              label: tool.label,
              scriptPath: tool.scriptPath,
              runId: context.runId,
              // 快捷入口就是典型的一次性任务：触发一次、跑完即止，没有下次触发。
              definition: OneShotTask(
                id: tool.id,
                name: tool.label,
                description: tool.scriptPath,
              ),
              arguments: tool.arguments,
              workingDirectory: tool.workingDirectory,
              projectRoot: projectRoot,
              extraEnvironment: tool.environment,
              onChanged: notifyListeners,
            );
          } catch (error, stackTrace) {
            if (!started.isCompleted) {
              started.completeError(error, stackTrace);
            }
            return TaskOutcome.failed(detail: '启动失败：$error');
          }
          currentRun = run;
          _runs.insert(0, run);
          if (_runs.length > _maxRuns) {
            _runs.removeRange(_maxRuns, _runs.length);
          }
          notifyListeners();
          if (!started.isCompleted) {
            started.complete(run);
          }
          await _waitUntilFinished(run);

          String? logPath;
          try {
            logPath = await QuickToolLogs.write(
              rootDirectory: _config.rootDirectory,
              label: run.label,
              output: run.output,
              startedAt: run.startedAt,
            );
          } catch (error) {
            AppLogger.instance.warn(
              'QuickTool',
              '${run.label} 日志写入失败',
              error: error,
            );
          }
          if (logPath != null) {
            _runLogPaths[run.id] = logPath;
            context.attachLog(logPath);
            notifyListeners();
          }
          if (context.isCancelled) {
            return TaskOutcome.cancelled(
              detail: '已手动停止（退出码 ${run.exitCode ?? '-'}）',
            );
          }
          if (run.succeeded) {
            if (tool.artifactPattern.trim().isNotEmpty) {
              await _attachArtifact(run, context, tool);
            }
            return const TaskOutcome.succeeded(detail: '退出码 0');
          }
          if (run.error != null) {
            return TaskOutcome.failed(detail: '启动失败：${run.error}');
          }
          return TaskOutcome.failed(detail: '退出码 ${run.exitCode}');
        },
      ),
    );
    final ScriptRun startedRun;
    try {
      startedRun = await started.future;
    } catch (error) {
      await handle.done;
      rethrow;
    }
    if (onFinished != null) {
      _finishCallbacks[startedRun.id] = onFinished;
    }
    unawaited(
      handle.done.then((_) {
        _dispatchFinishCallback(startedRun);
        onRunFinalized?.call(startedRun, _runLogPaths[startedRun.id]);
      }),
    );
    notifyListeners();
    return startedRun;
  }

  Future<void> _waitUntilFinished(ScriptRun run) {
    if (!run.isActive) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    void listener() {
      if (!run.isActive) {
        run.removeListener(listener);
        if (!completer.isCompleted) {
          completer.complete();
        }
      }
    }

    run.addListener(listener);
    if (!run.isActive) {
      run.removeListener(listener);
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
    return completer.future;
  }

  /// 运行彻底结束时（成功、失败或取消）额外触发的回调。
  final Map<String, void Function(ScriptRun run)> _finishCallbacks = {};

  void _dispatchFinishCallback(ScriptRun run) {
    final callback = _finishCallbacks.remove(run.id);
    if (callback != null) {
      callback(run);
    }
  }

  /// 解析入口的产物通配符，把最新产物挂到任务记录上。
  Future<void> _attachArtifact(
    ScriptRun run,
    TaskExecutionContext context,
    QuickTool tool,
  ) async {
    String? path;
    try {
      path = await ArtifactResolver.findLatest(tool.artifactPattern);
    } catch (error) {
      AppLogger.instance.warn(
        'QuickTool',
        '解析产物失败：${tool.artifactPattern}',
        error: error,
      );
      return;
    }
    if (path == null || path.isEmpty) {
      AppLogger.instance.warn(
        'QuickTool',
        '${run.label} 已结束，但没有匹配到产物：${tool.artifactPattern}',
      );
      return;
    }
    context.attachArtifact(
      path,
      detail: '产物 ${path.split(RegExp(r'[\\/]')).last}',
    );
  }

  /// 注册一个非进程型的运行句柄（如内置静态服务器），使它能被任务页与
  /// 能力面板的「运行中 / 停止」逻辑识别。调用方负责在结束时移除它。
  ScriptRun registerManagedRun(ScriptRun run) {
    _runs.insert(0, run);
    if (_runs.length > _maxRuns) {
      _runs.removeRange(_maxRuns, _runs.length);
    }
    notifyListeners();
    return run;
  }

  /// 移除一个已结束的托管运行句柄。
  void unregisterManagedRun(ScriptRun run) {
    _runs.removeWhere((item) => item.id == run.id);
    notifyListeners();
  }

  Future<void> cancelRun(ScriptRun run) async {
    final result = await _taskCenter.cancel(runId: run.id);
    if (!result.accepted) {
      await _runner.cancel(run);
    }
    notifyListeners();
  }

  void clearFinishedRuns() {
    final removed = _runs.where((run) => !run.isRunning).map((run) => run.id);
    for (final id in removed) {
      _runLogPaths.remove(id);
    }
    _runs.removeWhere((run) => !run.isRunning);
    notifyListeners();
  }

  Future<void> _persist() async {
    await _config.writeQuickTools(
      _customTools.map((tool) => tool.toJson()).toList(),
    );
  }
}

final class _QuickToolAvailability {
  const _QuickToolAvailability.listed()
    : listed = true,
      available = true,
      reason = '';

  const _QuickToolAvailability.disabled(this.reason)
    : listed = true,
      available = false;

  const _QuickToolAvailability.hidden()
    : listed = false,
      available = false,
      reason = '';

  final bool listed;
  final bool available;
  final String reason;
}

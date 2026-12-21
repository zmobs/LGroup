import 'dart:async';

/// 取消一次运行的结果。
enum RunCancelStatus {
  /// 已向运行实例发出中断请求（状态应由调用方切成 `stopping`）。
  accepted,

  /// 本机登记表里没有这个运行（不存在的 runId，或运行在别的宿主进程里）。
  notFound,

  /// 找到了对应运行，但当前不支持从外部中断（例如 QuickJS 脚本任务）。
  notCancelable,

  /// 按任务定义查找时命中了多个运行中实例，需要调用方改用 runId 指定。
  ambiguous,
}

/// [RunRegistry.cancel] 的返回值，带足够的上下文给能力层拼返回形状。
class RunCancelResult {
  const RunCancelResult(this.status, {this.runId, this.recordId, this.message});

  final RunCancelStatus status;
  final String? runId;
  final String? recordId;
  final String? message;

  bool get accepted => status == RunCancelStatus.accepted;
}

/// 一条运行实例的登记项。
class RunRegistration {
  const RunRegistration({
    required this.runId,
    this.recordId,
    this.definitionId,
    this.source = '',
    this.cancel,
  });

  final String runId;

  /// 任务中心记录 id；运行没有进任务中心时为空。
  final String? recordId;

  /// 产生这次运行的定义 id（计划任务 id / 快捷入口 toolId），用于按 taskId 查找。
  final String? definitionId;

  /// 来源 id（`quickTool` / `appBuild` / `automation`…）。
  final String source;

  /// 中断回调；为空表示这次运行登记了但不可中断。
  final Future<void> Function()? cancel;

  bool get cancellable => cancel != null;
}

/// 进程内运行实例登记表（纯 Dart，按宿主进程天然隔离）。
///
/// 「取消运行中的任务」只在本机持有运行实例的宿主进程内成立：哪个进程起的
/// 运行，就只有那个进程能中断它。这里不做任何跨进程/跨设备路由，别的设备或
/// 别的进程的 runId 查不到时直接返回 [RunCancelStatus.notFound]。
///
/// 登记与注销由创建运行的执行器负责（快捷入口、工程能力、自动化任务执行器），
/// 任务快照的 `cancelable` 从这里读取，保证界面显示与实际可取消性一致。
class RunRegistry {
  RunRegistry();

  /// 各宿主进程共用的单例；测试里可以 new 独立实例。
  static final RunRegistry instance = RunRegistry();

  final Map<String, RunRegistration> _entries = <String, RunRegistration>{};
  final Set<String> _stopping = <String>{};

  /// 登记一次运行。同一 runId 重复登记覆盖旧项并清除「已请求停止」标记。
  void register(
    String runId, {
    String? recordId,
    String? definitionId,
    String source = '',
    Future<void> Function()? cancel,
  }) {
    final id = runId.trim();
    if (id.isEmpty) {
      return;
    }
    _entries[id] = RunRegistration(
      runId: id,
      recordId: _optional(recordId),
      definitionId: _optional(definitionId),
      source: source,
      cancel: cancel,
    );
    _stopping.remove(id);
  }

  /// 运行结束时注销；重复注销安全。
  void unregister(String runId) {
    final id = runId.trim();
    if (id.isEmpty) {
      return;
    }
    _entries.remove(id);
    _stopping.remove(id);
  }

  RunRegistration? entryOf(String runId) => _entries[runId.trim()];

  /// 这次运行当前是否可被取消（已登记、有中断回调且尚未请求过停止）。
  bool canCancel(String runId) {
    final entry = _entries[runId.trim()];
    if (entry == null || !entry.cancellable) {
      return false;
    }
    return !_stopping.contains(entry.runId);
  }

  /// 某个任务定义当前登记在本机的运行实例。
  List<RunRegistration> runningForDefinition(String definitionId) {
    final id = definitionId.trim();
    if (id.isEmpty) {
      return const <RunRegistration>[];
    }
    return [
      for (final entry in _entries.values)
        if (entry.definitionId == id) entry,
    ];
  }

  /// 取消运行：优先按 `runId` 精确命中，否则按任务定义 `definitionId` 查唯一运行。
  ///
  /// 只查本进程登记表；不存在的 runId（含别的设备 / 别的宿主进程）返回 notFound。
  Future<RunCancelResult> cancel({String? runId, String? definitionId}) async {
    final id = runId?.trim() ?? '';
    if (id.isNotEmpty) {
      return _cancelOne(id);
    }
    final definition = definitionId?.trim() ?? '';
    if (definition.isEmpty) {
      return const RunCancelResult(
        RunCancelStatus.notFound,
        message: '需要 runId 或 taskId',
      );
    }
    final matches = runningForDefinition(definition);
    if (matches.isEmpty) {
      return RunCancelResult(
        RunCancelStatus.notFound,
        message: '本机没有正在运行的任务：$definition',
      );
    }
    if (matches.length > 1) {
      return RunCancelResult(
        RunCancelStatus.ambiguous,
        message: '该任务有 ${matches.length} 个运行中的实例，请改用 runId 指定',
      );
    }
    return _cancelOne(matches.single.runId);
  }

  Future<RunCancelResult> _cancelOne(String runId) async {
    final entry = _entries[runId];
    if (entry == null) {
      return RunCancelResult(
        RunCancelStatus.notFound,
        runId: runId,
        message: '未找到本机可取消的运行：它可能在其他宿主进程中，或已经结束',
      );
    }
    final handler = entry.cancel;
    if (handler == null) {
      return RunCancelResult(
        RunCancelStatus.notCancelable,
        runId: runId,
        recordId: entry.recordId,
        message: '当前运行不支持中断',
      );
    }
    // 已经请求过停止：保持幂等，不重复调用中断回调。
    if (!_stopping.add(runId)) {
      return RunCancelResult(
        RunCancelStatus.accepted,
        runId: runId,
        recordId: entry.recordId,
      );
    }
    try {
      await handler();
      return RunCancelResult(
        RunCancelStatus.accepted,
        runId: runId,
        recordId: entry.recordId,
      );
    } catch (error) {
      _stopping.remove(runId);
      return RunCancelResult(
        RunCancelStatus.notCancelable,
        runId: runId,
        recordId: entry.recordId,
        message: '中断失败：$error',
      );
    }
  }

  /// 清空登记表；测试用，避免不同用例之间互相干扰。
  void clear() {
    _entries.clear();
    _stopping.clear();
  }

  static String? _optional(String? value) {
    final text = value?.trim() ?? '';
    return text.isEmpty ? null : text;
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:lgroup_task_core/lgroup_task_core.dart';
import 'package:path/path.dart' as p;

import '../../../core/app_logger.dart';
import '../../../data/app_config.dart';
import '../../../data/task_record_database.dart';
import '../../../models/task_record.dart';
import '../models/task_run.dart';
import '../records/task_snapshot_export.dart';
import 'task_context.dart';
import 'task_queue.dart';
import 'task_submission.dart';

/// 主终端耗时任务的统一管理器与调度器。
///
/// - **队列调度**：优先级队列、全局并发上限、按资源通道限流、同定义去重策略；
/// - **运行托管**：状态机、进度、取消、超时与终态收口只在这里实现；
/// - **台账**：记录写配置目录 `tasks.db`（SQLite，最多 200 条）并导出只读快照；
/// - **外部记录**：远程派发、聊天任务、提醒等不经过本地执行的场景用
///   [begin] / [completeSuccess] 等只记账 API。
class TaskManager extends ChangeNotifier {
  TaskManager({
    AppConfig? config,
    this.storageDirectory,
    this.queueConfig = const TaskQueuePolicyConfig(),
    DateTime Function()? clock,
  }) : _config = config ?? AppConfig.instance,
       _clock = clock ?? DateTime.now;

  static final TaskManager instance = TaskManager();

  static const String fileName = TaskRecordDatabase.fileName;
  static const String legacyFileName = TaskRecordDatabase.legacyFileName;
  static const int schemaVersion = TaskRecordDatabase.schemaVersion;
  static const int _maxRecords = 200;

  static const int _maxDashboardRecords = 5;
  static const int _maxDashboardFailures = 10;
  static const int _maxAutoBackupRecords = 60;

  final AppConfig _config;
  final TaskQueuePolicyConfig queueConfig;
  final DateTime Function() _clock;

  /// 测试注入用；正式运行时记录写到配置根目录。
  final Directory? storageDirectory;

  final List<TaskRecord> _records = [];
  final Map<String, _ManagedRun> _active = <String, _ManagedRun>{};
  final TaskQueue _queue = TaskQueue();
  int _idSeed = 0;
  int _runSeed = 0;
  bool _loaded = false;
  bool _disposed = false;
  Future<void>? _loadFuture;
  Future<void> _saveQueue = Future<void>.value();
  bool _saveScheduled = false;
  bool _saveRequested = false;

  Directory get _directory => storageDirectory ?? _config.rootDirectory;

  late final TaskRecordDatabase _database = TaskRecordDatabase(_directory);

  late final TaskSnapshotExporter _snapshotExporter = TaskSnapshotExporter(
    _directory,
    isCancelable: _isRecordCancelableById,
  );

  File get _legacyFile => File(p.join(_directory.path, legacyFileName));

  Iterable<TaskRecord> get _visibleRecords =>
      _records.where((record) => record.source != TaskRecordSource.reminder);

  /// 任务中心口径的台账记录：提醒来源不进入列表与快照。
  List<TaskRecord> get records => List.unmodifiable(_visibleRecords);

  int get runningCount =>
      _visibleRecords.where((record) => !record.status.isFinished).length;

  /// 当前队列里等待的任务数。
  int get queuedCount => _queue.length;

  bool get loaded => _loaded;

  /// 等待所有排队的写入完成，测试用。
  Future<void> get idle => _saveQueue;

  /// 进行中/排队中的托管运行视图（含 `record=false` 的任务）。
  List<TaskRunView> get activeRuns => [
    for (final run in _active.values) _viewOf(run),
  ];

  /// 按 runId 取当前运行视图；已结束返回 null。
  TaskRunView? activeRunOf(String runId) {
    final run = _active[runId.trim()];
    return run == null ? null : _viewOf(run);
  }

  String _nextId() => 'task_${_clock().microsecondsSinceEpoch}_${_idSeed++}';

  String _nextRunId() => 'run_${_clock().microsecondsSinceEpoch}_${_runSeed++}';

  // ---------------------------------------------------------------------------
  // 托管运行 API
  // ---------------------------------------------------------------------------

  /// 提交一次耗时任务：先等台账加载完成，再按策略排队/跳过/替换。
  Future<TaskRunHandle> submit(TaskSubmission submission) async {
    if (_disposed) {
      throw StateError('TaskManager 已释放，无法提交新任务');
    }
    await load();
    final spec = submission.spec;
    final definitionId = spec.definitionId?.trim() ?? '';
    if (definitionId.isNotEmpty) {
      final existing = _active.values
          .where(
            (run) =>
                !run.finished && run.spec.definitionId?.trim() == definitionId,
          )
          .toList(growable: false);
      if (existing.isNotEmpty) {
        if (spec.queuePolicy == TaskQueuePolicy.skipIfRunning) {
          const skipped = TaskOutcome.skipped(detail: '上一次执行尚未结束');
          final runId = _nextRunId();
          if (spec.record) {
            recordFinished(
              source: _sourceOf(spec),
              label: spec.label,
              status: TaskStatus.skipped,
              detail: skipped.detail,
            );
          }
          return TaskRunHandle(
            runId: runId,
            recordId: null,
            spec: spec,
            done: Future<TaskOutcome>.value(skipped),
            onCancelRequest: () async => const RunCancelResult(
              RunCancelStatus.notFound,
              message: '任务已跳过',
            ),
          );
        }
        if (spec.queuePolicy == TaskQueuePolicy.replace) {
          for (final run in existing) {
            if (run.finished) {
              continue;
            }
            final isQueued = run.state == TaskState.pending;
            if (!isQueued && !run.submission.spec.cancelable) {
              // 不可取消的旧运行只能等它自然结束，避免同定义并发。
              await run.completer.future;
              continue;
            }
            // 先请求取消（内部会启动宽限计时），再等旧运行真正退出 _active。
            // 不直接 await cancel：即使驱动不响应 onCancel，宽限期也会兜底收口。
            unawaited(cancel(runId: run.runId));
            await run.completer.future;
          }
        }
      }
    }

    final requestedRunId = submission.runId?.trim() ?? '';
    final runId =
        requestedRunId.isNotEmpty && !_active.containsKey(requestedRunId)
        ? requestedRunId
        : _nextRunId();
    final run = _ManagedRun(
      runId: runId,
      submission: submission,
      queuedAt: _clock(),
    );
    if (spec.record) {
      final record = TaskRecord(
        id: _nextId(),
        source: _sourceOf(spec),
        label: spec.label,
        status: TaskStatus.pending,
        detail: spec.detail,
        startedAt: run.queuedAt,
        runId: runId,
        initiatorId: spec.initiatorId,
        initiatorName: spec.initiatorName,
        targetTerminalId: spec.targetTerminalId,
        targetName: spec.targetName,
        appId: spec.appId,
        remoteTaskId: spec.remoteTaskId,
        topicId: spec.topicId,
        topicName: spec.topicName,
      );
      run.record = record;
      _upsert(record);
    }
    _active[runId] = run;
    _queue.add(
      TaskQueueEntry(
        runId: runId,
        submission: submission,
        sequence: _runSeed++,
        queuedAt: run.queuedAt,
      ),
    );
    notifyListeners();
    _pump();
    return TaskRunHandle(
      runId: runId,
      recordId: run.record?.id,
      spec: spec,
      done: run.completer.future,
      onCancelRequest: () => cancel(runId: runId),
    );
  }

  /// 取消排队中或运行中的任务。
  Future<RunCancelResult> cancel({String? runId, String? definitionId}) async {
    final id = runId?.trim() ?? '';
    if (id.isNotEmpty) {
      return _cancelRunId(id);
    }
    final definition = definitionId?.trim() ?? '';
    if (definition.isEmpty) {
      return const RunCancelResult(
        RunCancelStatus.notFound,
        message: '需要 runId 或 taskId',
      );
    }
    final matches = _active.values
        .where(
          (run) => !run.finished && run.spec.definitionId?.trim() == definition,
        )
        .toList(growable: false);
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
    return _cancelRunId(matches.single.runId);
  }

  Future<RunCancelResult> _cancelRunId(String runId) async {
    final run = _active[runId];
    if (run == null || run.finished) {
      return RunCancelResult(
        RunCancelStatus.notFound,
        runId: runId,
        message: '未找到本机可取消的运行：它可能在其他宿主进程中，或已经结束',
      );
    }
    if (run.state == TaskState.pending) {
      _queue.remove(runId);
      _finishRun(run, TaskState.cancelled, '已取消排队');
      return RunCancelResult(
        RunCancelStatus.accepted,
        runId: runId,
        recordId: run.record?.id,
      );
    }
    if (!run.submission.spec.cancelable) {
      return RunCancelResult(
        RunCancelStatus.notCancelable,
        runId: runId,
        recordId: run.record?.id,
        message: '当前运行不支持中断',
      );
    }
    if (run.cancelRequested) {
      return RunCancelResult(
        RunCancelStatus.accepted,
        runId: runId,
        recordId: run.record?.id,
      );
    }
    run.cancelRequested = true;
    run.state = TaskState.stopping;
    _updateRecordStatus(run, TaskStatus.stopping, detail: '正在停止…');
    run.graceTimer?.cancel();
    run.graceTimer = Timer(queueConfig.timeoutGrace, () {
      if (!run.finished) {
        _finishRun(run, TaskState.cancelled, '已停止（取消等待超时，强制收口）');
      }
    });
    notifyListeners();
    try {
      final context = run.context;
      if (context != null) {
        await context.requestCancel();
      } else {
        final handler = run.submission.onCancel;
        if (handler != null) {
          await handler();
        }
      }
      return RunCancelResult(
        RunCancelStatus.accepted,
        runId: runId,
        recordId: run.record?.id,
      );
    } catch (error) {
      run.graceTimer?.cancel();
      run.graceTimer = null;
      if (run.finished) {
        return RunCancelResult(
          RunCancelStatus.notFound,
          runId: runId,
          recordId: run.record?.id,
          message: '运行已经结束',
        );
      }
      run.cancelRequested = false;
      run.state = TaskState.running;
      _updateRecordStatus(run, TaskStatus.running, detail: '中断失败：$error');
      notifyListeners();
      return RunCancelResult(
        RunCancelStatus.notCancelable,
        runId: runId,
        recordId: run.record?.id,
        message: '中断失败：$error',
      );
    }
  }

  void _pump() {
    if (_disposed) {
      return;
    }
    while (true) {
      if (_runningSlotCount() >= queueConfig.maxConcurrent) {
        return;
      }
      final entry = _queue.takeFirstWhere((entry) {
        final lane = entry.spec.lane;
        return _laneSlotCount(lane) < queueConfig.limitForLane(lane);
      });
      if (entry == null) {
        return;
      }
      final run = _active[entry.runId];
      if (run == null) {
        continue;
      }
      _startRun(run);
    }
  }

  int _runningSlotCount() => _active.values
      .where(
        (run) =>
            run.state == TaskState.starting ||
            run.state == TaskState.running ||
            run.state == TaskState.stopping,
      )
      .length;

  int _laneSlotCount(String lane) => _active.values
      .where(
        (run) =>
            run.spec.lane == lane &&
            (run.state == TaskState.starting ||
                run.state == TaskState.running ||
                run.state == TaskState.stopping),
      )
      .length;

  void _startRun(_ManagedRun run) {
    run.startedAt = _clock();
    run.state = TaskState.starting;
    _updateRecordStatus(run, TaskStatus.starting);
    notifyListeners();
    unawaited(_executeRun(run));
  }

  Future<void> _executeRun(_ManagedRun run) async {
    final spec = run.submission.spec;
    final context = TaskExecutionContext(
      runId: run.runId,
      recordId: run.record?.id,
      spec: spec,
      startedAt: run.startedAt ?? _clock(),
      onReportProgress: (completed, total, detail) =>
          _reportProgress(run, completed, total, detail),
      onAttachArtifact: (path, detail) => _attachArtifact(run, path, detail),
      onAttachAudit: (fingerprint, commit, dirty) =>
          _attachAudit(run, fingerprint, commit, dirty),
      onAttachLog: (path) => run.logPath = path,
      onSetResultPreview: (text) => _setResultPreview(run, text),
      onSetDetail: (detail) => _setDetail(run, detail),
      onCancelRequested: () async {
        final handler = run.submission.onCancel;
        if (handler != null) {
          await handler();
        }
      },
    );
    run.context = context;
    run.state = TaskState.running;
    _updateRecordStatus(run, TaskStatus.running);
    notifyListeners();

    if (spec.timeout > Duration.zero) {
      run.timeoutTimer = Timer(spec.timeout, () {
        unawaited(_handleTimeout(run));
      });
    }

    TaskOutcome outcome;
    try {
      outcome = await run.submission.work(context);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'TaskManager',
        '任务 ${spec.label} 执行失败',
        error: error,
        stackTrace: stackTrace,
      );
      outcome = TaskOutcome.failed(detail: '$error');
    }
    if (run.finished) {
      return;
    }
    if (run.timeoutRequested) {
      _finishRun(
        run,
        TaskState.timeout,
        outcome.detail.isEmpty ? _timeoutDetail(spec.timeout) : outcome.detail,
      );
      return;
    }
    if (run.cancelRequested) {
      _finishRun(
        run,
        TaskState.cancelled,
        outcome.detail.isEmpty ? '已停止' : outcome.detail,
      );
      return;
    }
    final state = switch (outcome.status) {
      TaskOutcomeStatus.succeeded => TaskState.succeeded,
      TaskOutcomeStatus.skipped => TaskState.skipped,
      TaskOutcomeStatus.failed => TaskState.failed,
      TaskOutcomeStatus.cancelled => TaskState.cancelled,
      TaskOutcomeStatus.timeout => TaskState.timeout,
    };
    _finishRun(run, state, outcome.detail);
  }

  Future<void> _handleTimeout(_ManagedRun run) async {
    if (run.finished) {
      return;
    }
    run.timeoutRequested = true;
    run.cancelRequested = true;
    run.state = TaskState.stopping;
    _updateRecordStatus(run, TaskStatus.stopping, detail: '执行超时，正在停止…');
    notifyListeners();
    if (run.submission.onCancel == null) {
      _finishRun(run, TaskState.timeout, _timeoutDetail(run.spec.timeout));
      return;
    }
    final context = run.context;
    if (context != null) {
      unawaited(context.requestCancel().catchError((Object _) {}));
    }
    run.graceTimer?.cancel();
    run.graceTimer = Timer(queueConfig.timeoutGrace, () {
      if (!run.finished) {
        _finishRun(run, TaskState.timeout, _timeoutDetail(run.spec.timeout));
      }
    });
  }

  String _timeoutDetail(Duration timeout) {
    final minutes = timeout.inMinutes;
    if (minutes >= 1) {
      return '执行超时（$minutes 分钟）';
    }
    return '执行超时（${timeout.inSeconds} 秒）';
  }

  void _finishRun(_ManagedRun run, TaskState state, String detail) {
    if (run.finished) {
      return;
    }
    run.finished = true;
    run.state = state;
    run.detail = detail;
    run.finishedAt = _clock();
    run.timeoutTimer?.cancel();
    run.graceTimer?.cancel();
    _active.remove(run.runId);
    final record = run.record;
    if (record != null) {
      _finish(
        record,
        _statusOf(state),
        detail.isEmpty ? null : detail,
        logPath: run.logPath,
      );
    }
    if (!run.completer.isCompleted) {
      run.completer.complete(_outcomeOf(state, detail));
    }
    notifyListeners();
    _pump();
  }

  TaskOutcome _outcomeOf(TaskState state, String detail) {
    return switch (state) {
      TaskState.succeeded => TaskOutcome.succeeded(detail: detail),
      TaskState.skipped => TaskOutcome.skipped(detail: detail),
      TaskState.cancelled => TaskOutcome.cancelled(detail: detail),
      TaskState.timeout => TaskOutcome.timeout(detail: detail),
      _ => TaskOutcome.failed(detail: detail),
    };
  }

  TaskStatus _statusOf(TaskState state) {
    return switch (state) {
      TaskState.pending => TaskStatus.pending,
      TaskState.starting => TaskStatus.starting,
      TaskState.running => TaskStatus.running,
      TaskState.stopping => TaskStatus.stopping,
      TaskState.succeeded => TaskStatus.succeeded,
      TaskState.failed => TaskStatus.failed,
      TaskState.cancelled => TaskStatus.cancelled,
      TaskState.skipped => TaskStatus.skipped,
      TaskState.timeout => TaskStatus.timeout,
    };
  }

  TaskRunView _viewOf(_ManagedRun run) {
    final record = run.record;
    final cancelable = run.finished
        ? false
        : run.state == TaskState.pending ||
              (run.submission.spec.cancelable && !run.cancelRequested);
    return TaskRunView(
      runId: run.runId,
      recordId: record?.id,
      spec: run.submission.spec,
      state: run.state,
      detail: run.detail.isEmpty ? (record?.detail ?? '') : run.detail,
      progressCompleted: run.completed ?? record?.progressCompleted,
      progressTotal: run.total ?? record?.progressTotal,
      queuedAt: run.queuedAt,
      startedAt: run.startedAt,
      finishedAt: run.finishedAt,
      cancelable: cancelable,
      artifactPath: run.artifactPath ?? record?.artifactPath,
      logPath: run.logPath ?? record?.logPath,
    );
  }

  void _reportProgress(
    _ManagedRun run,
    int completed,
    int total,
    String? detail,
  ) {
    if (run.finished) {
      return;
    }
    run.completed = completed;
    run.total = total;
    if (detail != null && detail.isNotEmpty) {
      run.detail = detail;
    }
    final record = run.record;
    if (record != null) {
      updateProgress(
        record,
        completed: completed,
        total: total,
        detail: detail,
      );
    } else {
      notifyListeners();
    }
  }

  void _attachArtifact(_ManagedRun run, String path, String? detail) {
    if (run.finished) {
      return;
    }
    run.artifactPath = path;
    final record = run.record;
    if (record != null) {
      attachArtifact(record, path, detail: detail);
    } else {
      notifyListeners();
    }
  }

  void _attachAudit(
    _ManagedRun run,
    String fingerprint,
    String commit,
    bool? dirty,
  ) {
    if (run.finished) {
      return;
    }
    final record = run.record;
    if (record != null) {
      attachAudit(
        record,
        fingerprint: fingerprint,
        commit: commit,
        dirty: dirty,
      );
    }
  }

  void _setResultPreview(_ManagedRun run, String text) {
    if (run.finished) {
      return;
    }
    final record = run.record;
    if (record != null) {
      setResultPreview(record, text);
    }
  }

  void _setDetail(_ManagedRun run, String detail) {
    if (run.finished) {
      return;
    }
    run.detail = detail;
    final record = run.record;
    if (record == null) {
      notifyListeners();
      return;
    }
    final index = _records.indexWhere((item) => item.id == record.id);
    if (index < 0) {
      return;
    }
    _records[index] = _records[index].copyWith(detail: detail);
    notifyListeners();
    _scheduleSave();
  }

  TaskRecordSource _sourceOf(TaskSpec spec) {
    final id = spec.sourceId.trim();
    final label = spec.sourceLabel.trim();
    if (id.isEmpty) {
      return TaskRecordSource('task', label.isEmpty ? '任务' : label);
    }
    final known = TaskRecordSource.fromId(id);
    if (known.id == id && known.label == id && label.isNotEmpty) {
      return TaskRecordSource(id, label);
    }
    return known;
  }

  /// 台账记录当前能否取消：本进程队列里排队中(pending)或可中断的运行项为 true。
  /// 终态、非本进程运行、以及正在请求停止的运行都返回 false。
  bool isRecordCancelable(TaskRecord record) {
    if (record.status.isFinished) {
      return false;
    }
    return _isRecordCancelableById(record.runId);
  }

  bool _isRecordCancelableById(String? runId) {
    if (runId == null || runId.isEmpty) {
      return false;
    }
    final run = _active[runId];
    if (run == null || run.finished) {
      return false;
    }
    if (run.state == TaskState.pending) {
      return true;
    }
    return run.submission.spec.cancelable && !run.cancelRequested;
  }

  // ---------------------------------------------------------------------------
  // 台账 / 外部记录 API
  // ---------------------------------------------------------------------------

  /// 开始一个外部记录（不经过本地队列），立即写一条「进行中」记录。
  TaskRecord begin({
    required TaskRecordSource source,
    required String label,
    String detail = '',
    String? initiatorId,
    String? initiatorName,
    String? targetTerminalId,
    String? targetName,
    String? appId,
    String? remoteTaskId,
    String? topicId,
    String? topicName,
  }) {
    final record = TaskRecord(
      id: _nextId(),
      source: source,
      label: label,
      status: TaskStatus.running,
      detail: detail,
      startedAt: _clock(),
      initiatorId: initiatorId,
      initiatorName: initiatorName,
      targetTerminalId: targetTerminalId,
      targetName: targetName,
      appId: appId,
      remoteTaskId: remoteTaskId,
      topicId: topicId,
      topicName: topicName,
    );
    _upsert(record);
    return record;
  }

  /// 外部记录别名：语义与 [begin] 一致。
  TaskRecord beginExternal({
    required TaskRecordSource source,
    required String label,
    String detail = '',
    String? initiatorId,
    String? initiatorName,
    String? targetTerminalId,
    String? targetName,
    String? appId,
    String? remoteTaskId,
    String? topicId,
    String? topicName,
  }) {
    return begin(
      source: source,
      label: label,
      detail: detail,
      initiatorId: initiatorId,
      initiatorName: initiatorName,
      targetTerminalId: targetTerminalId,
      targetName: targetName,
      appId: appId,
      remoteTaskId: remoteTaskId,
      topicId: topicId,
      topicName: topicName,
    );
  }

  TaskRecord beginRun(
    TaskRun run, {
    required TaskRecordSource source,
    String detail = '',
  }) {
    final record = TaskRecord(
      id: _nextId(),
      source: source,
      label: run.label,
      status: run.status,
      detail: detail,
      startedAt: run.startedAt,
      runId: run.id,
    );
    _upsert(record);
    return record;
  }

  void attachRun(TaskRecord record, TaskRun run) {
    final index = _records.indexWhere((item) => item.id == record.id);
    if (index < 0) {
      return;
    }
    _records[index] = _records[index].copyWith(runId: run.id);
    notifyListeners();
    _scheduleSave();
  }

  String? recordIdForRun(String runId) {
    for (final record in _records) {
      if (record.runId == runId) {
        return record.id;
      }
    }
    return null;
  }

  void markRunStopping(String runId, {String detail = '正在停止…'}) {
    final index = _records.indexWhere((item) => item.runId == runId);
    if (index < 0) {
      return;
    }
    final current = _records[index];
    if (!current.isRunning || current.status == TaskStatus.stopping) {
      return;
    }
    _records[index] = current.copyWith(
      status: TaskStatus.stopping,
      detail: current.detail.isEmpty ? detail : '${current.detail} · $detail',
    );
    notifyListeners();
    _scheduleSave();
  }

  void completeRun(
    TaskRun run, {
    TaskStatus? status,
    String? detail,
    String? logPath,
  }) {
    final target = status ?? run.status;
    if (!target.isFinished) {
      return;
    }
    final index = _records.indexWhere(
      (item) => item.runId == run.id || item.id == run.id,
    );
    if (index < 0) {
      return;
    }
    _finish(_records[index], target, detail ?? run.detail, logPath: logPath);
  }

  /// 直接记录一条已结束的外部任务（如提醒触发的成功/失败）。
  void recordFinished({
    required TaskRecordSource source,
    required String label,
    required TaskStatus status,
    String detail = '',
  }) {
    final now = _clock();
    _upsert(
      TaskRecord(
        id: _nextId(),
        source: source,
        label: label,
        status: status,
        detail: detail,
        startedAt: now,
        finishedAt: now,
      ),
    );
  }

  void completeSuccess(TaskRecord record, {String? detail, String? logPath}) {
    _finish(record, TaskStatus.succeeded, detail, logPath: logPath);
  }

  void completeFailed(TaskRecord record, {String? detail, String? logPath}) {
    _finish(record, TaskStatus.failed, detail, logPath: logPath);
  }

  void completeCancelled(TaskRecord record, {String? detail, String? logPath}) {
    _finish(record, TaskStatus.cancelled, detail, logPath: logPath);
  }

  void completeSkipped(TaskRecord record, {String? detail, String? logPath}) {
    _finish(record, TaskStatus.skipped, detail, logPath: logPath);
  }

  void completeExternal(
    TaskRecord record, {
    required TaskStatus status,
    String? detail,
    String? logPath,
  }) {
    _finish(record, status, detail, logPath: logPath);
  }

  void updateProgress(
    TaskRecord record, {
    required int completed,
    required int total,
    String? detail,
  }) {
    final index = _records.indexWhere((item) => item.id == record.id);
    if (index < 0) {
      return;
    }
    final current = _records[index];
    if (!current.isRunning) {
      return;
    }
    _records[index] = current.copyWith(
      progressCompleted: completed,
      progressTotal: total,
      detail: detail == null || detail.isEmpty ? current.detail : detail,
    );
    notifyListeners();
    _scheduleSave();
  }

  void attachArtifact(TaskRecord record, String path, {String? detail}) {
    final index = _records.indexWhere((item) => item.id == record.id);
    if (index < 0) {
      return;
    }
    final current = _records[index];
    _records[index] = current.copyWith(
      artifactPath: path,
      detail: detail == null || detail.isEmpty
          ? current.detail
          : current.detail.isEmpty
          ? detail
          : '${current.detail} · $detail',
    );
    notifyListeners();
    _scheduleSave();
  }

  void attachAudit(
    TaskRecord record, {
    String fingerprint = '',
    String commit = '',
    bool? dirty,
  }) {
    final index = _records.indexWhere((item) => item.id == record.id);
    if (index < 0) {
      return;
    }
    final current = _records[index];
    final nextFingerprint = fingerprint.trim();
    final nextCommit = commit.trim();
    final unchanged =
        current.fingerprint ==
            (nextFingerprint.isEmpty ? null : nextFingerprint) &&
        current.commit == (nextCommit.isEmpty ? null : nextCommit) &&
        current.dirty == dirty;
    if (unchanged) {
      return;
    }
    _records[index] = current.copyWith(
      fingerprint: nextFingerprint.isEmpty ? null : nextFingerprint,
      commit: nextCommit.isEmpty ? null : nextCommit,
      dirty: dirty,
    );
    notifyListeners();
    _scheduleSave();
  }

  void attachRemoteTaskId(TaskRecord record, String remoteTaskId) {
    final value = remoteTaskId.trim();
    if (value.isEmpty) {
      return;
    }
    final index = _records.indexWhere((item) => item.id == record.id);
    if (index < 0 || _records[index].remoteTaskId == value) {
      return;
    }
    _records[index] = _records[index].copyWith(remoteTaskId: value);
    notifyListeners();
    _scheduleSave();
  }

  void attachTopic(TaskRecord record, String topicId, String topicName) {
    if (topicId.trim().isEmpty) {
      return;
    }
    final index = _records.indexWhere((item) => item.id == record.id);
    if (index < 0) {
      return;
    }
    final current = _records[index];
    if (current.topicId == topicId && current.topicName == topicName) {
      return;
    }
    _records[index] = current.copyWith(topicId: topicId, topicName: topicName);
    notifyListeners();
    _scheduleSave();
  }

  void setResultPreview(TaskRecord record, String preview) {
    final value = preview.trim();
    if (value.isEmpty) {
      return;
    }
    final index = _records.indexWhere((item) => item.id == record.id);
    if (index < 0) {
      return;
    }
    final clipped = value.length > 200 ? value.substring(0, 200) : value;
    if (_records[index].resultPreview == clipped) {
      return;
    }
    _records[index] = _records[index].copyWith(resultPreview: clipped);
    notifyListeners();
    _scheduleSave();
  }

  void _updateRecordStatus(
    _ManagedRun run,
    TaskStatus status, {
    String? detail,
  }) {
    final record = run.record;
    if (record == null) {
      return;
    }
    final index = _records.indexWhere((item) => item.id == record.id);
    if (index < 0) {
      return;
    }
    final current = _records[index];
    if (current.status == status) {
      if (detail != null && detail.isNotEmpty) {
        _records[index] = current.copyWith(detail: detail);
        notifyListeners();
        _scheduleSave();
      }
      return;
    }
    final next = current.copyWith(
      status: status,
      detail: detail ?? current.detail,
    );
    run.record = next;
    _records[index] = next;
    notifyListeners();
    _scheduleSave();
  }

  void _finish(
    TaskRecord record,
    TaskStatus status,
    String? detail, {
    String? logPath,
  }) {
    final index = _records.indexWhere((item) => item.id == record.id);
    if (index < 0) {
      return;
    }
    final current = _records[index];
    if (current.status.isFinished) {
      return;
    }
    _records[index] = current.copyWith(
      status: status,
      detail: detail == null || detail.isEmpty
          ? current.detail
          : current.detail.isEmpty
          ? detail
          : '${current.detail} · $detail',
      finishedAt: _clock(),
      logPath: logPath ?? current.logPath,
    );
    final runId = current.runId;
    if (runId != null && status.isFinished) {
      RunRegistry.instance.unregister(runId);
    }
    notifyListeners();
    _scheduleSave();
  }

  void clearFinished() {
    _records.removeWhere((record) => record.status.isFinished);
    notifyListeners();
    _scheduleSave();
  }

  void remove(String id) {
    final index = _records.indexWhere((record) => record.id == id);
    if (index < 0) {
      return;
    }
    // pending / starting / running / stopping 仍未结束，删除会让托管运行
    // 持有的 record 悬空，后续进度与收口都会静默丢失；直接忽略。
    if (!_records[index].status.isFinished) {
      return;
    }
    _records.removeAt(index);
    notifyListeners();
    _scheduleSave();
  }

  /// 加载历史记录。并发调用共享同一次读取。
  Future<void> load() {
    final pending = _loadFuture;
    if (pending != null) {
      return pending;
    }
    if (_loaded) {
      return Future.value();
    }
    return _loadFuture = _load();
  }

  Future<void> _load() async {
    var changed = false;
    try {
      final loaded = List<TaskRecord>.of(await _database.loadAll());
      if (loaded.isEmpty && await _legacyFile.exists()) {
        final imported = await _readLegacyJson();
        if (imported.isNotEmpty) {
          loaded.addAll(imported);
          changed = true;
        }
      }
      for (var index = 0; index < loaded.length; index++) {
        final record = loaded[index];
        if (record.status.isFinished) {
          continue;
        }
        loaded[index] = record.copyWith(
          status: TaskStatus.failed,
          detail: record.detail.isEmpty
              ? '应用关闭，任务中断'
              : '${record.detail} · 应用关闭，任务中断',
          finishedAt: _clock(),
        );
        changed = true;
      }
      // 加载期间可能已有本会话的新记录（启动阶段调度器/外部记录先写入）：
      // 与旧库合并后再替换内存列表，读取期间不清空，避免界面/测试看到空窗。
      final pendingRecords = List<TaskRecord>.of(_records);
      _records
        ..clear()
        ..addAll(loaded);
      for (final record in pendingRecords) {
        final index = _records.indexWhere((item) => item.id == record.id);
        if (index >= 0) {
          _records[index] = record;
        } else {
          _records.insert(0, record);
        }
        changed = true;
      }
      if (_records.length > _maxRecords) {
        _records.removeRange(_maxRecords, _records.length);
      }
      if (changed) {
        await _database.replaceAll(_records);
      }
      _loaded = true;
    } catch (error) {
      AppLogger.instance.warn('TaskManager', '读取任务记录失败', error: error);
    } finally {
      _loadFuture = null;
      notifyListeners();
      if (_loaded) {
        await _exportSnapshot();
      }
    }
  }

  Future<void> _exportSnapshot() async {
    try {
      await _snapshotExporter.write(_visibleRecords.toList());
    } catch (error) {
      AppLogger.instance.warn('TaskManager', '导出任务快照失败', error: error);
    }
  }

  Future<List<TaskRecord>> _readLegacyJson() async {
    try {
      final decoded = jsonDecode(await _legacyFile.readAsString());
      final rawList = decoded is Map ? decoded['records'] : null;
      if (rawList is! List) {
        return const <TaskRecord>[];
      }
      final records = <TaskRecord>[
        for (final item in rawList)
          if (item is Map) TaskRecord.fromJson(Map<String, dynamic>.from(item)),
      ];
      try {
        await _legacyFile.rename('${_legacyFile.path}.migrated');
      } catch (_) {}
      return records;
    } catch (error) {
      AppLogger.instance.warn('TaskManager', '导入旧任务记录失败', error: error);
      return const <TaskRecord>[];
    }
  }

  void _upsert(TaskRecord record) {
    final index = _records.indexWhere((item) => item.id == record.id);
    if (index >= 0) {
      _records[index] = record;
    } else {
      _records.insert(0, record);
      _prune();
    }
    notifyListeners();
    _scheduleSave();
  }

  void _prune() {
    if (_records.length > _maxRecords) {
      _records.removeRange(_maxRecords, _records.length);
    }
    var refreshSuccessCount = 0;
    var refreshFailureCount = 0;
    _records.removeWhere((record) {
      if (record.source != TaskRecordSource.dashboardRefresh) {
        return false;
      }
      if (record.isFoldableBackground) {
        refreshSuccessCount++;
        return refreshSuccessCount > _maxDashboardRecords;
      }
      refreshFailureCount++;
      return refreshFailureCount > _maxDashboardFailures;
    });
    var autoBackupCount = 0;
    _records.removeWhere((record) {
      if (record.source != TaskRecordSource.autoBackup) {
        return false;
      }
      autoBackupCount++;
      return autoBackupCount > _maxAutoBackupRecords;
    });
  }

  void _scheduleSave() {
    _saveRequested = true;
    if (_saveScheduled) {
      return;
    }
    _saveScheduled = true;
    _saveQueue = _saveQueue.then((_) => _drainSaves());
  }

  Future<void> _drainSaves() async {
    try {
      while (_saveRequested) {
        _saveRequested = false;
        await _save();
      }
    } finally {
      _saveScheduled = false;
      if (_saveRequested) {
        _scheduleSave();
      }
    }
  }

  Future<void> _save() async {
    if (!_loaded) {
      await load();
    } else {
      final pendingLoad = _loadFuture;
      if (pendingLoad != null) {
        await pendingLoad;
      }
    }
    if (!_loaded) {
      // 加载失败时内存里只有本会话记录，整表替换会冲掉磁盘旧历史。
      return;
    }
    try {
      await _database.replaceAll(_records);
      await _exportSnapshot();
    } catch (error) {
      AppLogger.instance.warn('TaskManager', '保存任务记录失败', error: error);
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    final runs = _active.values.toList(growable: false);
    for (final run in runs) {
      if (run.finished) {
        run.timeoutTimer?.cancel();
        run.graceTimer?.cancel();
        continue;
      }
      _finishRun(run, TaskState.cancelled, '任务管理器已释放');
    }
    _active.clear();
    _queue.clear();
    super.dispose();
  }
}

class _ManagedRun {
  _ManagedRun({
    required this.runId,
    required this.submission,
    required this.queuedAt,
  });

  final String runId;
  final TaskSubmission submission;
  final DateTime queuedAt;
  final Completer<TaskOutcome> completer = Completer<TaskOutcome>();

  TaskRecord? record;
  TaskExecutionContext? context;
  TaskState state = TaskState.pending;
  String detail = '';
  int? completed;
  int? total;
  String? artifactPath;
  String? logPath;
  DateTime? startedAt;
  DateTime? finishedAt;
  bool cancelRequested = false;
  bool timeoutRequested = false;
  bool finished = false;
  Timer? timeoutTimer;
  Timer? graceTimer;

  TaskSpec get spec => submission.spec;
}

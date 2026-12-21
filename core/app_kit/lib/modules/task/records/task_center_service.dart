import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:dobuilder_task_core/dobuilder_task_core.dart';

import '../../../core/app_logger.dart';
import '../../../data/app_config.dart';
import '../../../data/task_record_database.dart';
import '../../../models/task_record.dart';
import '../models/task_run.dart';
import 'task_snapshot_export.dart';

/// 任务中心：集中记录提醒与长时间执行的后台任务状态。
///
/// 每条记录先以「进行中」写入，任务结束（成功/失败/取消）时更新状态；
/// 记录持久化在配置目录的 tasks.db（SQLite），首次启动会把旧的
/// task_records.json 导入一次后改名，跨会话可见。记录只保留最近
/// [_maxRecords] 条，加载时把上次会话遗留的「进行中」统一标记为失败。
class TaskCenterService extends ChangeNotifier {
  TaskCenterService({AppConfig? config, this.storageDirectory})
    : _config = config ?? AppConfig.instance;

  static final TaskCenterService instance = TaskCenterService();

  static const String fileName = TaskRecordDatabase.fileName;
  static const String legacyFileName = TaskRecordDatabase.legacyFileName;
  static const int schemaVersion = TaskRecordDatabase.schemaVersion;
  static const int _maxRecords = 200;

  /// 实时刷新默认 5 分钟一条，成功的记录没有回看价值，只留少量供确认「最近
  /// 刷新过」；失败 / 取消 / 跳过单独限量，别让持续失败反而把其他记录挤光。
  static const int _maxDashboardRecords = 5;
  static const int _maxDashboardFailures = 10;
  static const int _maxAutoBackupRecords = 60;

  final AppConfig _config;

  /// 测试注入用；正式运行时记录写到配置根目录。
  final Directory? storageDirectory;

  final List<TaskRecord> _records = [];
  int _idSeed = 0;
  bool _loaded = false;
  Future<void>? _loadFuture;
  Future<void> _saveQueue = Future<void>.value();
  bool _saveScheduled = false;

  Directory get _directory => storageDirectory ?? _config.rootDirectory;

  late final TaskRecordDatabase _database = TaskRecordDatabase(_directory);

  late final TaskSnapshotExporter _snapshotExporter = TaskSnapshotExporter(
    _directory,
  );

  File get _legacyFile => File(p.join(_directory.path, legacyFileName));

  /// 任务中心口径的记录：提醒的触发与确认由提醒中心呈现（到点状态、待确认、
  /// 已确认），来源为 [TaskRecordSource.reminder] 的记录不再属于任务中心——
  /// 新记录不再写入，历史上遗留的也只留在库里、不进入列表与快照。
  Iterable<TaskRecord> get _visibleRecords =>
      _records.where((record) => record.source != TaskRecordSource.reminder);

  List<TaskRecord> get records => List.unmodifiable(_visibleRecords);

  int get runningCount =>
      _visibleRecords.where((record) => record.isRunning).length;

  bool get loaded => _loaded;

  /// 等待所有排队的写入完成，测试用。
  Future<void> get idle => _saveQueue;

  String _nextId() =>
      'task_${DateTime.now().microsecondsSinceEpoch}_${_idSeed++}';

  /// 开始一个任务，立即记录一条「进行中」的记录。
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
      startedAt: DateTime.now(),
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

  /// 开始一个运行实例，立即写一条「启动中」记录并带上 `runId`。
  ///
  /// 与 [begin] 的区别：记录与 [TaskRun] 绑定，结束时用 [completeRun] 按运行
  /// 实例的真实状态收尾，调用方不再各自判断成功/失败。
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

  /// 把已有记录关联到运行实例（先 [begin] 后拿到运行对象时使用）。
  void attachRun(TaskRecord record, TaskRun run) {
    final index = _records.indexWhere((item) => item.id == record.id);
    if (index < 0) {
      return;
    }
    _records[index] = _records[index].copyWith(runId: run.id);
    notifyListeners();
    _scheduleSave();
  }

  /// 按运行实例 id 查任务记录 id；找不到返回 null。
  String? recordIdForRun(String runId) {
    for (final record in _records) {
      if (record.runId == runId) {
        return record.id;
      }
    }
    return null;
  }

  /// 请求取消后把记录切到「正在退出」，等运行实例收尾再写入终态（通常为
  /// `cancelled`）。已经结束或已经是 `stopping` 的记录保持不变。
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

  /// 按运行实例的状态收尾；只有进入终态的运行才会更新记录。
  ///
  /// [status] 用于调用方需要覆盖真实退出状态时（例如用户主动取消，进程却
  /// 以非零码退出）。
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

  /// 直接记录一条已结束的任务（如提醒触发的成功/失败）。
  void recordFinished({
    required TaskRecordSource source,
    required String label,
    required TaskStatus status,
    String detail = '',
  }) {
    final now = DateTime.now();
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

  /// 更新长任务的实时进度。
  ///
  /// 进度更新很频繁（例如每上传一个文件一次），每次都写盘会很浪费；
  /// 这里只做内存更新 + 通知，写盘由 [_scheduleSave] 合并。
  /// 传入 detail 时**替换**当前详情，而不是追加，避免长任务详情无限膨胀。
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

  /// 记下这次任务产出的可打开文件，任务页据此显示「打开最新」按钮。
  ///
  /// 解析产物是脚本结束后的异步动作，可能晚于完成状态到达，因此单独入口，
  /// 并且只对已存在的记录生效。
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

  /// 给任务记录补上源码依据（工程构建 / 发布用）。
  ///
  /// 指纹与 commit 都是启动时采样的：任务卡和复制文本能回答「这次构建对应哪份
  /// 源码」，不用再去翻产物时间。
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

  /// 把本地派发记录关联到服务端返回的任务 id，供两侧对账与结果回填。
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

  /// 给任务记录补上协作主题（服务端确认后回填，名称取当时快照）。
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

  /// 记录结果预览（≤200 字），任务卡在没有完整正文时也能看到执行结果。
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

  void _finish(
    TaskRecord record,
    TaskStatus status,
    String? detail, {
    String? logPath,
  }) {
    // 调用方手里的对象可能已经过期（重复回调），以当前存储的版本为准。
    final index = _records.indexWhere((item) => item.id == record.id);
    if (index < 0) {
      return;
    }
    final current = _records[index];
    if (!current.isRunning) {
      return;
    }
    _records[index] = current.copyWith(
      status: status,
      detail: detail == null || detail.isEmpty
          ? current.detail
          : current.detail.isEmpty
          ? detail
          : '${current.detail} · $detail',
      finishedAt: DateTime.now(),
      logPath: logPath,
    );
    // 终态记录不再可取消：同步清掉进程内登记，避免快照继续显示 cancelable。
    final runId = current.runId;
    if (runId != null && status.isFinished) {
      RunRegistry.instance.unregister(runId);
    }
    notifyListeners();
    _scheduleSave();
  }

  /// 清空「已完成」分区的记录，进行中的任务保持不变。
  /// 库里遗留的提醒来源记录也一并清理（它们本就不在任务中心视图里）。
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
    _records.removeAt(index);
    notifyListeners();
    _scheduleSave();
  }

  /// 加载历史记录。并发调用共享同一次读取，避免首刷写入被后完成的 load 清空。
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
    _loaded = true;
    var changed = false;
    try {
      _records
        ..clear()
        ..addAll(await _database.loadAll());
      // 首次升级到 SQLite：库为空时导入一次旧 JSON，成功后改名避免重复导入。
      if (_records.isEmpty && await _legacyFile.exists()) {
        changed = await _importLegacyJson();
      }
      // 上次会话遗留的「进行中」记录统一标记为失败，避免永远显示转圈。
      for (var index = 0; index < _records.length; index++) {
        final record = _records[index];
        if (!record.isRunning) {
          continue;
        }
        _records[index] = record.copyWith(
          status: TaskStatus.failed,
          detail: record.detail.isEmpty
              ? '应用关闭，任务中断'
              : '${record.detail} · 应用关闭，任务中断',
          finishedAt: DateTime.now(),
        );
        changed = true;
      }
      if (changed) {
        await _database.replaceAll(_records);
      }
    } catch (error) {
      AppLogger.instance.warn('TaskCenter', '读取任务记录失败', error: error);
    } finally {
      _loadFuture = null;
      notifyListeners();
      await _exportSnapshot();
    }
  }

  /// 导出 CLI 只读快照；失败只告警，不影响任务写入。
  Future<void> _exportSnapshot() async {
    try {
      await _snapshotExporter.write(_visibleRecords.toList());
    } catch (error) {
      AppLogger.instance.warn('TaskCenter', '导出任务快照失败', error: error);
    }
  }

  /// 读取旧版 task_records.json 并写入内存；返回是否有导入记录。
  Future<bool> _importLegacyJson() async {
    try {
      final decoded = jsonDecode(await _legacyFile.readAsString());
      final rawList = decoded is Map ? decoded['records'] : null;
      if (rawList is! List) {
        return false;
      }
      _records.addAll([
        for (final item in rawList)
          if (item is Map) TaskRecord.fromJson(Map<String, dynamic>.from(item)),
      ]);
      try {
        await _legacyFile.rename('${_legacyFile.path}.migrated');
      } catch (_) {
        // 改名失败不影响导入结果，最坏下次启动再导一遍（记录 id 幂等覆盖）。
      }
      return _records.isNotEmpty;
    } catch (error) {
      AppLogger.instance.warn('TaskCenter', '导入旧任务记录失败', error: error);
      return false;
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

  /// 高频来源单独限量，避免定时刷新、定时备份把其他记录挤出列表。
  ///
  /// 实时刷新把成功与异常分开限量：[TaskRecord.isFoldableBackground] 为真的
  /// 只留最新几条，失败 / 取消 / 跳过单独留一批——异常要冒头，但也不能让
  /// 持续失败反而挤光其他记录。定时备份成功记录价值更高（可能要回看备份
  /// 结果），仍按原来的整源限量。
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

  /// 串行化写入，避免两次保存并发执行；排队的更新合并成一次落盘。
  void _scheduleSave() {
    if (_saveScheduled) {
      return;
    }
    _saveScheduled = true;
    _saveQueue = _saveQueue.then((_) async {
      // 在写盘前放开标记：写盘期间到达的更新会再排一次，不会丢失。
      _saveScheduled = false;
      await _save();
    });
  }

  Future<void> _save() async {
    try {
      await _database.replaceAll(_records);
      await _exportSnapshot();
    } catch (error) {
      AppLogger.instance.warn('TaskCenter', '保存任务记录失败', error: error);
    }
  }
}

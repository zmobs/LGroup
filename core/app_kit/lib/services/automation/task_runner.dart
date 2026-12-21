import 'package:http/http.dart' as http;

import '../../core/app_logger.dart';
import '../../data/automation_task_storage_store.dart';

import 'package:dobuilder_task_core/dobuilder_task_core.dart';

import '../../modules/task/models/automation_task_run.dart';
import '../../models/task_record.dart';
import '../apps/app_invocation_service.dart';
import '../../modules/task/records/task_center_service.dart';
import 'automation_engine.dart';
import 'task_api.dart';
import 'url_policy.dart';

/// 执行一条自动化任务：装配权限、运行脚本、写任务中心。
///
/// 当前一次执行创建一个引擎，执行完立即释放；调度器和引擎池属于后续工作。
class AutomationTaskRunner {
  AutomationTaskRunner({
    TaskCenterService? taskCenter,
    AutomationEngine Function(TaskApiHost api)? engineFactory,
    this.httpClient,
    this.notifier,
    this.storage,
    AutomationTaskStorageStore? storageStore,
    this.diaryContentReader,
    this.appInvocationProvider,
    this.timeout = const Duration(seconds: 10),
  }) : _taskCenter = taskCenter ?? TaskCenterService.instance,
       _engineFactory =
           engineFactory ??
           ((TaskApiHost api) => QuickJsAutomationEngine(api: api)),
       _storageStore = storageStore ?? AutomationTaskStorageStore();

  final TaskCenterService _taskCenter;
  final AutomationEngine Function(TaskApiHost api) _engineFactory;
  final http.Client? httpClient;
  final void Function(String title, String body)? notifier;

  /// 日记只读数据源；未注入时脚本调用 `app.diary.read` 会明确报不可用。
  final Future<String> Function(String dateKey)? diaryContentReader;

  /// `app.invoke` / `app.status` 的调用服务；未注入时脚本调用会明确报不可用。
  final AppInvocationService? Function()? appInvocationProvider;

  /// 测试或调用方注入的共享存储；为空时按任务 id 读写
  /// `automation_storage/<taskId>.json`。
  final Map<String, String>? storage;
  final AutomationTaskStorageStore _storageStore;
  final Duration timeout;

  /// 执行任务。失败会写成任务记录并重新抛出，调用方决定是否展示。
  Future<AutomationRunResult> run(AutomationTask task) async {
    final injectedStorage = storage;
    final values = injectedStorage ?? await _storageStore.load(task.id);
    final permissions = TaskPermissions(
      capabilities: task.capabilities,
      httpHosts: task.httpHosts,
    );
    final api = TaskApiHost(
      permissions: permissions,
      urlPolicy: UrlPolicy(allowedHosts: task.httpHosts),
      client: httpClient,
      notifier: notifier,
      storage: values,
      onStorageChanged: injectedStorage == null
          ? (next) => _storageStore.save(task.id, next)
          : null,
      diaryContentReader: diaryContentReader,
      taskRecordsReader: _readTaskRecords,
      appInvocationProvider: appInvocationProvider,
      requestTimeout: timeout,
    );
    final run = AutomationTaskRun(
      id: 'automation_${DateTime.now().microsecondsSinceEpoch}',
      label: task.name,
      startedAt: DateTime.now(),
      task: task,
    );
    final record = _taskCenter.beginRun(
      run,
      source: TaskRecordSource.automation,
    );
    // QuickJS 暂无外部中断入口（见方案 §3.3）：登记为不可取消，让
    // builtin.tasks.cancel 返回「当前运行不支持中断」而不是「找不到」。
    RunRegistry.instance.register(
      run.id,
      recordId: record.id,
      definitionId: task.id,
      source: TaskRecordSource.automation.id,
    );

    AutomationEngine? engine;
    try {
      engine = _engineFactory(api);
      run.markRunning();
      final result = await engine.run(task.script, timeout: timeout);
      if (result.isError) {
        run.markFailed(result.text);
      } else {
        run.markSucceeded(result.text);
      }
      _taskCenter.completeRun(run, detail: result.text);
      return result;
    } catch (error, stackTrace) {
      run.markFailed('$error');
      _taskCenter.completeRun(run, detail: '$error');
      AppLogger.instance.error(
        'Automation',
        '任务 ${task.id} 执行失败',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    } finally {
      // 释放失败不能掩盖任务本身的结果（QuickJS 可能报告引用泄漏）。
      try {
        engine?.dispose();
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'Automation',
          '任务 ${task.id} 释放引擎失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
      api.dispose();
    }
  }

  /// 把任务中心记录裁剪成脚本可见的精简快照；详情截断避免撑爆桥接。
  ///
  /// `state` 是任务契约的稳定状态 id（`succeeded` / `failed`…），脚本判断用它；
  /// `status` 保留中文文案，只为兼容既有脚本，后续版本再下线。
  Future<List<Map<String, Object?>>> _readTaskRecords(int limit) async {
    await _taskCenter.load();
    return [
      for (final record in _taskCenter.records.take(limit))
        <String, Object?>{
          'id': record.id,
          'source': record.sourceText,
          'label': record.label,
          'state': record.status.taskState.id,
          'status': record.statusText,
          'detail': _shorten(record.detail),
          'startedAt': record.startedAt.toIso8601String(),
          'finishedAt': record.finishedAt?.toIso8601String(),
        },
    ];
  }

  static String _shorten(String text, {int maxLength = 300}) {
    return text.length <= maxLength ? text : '${text.substring(0, maxLength)}…';
  }
}

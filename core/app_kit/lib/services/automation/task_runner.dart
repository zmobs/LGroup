import 'package:http/http.dart' as http;
import 'package:lgroup_task_core/lgroup_task_core.dart';

import '../../data/automation_task_storage_store.dart';
import '../../models/task_record.dart';
import '../../modules/task/runtime/task_manager.dart';
import '../../modules/task/runtime/task_submission.dart';
import '../apps/app_invocation_service.dart';
import 'automation_engine.dart';
import 'task_api.dart';
import 'url_policy.dart';

/// 执行一条自动化任务：装配权限、运行脚本、经 TaskManager 托管写台账。
class AutomationTaskRunner {
  AutomationTaskRunner({
    TaskManager? taskCenter,
    TaskManager? taskManager,
    AutomationEngine Function(TaskApiHost api)? engineFactory,
    this.httpClient,
    this.notifier,
    this.storage,
    AutomationTaskStorageStore? storageStore,
    this.diaryContentReader,
    this.appInvocationProvider,
    this.timeout = const Duration(seconds: 10),
  }) : _taskCenter = taskManager ?? taskCenter ?? TaskManager.instance,
       _engineFactory =
           engineFactory ??
           ((TaskApiHost api) => QuickJsAutomationEngine(api: api)),
       _storageStore = storageStore ?? AutomationTaskStorageStore();

  final TaskManager _taskCenter;
  final AutomationEngine Function(TaskApiHost api) _engineFactory;
  final http.Client? httpClient;
  final void Function(String title, String body)? notifier;

  final Future<String> Function(String dateKey)? diaryContentReader;
  final AppInvocationService? Function()? appInvocationProvider;

  final Map<String, String>? storage;
  final AutomationTaskStorageStore _storageStore;
  final Duration timeout;

  /// 执行任务。失败仍会先收口为任务记录，再按调用约定重新抛出异常。
  Future<AutomationRunResult> run(AutomationTask task) async {
    final injectedStorage = storage;
    final values = injectedStorage ?? await _storageStore.load(task.id);
    final permissions = TaskPermissions(
      capabilities: task.capabilities,
      httpHosts: task.httpHosts,
    );
    Object? failure;
    StackTrace? failureStack;
    AutomationRunResult? result;
    final handle = await _taskCenter.submit(
      TaskSubmission(
        spec: TaskSpec(
          label: task.name,
          sourceId: TaskRecordSource.automation.id,
          sourceLabel: TaskRecordSource.automation.label,
          definitionId: task.id,
          priority: TaskPriority.normal,
          lane: 'cpu',
          timeout: timeout,
          cancelable: false,
          queuePolicy: TaskQueuePolicy.queue,
        ),
        work: (context) async {
          AutomationEngine? engine;
          TaskApiHost? api;
          try {
            api = TaskApiHost(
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
            engine = _engineFactory(api);
            final outcome = await engine.run(task.script, timeout: timeout);
            result = outcome;
            return outcome.isError
                ? TaskOutcome.failed(detail: outcome.text)
                : TaskOutcome.succeeded(detail: outcome.text);
          } catch (error, stackTrace) {
            failure = error;
            failureStack = stackTrace;
            return TaskOutcome.failed(detail: '$error');
          } finally {
            try {
              engine?.dispose();
            } catch (_) {}
            api?.dispose();
          }
        },
      ),
    );
    final outcome = await handle.done;
    final thrown = failure;
    if (thrown != null) {
      Error.throwWithStackTrace(thrown, failureStack ?? StackTrace.current);
    }
    final finished = result;
    if (finished != null) {
      return finished;
    }
    return AutomationRunResult(
      text: outcome.detail,
      isError: !outcome.isSucceeded,
    );
  }

  /// 把任务中心记录裁剪成脚本可见的精简快照；详情截断避免撑爆桥接。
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

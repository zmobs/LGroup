import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/models/task_record.dart';
import 'package:dobuilder_app_kit/modules/task/models/task_run.dart';
import 'package:dobuilder_app_kit/modules/task/records/task_center_service.dart';
import 'package:dobuilder_app_kit/modules/task/records/task_snapshot_export.dart';
import 'package:dobuilder_task_core/dobuilder_task_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeRun extends TaskRun {
  _FakeRun(String id)
    : super(id: id, label: '可取消的运行', startedAt: DateTime.now());

  @override
  Future<void> stop() async {}
}

void main() {
  late Directory tempDirectory;
  final services = <TaskCenterService>[];

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('do_builder_tasks_');
  });

  tearDown(() async {
    for (final service in services) {
      await service.idle;
    }
    services.clear();
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  TaskCenterService createService() {
    final service = TaskCenterService(storageDirectory: tempDirectory);
    services.add(service);
    return service;
  }

  test('begins a running record and completes it with a status', () async {
    final service = createService();
    final record = service.begin(
      source: TaskRecordSource.quickTool,
      label: '打包调试',
      detail: r'D:\scripts\build.bat',
    );

    expect(service.records, hasLength(1));
    expect(record.isRunning, isTrue);
    expect(service.runningCount, 1);

    service.completeSuccess(record, detail: '退出码 0');
    expect(service.runningCount, 0);
    expect(service.records.single.status, TaskStatus.succeeded);
    expect(service.records.single.detail, contains('build.bat'));
    expect(service.records.single.detail, contains('退出码 0'));
    expect(service.records.single.finishedAt, isNotNull);
  });

  test('completing a finished record twice keeps the first result', () async {
    final service = createService();
    final record = service.begin(
      source: TaskRecordSource.quickTool,
      label: 'x',
    );

    service.completeFailed(record, detail: '退出码 1');
    service.completeSuccess(record);

    expect(service.records.single.status, TaskStatus.failed);
  });

  test('records persist to disk and reload', () async {
    final service = createService();
    final record = service.begin(
      source: TaskRecordSource.quickTool,
      label: '打包调试',
    );
    service.completeSuccess(record);
    await service.idle;

    final reloaded = createService();
    await reloaded.load();
    expect(reloaded.records, hasLength(1));
    expect(reloaded.records.single.label, '打包调试');
    expect(reloaded.records.single.status, TaskStatus.succeeded);
  });

  test('提醒来源的记录不进入任务中心视图与快照', () async {
    final service = createService();
    service.recordFinished(
      source: TaskRecordSource.reminder,
      label: '写日记',
      status: TaskStatus.succeeded,
    );
    service.begin(source: TaskRecordSource.quickTool, label: '打包调试');
    await service.idle;

    expect(service.records.map((record) => record.label), ['打包调试']);
    final snapshotFile = File(
      p.join(tempDirectory.path, 'tasks', 'snapshot.json'),
    );
    final snapshot = await snapshotFile.readAsString();
    expect(snapshot, contains('打包调试'));
    expect(snapshot, isNot(contains('写日记')));

    final reloaded = createService();
    await reloaded.load();
    expect(reloaded.records.map((record) => record.label), ['打包调试']);
  });

  test('构建任务的源码依据随记录持久化', () async {
    final service = createService();
    final record = service.begin(
      source: TaskRecordSource.appBuild,
      label: '打包调试版',
    );
    service.attachAudit(
      record,
      fingerprint: 'fp-abc',
      commit: 'abc1234',
      dirty: true,
    );
    service.completeSuccess(record);
    await service.idle;

    final reloaded = createService();
    await reloaded.load();
    final saved = reloaded.records.single;
    expect(saved.fingerprint, 'fp-abc');
    expect(saved.commit, 'abc1234');
    expect(saved.dirty, isTrue);
    expect(saved.auditText, 'commit abc1234 · 含未提交改动');
  });

  test('首次加载把旧 task_records.json 导入 SQLite 并改名', () async {
    final legacy = File(
      p.join(tempDirectory.path, TaskCenterService.legacyFileName),
    );
    await legacy.writeAsString(
      jsonEncode(<String, dynamic>{
        'version': 1,
        'records': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'legacy_1',
            'source': 'quickTool',
            'label': '旧任务',
            'status': 'success',
            'startedAt': DateTime.now().millisecondsSinceEpoch,
          },
        ],
      }),
    );

    final service = createService();
    await service.load();

    expect(service.records.single.label, '旧任务');
    expect(await legacy.exists(), isFalse);
    expect(await File('${legacy.path}.migrated').exists(), isTrue);

    final reloaded = createService();
    await reloaded.load();
    expect(reloaded.records.single.label, '旧任务');
  });

  test('派发记录的角色字段持久化并可重新加载', () async {
    final service = createService();
    service.begin(
      source: TaskRecordSource.chatDispatch,
      label: 'Mac 分身 · device.info',
      detail: '看下设备',
      initiatorId: 'term_owner',
      initiatorName: '主终端',
      targetTerminalId: 'term_mac',
      targetName: 'Mac 分身',
      appId: 'device.info',
      remoteTaskId: 'tsk_1',
    );
    await service.idle;

    final reloaded = createService();
    await reloaded.load();
    final record = reloaded.records.single;
    expect(record.source, TaskRecordSource.chatDispatch);
    expect(record.initiatorName, '主终端');
    expect(record.targetName, 'Mac 分身');
    expect(record.appId, 'device.info');
    expect(record.remoteTaskId, 'tsk_1');
  });

  test('stale running records are marked failed on load', () async {
    final service = createService();
    service.begin(source: TaskRecordSource.quickTool, label: '后台构建');
    await service.idle;

    final reloaded = createService();
    await reloaded.load();
    expect(reloaded.records.single.status, TaskStatus.failed);
    expect(reloaded.records.single.detail, contains('应用关闭'));
    expect(reloaded.runningCount, 0);
  });

  test('artifacts attach to a finished record and survive reload', () async {
    final service = createService();
    final record = service.begin(
      source: TaskRecordSource.quickTool,
      label: '打包调试',
    );
    service.completeSuccess(record, detail: '退出码 0');
    service.attachArtifact(
      record,
      r'D:\dist\debug\admin\pack-a\geo_client_admin.exe',
      detail: '产物 geo_client_admin.exe',
    );
    await service.idle;

    expect(
      service.records.single.artifactPath,
      contains('geo_client_admin.exe'),
    );
    expect(service.records.single.detail, contains('产物'));

    final reloaded = createService();
    await reloaded.load();
    expect(
      reloaded.records.single.artifactPath,
      contains('geo_client_admin.exe'),
    );
  });

  test('a failed record keeps the log path and survives reload', () async {
    final service = createService();
    final record = service.begin(
      source: TaskRecordSource.quickTool,
      label: '打包调试',
    );
    service.completeFailed(
      record,
      detail: '退出码 5',
      logPath: r'C:\logs\quick-tools\20261114-101106-打包调试.log',
    );
    await service.idle;

    expect(service.records.single.logPath, contains('quick-tools'));
    expect(service.records.single.status, TaskStatus.failed);

    final reloaded = createService();
    await reloaded.load();
    expect(reloaded.records.single.logPath, contains('quick-tools'));
  });

  test('clearFinished keeps running and pending records', () {
    final service = createService();
    final running = service.begin(
      source: TaskRecordSource.quickTool,
      label: 'a',
    );
    final finished = service.begin(
      source: TaskRecordSource.quickTool,
      label: 'b',
    );
    service.completeSuccess(finished);
    service.recordFinished(
      source: TaskRecordSource.quickTool,
      label: 'planned',
      status: TaskStatus.pending,
    );

    service.clearFinished();

    // 只删掉已完成的终态记录，进行中和历史待开始记录都保留。
    expect(service.records, hasLength(2));
    expect(service.records.map((r) => r.id), contains(running.id));
    expect(service.records.any((r) => r.status.isFinished), isFalse);
  });

  test('custom source ids round-trip through JSON', () async {
    final service = createService();
    service.recordFinished(
      source: TaskRecordSource.dashboardRefresh,
      label: '实时面板刷新',
      status: TaskStatus.succeeded,
      detail: '定时刷新 · 耗时 12 ms',
    );
    await service.idle;

    final reloaded = createService();
    await reloaded.load();

    expect(reloaded.records.single.source, TaskRecordSource.dashboardRefresh);
    expect(reloaded.records.single.sourceText, '实时刷新');
    expect(reloaded.records.single.detail, contains('耗时'));

    final custom = TaskRecordSource.fromId('futureModule');
    expect(custom.id, 'futureModule');
    expect(custom.label, 'futureModule');
    expect(TaskRecordSource.fromId(null), TaskRecordSource.quickTool);
  });

  test('concurrent load calls share one future', () async {
    final service = createService();
    final first = service.load();
    final second = service.load();

    expect(identical(first, second), isTrue);
    await Future.wait([first, second]);
  });

  test('successful dashboard records are capped at five, others untouched', () {
    final service = createService();
    for (var index = 0; index < 25; index++) {
      service.recordFinished(
        source: TaskRecordSource.dashboardRefresh,
        label: '刷新 $index',
        status: TaskStatus.succeeded,
      );
    }
    service.recordFinished(
      source: TaskRecordSource.quickTool,
      label: '打包',
      status: TaskStatus.succeeded,
    );

    final refreshRecords = service.records.where(
      (record) => record.source == TaskRecordSource.dashboardRefresh,
    );

    expect(refreshRecords, hasLength(5));
    // 保留的是最新几条（_upsert 头插，removeWhere 从头数）。
    expect(
      refreshRecords.map((record) => record.label),
      containsAll(<String>['刷新 24', '刷新 23', '刷新 22', '刷新 21', '刷新 20']),
    );
    expect(service.records.any((record) => record.label == '打包'), isTrue);
    expect(service.records.first.label, '打包');
  });

  test('failed dashboard records survive a flood of successful refreshes', () {
    final service = createService();
    // 先塞满成功记录，再落一条失败；失败不应被成功记录的上限挤掉。
    for (var index = 0; index < 30; index++) {
      service.recordFinished(
        source: TaskRecordSource.dashboardRefresh,
        label: '刷新 $index',
        status: TaskStatus.succeeded,
      );
    }
    service.recordFinished(
      source: TaskRecordSource.dashboardRefresh,
      label: '刷新失败',
      status: TaskStatus.failed,
    );

    final failed = service.records.where((record) => record.label == '刷新失败');
    expect(failed, hasLength(1), reason: '失败记录不能因为来源高频就被裁掉');
    expect(failed.single.isFoldableBackground, isFalse);
  });

  test('failed dashboard records are capped separately and bounded', () {
    final service = createService();
    for (var index = 0; index < 30; index++) {
      service.recordFinished(
        source: TaskRecordSource.dashboardRefresh,
        label: '失败 $index',
        status: TaskStatus.failed,
      );
    }

    final failures = service.records.where(
      (record) =>
          record.source == TaskRecordSource.dashboardRefresh &&
          record.status == TaskStatus.failed,
    );
    expect(failures, hasLength(10));
    expect(failures.first.label, '失败 29');
  });

  test('cancelled and skipped refreshes keep surfacing in the main list', () {
    final service = createService();
    for (final status in <TaskStatus>[
      TaskStatus.cancelled,
      TaskStatus.skipped,
    ]) {
      service.recordFinished(
        source: TaskRecordSource.dashboardRefresh,
        label: '刷新 $status',
        status: status,
      );
    }

    final refreshes = service.records.where(
      (record) => record.source == TaskRecordSource.dashboardRefresh,
    );
    expect(refreshes, hasLength(2));
    expect(refreshes.every((record) => !record.isFoldableBackground), isTrue);
  });

  test(
    'progress updates replace detail, persist and ignore finished records',
    () async {
      final service = createService();
      final record = service.begin(
        source: TaskRecordSource.backup,
        label: '备份同步',
        detail: '扫描本地数据',
      );
      var notifications = 0;
      service.addListener(() => notifications++);

      service.updateProgress(record, completed: 2, total: 5, detail: '备份 2/5');
      service.updateProgress(record, completed: 3, total: 5, detail: '备份 3/5');

      expect(notifications, greaterThanOrEqualTo(2));
      expect(service.records.single.progressCompleted, 3);
      expect(service.records.single.progressTotal, 5);
      expect(service.records.single.progressFraction, closeTo(0.6, 0.0001));
      expect(service.records.single.detail, '备份 3/5');

      service.completeSuccess(record, detail: '全部完成');
      service.updateProgress(record, completed: 4, total: 5, detail: '迟到更新');

      expect(service.records.single.detail, contains('全部完成'));
      expect(service.records.single.progressCompleted, 3);
      await service.idle;

      final reloaded = createService();
      await reloaded.load();
      expect(reloaded.records.single.progressCompleted, 3);
      expect(reloaded.records.single.progressTotal, 5);

      final legacy = TaskRecord.fromJson({
        'id': 'legacy',
        'source': 'quickTool',
        'label': '旧记录',
        'status': 'success',
        'startedAt': DateTime.now().millisecondsSinceEpoch,
      });
      expect(legacy.progressCompleted, isNull);
      expect(legacy.progressTotal, isNull);
      expect(legacy.progressFraction, isNull);
    },
  );

  test('导出 tasks/snapshot.json 供 CLI 读取', () async {
    final service = createService();
    final record = service.begin(
      source: TaskRecordSource.quickTool,
      label: '导出快照',
    );
    service.completeSuccess(record, detail: '完成');
    await service.idle;

    final file = File(p.join(tempDirectory.path, 'tasks', 'snapshot.json'));
    expect(await file.exists(), isTrue);
    final decoded = jsonDecode(await file.readAsString()) as Map;
    final snapshot = decoded['snapshot'] as Map;
    final tasks = snapshot['tasks'] as List;
    expect(tasks, hasLength(1));
    expect((tasks.single as Map)['id'], record.id);
    expect((tasks.single as Map)['state'], 'succeeded');
  });

  test('取消运行：记录先进入 stopping，登记表决定快照 cancelable', () async {
    final registry = RunRegistry.instance;
    registry.clear();
    addTearDown(registry.clear);

    final service = createService();
    final run = _FakeRun('run_cancel_${DateTime.now().microsecondsSinceEpoch}');
    final record = service.beginRun(run, source: TaskRecordSource.quickTool);
    await service.idle;

    // 未登记中断回调前：快照不可取消。
    expect(
      TaskSnapshotExporter.toEntry(service.records.single).cancelable,
      isFalse,
    );

    var cancelled = 0;
    registry.register(
      run.id,
      recordId: record.id,
      cancel: () async => cancelled++,
    );
    expect(
      TaskSnapshotExporter.toEntry(service.records.single).cancelable,
      isTrue,
    );

    service.markRunStopping(run.id);
    expect(service.records.single.status, TaskStatus.stopping);

    final result = await registry.cancel(runId: run.id);
    expect(result.status, RunCancelStatus.accepted);
    expect(result.recordId, record.id);
    expect(cancelled, 1);
    // 已请求停止：快照不再显示可取消。
    expect(
      TaskSnapshotExporter.toEntry(service.records.single).cancelable,
      isFalse,
    );

    service.completeRun(run, status: TaskStatus.cancelled, detail: '已手动停止');
    expect(service.records.single.status, TaskStatus.cancelled);
    expect(registry.entryOf(run.id), isNull);
    await service.idle;
  });
}

import 'dart:io';

import 'package:lgroup_capability_core/capability_core.dart';
import 'package:lgroup_module_core/lgroup_module_core.dart';
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart';
import 'package:lgroup_task_core/lgroup_task_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _FakeBackends implements ModuleBackends {
  _FakeBackends(this.reminder);

  final Reminder reminder;

  @override
  Future<Reminder> acknowledgeReminder(String id) async => reminder;

  @override
  Future<bool> cancelReminder(String id) async => id == reminder.id;

  @override
  Future<Reminder> createReminder(ReminderRequest request) async => reminder;

  @override
  Future<String?> localDeviceId() async => 'dev_test';

  @override
  Future<DashboardSnapshotDocument?> dashboardSnapshot() async =>
      DashboardSnapshotDocument(
        generatedAt: DateTime(2026, 12, 14, 10),
        metrics: <String, DashboardMetric>{
          'demo.value': DashboardMetric(
            id: 'demo.value',
            label: '演示',
            value: 1,
            updatedAt: DateTime(2026, 12, 14, 10),
          ),
        },
      );

  @override
  Future<List<Reminder>> listReminders({
    ReminderStatus? status,
    ReminderKind? kind,
    int limit = 50,
  }) async => <Reminder>[reminder];

  @override
  Future<TaskSnapshot?> taskSnapshot() async =>
      TaskSnapshot.fromEntries(<TaskEntry>[
        TaskEntry(
          id: 't1',
          kind: TaskKind.record,
          state: TaskState.succeeded,
          source: '快捷入口',
          sourceId: 'quickTool',
          label: '演示任务',
        ),
      ], generatedAt: DateTime(2026, 12, 14, 10));

  @override
  Future<AutomationTaskRecord> setTaskEnabled(String id, bool enabled) async {
    if (id != 'check_stock') {
      throw ModuleBackendException(CapabilityErrorCodes.failed, '找不到任务：$id');
    }
    return AutomationTaskRecord(
      task: AutomationTask(
        id: id,
        name: '检查库存',
        script: 'return 1',
        trigger: IntervalTrigger(const Duration(minutes: 30)),
        enabled: enabled,
      ),
      nextRunAt: enabled ? DateTime(2026, 12, 14, 10, 30) : null,
    );
  }

  @override
  Future<RunCancelResult> cancelTaskRun({String? runId, String? taskId}) async {
    if (runId == 'ambiguous') {
      return const RunCancelResult(
        RunCancelStatus.ambiguous,
        message: '该任务有 2 个运行中的实例，请改用 runId 指定',
      );
    }
    if (runId == 'not_cancelable') {
      return const RunCancelResult(
        RunCancelStatus.notCancelable,
        runId: 'not_cancelable',
        message: '当前运行不支持中断',
      );
    }
    if (runId == 'missing' || taskId == 'missing') {
      return const RunCancelResult(
        RunCancelStatus.notFound,
        message: '未找到本机可取消的运行：它可能在其他宿主进程中，或已经结束',
      );
    }
    return RunCancelResult(
      RunCancelStatus.accepted,
      runId: runId ?? 'run_by_task',
      recordId: 'task_1',
    );
  }
}

void main() {
  final reminder = Reminder(
    id: 'r1',
    title: '喝水',
    kind: ReminderKind.timer,
    source: 'manual',
    severity: ReminderSeverity.info,
    scheduledAt: DateTime(2026, 12, 14, 10),
    createdAt: DateTime(2026, 12, 14, 9),
  );

  CapabilityDescriptor find(String id) {
    final descriptors = buildModuleCapabilityDescriptors(
      _FakeBackends(reminder),
    );
    return descriptors.firstWhere((descriptor) => descriptor.spec.id == id);
  }

  test('模块能力覆盖 9 条 canonical spec', () {
    final ids = buildModuleCapabilityDescriptors(_FakeBackends(reminder))
        .map((descriptor) => descriptor.spec.id)
        .toSet();
    expect(ids, <String>{
      'builtin.tasks.records',
      'builtin.tasks.disable',
      'builtin.tasks.enable',
      'builtin.tasks.cancel',
      'builtin.reminder.list',
      'builtin.reminder.create',
      'builtin.reminder.ack',
      'builtin.reminder.cancel',
      'builtin.dashboard.snapshot',
    });
  });

  test('任务记录按 scope/limit 返回契约 JSON', () async {
    final result = await find('builtin.tasks.records').run(
      const CapabilityContext(platform: 'windows'),
      <String, dynamic>{'limit': 10},
    );
    expect(result.ok, isTrue);
    final data = result.data! as Map<String, Object?>;
    expect(data['tasks'], isA<List<Object?>>());
  });

  test('提醒列表与写操作走同一 backends', () async {
    final list = await find('builtin.reminder.list')
        .run(const CapabilityContext(platform: 'windows'), <String, dynamic>{});
    expect(list.ok, isTrue);
    expect((list.data! as Map<String, Object?>)['count'], 1);

    final conditions = await find('builtin.reminder.list').run(
      const CapabilityContext(platform: 'windows'),
      <String, dynamic>{'kind': 'condition'},
    );
    expect(conditions.ok, isTrue);

    final create = find('builtin.reminder.create');
    final rejected = await create.run(
      const CapabilityContext(platform: 'windows'),
      <String, dynamic>{'message': '喝水', 'in': '5 分钟后'},
    );
    expect(rejected.code, CapabilityErrorCodes.confirmationRequired);

    final accepted = await create.run(
      const CapabilityContext(platform: 'windows', confirmed: true),
      <String, dynamic>{'message': '喝水', 'in': '5 分钟后'},
    );
    expect(accepted.ok, isTrue);
  });

  test('停用 / 启用计划任务是写操作，返回只作用本机的形状', () async {
    final disable = find('builtin.tasks.disable');
    final unconfirmed = await disable.run(
      const CapabilityContext(platform: 'windows'),
      <String, dynamic>{'id': 'check_stock'},
    );
    expect(unconfirmed.code, CapabilityErrorCodes.confirmationRequired);

    final disabled = await disable.run(
      const CapabilityContext(platform: 'windows', confirmed: true),
      <String, dynamic>{'id': 'check_stock'},
    );
    expect(disabled.ok, isTrue);
    final disabledData = disabled.data! as Map<String, Object?>;
    expect(disabledData['enabled'], isFalse);
    expect(disabledData['nextRunAt'], isNull);
    expect(disabledData['scope'], 'device');

    final enabled = await find('builtin.tasks.enable').run(
      const CapabilityContext(platform: 'windows', confirmed: true),
      <String, dynamic>{'id': 'check_stock'},
    );
    expect(enabled.ok, isTrue);
    final enabledData = enabled.data! as Map<String, Object?>;
    expect(enabledData['enabled'], isTrue);
    expect(enabledData['nextRunAt'], '2026-12-14T10:30:00.000');
    expect(enabledData['scope'], 'device');

    final missing = await disable.run(
      const CapabilityContext(platform: 'windows', confirmed: true),
      <String, dynamic>{'id': 'missing'},
    );
    expect(missing.ok, isFalse);
    expect(missing.message, contains('找不到任务'));
  });

  test('文件后端的停用 / 启用只改本机 automation_tasks.json', () async {
    final directory = await Directory.systemTemp.createTemp('module-tasks-');
    addTearDown(() => directory.delete(recursive: true));
    final now = DateTime(2026, 12, 14, 10);
    final store = AutomationTaskStore(rootDirectory: directory);
    await store.save(<AutomationTaskRecord>[
      AutomationTaskRecord(
        task: AutomationTask(
          id: 'check_stock',
          name: '检查库存',
          script: 'return 1',
          trigger: IntervalTrigger(const Duration(minutes: 30)),
        ),
        nextRunAt: DateTime(2026, 12, 14, 10, 30),
      ),
    ]);
    final backends = FileModuleBackends(
      dataDirectory: directory,
      clock: () => now,
    );
    final disable = buildModuleCapabilityDescriptors(
      backends,
    ).firstWhere((descriptor) => descriptor.spec.id == 'builtin.tasks.disable');
    final enable = buildModuleCapabilityDescriptors(
      backends,
    ).firstWhere((descriptor) => descriptor.spec.id == 'builtin.tasks.enable');

    final disabled = await disable.run(
      const CapabilityContext(platform: 'linux', confirmed: true),
      <String, dynamic>{'id': 'check_stock'},
    );
    expect(disabled.ok, isTrue);
    expect((disabled.data! as Map<String, Object?>)['nextRunAt'], isNull);
    var saved = await store.load();
    expect(saved.single.task.enabled, isFalse);
    expect(saved.single.nextRunAt, isNull);

    final enabled = await enable.run(
      const CapabilityContext(platform: 'linux', confirmed: true),
      <String, dynamic>{'id': 'check_stock'},
    );
    expect(enabled.ok, isTrue);
    expect(
      (enabled.data! as Map<String, Object?>)['nextRunAt'],
      '2026-12-14T10:30:00.000',
    );
    saved = await store.load();
    expect(saved.single.task.enabled, isTrue);
    expect(saved.single.nextRunAt, DateTime(2026, 12, 14, 10, 30));

    final missing = await enable.run(
      const CapabilityContext(platform: 'linux', confirmed: true),
      <String, dynamic>{'id': 'nope'},
    );
    expect(missing.ok, isFalse);
    expect(missing.message, contains('找不到任务'));
  });

  test('取消运行中任务：写操作要确认，参数二选一，返回 stopping 与本机作用域', () async {
    final cancel = find('builtin.tasks.cancel');
    final unconfirmed = await cancel.run(
      const CapabilityContext(platform: 'windows'),
      <String, dynamic>{'runId': 'run_1'},
    );
    expect(unconfirmed.code, CapabilityErrorCodes.confirmationRequired);

    final both = await cancel.run(
      const CapabilityContext(platform: 'windows', confirmed: true),
      <String, dynamic>{'runId': 'run_1', 'taskId': 'task_x'},
    );
    expect(both.code, CapabilityErrorCodes.invalidArguments);

    final neither = await cancel.run(
      const CapabilityContext(platform: 'windows', confirmed: true),
      <String, dynamic>{},
    );
    expect(neither.code, CapabilityErrorCodes.invalidArguments);

    final accepted = await cancel.run(
      const CapabilityContext(platform: 'windows', confirmed: true),
      <String, dynamic>{'runId': 'run_1'},
    );
    expect(accepted.ok, isTrue);
    final data = accepted.data! as Map<String, Object?>;
    expect(data['runId'], 'run_1');
    expect(data['recordId'], 'task_1');
    expect(data['state'], 'stopping');
    expect(data['scope'], 'device');

    final byTask = await cancel.run(
      const CapabilityContext(platform: 'windows', confirmed: true),
      <String, dynamic>{'taskId': 'tool_1'},
    );
    expect(byTask.ok, isTrue);
    expect((byTask.data! as Map<String, Object?>)['runId'], 'run_by_task');

    final ambiguous = await cancel.run(
      const CapabilityContext(platform: 'windows', confirmed: true),
      <String, dynamic>{'runId': 'ambiguous'},
    );
    expect(ambiguous.code, CapabilityErrorCodes.invalidArguments);

    final missing = await cancel.run(
      const CapabilityContext(platform: 'windows', confirmed: true),
      <String, dynamic>{'runId': 'missing'},
    );
    expect(missing.ok, isFalse);
    expect(missing.code, CapabilityErrorCodes.failed);
    expect(missing.message, contains('其他宿主进程'));

    final unsupported = await cancel.run(
      const CapabilityContext(platform: 'windows', confirmed: true),
      <String, dynamic>{'runId': 'not_cancelable'},
    );
    expect(unsupported.ok, isFalse);
    expect(unsupported.message, contains('不支持中断'));
  });

  test('文件后端只取消本机登记表里的运行，不认识的 runId 明确失败', () async {
    final directory = await Directory.systemTemp.createTemp('module-cancel-');
    addTearDown(() => directory.delete(recursive: true));
    final registry = RunRegistry();
    var cancelled = 0;
    registry.register(
      'run_local',
      recordId: 'task_record',
      definitionId: 'tool_1',
      source: 'quickTool',
      cancel: () async => cancelled++,
    );
    final backends = FileModuleBackends(
      dataDirectory: directory,
      runs: registry,
    );
    final cancel = buildModuleCapabilityDescriptors(
      backends,
    ).firstWhere((descriptor) => descriptor.spec.id == 'builtin.tasks.cancel');

    final ok = await cancel.run(
      const CapabilityContext(platform: 'linux', confirmed: true),
      <String, dynamic>{'runId': 'run_local'},
    );
    expect(ok.ok, isTrue);
    expect(cancelled, 1);
    expect((ok.data! as Map<String, Object?>)['recordId'], 'task_record');

    final otherHost = await cancel.run(
      const CapabilityContext(platform: 'linux', confirmed: true),
      <String, dynamic>{'runId': 'run_elsewhere'},
    );
    expect(otherHost.ok, isFalse);
    expect(otherHost.code, CapabilityErrorCodes.failed);
  });

  test('提醒创建：缺省 runOn 绑定本机 device.json，显式 all 原样落盘', () async {
    final directory = await Directory.systemTemp.createTemp('module-remind-');
    addTearDown(() => directory.delete(recursive: true));
    await File(p.join(directory.path, 'device.json')).writeAsString(
      '{"version":1,"deviceId":"dev_local","name":"pc","platform":"linux",'
      '"createdAt":0}',
    );
    final backends = FileModuleBackends(
      dataDirectory: directory,
      clock: () => DateTime(2026, 12, 18, 10),
    );
    final create = buildModuleCapabilityDescriptors(backends).firstWhere(
      (descriptor) => descriptor.spec.id == 'builtin.reminder.create',
    );

    final bound = await create.run(
      const CapabilityContext(platform: 'linux', confirmed: true),
      <String, dynamic>{'message': '喝水', 'in': '5 分钟后', 'delivery': 'silent'},
    );
    expect(bound.ok, isTrue);
    final boundReminder =
        (bound.data! as Map<String, Object?>)['reminder'] as Map;
    expect(boundReminder['runOn'], <String, Object?>{
      'scope': 'one',
      'deviceId': 'dev_local',
    });
    expect(boundReminder['delivery'], 'silent');

    final all = await create.run(
      const CapabilityContext(platform: 'linux', confirmed: true),
      <String, dynamic>{
        'message': '所有人喝水',
        'in': '10 分钟后',
        'runOn': <String, dynamic>{'scope': 'all'},
      },
    );
    expect(all.ok, isTrue);
    final allReminder = (all.data! as Map<String, Object?>)['reminder'] as Map;
    expect(allReminder['runOn'], <String, Object?>{'scope': 'all'});

    final invalid = await create.run(
      const CapabilityContext(platform: 'linux', confirmed: true),
      <String, dynamic>{
        'message': 'x',
        'in': '5 分钟后',
        'runOn': <String, dynamic>{'scope': 'one'},
      },
    );
    expect(invalid.ok, isFalse);
    expect(invalid.code, CapabilityErrorCodes.invalidArguments);
  });

  test('数据大盘快照带 staleSeconds', () async {
    final result = await find('builtin.dashboard.snapshot')
        .run(const CapabilityContext(platform: 'windows'), <String, dynamic>{});
    expect(result.ok, isTrue);
    final data = result.data! as Map<String, Object?>;
    expect(data['staleSeconds'], isA<int>());
  });

  test('快照存储原子读写且缺失返回 null', () async {
    final directory = await Directory.systemTemp.createTemp('module-core-');
    addTearDown(() => directory.delete(recursive: true));
    final store = ModuleSnapshotStore(directory);
    expect(await store.read('tasks'), isNull);

    await store.write('tasks', <String, Object?>{'ok': true});
    expect(await store.read('tasks'), <String, dynamic>{'ok': true});
    expect(await store.modifiedAt('tasks'), isNotNull);
  });
}

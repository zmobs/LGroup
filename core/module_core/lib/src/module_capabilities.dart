import 'package:lgroup_capability_core/capability_core.dart';
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart';
import 'package:lgroup_task_core/lgroup_task_core.dart';

import 'module_backends.dart';

/// 把模块 spec 组装成可执行描述符；执行器全部走 [ModuleBackends]。
///
/// 参数校验、错误码与返回形状只在这里实现一次，agent 与 Flutter 共用。
List<CapabilityDescriptor> buildModuleCapabilityDescriptors(
  ModuleBackends backends,
) {
  return <CapabilityDescriptor>[
    for (final spec in kModuleCapabilitySpecs)
      CapabilityDescriptor(
        spec: spec,
        run: (context, args) => _run(spec, backends, context, args),
      ),
  ];
}

Future<CapabilityResult> _run(
  CapabilitySpec spec,
  ModuleBackends backends,
  CapabilityContext context,
  Map<String, dynamic> args,
) async {
  if (spec.write && !context.confirmed) {
    return const CapabilityResult.failure(
      CapabilityErrorCodes.confirmationRequired,
      message: '写操作需要先确认',
    );
  }
  try {
    switch (spec.id) {
      case 'builtin.tasks.records':
        return await _taskRecords(backends, args);
      case 'builtin.tasks.disable':
        return await _taskSetEnabled(backends, args, enabled: false);
      case 'builtin.tasks.enable':
        return await _taskSetEnabled(backends, args, enabled: true);
      case 'builtin.tasks.cancel':
        return await _taskCancel(backends, args);
      case 'builtin.reminder.list':
        return await _reminderList(backends, args);
      case 'builtin.reminder.create':
        return await _reminderCreate(backends, args);
      case 'builtin.reminder.ack':
        return await _reminderAck(backends, args);
      case 'builtin.reminder.cancel':
        return await _reminderCancel(backends, args);
      case 'builtin.dashboard.snapshot':
        return await _dashboardSnapshot(backends);
      default:
        return CapabilityResult.failure(
          CapabilityErrorCodes.unknownCapability,
          message: '未实现的模块能力：${spec.id}',
        );
    }
  } on ReminderArgumentException catch (error) {
    return CapabilityResult.failure(
      CapabilityErrorCodes.invalidArguments,
      message: error.message,
    );
  } on ReminderValidationException catch (error) {
    return CapabilityResult.failure(
      CapabilityErrorCodes.invalidArguments,
      message: error.message,
    );
  } on ReminderNotFoundException catch (error) {
    return CapabilityResult.failure(
      CapabilityErrorCodes.failed,
      message: '找不到提醒：${error.id}',
    );
  } on ModuleBackendException catch (error) {
    return CapabilityResult.failure(error.code, message: error.message);
  } catch (error) {
    return CapabilityResult.failure(
      CapabilityErrorCodes.failed,
      message: '$error',
    );
  }
}

Future<CapabilityResult> _taskRecords(
  ModuleBackends backends,
  Map<String, dynamic> args,
) async {
  final scope = TaskScope.fromId(args['scope']);
  final limit = _readLimit(args['limit'], defaultValue: 50, max: 200);
  final snapshot = await backends.taskSnapshot();
  if (snapshot == null) {
    return const CapabilityResult.failure(
      CapabilityErrorCodes.notInstalled,
      message: '还没有任务快照：先在任务中心产生一条记录，再重试',
    );
  }
  final filtered = TaskSnapshot.fromEntries(
    snapshot.entries,
    scope: scope,
    limit: limit,
    generatedAt: snapshot.generatedAt,
  );
  return CapabilityResult.ok(data: filtered.toJson());
}

Future<CapabilityResult> _taskSetEnabled(
  ModuleBackends backends,
  Map<String, dynamic> args, {
  required bool enabled,
}) async {
  final id = _readId(args);
  final record = await backends.setTaskEnabled(id, enabled);
  return CapabilityResult.ok(
    message: enabled ? '已启用计划任务' : '已停用计划任务',
    data: <String, Object?>{
      'id': record.task.id,
      'enabled': record.task.enabled,
      'nextRunAt': record.nextRunAt?.toIso8601String(),
      // 任务定义只属于本机：显式标注作用域，调用方一眼看到不影响其他设备。
      'scope': 'device',
    },
  );
}

Future<CapabilityResult> _taskCancel(
  ModuleBackends backends,
  Map<String, dynamic> args,
) async {
  final runId = _optionalText(args['runId']);
  final taskId = _optionalText(args['taskId']);
  if (runId == null && taskId == null) {
    throw const ReminderArgumentException('runId 与 taskId 至少填一个');
  }
  if (runId != null && taskId != null) {
    throw const ReminderArgumentException('runId 与 taskId 只能填一个');
  }
  final result = await backends.cancelTaskRun(runId: runId, taskId: taskId);
  switch (result.status) {
    case RunCancelStatus.accepted:
      return CapabilityResult.ok(
        message: '已请求停止任务',
        data: <String, Object?>{
          'runId': result.runId,
          'recordId': result.recordId,
          'state': 'stopping',
          // 运行登记表按宿主进程隔离：只作用本机。
          'scope': 'device',
        },
      );
    case RunCancelStatus.ambiguous:
      throw ReminderArgumentException(result.message ?? '有多个运行中的实例，请指定 runId');
    case RunCancelStatus.notFound:
      return CapabilityResult.failure(
        CapabilityErrorCodes.failed,
        message: result.message ?? '未找到本机可取消的运行：它可能在其他宿主进程中，或已经结束',
      );
    case RunCancelStatus.notCancelable:
      return CapabilityResult.failure(
        CapabilityErrorCodes.failed,
        message: result.message ?? '当前运行不支持中断',
      );
  }
}

Future<CapabilityResult> _reminderList(
  ModuleBackends backends,
  Map<String, dynamic> args,
) async {
  final status = switch ('${args['status'] ?? 'pending'}'
      .trim()
      .toLowerCase()) {
    'all' => null,
    'pending' => ReminderStatus.pending,
    'done' => ReminderStatus.done,
    _ => throw const ReminderArgumentException(
      'status 只能是 pending / done / all',
    ),
  };
  final kind = switch ('${args['kind'] ?? 'all'}'.trim().toLowerCase()) {
    'all' => null,
    'timer' => ReminderKind.timer,
    'notice' => ReminderKind.notice,
    'condition' => ReminderKind.condition,
    _ => throw const ReminderArgumentException(
      'kind 只能是 timer / notice / condition / all',
    ),
  };
  final limit = _readLimit(args['limit'], defaultValue: 50, max: 200);
  final reminders = await backends.listReminders(
    status: status,
    kind: kind,
    limit: limit,
  );
  return CapabilityResult.ok(
    data: <String, Object?>{
      'generatedAt': DateTime.now().toIso8601String(),
      'count': reminders.length,
      'reminders': [for (final reminder in reminders) reminder.toJson()],
    },
  );
}

Future<CapabilityResult> _reminderCreate(
  ModuleBackends backends,
  Map<String, dynamic> args,
) async {
  final request = parseReminderRequest(
    args,
    now: DateTime.now(),
    // 未传 runOn 时默认绑定创建它的终端（这是哪台设备由后端给出）。
    defaultDeviceId: await backends.localDeviceId(),
  );
  final reminder = await backends.createReminder(request);
  return CapabilityResult.ok(
    message: '已创建提醒',
    data: <String, Object?>{'reminder': reminder.toJson()},
  );
}

Future<CapabilityResult> _reminderAck(
  ModuleBackends backends,
  Map<String, dynamic> args,
) async {
  final id = _readId(args);
  final reminder = await backends.acknowledgeReminder(id);
  return CapabilityResult.ok(
    message: '已确认提醒',
    data: <String, Object?>{'reminder': reminder.toJson()},
  );
}

Future<CapabilityResult> _reminderCancel(
  ModuleBackends backends,
  Map<String, dynamic> args,
) async {
  final id = _readId(args);
  final removed = await backends.cancelReminder(id);
  if (!removed) {
    return CapabilityResult.failure(
      CapabilityErrorCodes.failed,
      message: '找不到提醒：$id',
    );
  }
  return CapabilityResult.ok(
    message: '已取消提醒',
    data: <String, Object?>{'id': id},
  );
}

Future<CapabilityResult> _dashboardSnapshot(ModuleBackends backends) async {
  final document = await backends.dashboardSnapshot();
  if (document == null) {
    return const CapabilityResult.failure(
      CapabilityErrorCodes.notInstalled,
      message: '还没有千里眼快照：先在千里眼页刷新一次，再重试',
    );
  }
  final now = DateTime.now();
  final age = now.difference(document.generatedAt).inSeconds;
  return CapabilityResult.ok(
    data: <String, Object?>{
      ...document.toJson(),
      'staleSeconds': age < 0 ? 0 : age,
    },
  );
}

String? _optionalText(Object? value) {
  if (value == null) {
    return null;
  }
  final text = '$value'.trim();
  return text.isEmpty ? null : text;
}

String _readId(Map<String, dynamic> args) {
  final id = '${args['id'] ?? ''}'.trim();
  if (id.isEmpty) {
    throw const ReminderArgumentException('id 不能为空');
  }
  return id;
}

int _readLimit(Object? raw, {required int defaultValue, required int max}) {
  if (raw == null) {
    return defaultValue;
  }
  if (raw is! num) {
    throw const ReminderArgumentException('limit 必须是数字');
  }
  return raw.round().clamp(1, max);
}

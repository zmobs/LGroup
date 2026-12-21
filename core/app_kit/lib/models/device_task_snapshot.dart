/// 任务快照在本机侧的转发入口。
///
/// 契约实体（[TaskState] / [TaskKind] / [TaskScope] / [TaskEntry] /
/// [TaskSnapshot]）在纯 Dart 包 `packages/task_core`：主终端、无头 agent 与
/// 分身控制台必须读同一份形状，细节见该包的 `lib/dobuilder_task_core.dart`。
/// 这里只保留转发与本机运行态 [DeviceRuntimeStatus]。
library;

export 'package:dobuilder_task_core/dobuilder_task_core.dart'
    show TaskEntry, TaskKind, TaskScope, TaskSnapshot, TaskState;

/// 应用与调度器的运行时状态。
///
/// 能力在应用进程内执行，能返回结果就说明进程存活；[processRunning] 因此恒为
/// true。其余字段用于诚实上报「定时任务是否真的会在本机触发」。
class DeviceRuntimeStatus {
  const DeviceRuntimeStatus({
    required this.processRunning,
    required this.lifecycle,
    required this.vaultUnlocked,
    required this.automation,
    required this.reminders,
    required this.autoBackup,
    required this.generatedAt,
  });

  final bool processRunning;
  final String lifecycle;
  final bool vaultUnlocked;
  final Map<String, Object?> automation;
  final Map<String, Object?> reminders;
  final Map<String, Object?> autoBackup;
  final DateTime generatedAt;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'generatedAt': generatedAt.toIso8601String(),
      'processRunning': processRunning,
      'lifecycle': lifecycle,
      'vaultUnlocked': vaultUnlocked,
      'automation': automation,
      'reminders': reminders,
      'autoBackup': autoBackup,
      'note': '应用进程存活期间定时任务才会触发。',
    };
  }
}

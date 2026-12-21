import 'automation_trigger.dart';
import 'task_definition.dart';

/// 任务可以申请的能力。
///
/// 定义放在模型层：调度、持久化和沙箱宿主都按同一份枚举授权。
enum TaskCapability { http, notify, storage, diary, tasks, apps }

/// 一条自动化任务的定义。
///
/// 只描述「执行什么」「何时触发」「被允许使用哪些能力/主机」，不负责调度与
/// 执行；调度状态由 [AutomationTaskRecord] 持有，执行器按 [script] 创建引擎。
/// 继承 [ScheduledTaskDefinition]，与一次性任务共用「任务定义」这一层父子关系。
class AutomationTask extends ScheduledTaskDefinition {
  AutomationTask({
    required this.id,
    required this.name,
    required this.script,
    this.httpHosts = const <String>{},
    AutomationTrigger? trigger,
    Duration interval = const Duration(minutes: 30),
    bool notify = false,
    Set<TaskCapability>? capabilities,
    this.enabled = true,
  }) : trigger = trigger ?? IntervalTrigger(interval),
       capabilities = <TaskCapability>{
         ...capabilities ??
             const <TaskCapability>{
               TaskCapability.http,
               TaskCapability.storage,
             },
         if (notify) TaskCapability.notify,
       };

  @override
  final String id;
  @override
  final String name;

  /// 用户确认过的脚本原文；运行期不会再让 LLM 改写。
  final String script;

  /// `app.http.get` 允许访问的主机白名单。
  final Set<String> httpHosts;

  /// 触发方式：固定间隔或每天固定时点。
  final AutomationTrigger trigger;

  /// 授予脚本的能力集合；`http` 与 `storage` 始终包含（与历史行为一致）。
  final Set<TaskCapability> capabilities;

  /// 兼容读取：是否授予 `app.notify` 能力。
  bool get notify => capabilities.contains(TaskCapability.notify);

  /// 兼容读取：固定间隔触发返回其间隔；时点触发按「每天」近似展示。
  Duration get interval => switch (trigger) {
    final IntervalTrigger value => value.normalizedInterval,
    _ => const Duration(hours: 24),
  };

  /// 定义层的统一「下次触发」抽象，直接委托给触发方式。
  @override
  DateTime nextRunAfter(DateTime from) => trigger.nextRunAfter(from);

  /// 关闭后调度器不再触发，但定义仍保留。
  @override
  final bool enabled;

  AutomationTask copyWith({
    String? id,
    String? name,
    String? script,
    Set<String>? httpHosts,
    AutomationTrigger? trigger,
    bool? notify,
    bool? enabled,
  }) {
    final nextCapabilities = <TaskCapability>{...capabilities};
    if (notify != null) {
      if (notify) {
        nextCapabilities.add(TaskCapability.notify);
      } else {
        nextCapabilities.remove(TaskCapability.notify);
      }
    }
    return AutomationTask(
      id: id ?? this.id,
      name: name ?? this.name,
      script: script ?? this.script,
      httpHosts: httpHosts ?? this.httpHosts,
      trigger: trigger ?? this.trigger,
      capabilities: nextCapabilities,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'name': name,
      'script': script,
      'httpHosts': httpHosts.toList()..sort(),
      'trigger': trigger.toJson(),
      'capabilities': [
        for (final name
            in capabilities.map((item) => item.name).toList()..sort())
          name,
      ],
      'enabled': enabled,
      // 继续写旧字段：新版读取时以 trigger/capabilities 为准，这里只保证
      // 旧版本程序降级读取时语义仍然合理。
      'notify': notify,
      'intervalMinutes': switch (trigger) {
        final IntervalTrigger value => value.normalizedInterval.inMinutes,
        _ => 1440,
      },
    };
  }

  factory AutomationTask.fromJson(Map<String, dynamic> json) {
    final rawId = json['id'];
    final rawHosts = json['httpHosts'];
    final hosts = <String>{};
    if (rawHosts is List) {
      for (final item in rawHosts) {
        if (item is String && item.trim().isNotEmpty) {
          hosts.add(item.trim().toLowerCase());
        }
      }
    }
    final rawTrigger = json['trigger'];
    final AutomationTrigger trigger;
    if (rawTrigger is Map) {
      trigger = AutomationTrigger.fromJson(<String, Object?>{
        for (final e in rawTrigger.entries) '${e.key}': e.value,
      });
    } else {
      final rawInterval = json['intervalMinutes'];
      final minutes = rawInterval is num && rawInterval > 0
          ? rawInterval.round()
          : IntervalTrigger.fallbackMinutes;
      trigger = IntervalTrigger(Duration(minutes: minutes));
    }
    final rawCapabilities = json['capabilities'];
    final capabilities = <TaskCapability>{
      TaskCapability.http,
      TaskCapability.storage,
    };
    if (rawCapabilities is List) {
      for (final item in rawCapabilities) {
        final capability = switch (item is String ? item : null) {
          'notify' => TaskCapability.notify,
          'diary' => TaskCapability.diary,
          'tasks' => TaskCapability.tasks,
          'apps' => TaskCapability.apps,
          'http' => TaskCapability.http,
          'storage' => TaskCapability.storage,
          _ => null,
        };
        if (capability != null) {
          capabilities.add(capability);
        }
      }
    } else if (json['notify'] == true) {
      capabilities.add(TaskCapability.notify);
    }
    return AutomationTask(
      id: rawId is String && rawId.trim().isNotEmpty
          ? rawId.trim()
          : 'task_${DateTime.now().microsecondsSinceEpoch}',
      name: json['name'] is String ? json['name'] as String : '',
      script: json['script'] is String ? json['script'] as String : '',
      httpHosts: hosts,
      trigger: trigger,
      capabilities: capabilities,
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
    );
  }
}

/// 任务定义 + 调度状态，落盘时写成一条记录。
class AutomationTaskRecord {
  const AutomationTaskRecord({
    required this.task,
    this.lastRunAt,
    this.nextRunAt,
  });

  final AutomationTask task;

  /// 最近一次触发时间；从未执行过时为空。
  final DateTime? lastRunAt;

  /// 下一次触发时间；任务禁用时为空。
  final DateTime? nextRunAt;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      ...task.toJson(),
      'lastRunAt': lastRunAt?.millisecondsSinceEpoch,
      'nextRunAt': nextRunAt?.millisecondsSinceEpoch,
    };
  }

  factory AutomationTaskRecord.fromJson(Map<String, dynamic> json) {
    return AutomationTaskRecord(
      task: AutomationTask.fromJson(json),
      lastRunAt: _parseTime(json['lastRunAt']),
      nextRunAt: _parseTime(json['nextRunAt']),
    );
  }

  static DateTime? _parseTime(Object? value) {
    if (value is int) {
      return DateTime.fromMillisecondsSinceEpoch(value);
    }
    if (value is String) {
      return DateTime.tryParse(value)?.toLocal();
    }
    return null;
  }
}

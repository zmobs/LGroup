import 'task_state.dart';

/// 一条任务属于哪一类。
///
/// 取代旧契约里靠 `owner` 魔法字符串判定的写法（`owner != 'taskCenter'`）：
/// 「是不是计划定义」是语义，应该有一个明确字段，而不是从来源名推。
enum TaskKind {
  /// 将来会跑的定义（计划任务、提醒、定时备份）。
  schedule,

  /// 已经跑过（或正在跑）的一次执行记录。
  record;

  String get id => name;

  /// 展示/日志用文案。
  String get label => switch (this) {
    TaskKind.schedule => '计划定义',
    TaskKind.record => '执行记录',
  };

  /// 解析 kind；认不出来返回 null。
  static TaskKind? tryParse(Object? value) {
    if (value is! String) {
      return null;
    }
    return switch (value.trim()) {
      'schedule' || 'planned' => TaskKind.schedule,
      'record' || 'run' => TaskKind.record,
      _ => null,
    };
  }
}

/// 归一化后的一条任务：可能是计划定义，也可能是一次执行记录。
///
/// 这是 CLI / 机器人 / 分身控制台唯一该读的形状。`toJson` 的字段集合由
/// `test/task_contract_test.dart` 守住，增删字段要同步改契约测试与文档。
class TaskEntry {
  const TaskEntry({
    required this.id,
    required this.kind,
    required this.state,
    required this.source,
    required this.sourceId,
    required this.label,
    this.detail = '',
    this.triggerAt,
    this.triggerDescription = '',
    this.progressCompleted,
    this.progressTotal,
    this.startedAt,
    this.finishedAt,
    this.runId,
    this.cancelable = false,
  });

  /// 稳定标识；执行记录用任务中心记录 id，计划定义用任务/规则 id。
  final String id;

  final TaskKind kind;
  final TaskState state;

  /// 展示用来源文案（"快捷入口"），兼容旧 `tasks.list` 的 `source` 字段。
  final String source;

  /// 稳定的来源 id（"quickTool"），便于机器人与脚本做条件判断。
  final String sourceId;

  final String label;

  /// 结果摘要；脚本原文不会进入这里。
  final String detail;

  /// 计划定义的下一次触发时刻。
  final DateTime? triggerAt;

  /// 触发方式的可读描述（"每天 09:00"）。
  final String triggerDescription;

  final int? progressCompleted;
  final int? progressTotal;
  final DateTime? startedAt;
  final DateTime? finishedAt;

  /// 对应的运行实例 id；只有执行记录可能有。
  final String? runId;

  /// 当前阶段能否取消：只有在本机登记表里注册了中断回调的运行才是 true。
  /// 别的宿主进程里跑的、或宿主不支持中断的运行一律 false。
  final bool cancelable;

  /// 计划定义（还没跑过的那些）。
  bool get isPlanned => kind == TaskKind.schedule;

  /// 0~1 的进度比例；没有可用进度时返回 null。
  double? get progressFraction {
    final total = progressTotal;
    final completed = progressCompleted;
    if (total == null || total <= 0 || completed == null || completed < 0) {
      return null;
    }
    return (completed / total).clamp(0.0, 1.0);
  }

  TaskEntry copyWith({
    String? id,
    TaskKind? kind,
    TaskState? state,
    String? source,
    String? sourceId,
    String? label,
    String? detail,
    DateTime? triggerAt,
    String? triggerDescription,
    int? progressCompleted,
    int? progressTotal,
    DateTime? startedAt,
    DateTime? finishedAt,
    String? runId,
    bool? cancelable,
  }) {
    return TaskEntry(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      state: state ?? this.state,
      source: source ?? this.source,
      sourceId: sourceId ?? this.sourceId,
      label: label ?? this.label,
      detail: detail ?? this.detail,
      triggerAt: triggerAt ?? this.triggerAt,
      triggerDescription: triggerDescription ?? this.triggerDescription,
      progressCompleted: progressCompleted ?? this.progressCompleted,
      progressTotal: progressTotal ?? this.progressTotal,
      startedAt: startedAt ?? this.startedAt,
      finishedAt: finishedAt ?? this.finishedAt,
      runId: runId ?? this.runId,
      cancelable: cancelable ?? this.cancelable,
    );
  }

  /// 契约 JSON：`state` 是稳定 id，`stateLabel` 才是给人看的中文。
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'kind': kind.id,
      'state': state.id,
      'stateLabel': state.label,
      'source': source,
      'sourceId': sourceId,
      'label': label,
      'detail': detail,
      'triggerAt': triggerAt?.toIso8601String(),
      'triggerDescription': triggerDescription,
      'progressCompleted': progressCompleted,
      'progressTotal': progressTotal,
      'startedAt': startedAt?.toIso8601String(),
      'finishedAt': finishedAt?.toIso8601String(),
      'runId': runId,
      'cancelable': cancelable,
    };
  }

  /// 反解契约 JSON，同时兼容旧形状（`status` 中文标签、`owner` 代替 `kind`）。
  factory TaskEntry.fromJson(Map<String, dynamic> json) {
    return TaskEntry(
      id: _text(json['id']),
      kind: _kindOf(json),
      state: _stateOf(json),
      source: _text(json['source']),
      sourceId: _text(json['sourceId']),
      label: _text(json['label']),
      detail: _text(json['detail']),
      triggerAt: _time(json['triggerAt']),
      triggerDescription: _text(json['triggerDescription']),
      progressCompleted: _int(json['progressCompleted']),
      progressTotal: _int(json['progressTotal']),
      startedAt: _time(json['startedAt']),
      finishedAt: _time(json['finishedAt']),
      runId: _optionalText(json['runId']),
      cancelable: json['cancelable'] == true,
    );
  }

  static TaskKind _kindOf(Map<String, dynamic> json) {
    final parsed = TaskKind.tryParse(json['kind']);
    if (parsed != null) {
      return parsed;
    }
    // 旧形状：owner 为 'taskCenter' 的是执行记录，其余是计划定义。
    final owner = _text(json['owner']);
    if (owner.isNotEmpty) {
      return owner == 'taskCenter' ? TaskKind.record : TaskKind.schedule;
    }
    return TaskKind.record;
  }

  static TaskState _stateOf(Map<String, dynamic> json) {
    return TaskState.tryParse(json['state']) ??
        TaskState.tryParse(json['status']) ??
        TaskState.tryParseLabel(json['status']) ??
        // 认不出来时落到 pending：宁可显示模糊，也不谎报成功/失败。
        TaskState.pending;
  }

  static String _text(Object? value) => value is String ? value.trim() : '';

  static String? _optionalText(Object? value) {
    final text = _text(value);
    return text.isEmpty ? null : text;
  }

  static int? _int(Object? value) => value is int ? value : null;

  static DateTime? _time(Object? value) {
    if (value is DateTime) {
      return value;
    }
    if (value is int) {
      return DateTime.fromMillisecondsSinceEpoch(value);
    }
    if (value is String) {
      return DateTime.tryParse(value);
    }
    return null;
  }
}

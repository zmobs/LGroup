import 'dart:async';

import 'package:dobuilder_runtime_core/dobuilder_runtime_core.dart';
import 'package:dobuilder_task_core/dobuilder_task_core.dart';
import 'package:flutter/foundation.dart';

import '../../models/agent_task_record.dart';

/// 把统一内核（`runtime_core`）的任务快照投影成控制台用的可监听列表。
///
/// 内核只认任务契约（[TaskEntry]），控制台要的是展示模型（[AgentTaskRecord]）：
/// 这里做一次单向映射，**不给 runtime_core 引入 Flutter**。主终端可以注入
/// 补充字段（自然语言指令、结果预览）的映射函数，其余字段仍以契约为准。
class RuntimeTaskFeedAdapter extends ValueNotifier<List<AgentTaskRecord>> {
  RuntimeTaskFeedAdapter(
    this._feed, {
    AgentTaskRecord Function(TaskEntry entry)? mapper,
    this.maxRecords = 50,
  }) : _mapper = mapper ?? _defaultMapper,
       super(const <AgentTaskRecord>[]) {
    value = _snapshot();
    _subscription = _feed.updates.listen((_) => value = _snapshot());
  }

  final AgentTaskFeed _feed;
  final AgentTaskRecord Function(TaskEntry entry) _mapper;

  /// 最多保留多少条：与内核默认上限一致，避免界面无限增长。
  final int maxRecords;

  late final StreamSubscription<TaskEntry> _subscription;

  static AgentTaskRecord _defaultMapper(TaskEntry entry) =>
      AgentTaskRecord.fromControlPlane(entry.toJson());

  List<AgentTaskRecord> _snapshot() => <AgentTaskRecord>[
    for (final entry in _feed.records.take(maxRecords)) _mapper(entry),
  ];

  @override
  void dispose() {
    unawaited(_subscription.cancel());
    super.dispose();
  }
}

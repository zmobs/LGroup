import '../../../core/metrics/metric_registry.dart';
import '../../../core/metrics/metric_value.dart';

/// 任务的前置条件：引用一条布尔指标，到点不满足时不视为已执行。
///
/// 只描述「满足什么」，不负责监听；[TaskScheduler] 统一读取 [MetricRegistry]
/// 并在指标变化时重新检查延迟任务。
class TaskPrecondition {
  const TaskPrecondition.metric(
    this.metricId, {
    this.expect = true,
    this.description = '',
  });

  /// 指标稳定 id，例如 `vault.unlocked`。
  final String metricId;

  /// 期望值；默认 true。
  final bool expect;

  /// 诊断/跳过记录里的中文说明；为空时按 metricId/expect 生成。
  final String description;

  bool isSatisfied(MetricRegistry registry) {
    final snapshot = registry.read(metricId);
    if (snapshot == null) {
      return false;
    }
    final value = snapshot.value;
    if (value is! MetricBool) {
      return false;
    }
    return value.value == expect;
  }

  String describe() {
    if (description.trim().isNotEmpty) {
      return description;
    }
    return '需要指标 $metricId 为 $expect';
  }
}

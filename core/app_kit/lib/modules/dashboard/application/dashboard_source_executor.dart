import 'package:lgroup_vision_core/lgroup_vision_core.dart';

import '../domain/dashboard_data_source.dart';
import '../domain/dashboard_metric.dart';

/// 把现有 [DashboardDataSource] 适配成千里眼执行器。
///
/// 迁移期使用：观测点描述符仍由面板/目录提供，采集逻辑继续复用原数据源；
/// 新插件应直接注册 `ObservationExecutor`。
class DashboardSourceExecutor implements ObservationExecutor {
  DashboardSourceExecutor(this.source, {this.producerTerminalId});

  final DashboardDataSource source;
  final String? producerTerminalId;
  bool _started = false;

  @override
  Future<void> start(ObservationPoint point) async {
    if (_started) {
      return;
    }
    await source.start();
    _started = true;
  }

  @override
  Future<void> stop(ObservationPoint point) async {
    if (!_started) {
      return;
    }
    _started = false;
    await source.stop();
  }

  @override
  Future<ObservationSnapshot> fetch(ObservationPoint point) async {
    final result = await source.refresh();
    final descriptors = <String, MetricDescriptor>{
      for (final descriptor in point.metrics) descriptor.id: descriptor,
    };
    final metrics = <String, MetricSample>{};
    DateTime? latest;
    for (final entry in result.metrics.entries) {
      final localId = entry.key.startsWith('${point.id}.')
          ? entry.key.substring(point.id.length + 1)
          : entry.key;
      metrics[localId] = _sampleOf(entry.value, descriptors[localId]);
      final updatedAt = entry.value.updatedAt;
      if (latest == null || updatedAt.isAfter(latest)) {
        latest = updatedAt;
      }
    }
    return ObservationSnapshot(
      pointId: point.id,
      observedAt: latest ?? DateTime.now(),
      metrics: Map<String, MetricSample>.unmodifiable(metrics),
      freshness: result.ok ? Freshness.fresh : Freshness.error,
      error: result.ok ? null : result.message,
      producerTerminalId: producerTerminalId,
    );
  }

  static MetricSample _sampleOf(
    DashboardMetric metric,
    MetricDescriptor? descriptor,
  ) {
    final text = metric.text;
    final value = metric.value;
    // 文本型指标以文案为准：否则「工作日/休息日」会被同时携带的 1/0 盖成数字。
    if (descriptor?.kind == MetricKind.text && text.isNotEmpty) {
      return MetricSample.ofText(text);
    }
    if (value != null) {
      return MetricSample.ofNumber(value);
    }
    if (text.isNotEmpty) {
      return MetricSample.ofText(text);
    }
    return const MetricSample.ofText('');
  }
}

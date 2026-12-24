import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/dashboard_source_executor.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_data_source.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_metric.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_refresh_result.dart';
import 'package:lgroup_vision_core/lgroup_vision_core.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier, Listenable;
import 'package:flutter_test/flutter_test.dart';

/// 展示型指标同时带数值与文案时，千里眼必须取文案，不能把「工作日」坍缩成 1。
void main() {
  final now = DateTime.utc(2026, 12, 24, 9);

  test('文本型指标的采样取 text，而不是同时携带的数值', () async {
    final executor = DashboardSourceExecutor(
      _FakeSource(
        DashboardMetric(
          id: 'demo.today.isWorkday',
          label: '今天',
          value: 1,
          text: '工作日',
          updatedAt: now,
        ),
      ),
    );

    final snapshot = await executor.fetch(_point(MetricKind.text));

    final sample = snapshot.metrics['today.isWorkday']!;
    expect(sample.text, '工作日');
    expect(sample.number, isNull);
    expect(
      _point(MetricKind.text).metric('today.isWorkday')!.format(sample),
      '工作日',
    );
  });

  test('数值型指标仍按数字采样', () async {
    final executor = DashboardSourceExecutor(
      _FakeSource(
        DashboardMetric(
          id: 'demo.usedPercent',
          label: '已用',
          value: 42,
          text: '已用 42%',
          updatedAt: now,
        ),
      ),
    );

    final snapshot = await executor.fetch(_point(MetricKind.number));

    final sample = snapshot.metrics['usedPercent']!;
    expect(sample.number, 42);
    expect(sample.text, isNull);
  });
}

ObservationPoint _point(MetricKind kind) {
  return ObservationPoint(
    id: 'demo',
    title: '演示',
    owner: 'test',
    schedule: RecurrenceSchedule.interval(const Duration(minutes: 15)),
    metrics: <MetricDescriptor>[
      MetricDescriptor(
        id: kind == MetricKind.text ? 'today.isWorkday' : 'usedPercent',
        label: '指标',
        kind: kind,
      ),
    ],
  );
}

class _FakeSource implements DashboardDataSource {
  _FakeSource(this.metric);

  final DashboardMetric metric;
  final ChangeNotifier _listenable = ChangeNotifier();

  @override
  String get id => 'demo';

  @override
  String get title => '演示数据源';

  @override
  bool get isPull => true;

  @override
  Duration? get refreshInterval => null;

  @override
  Listenable get listenable => _listenable;

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<DashboardRefreshResult> refresh() async {
    return DashboardRefreshResult.success(
      metrics: <String, DashboardMetric>{metric.id: metric},
    );
  }
}

import 'package:dobuilder_calendar_core/dobuilder_calendar_core.dart';
import 'package:dobuilder_vision_core/dobuilder_vision_core.dart';
import 'package:test/test.dart';

ObservationPoint _point() {
  return ObservationPoint(
    id: 'opencode.quota',
    title: 'OpenCode 额度',
    owner: 'opencode_quota',
    action: 'quota.refresh',
    schedule: RecurrenceSchedule.interval(const Duration(minutes: 15)),
    primaryMetricId: 'rolling.usedPercent',
    metrics: const <MetricDescriptor>[
      MetricDescriptor(
        id: 'rolling.usedPercent',
        label: '5 小时额度',
        unit: '%',
        min: 0,
        max: 100,
        polarity: MetricPolarity.higherIsWorse,
        bands: <MetricBand>[
          MetricBand(at: 80, severity: Severity.warning),
          MetricBand(at: 100, severity: Severity.critical),
        ],
      ),
      MetricDescriptor(
        id: 'weekly.usedPercent',
        label: '本周额度',
        unit: '%',
        min: 0,
        max: 100,
      ),
    ],
  );
}

void main() {
  test('观测点校验 id、主指标与 action', () {
    final point = _point();
    expect(point.validate(), isEmpty);
    expect(
      point.globalMetricId('rolling.usedPercent'),
      'opencode.quota.rolling.usedPercent',
    );
    expect(point.primaryId, 'rolling.usedPercent');
  });

  test('指标分档与比例', () {
    final descriptor = _point().metric('rolling.usedPercent')!;
    expect(descriptor.severityOf(const MetricSample.ofNumber(72)), Severity.ok);
    expect(
      descriptor.severityOf(const MetricSample.ofNumber(85)),
      Severity.warning,
    );
    expect(
      descriptor.severityOf(const MetricSample.ofNumber(100)),
      Severity.critical,
    );
    expect(descriptor.ratioOf(const MetricSample.ofNumber(25)), 0.25);
  });

  test('结果集 JSON 往返并保留新鲜度', () {
    final snapshot = ObservationSnapshot(
      pointId: 'opencode.quota',
      observedAt: DateTime.utc(2026, 12, 21, 1, 15),
      metrics: const <String, MetricSample>{
        'rolling.usedPercent': MetricSample.ofNumber(85),
      },
      producerTerminalId: 'desktop-1',
    );
    final parsed = ObservationSnapshot.fromJson(snapshot.toJson());
    expect(parsed, isNotNull);
    expect(parsed!.pointId, snapshot.pointId);
    expect(parsed.metrics['rolling.usedPercent']!.number, 85);
    expect(parsed.freshness, Freshness.fresh);
    expect(
      parsed.isStaleAt(
        DateTime.utc(2026, 12, 21, 1, 45),
        const Duration(minutes: 15),
      ),
      isTrue,
    );
  });

  test('观测点 JSON 往返', () {
    final point = _point();
    final parsed = ObservationPoint.fromJson(point.toJson());
    expect(parsed, isNotNull);
    expect(parsed!.id, point.id);
    expect(parsed.schedule.kind, ScheduleKind.interval);
    expect(parsed.metrics.length, 2);
    expect(parsed.validate(), isEmpty);
  });
}

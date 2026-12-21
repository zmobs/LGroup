/// 观测点结果集：一次采集的原子快照。
library;

import 'metric.dart';

enum Freshness {
  fresh('fresh'),
  stale('stale'),
  error('error'),
  unsupported('unsupported');

  const Freshness(this.wire);

  final String wire;

  static Freshness fromWire(Object? value) {
    for (final freshness in values) {
      if (freshness.wire == value || freshness.name == value) {
        return freshness;
      }
    }
    return Freshness.fresh;
  }
}

/// 一个观测点一次采集的结果。
class ObservationSnapshot {
  const ObservationSnapshot({
    required this.pointId,
    required this.observedAt,
    required this.metrics,
    this.schemaVersion = 1,
    this.freshness = Freshness.fresh,
    this.error,
    this.producerTerminalId,
    this.checksum,
  });

  static ObservationSnapshot? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final pointId = raw['pointId'];
    final observedAt = DateTime.tryParse('${raw['observedAt'] ?? ''}');
    if (pointId is! String || pointId.isEmpty || observedAt == null) {
      return null;
    }
    final metrics = <String, MetricSample>{};
    final rawMetrics = raw['metrics'];
    if (rawMetrics is List) {
      for (final item in rawMetrics) {
        if (item is! Map) {
          continue;
        }
        final id = item['id'];
        final sample = MetricSample.fromJson(item);
        if (id is String && sample != null) {
          metrics[id] = sample;
        }
      }
    } else if (rawMetrics is Map) {
      for (final entry in rawMetrics.entries) {
        final sample = MetricSample.fromJson(entry.value);
        if (sample != null) {
          metrics['${entry.key}'] = sample;
        }
      }
    }
    final version = raw['schemaVersion'];
    final error = raw['error'];
    final producer = raw['producerTerminalId'];
    final checksum = raw['checksum'];
    return ObservationSnapshot(
      pointId: pointId,
      observedAt: observedAt,
      metrics: Map<String, MetricSample>.unmodifiable(metrics),
      schemaVersion: version is num ? version.toInt() : 1,
      freshness: Freshness.fromWire(raw['freshness']),
      error: error is String && error.isNotEmpty ? error : null,
      producerTerminalId: producer is String && producer.isNotEmpty
          ? producer
          : null,
      checksum: checksum is String && checksum.isNotEmpty ? checksum : null,
    );
  }

  final int schemaVersion;
  final String pointId;
  final DateTime observedAt;
  final Freshness freshness;
  final String? error;
  final String? producerTerminalId;
  final String? checksum;
  final Map<String, MetricSample> metrics;

  MetricSample? metric(String metricId) => metrics[metricId];

  bool get hasData => metrics.isNotEmpty;

  bool isStaleAt(DateTime now, Duration ttl) {
    if (freshness != Freshness.fresh) {
      return true;
    }
    return now.difference(observedAt) > ttl;
  }

  ObservationSnapshot copyWith({
    Freshness? freshness,
    String? error,
    Map<String, MetricSample>? metrics,
  }) {
    return ObservationSnapshot(
      schemaVersion: schemaVersion,
      pointId: pointId,
      observedAt: observedAt,
      freshness: freshness ?? this.freshness,
      error: error ?? this.error,
      producerTerminalId: producerTerminalId,
      checksum: checksum,
      metrics: metrics ?? this.metrics,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': schemaVersion,
    'pointId': pointId,
    'observedAt': observedAt.toIso8601String(),
    'freshness': freshness.wire,
    if (error != null) 'error': error,
    if (producerTerminalId != null) 'producerTerminalId': producerTerminalId,
    if (checksum != null) 'checksum': checksum,
    'metrics': <String, Object?>{
      for (final entry in metrics.entries) entry.key: entry.value.toJson(),
    },
  };
}

/// CLI / 账号同步用的只读汇总。
class VisionSnapshotDocument {
  const VisionSnapshotDocument({
    required this.generatedAt,
    this.snapshots = const <ObservationSnapshot>[],
  });

  static VisionSnapshotDocument? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final generatedAt = DateTime.tryParse('${raw['generatedAt'] ?? ''}');
    if (generatedAt == null) {
      return null;
    }
    final snapshots = <ObservationSnapshot>[
      if (raw['snapshots'] is List)
        for (final item in raw['snapshots'] as List)
          if (ObservationSnapshot.fromJson(item) != null)
            ObservationSnapshot.fromJson(item)!,
    ];
    return VisionSnapshotDocument(
      generatedAt: generatedAt,
      snapshots: List<ObservationSnapshot>.unmodifiable(snapshots),
    );
  }

  static const int version = 1;

  final DateTime generatedAt;
  final List<ObservationSnapshot> snapshots;

  Map<String, Object?> toJson() => <String, Object?>{
    'version': version,
    'generatedAt': generatedAt.toIso8601String(),
    'snapshots': <Map<String, Object?>>[
      for (final snapshot in snapshots) snapshot.toJson(),
    ],
  };
}

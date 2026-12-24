/// 数据大盘的纯 Dart 值对象：指标、刷新结果与快照文档。
///
/// Flutter 侧的 `lib/modules/dashboard/domain/*` 只做 re-export，卡片与页面
/// 继续使用这些类型；CLI 读到的是同一份 JSON 形状。
library;

class DashboardMetric {
  const DashboardMetric({
    required this.id,
    required this.label,
    this.value,
    this.unit = '',
    this.ratio,
    this.text = '',
    this.status = DashboardMetricStatus.normal,
    this.expiresAt,
    required this.updatedAt,
  });

  final String id;
  final String label;
  final num? value;
  final String unit;

  /// 0..1，进度类展示使用；null 表示不适用。
  final double? ratio;
  final String text;
  final DashboardMetricStatus status;
  final DateTime updatedAt;

  /// 该指标对应的到期/重置时间；null 表示不适用（如实时占用率）。
  final DateTime? expiresAt;

  bool get hasValue => value != null;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'label': label,
    'value': value,
    'unit': unit,
    'ratio': ratio,
    'text': text,
    'status': status.name,
    'expiresAt': expiresAt?.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };

  static DashboardMetric? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final id = raw['id'];
    final label = raw['label'];
    if (id is! String || id.trim().isEmpty || label is! String) {
      return null;
    }
    final value = raw['value'];
    final ratio = raw['ratio'];
    final updatedAt = DateTime.tryParse('${raw['updatedAt'] ?? ''}');
    return DashboardMetric(
      id: id,
      label: label,
      value: value is num ? value : null,
      unit: '${raw['unit'] ?? ''}',
      ratio: ratio is num ? ratio.toDouble() : null,
      text: '${raw['text'] ?? ''}',
      status: DashboardMetricStatus.values.firstWhere(
        (item) => item.name == raw['status'],
        orElse: () => DashboardMetricStatus.normal,
      ),
      expiresAt: DateTime.tryParse('${raw['expiresAt'] ?? ''}'),
      updatedAt: updatedAt ?? DateTime.now(),
    );
  }
}

enum DashboardMetricStatus { normal, warning, error, unavailable }

/// 一次实时面板刷新的结果。
class DashboardRefreshResult {
  const DashboardRefreshResult({
    required this.ok,
    this.message = '',
    this.duration = Duration.zero,
    this.metrics = const <String, DashboardMetric>{},
  });

  factory DashboardRefreshResult.success({
    String message = '',
    Duration duration = Duration.zero,
    Map<String, DashboardMetric> metrics = const <String, DashboardMetric>{},
  }) => DashboardRefreshResult(
    ok: true,
    message: message,
    duration: duration,
    metrics: metrics,
  );

  factory DashboardRefreshResult.failure(
    String message, {
    Duration duration = Duration.zero,
    Map<String, DashboardMetric> metrics = const <String, DashboardMetric>{},
  }) => DashboardRefreshResult(
    ok: false,
    message: message,
    duration: duration,
    metrics: metrics,
  );

  final bool ok;
  final String message;
  final Duration duration;
  final Map<String, DashboardMetric> metrics;

  String get summary {
    if (ok) {
      return message.isEmpty ? '成功' : message;
    }
    return message.isEmpty ? '失败' : '失败：$message';
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'ok': ok,
    'message': message,
    'durationMs': duration.inMilliseconds,
    'metrics': [for (final metric in metrics.values) metric.toJson()],
  };

  static DashboardRefreshResult? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final metrics = <String, DashboardMetric>{};
    final rawMetrics = raw['metrics'];
    if (rawMetrics is List) {
      for (final item in rawMetrics) {
        final metric = DashboardMetric.fromJson(item);
        if (metric != null) {
          metrics[metric.id] = metric;
        }
      }
    }
    final durationMs = raw['durationMs'];
    return DashboardRefreshResult(
      ok: raw['ok'] == true,
      message: '${raw['message'] ?? ''}',
      duration: Duration(milliseconds: durationMs is int ? durationMs : 0),
      metrics: metrics,
    );
  }
}

/// 面板元数据（不含 Flutter 的 IconData / Widget）。
class DashboardPanelInfo {
  const DashboardPanelInfo({
    required this.id,
    required this.title,
    this.description = '',
    this.group = '',
    this.ownerId = 'builtin',
    this.priority = 100,
    this.display = 'text',
    this.metricIds = const <String>[],
    this.dataSourceId,
  });

  final String id;
  final String title;
  final String description;
  final String group;
  final String ownerId;
  final int priority;
  final String display;
  final List<String> metricIds;
  final String? dataSourceId;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'description': description,
    'group': group,
    'ownerId': ownerId,
    'priority': priority,
    'display': display,
    'metricIds': metricIds,
    'dataSourceId': dataSourceId,
  };

  static DashboardPanelInfo? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final id = raw['id'];
    final title = raw['title'];
    if (id is! String || id.trim().isEmpty || title is! String) {
      return null;
    }
    final metricIds = <String>[];
    final rawIds = raw['metricIds'];
    if (rawIds is List) {
      for (final item in rawIds) {
        if (item is String && item.trim().isNotEmpty) {
          metricIds.add(item);
        }
      }
    }
    final priority = raw['priority'];
    return DashboardPanelInfo(
      id: id,
      title: title,
      description: '${raw['description'] ?? ''}',
      group: '${raw['group'] ?? ''}',
      ownerId: '${raw['ownerId'] ?? 'builtin'}',
      priority: priority is int ? priority : 100,
      display: '${raw['display'] ?? 'text'}',
      metricIds: metricIds,
      dataSourceId: raw['dataSourceId'] is String
          ? raw['dataSourceId'] as String
          : null,
    );
  }
}

/// 数据大盘只读快照文档：Flutter 写、CLI 读。
class DashboardSnapshotDocument {
  const DashboardSnapshotDocument({
    required this.generatedAt,
    this.lastRefresh,
    this.nextRefreshAt,
    this.refreshing = false,
    this.panels = const <DashboardPanelInfo>[],
    this.metrics = const <String, DashboardMetric>{},
    this.results = const <String, DashboardRefreshResult>{},
  });

  static const int version = 1;

  final DateTime generatedAt;
  final DateTime? lastRefresh;
  final DateTime? nextRefreshAt;
  final bool refreshing;
  final List<DashboardPanelInfo> panels;
  final Map<String, DashboardMetric> metrics;
  final Map<String, DashboardRefreshResult> results;

  Map<String, Object?> toJson() => <String, Object?>{
    'version': version,
    'generatedAt': generatedAt.toIso8601String(),
    'lastRefresh': lastRefresh?.toIso8601String(),
    'nextRefreshAt': nextRefreshAt?.toIso8601String(),
    'refreshing': refreshing,
    'panels': [for (final panel in panels) panel.toJson()],
    'metrics': [for (final metric in metrics.values) metric.toJson()],
    'results': <String, Object?>{
      for (final entry in results.entries) entry.key: entry.value.toJson(),
    },
  };

  static DashboardSnapshotDocument? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final generatedAt = DateTime.tryParse('${raw['generatedAt'] ?? ''}');
    if (generatedAt == null) {
      return null;
    }
    final panels = <DashboardPanelInfo>[];
    final rawPanels = raw['panels'];
    if (rawPanels is List) {
      for (final item in rawPanels) {
        final panel = DashboardPanelInfo.fromJson(item);
        if (panel != null) {
          panels.add(panel);
        }
      }
    }
    final metrics = <String, DashboardMetric>{};
    final rawMetrics = raw['metrics'];
    if (rawMetrics is List) {
      for (final item in rawMetrics) {
        final metric = DashboardMetric.fromJson(item);
        if (metric != null) {
          metrics[metric.id] = metric;
        }
      }
    }
    final results = <String, DashboardRefreshResult>{};
    final rawResults = raw['results'];
    if (rawResults is Map) {
      for (final entry in rawResults.entries) {
        final result = DashboardRefreshResult.fromJson(entry.value);
        if (result != null) {
          results['${entry.key}'] = result;
        }
      }
    }
    return DashboardSnapshotDocument(
      generatedAt: generatedAt,
      lastRefresh: DateTime.tryParse('${raw['lastRefresh'] ?? ''}'),
      nextRefreshAt: DateTime.tryParse('${raw['nextRefreshAt'] ?? ''}'),
      refreshing: raw['refreshing'] == true,
      panels: panels,
      metrics: metrics,
      results: results,
    );
  }
}

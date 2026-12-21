/// 观测点描述：注册、采集、新鲜度与生命周期的单位。
library;

import 'package:dobuilder_calendar_core/dobuilder_calendar_core.dart';

import 'metric.dart';

enum ObservationMode {
  pull('pull'),
  push('push');

  const ObservationMode(this.wire);

  final String wire;

  static ObservationMode fromWire(Object? value) {
    return value == 'push' ? ObservationMode.push : ObservationMode.pull;
  }
}

/// 执行范围。v1 固定只有桌面主终端执行；device 预留给本机专属观测点。
enum ObservationExecution {
  primary('primary'),
  device('device');

  const ObservationExecution(this.wire);

  final String wire;

  static ObservationExecution fromWire(Object? value) {
    return value == 'device'
        ? ObservationExecution.device
        : ObservationExecution.primary;
  }
}

enum ObservationResultScope {
  account('account'),
  device('device');

  const ObservationResultScope(this.wire);

  final String wire;

  static ObservationResultScope fromWire(Object? value) {
    return value == 'device'
        ? ObservationResultScope.device
        : ObservationResultScope.account;
  }
}

enum ObservationCost {
  low('low'),
  normal('normal'),
  high('high');

  const ObservationCost(this.wire);

  final String wire;

  static ObservationCost fromWire(Object? value) {
    for (final cost in values) {
      if (cost.wire == value) {
        return cost;
      }
    }
    return ObservationCost.normal;
  }
}

enum ObservationExposure {
  local('local'),
  remote('remote');

  const ObservationExposure(this.wire);

  final String wire;

  static ObservationExposure fromWire(Object? value) {
    return value == 'remote'
        ? ObservationExposure.remote
        : ObservationExposure.local;
  }
}

enum StalePolicy {
  block('block'),
  warn('warn'),
  allow('allow');

  const StalePolicy(this.wire);

  final String wire;

  static StalePolicy fromWire(Object? value) {
    for (final policy in values) {
      if (policy.wire == value) {
        return policy;
      }
    }
    return StalePolicy.warn;
  }
}

enum CacheScope {
  none('none'),
  device('device'),
  account('account');

  const CacheScope(this.wire);

  final String wire;

  static CacheScope fromWire(Object? value) {
    for (final scope in values) {
      if (scope.wire == value) {
        return scope;
      }
    }
    return CacheScope.device;
  }
}

class CachePolicy {
  const CachePolicy({
    this.scope = CacheScope.device,
    this.ttl = const Duration(minutes: 15),
    this.sensitive = false,
  });

  static CachePolicy? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final ttlSeconds = raw['ttlSeconds'];
    return CachePolicy(
      scope: CacheScope.fromWire(raw['scope']),
      ttl: ttlSeconds is num
          ? Duration(seconds: ttlSeconds.toInt())
          : const Duration(minutes: 15),
      sensitive: raw['sensitive'] == true,
    );
  }

  final CacheScope scope;
  final Duration ttl;
  final bool sensitive;

  Map<String, Object?> toJson() => <String, Object?>{
    'scope': scope.wire,
    'ttlSeconds': ttl.inSeconds,
    'sensitive': sensitive,
  };
}

/// 一个观测点。
///
/// 不变量：同一观测点内的所有指标共享同一次采集、同一时间戳、同一新鲜度与
/// 同一失败语义。不满足就拆成两个观测点。
class ObservationPoint {
  ObservationPoint({
    required this.id,
    required this.title,
    required this.owner,
    required List<MetricDescriptor> metrics,
    required this.schedule,
    this.description = '',
    this.iconToken = 'dashboard',
    this.mode = ObservationMode.pull,
    this.scheduleEditable = const ScheduleEditable.none(),
    this.action,
    this.timeout = const Duration(seconds: 30),
    this.stalenessTtl = const Duration(minutes: 15),
    this.stalePolicy = StalePolicy.warn,
    this.cost = ObservationCost.normal,
    this.exposure = ObservationExposure.local,
    this.execution = ObservationExecution.primary,
    this.resultScope = ObservationResultScope.account,
    this.cache = const CachePolicy(),
    this.primaryMetricId,
    this.priority = 100,
    this.builtin = false,
    this.removable = true,
    this.disableable = true,
  }) : metrics = List<MetricDescriptor>.unmodifiable(metrics);

  static ObservationPoint? fromJson(Object? raw, {String? fallbackOwner}) {
    if (raw is! Map) {
      return null;
    }
    final id = raw['id'];
    final title = raw['title'];
    if (id is! String || id.trim().isEmpty || title is! String) {
      return null;
    }
    final schedule = RecurrenceSchedule.fromJson(raw['schedule']);
    if (schedule == null) {
      return null;
    }
    final metrics = <MetricDescriptor>[
      if (raw['metrics'] is List)
        for (final item in raw['metrics'] as List)
          if (MetricDescriptor.fromJson(item) != null)
            MetricDescriptor.fromJson(item)!,
    ];
    if (metrics.isEmpty) {
      return null;
    }
    final owner = raw['owner'];
    final builtin = raw['builtin'] == true;
    final timeoutMs = raw['timeoutMs'];
    final staleSeconds = raw['stalenessTtlSeconds'];
    final priority = raw['priority'];
    final primary = raw['primaryMetricId'];
    return ObservationPoint(
      id: id,
      title: title,
      owner: owner is String && owner.trim().isNotEmpty
          ? owner
          : fallbackOwner ?? (builtin ? 'builtin' : 'plugin'),
      description: raw['description'] is String
          ? raw['description'] as String
          : '',
      iconToken: raw['icon'] is String ? raw['icon'] as String : 'dashboard',
      mode: ObservationMode.fromWire(raw['mode']),
      metrics: metrics,
      schedule: schedule,
      scheduleEditable:
          ScheduleEditable.fromJson(raw['scheduleEditable']) ??
          const ScheduleEditable.none(),
      action: raw['action'] is String ? raw['action'] as String : null,
      timeout: timeoutMs is num
          ? Duration(milliseconds: timeoutMs.toInt())
          : const Duration(seconds: 30),
      stalenessTtl: staleSeconds is num
          ? Duration(seconds: staleSeconds.toInt())
          : const Duration(minutes: 15),
      stalePolicy: StalePolicy.fromWire(raw['stalePolicy']),
      cost: ObservationCost.fromWire(raw['cost']),
      exposure: ObservationExposure.fromWire(raw['exposure']),
      execution: ObservationExecution.fromWire(raw['execution']),
      resultScope: ObservationResultScope.fromWire(raw['resultScope']),
      cache: CachePolicy.fromJson(raw['cache']) ?? const CachePolicy(),
      primaryMetricId: primary is String && primary.isNotEmpty ? primary : null,
      priority: priority is num ? priority.toInt() : 100,
      builtin: builtin,
      removable: builtin ? false : raw['removable'] != false,
      disableable: builtin ? false : raw['disableable'] != false,
    );
  }

  final String id;
  final String title;
  final String owner;
  final String description;
  final String iconToken;
  final ObservationMode mode;
  final RecurrenceSchedule schedule;
  final ScheduleEditable scheduleEditable;

  /// 拉取型观测点的宿主动作 id；内置执行器可以为空。
  final String? action;

  final Duration timeout;
  final Duration stalenessTtl;
  final StalePolicy stalePolicy;
  final ObservationCost cost;
  final ObservationExposure exposure;
  final ObservationExecution execution;
  final ObservationResultScope resultScope;
  final CachePolicy cache;

  /// 首页格子默认展示的指标；为空时取第一个。
  final String? primaryMetricId;

  final int priority;
  final bool builtin;
  final bool removable;
  final bool disableable;
  final List<MetricDescriptor> metrics;

  MetricDescriptor? metric(String metricId) {
    for (final item in metrics) {
      if (item.id == metricId) {
        return item;
      }
    }
    return null;
  }

  String get primaryId => primaryMetricId ?? metrics.first.id;

  String globalMetricId(String metricId) => '$id.$metricId';

  List<String> get globalMetricIds => <String>[
    for (final metric in metrics) globalMetricId(metric.id),
  ];

  bool get isManual => schedule.isManual;

  /// 校验声明是否自洽；返回空表示通过。
  List<String> validate() {
    final issues = <String>[];
    if (!RegExp(r'^[a-z0-9][a-z0-9._-]*$').hasMatch(id)) {
      issues.add('观测点 id 只能包含小写字母、数字、点、下划线与短横线');
    }
    final seen = <String>{};
    if (metrics.isEmpty) {
      issues.add('观测点至少需要一个指标');
    }
    for (final metric in metrics) {
      if (metric.id.trim().isEmpty) {
        issues.add('指标 id 不能为空');
      }
      if (!seen.add(metric.id)) {
        issues.add('指标 id 重复：${metric.id}');
      }
    }
    if (metrics.isNotEmpty && !seen.contains(primaryId)) {
      issues.add('主指标 $primaryId 不在 metrics 中');
    }
    if (stalenessTtl <= Duration.zero) {
      issues.add('stalenessTtl 必须大于 0');
    }
    if (timeout <= Duration.zero) {
      issues.add('timeout 必须大于 0');
    }
    if (mode == ObservationMode.pull && action == null && !builtin) {
      issues.add('拉取型插件观测点必须声明 action');
    }
    return issues;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'owner': owner,
    if (description.isNotEmpty) 'description': description,
    if (iconToken.isNotEmpty) 'icon': iconToken,
    'mode': mode.wire,
    'schedule': schedule.toJson(),
    'scheduleEditable': scheduleEditable.toJson(),
    if (action != null) 'action': action,
    'timeoutMs': timeout.inMilliseconds,
    'stalenessTtlSeconds': stalenessTtl.inSeconds,
    'stalePolicy': stalePolicy.wire,
    'cost': cost.wire,
    'exposure': exposure.wire,
    'execution': execution.wire,
    'resultScope': resultScope.wire,
    'cache': cache.toJson(),
    if (primaryMetricId != null) 'primaryMetricId': primaryMetricId,
    'priority': priority,
    'builtin': builtin,
    'removable': removable,
    'disableable': disableable,
    'metrics': <Map<String, Object?>>[
      for (final metric in metrics) metric.toJson(),
    ],
  };
}

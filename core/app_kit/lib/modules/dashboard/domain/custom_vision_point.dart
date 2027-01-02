import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';
import 'package:lgroup_vision_core/lgroup_vision_core.dart';

/// 用户通过自然语言创建的自定义观测点。
///
/// 与插件声明的观测点区分：定义存在本地 JSON 里，采集脚本走受限 QuickJS，
/// 只允许访问 [allowedHosts] 里的 HTTP 主机。
class CustomVisionPoint {
  const CustomVisionPoint({
    required this.id,
    required this.title,
    this.description = '',
    required this.prompt,
    required this.script,
    required this.metrics,
    required this.schedule,
    required this.allowedHosts,
    this.timeout = const Duration(seconds: 30),
    this.stalenessTtl = const Duration(minutes: 15),
    this.cost = ObservationCost.normal,
    this.enabled = true,
  });

  static const String idPrefix = 'custom.';
  static const String owner = 'custom';
  static const String action = 'custom.fetch';

  static final RegExp idPattern = RegExp(r'^[a-z][a-z0-9_]{1,31}$');

  static CustomVisionPoint? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final id = raw['id'];
    final title = raw['title'];
    if (id is! String || !idPattern.hasMatch(id) || title is! String) {
      return null;
    }
    final scheme = RecurrenceSchedule.fromJson(raw['schedule']);
    final metrics = <MetricDescriptor>[
      if (raw['metrics'] is List)
        for (final item in raw['metrics'] as List)
          if (MetricDescriptor.fromJson(item) != null)
            MetricDescriptor.fromJson(item)!,
    ];
    final hosts = <String>[
      if (raw['allowedHosts'] is List)
        for (final item in raw['allowedHosts'] as List)
          if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
    final script = raw['script'];
    if (scheme == null ||
        metrics.isEmpty ||
        hosts.isEmpty ||
        script is! String ||
        script.trim().isEmpty) {
      return null;
    }
    final timeoutSeconds = raw['timeoutSeconds'];
    final staleSeconds = raw['stalenessTtlSeconds'];
    final prompt = raw['prompt'];
    return CustomVisionPoint(
      id: id,
      title: title.trim().isEmpty ? id : title.trim(),
      description: raw['description'] is String
          ? raw['description'] as String
          : '',
      prompt: prompt is String ? prompt : '',
      script: script,
      metrics: metrics,
      schedule: scheme,
      allowedHosts: hosts,
      timeout: timeoutSeconds is num
          ? Duration(seconds: timeoutSeconds.toInt().clamp(5, 120))
          : const Duration(seconds: 30),
      stalenessTtl: staleSeconds is num
          ? Duration(seconds: staleSeconds.toInt().clamp(30, 86400))
          : const Duration(minutes: 15),
      cost: ObservationCost.fromWire(raw['cost']),
      enabled: raw['enabled'] != false,
    );
  }

  final String id;
  final String title;
  final String description;
  final String prompt;
  final String script;
  final List<MetricDescriptor> metrics;
  final RecurrenceSchedule schedule;
  final List<String> allowedHosts;
  final Duration timeout;
  final Duration stalenessTtl;
  final ObservationCost cost;
  final bool enabled;

  /// 注册进千里眼的观测点 id。
  String get observationPointId => '$idPrefix$id';

  ObservationPoint toObservationPoint() {
    return ObservationPoint(
      id: observationPointId,
      title: title,
      owner: owner,
      description: description.isEmpty ? prompt : description,
      mode: ObservationMode.pull,
      schedule: schedule,
      scheduleEditable: const ScheduleEditable.free(),
      action: action,
      timeout: timeout,
      stalenessTtl: stalenessTtl,
      stalePolicy: StalePolicy.warn,
      cost: cost,
      exposure: ObservationExposure.local,
      execution: ObservationExecution.primary,
      resultScope: ObservationResultScope.device,
      cache: CachePolicy(scope: CacheScope.device, ttl: stalenessTtl),
      priority: 50,
      builtin: false,
      removable: true,
      disableable: true,
      metrics: metrics,
    );
  }

  CustomVisionPoint copyWith({
    String? title,
    String? description,
    String? script,
    List<MetricDescriptor>? metrics,
    RecurrenceSchedule? schedule,
    List<String>? allowedHosts,
    Duration? timeout,
    bool? enabled,
  }) {
    return CustomVisionPoint(
      id: id,
      title: title ?? this.title,
      description: description ?? this.description,
      prompt: prompt,
      script: script ?? this.script,
      metrics: metrics ?? this.metrics,
      schedule: schedule ?? this.schedule,
      allowedHosts: allowedHosts ?? this.allowedHosts,
      timeout: timeout ?? this.timeout,
      stalenessTtl: stalenessTtl,
      cost: cost,
      enabled: enabled ?? this.enabled,
    );
  }

  List<String> validate() {
    final issues = <String>[];
    if (!idPattern.hasMatch(id)) {
      issues.add('id 只能是小写字母开头、字母数字下划线，2~32 位');
    }
    if (title.trim().isEmpty || title.length > 40) {
      issues.add('名称需为 1~40 字');
    }
    if (metrics.isEmpty) {
      issues.add('至少需要一个指标');
    }
    for (final metric in metrics) {
      if (metric.id.trim().isEmpty) {
        issues.add('指标 id 不能为空');
      }
    }
    if (allowedHosts.isEmpty) {
      issues.add('至少需要允许一个访问主机');
    }
    if (script.trim().isEmpty) {
      issues.add('采集脚本不能为空');
    }
    if (script.length > 12000) {
      issues.add('采集脚本不能超过 12000 字');
    }
    if (timeout < const Duration(seconds: 5) ||
        timeout > const Duration(seconds: 120)) {
      issues.add('超时需在 5~120 秒之间');
    }
    return issues;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    if (description.isNotEmpty) 'description': description,
    'prompt': prompt,
    'script': script,
    'metrics': <Object?>[for (final metric in metrics) metric.toJson()],
    'schedule': schedule.toJson(),
    'allowedHosts': allowedHosts,
    'timeoutSeconds': timeout.inSeconds,
    'stalenessTtlSeconds': stalenessTtl.inSeconds,
    'cost': cost.wire,
    'enabled': enabled,
  };
}

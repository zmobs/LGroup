/// 插件在 manifest 里声明的千里眼观测点（`vision.points`）。
///
/// 新插件应直接声明观测点，由千里眼宿主统一调度采集并渲染；旧
/// `dashboard.panels` 面板声明保留兼容解析（见 `dashboard.dart`），迁移完成
/// 后删除。本文件只做声明与校验，不做文件 IO，也不依赖 Flutter。
library;

import 'validation.dart';

/// 一个插件声明的千里眼观测点。
///
/// 字段与 `vision-observation-plan.md` §3.1 的 `ObservationPoint` 对应；
/// 采集动作在宿主侧执行，插件只声明元数据与调度。
final class PluginVisionPoint {
  const PluginVisionPoint({
    required this.id,
    required this.title,
    this.description = '',
    required this.mode,
    required this.action,
    this.schedule = const PluginVisionSchedule.interval(),
    this.scheduleEditable = 'none',
    this.minIntervalSeconds,
    this.maxIntervalSeconds,
    this.timeoutSeconds,
    this.stalenessTtlSeconds,
    this.cost = 'normal',
    this.resultScope = 'account',
    this.cacheScope = 'device',
    this.cacheTtlSeconds,
    this.cacheSensitive = false,
    this.primaryMetricId,
    required this.metrics,
    this.priority = 100,
  });

  /// 观测点全局 id；解析时由宿主加插件命名空间前缀（`<pluginId>.<id>`），
  /// 避免跨插件撞名。
  final String id;

  final String title;
  final String description;

  /// `pull` | `push`；当前宿主只实现 pull，push 声明在装配时降级并告警。
  final String mode;

  /// 采集动作；必须是插件 uses / actions 里声明过的动作。
  final String action;

  final PluginVisionSchedule schedule;

  /// `none` | `range` | `free`。
  final String scheduleEditable;
  final int? minIntervalSeconds;
  final int? maxIntervalSeconds;
  final int? timeoutSeconds;
  final int? stalenessTtlSeconds;

  /// `low` | `normal` | `high`。
  final String cost;

  /// `account` | `device`。
  final String resultScope;

  final String cacheScope;
  final int? cacheTtlSeconds;
  final bool cacheSensitive;

  /// 缺省时取第一个 gauge 指标，再取第一个指标。
  final String? primaryMetricId;

  final List<PluginVisionMetric> metrics;

  final int priority;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'title': title,
      if (description.isNotEmpty) 'description': description,
      'mode': mode,
      'action': action,
      'schedule': schedule.toJson(),
      'scheduleEditable': scheduleEditable,
      if (minIntervalSeconds != null) 'minIntervalSeconds': minIntervalSeconds,
      if (maxIntervalSeconds != null) 'maxIntervalSeconds': maxIntervalSeconds,
      if (timeoutSeconds != null) 'timeoutSeconds': timeoutSeconds,
      if (stalenessTtlSeconds != null)
        'stalenessTtlSeconds': stalenessTtlSeconds,
      'cost': cost,
      'resultScope': resultScope,
      'cache': <String, Object?>{
        'scope': cacheScope,
        if (cacheTtlSeconds != null) 'ttlSeconds': cacheTtlSeconds,
        if (cacheSensitive) 'sensitive': true,
      },
      if (primaryMetricId != null) 'primaryMetricId': primaryMetricId,
      'metrics': <Object?>[for (final metric in metrics) metric.toJson()],
      'priority': priority,
    };
  }
}

/// 观测点调度声明。
final class PluginVisionSchedule {
  const PluginVisionSchedule.interval({this.intervalSeconds = 300})
    : kind = 'interval',
      time = null,
      weekdays = null,
      useWorkdayCalendar = false;

  const PluginVisionSchedule.manual()
    : kind = 'manual',
      intervalSeconds = null,
      time = null,
      weekdays = null,
      useWorkdayCalendar = false;

  const PluginVisionSchedule.daily({
    required this.time,
    List<int>? weekdays,
    bool useWorkdayCalendar = false,
  }) : kind = 'daily',
       intervalSeconds = null,
       weekdays = weekdays,
       useWorkdayCalendar = useWorkdayCalendar;

  /// `interval` | `manual` | `daily`；calendar 周期用 daily + 工作日日历表达。
  final String kind;

  /// interval 周期的间隔秒数。
  final int? intervalSeconds;

  /// daily 周期的 `HH:mm`（北京时间）。
  final String? time;

  /// daily 周期限定星期（1=周一 … 7=周日）；为空表示每天。
  final List<int>? weekdays;

  /// daily 周期是否只在法定工作日执行（cn-workday 日历）。
  final bool useWorkdayCalendar;

  Map<String, Object?> toJson() {
    // wire 与 calendar_core 的 RecurrenceSchedule.fromJson 对齐：interval 用
    // seconds；daily 用 time/weekdays/calendar，宿主装配时直接复用同一解析。
    return <String, Object?>{
      'kind': kind,
      if (intervalSeconds != null) 'seconds': intervalSeconds,
      if (time != null) 'time': time,
      if (weekdays != null) 'weekdays': weekdays,
      if (useWorkdayCalendar) 'calendar': 'cn-workday',
    };
  }
}

/// 观测点内的指标描述。
final class PluginVisionMetric {
  const PluginVisionMetric({
    required this.id,
    required this.label,
    this.kind = 'number',
    this.role = 'gauge',
    this.unit = '',
    this.min,
    this.max,
    this.polarity = 'neutral',
    this.bands = const <PluginVisionBand>[],
    this.valueLabels = const <String, String>{},
    this.ruleable,
  });

  /// 指标在观测点内的局部 id；全局地址为 `<pointId>.<metricId>`。
  final String id;
  final String label;

  /// `number` | `bool` | `text`。
  final String kind;

  /// `gauge` | `state` | `event` | `display`。
  final String role;
  final String unit;
  final num? min;
  final num? max;

  /// `higherIsWorse` | `lowerIsWorse` | `neutral`。
  final String polarity;

  /// 阈值分档，按 `at` 升序声明。
  final List<PluginVisionBand> bands;

  /// enum/bool 的显示映射。
  final Map<String, String> valueLabels;

  /// 为空时按 role 推断（display 不进规则）。
  final bool? ruleable;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'label': label,
      'kind': kind,
      'role': role,
      'unit': unit,
      if (min != null) 'min': min,
      if (max != null) 'max': max,
      'polarity': polarity,
      if (bands.isNotEmpty)
        'bands': <Object?>[for (final band in bands) band.toJson()],
      if (valueLabels.isNotEmpty) 'valueLabels': valueLabels,
      if (ruleable != null) 'ruleable': ruleable,
    };
  }
}

/// 阈值分档：`at` 为触发阈值，`severity` 为 `warning` | `critical`。
final class PluginVisionBand {
  const PluginVisionBand({required this.at, required this.severity});

  final num at;
  final String severity;

  Map<String, Object?> toJson() => <String, Object?>{
    'at': at,
    'severity': severity,
  };
}

/// manifest 顶层 `vision.points` 解析。
///
/// 结构：`"vision": { "points": [ ... ] }`；每个条目是一个观测点声明。
/// 解析失败只报 issue，不抛异常；宿主装配时遇到空列表直接跳过。
List<PluginVisionPoint> parsePluginVisionPoints(
  Map<String, Object?> map,
  List<PluginIssue> issues, {
  required Set<String> declaredActions,
}) {
  const root = 'manifest.vision';
  final raw = map['vision'];
  if (raw == null) {
    return const <PluginVisionPoint>[];
  }
  final vision = asJsonMap(raw);
  if (vision == null) {
    issues.add(const PluginIssue(root, 'vision 必须是对象'));
    return const <PluginVisionPoint>[];
  }
  warnUnknownKeys(vision, const <String>{'points', 'dependsOn'}, root, issues);

  final rawPoints = vision['points'];
  final list = asJsonList(rawPoints);
  if (list == null) {
    if (rawPoints != null) {
      issues.add(const PluginIssue('$root.points', 'points 必须是数组'));
    }
    return const <PluginVisionPoint>[];
  }
  if (list.length > _maxVisionPoints) {
    issues.add(PluginIssue('$root.points', '一个插件最多声明 $_maxVisionPoints 个观测点'));
    return const <PluginVisionPoint>[];
  }

  final points = <PluginVisionPoint>[];
  final ids = <String>{};
  for (var index = 0; index < list.length; index++) {
    final point = _parseVisionPoint(
      list[index],
      indexPath(root, index),
      issues,
      declaredActions: declaredActions,
    );
    if (point == null) {
      continue;
    }
    if (!ids.add(point.id)) {
      issues.add(PluginIssue('$root[$index]', '观测点 id「${point.id}」重复声明'));
      continue;
    }
    points.add(point);
  }
  return List<PluginVisionPoint>.unmodifiable(points);
}

/// 解析 manifest 顶层 `vision.dependsOn`：插件运行前依赖的观测点 id 列表。
///
/// 依赖是插件级的声明，宿主据此调度依赖点并把可读取范围限制在这些 id 内，
/// 插件脚本通过 `plugin.vision.get(pointId)` 读取。缺省为空列表。
List<String> parsePluginVisionDependsOn(
  Map<String, Object?> map,
  List<PluginIssue> issues,
) {
  const root = 'manifest.vision.dependsOn';
  final raw = map['vision'];
  if (raw == null) {
    return const <String>[];
  }
  final vision = asJsonMap(raw);
  if (vision == null) {
    // `parsePluginVisionPoints` 已经报过 vision 不是对象的问题。
    return const <String>[];
  }
  final rawDeps = vision['dependsOn'];
  if (rawDeps == null) {
    return const <String>[];
  }
  final list = asJsonList(rawDeps);
  if (list == null) {
    issues.add(const PluginIssue(root, 'dependsOn 必须是数组'));
    return const <String>[];
  }
  if (list.length > _maxVisionPoints) {
    issues.add(const PluginIssue(root, '一个插件最多依赖 $_maxVisionPoints 个观测点'));
    return const <String>[];
  }
  final deps = <String>[];
  for (var index = 0; index < list.length; index++) {
    final item = list[index];
    if (item is! String || item.trim().isEmpty) {
      issues.add(PluginIssue('$root[$index]', '观测点 id 必须是非空字符串'));
      continue;
    }
    final id = item.trim();
    if (!_visionPointDependencyPattern.hasMatch(id)) {
      issues.add(PluginIssue('$root[$index]', '观测点 id「$id」不合法'));
      continue;
    }
    if (deps.contains(id)) {
      issues.add(PluginIssue('$root[$index]', '观测点 id「$id」重复声明'));
      continue;
    }
    deps.add(id);
  }
  return List<String>.unmodifiable(deps);
}

const int _maxVisionPoints = 8;
final RegExp _visionPointDependencyPattern = RegExp(
  r'^[a-z][a-z0-9_.-]{0,127}$',
);
const int _maxVisionMetrics = 12;
const int _minVisionIntervalSeconds = 30;

final RegExp _visionIdPattern = RegExp(r'^[a-z][a-z0-9_.]{0,63}$');

/// 指标局部 id 允许驼峰（方案示例 rolling.usedPercent）；观测点 id 保持小写。
final RegExp _visionMetricIdPattern = RegExp(r'^[a-zA-Z][a-zA-Z0-9_.]{0,63}$');

PluginVisionPoint? _parseVisionPoint(
  Object? raw,
  String path,
  List<PluginIssue> issues, {
  required Set<String> declaredActions,
}) {
  final map = asJsonMap(raw);
  if (map == null) {
    issues.add(PluginIssue(path, '观测点必须是对象'));
    return null;
  }
  final id = readString(
    map,
    'id',
    path: path,
    issues: issues,
    required: true,
    maxRunes: 64,
  );
  if (id != null && !_visionIdPattern.hasMatch(id)) {
    issues.add(
      PluginIssue(childPath(path, 'id'), '观测点 id「$id」不合法（小写字母开头，可含数字、下划线与点）'),
    );
  }
  final title = readString(
    map,
    'title',
    path: path,
    issues: issues,
    required: true,
    maxRunes: 40,
  );
  final description = readString(
    map,
    'description',
    path: path,
    issues: issues,
    maxRunes: 200,
  );

  final rawMode = readString(
    map,
    'mode',
    path: path,
    issues: issues,
    maxRunes: 10,
  );
  final mode = rawMode ?? 'pull';
  if (mode != 'pull' && mode != 'push') {
    issues.add(
      PluginIssue(childPath(path, 'mode'), '未知 mode「$mode」，只允许 pull / push'),
    );
  } else if (mode == 'push') {
    issues.add(
      PluginIssue(childPath(path, 'mode'), '当前宿主只支持 pull 观测点，push 声明暂不接受'),
    );
  }

  final action = readString(
    map,
    'action',
    path: path,
    issues: issues,
    required: true,
    maxRunes: 64,
  );
  if (action != null && !declaredActions.contains(action)) {
    issues.add(
      PluginIssue(
        childPath(path, 'action'),
        '采集动作「$action」没有在 uses 或 actions 里声明',
      ),
    );
  }

  final schedule = _parseVisionSchedule(
    map['schedule'],
    childPath(path, 'schedule'),
    issues,
  );

  final rawEditable = readString(
    map,
    'scheduleEditable',
    path: path,
    issues: issues,
    maxRunes: 8,
  );
  final editable = rawEditable ?? 'none';
  if (editable != 'none' && editable != 'range' && editable != 'free') {
    issues.add(
      PluginIssue(
        childPath(path, 'scheduleEditable'),
        '未知 scheduleEditable「$editable」，只允许 none / range / free',
      ),
    );
  }
  final minInterval = readInt(
    map,
    'minIntervalSeconds',
    path: path,
    issues: issues,
  );
  final maxInterval = readInt(
    map,
    'maxIntervalSeconds',
    path: path,
    issues: issues,
  );
  if (editable == 'range' &&
      minInterval != null &&
      maxInterval != null &&
      minInterval > maxInterval) {
    issues.add(
      PluginIssue(
        childPath(path, 'scheduleEditable'),
        'minIntervalSeconds 不能大于 maxIntervalSeconds',
      ),
    );
  }
  final timeout = readInt(map, 'timeoutSeconds', path: path, issues: issues);
  if (timeout != null && timeout < 5) {
    issues.add(
      PluginIssue(childPath(path, 'timeoutSeconds'), 'timeoutSeconds 不能小于 5'),
    );
  }
  final stalenessTtl = readInt(
    map,
    'stalenessTtlSeconds',
    path: path,
    issues: issues,
  );
  if (stalenessTtl != null && stalenessTtl < 30) {
    issues.add(
      PluginIssue(
        childPath(path, 'stalenessTtlSeconds'),
        'stalenessTtlSeconds 不能小于 30',
      ),
    );
  }

  final rawCost = readString(
    map,
    'cost',
    path: path,
    issues: issues,
    maxRunes: 8,
  );
  final cost = rawCost ?? 'normal';
  if (cost != 'low' && cost != 'normal' && cost != 'high') {
    issues.add(
      PluginIssue(
        childPath(path, 'cost'),
        '未知 cost「$cost」，只允许 low / normal / high',
      ),
    );
  }

  final rawResultScope = readString(
    map,
    'resultScope',
    path: path,
    issues: issues,
    maxRunes: 8,
  );
  final resultScope = rawResultScope ?? 'account';
  if (resultScope != 'account' && resultScope != 'device') {
    issues.add(
      PluginIssue(
        childPath(path, 'resultScope'),
        '未知 resultScope「$resultScope」，只允许 account / device',
      ),
    );
  }

  String cacheScope = 'device';
  int? cacheTtl;
  var cacheSensitive = false;
  final rawCache = map['cache'];
  if (rawCache != null) {
    final cachePath = childPath(path, 'cache');
    final cacheMap = asJsonMap(rawCache);
    if (cacheMap == null) {
      issues.add(PluginIssue(cachePath, 'cache 必须是对象'));
    } else {
      warnUnknownKeys(
        cacheMap,
        const <String>{'scope', 'ttlSeconds', 'sensitive'},
        cachePath,
        issues,
      );
      final rawScope = readString(
        cacheMap,
        'scope',
        path: cachePath,
        issues: issues,
        maxRunes: 8,
      );
      if (rawScope != null) {
        if (rawScope != 'device' && rawScope != 'account') {
          issues.add(
            PluginIssue(
              childPath(cachePath, 'scope'),
              '未知 cache.scope「$rawScope」，只允许 device / account',
            ),
          );
        } else {
          cacheScope = rawScope;
        }
      }
      cacheTtl = readInt(
        cacheMap,
        'ttlSeconds',
        path: cachePath,
        issues: issues,
      );
      if (cacheTtl != null && cacheTtl < 10) {
        issues.add(
          PluginIssue(
            childPath(cachePath, 'ttlSeconds'),
            'cache.ttlSeconds 不能小于 10',
          ),
        );
      }
      final rawSensitive = cacheMap['sensitive'];
      if (rawSensitive is bool) {
        cacheSensitive = rawSensitive;
      } else if (rawSensitive != null) {
        issues.add(
          PluginIssue(
            childPath(cachePath, 'sensitive'),
            'cache.sensitive 必须是布尔值',
          ),
        );
      }
    }
  }

  var metrics = _parseVisionMetrics(map['metrics'], path, issues);
  if (metrics.isEmpty) {
    metrics = const <PluginVisionMetric>[];
  }
  final metricIds = <String>{for (final metric in metrics) metric.id};
  final primaryMetricId = readString(
    map,
    'primaryMetricId',
    path: path,
    issues: issues,
    maxRunes: 64,
  );
  if (primaryMetricId != null && !metricIds.contains(primaryMetricId)) {
    issues.add(
      PluginIssue(
        childPath(path, 'primaryMetricId'),
        'primaryMetricId「$primaryMetricId」不在 metrics 里',
      ),
    );
  }

  final priority = readInt(map, 'priority', path: path, issues: issues) ?? 100;
  if (priority < 0 || priority > 1000) {
    issues.add(
      PluginIssue(childPath(path, 'priority'), 'priority 必须在 0~1000 之间'),
    );
  }

  warnUnknownKeys(
    map,
    const <String>{
      'id',
      'title',
      'description',
      'icon',
      'mode',
      'action',
      'schedule',
      'scheduleEditable',
      'minIntervalSeconds',
      'maxIntervalSeconds',
      'timeoutSeconds',
      'stalenessTtlSeconds',
      'cost',
      'resultScope',
      'cache',
      'primaryMetricId',
      'metrics',
      'priority',
    },
    path,
    issues,
  );

  if (id == null || title == null || action == null) {
    return null;
  }
  return PluginVisionPoint(
    id: id,
    title: title,
    description: description ?? '',
    mode: mode,
    action: action,
    schedule: schedule,
    scheduleEditable: editable,
    minIntervalSeconds: minInterval,
    maxIntervalSeconds: maxInterval,
    timeoutSeconds: timeout,
    stalenessTtlSeconds: stalenessTtl,
    cost: cost,
    resultScope: resultScope,
    cacheScope: cacheScope,
    cacheTtlSeconds: cacheTtl,
    cacheSensitive: cacheSensitive,
    primaryMetricId: primaryMetricId,
    metrics: metrics,
    priority: priority,
  );
}

PluginVisionSchedule _parseVisionSchedule(
  Object? raw,
  String path,
  List<PluginIssue> issues,
) {
  if (raw == null) {
    return const PluginVisionSchedule.interval();
  }
  final map = asJsonMap(raw);
  if (map == null) {
    issues.add(PluginIssue(path, 'schedule 必须是对象'));
    return const PluginVisionSchedule.interval();
  }
  warnUnknownKeys(
    map,
    const <String>{
      'kind',
      'intervalSeconds',
      'seconds',
      'time',
      'weekdays',
      'calendar',
    },
    path,
    issues,
  );
  final kind = readString(
    map,
    'kind',
    path: path,
    issues: issues,
    maxRunes: 10,
  );
  switch (kind) {
    case null:
    case 'interval':
      // wire 与 calendar_core 的 RecurrenceSchedule.fromJson 对齐：interval 用
      // seconds；兼容读 intervalSeconds 别名。
      final interval =
          _readNumOrNull(map, 'seconds')?.toInt() ??
          readInt(map, 'intervalSeconds', path: path, issues: issues) ??
          300;
      if (interval < _minVisionIntervalSeconds) {
        issues.add(
          PluginIssue(
            childPath(path, 'intervalSeconds'),
            'intervalSeconds 不能小于 $_minVisionIntervalSeconds',
          ),
        );
      }
      return PluginVisionSchedule.interval(
        intervalSeconds: interval
            .clamp(_minVisionIntervalSeconds, 86400)
            .toInt(),
      );
    case 'manual':
      return const PluginVisionSchedule.manual();
    case 'daily':
      final time = readString(
        map,
        'time',
        path: path,
        issues: issues,
        required: true,
        maxRunes: 5,
      );
      if (time != null && !RegExp(r'^[01]\d:[0-5]\d$').hasMatch(time)) {
        issues.add(
          PluginIssue(childPath(path, 'time'), 'time 必须是 HH:mm（北京时间）'),
        );
      }
      final rawWeekdays = map['weekdays'];
      var weekdays = const <int>[];
      if (rawWeekdays != null) {
        final weekdayList = asJsonList(rawWeekdays);
        if (weekdayList == null) {
          issues.add(
            PluginIssue(childPath(path, 'weekdays'), 'weekdays 必须是数组'),
          );
        } else {
          final parsed = <int>{};
          for (final value in weekdayList) {
            if (value is int && value >= 1 && value <= 7) {
              parsed.add(value);
            } else {
              issues.add(
                PluginIssue(
                  childPath(path, 'weekdays'),
                  'weekdays 只允许 1~7 的整数（1=周一）',
                ),
              );
              break;
            }
          }
          weekdays = parsed.toList()..sort();
        }
      }
      final calendar = readString(
        map,
        'calendar',
        path: path,
        issues: issues,
        maxRunes: 16,
      );
      if (calendar != null && calendar != 'cn-workday') {
        issues.add(
          PluginIssue(
            childPath(path, 'calendar'),
            '未知 calendar「$calendar」，当前只支持 cn-workday',
          ),
        );
      }
      return PluginVisionSchedule.daily(
        time: time ?? '09:00',
        weekdays: weekdays.isEmpty ? null : weekdays,
        useWorkdayCalendar: calendar == 'cn-workday',
      );
    default:
      issues.add(
        PluginIssue(
          childPath(path, 'kind'),
          '未知 schedule.kind「$kind」，只允许 interval / manual / daily',
        ),
      );
      return const PluginVisionSchedule.interval();
  }
}

List<PluginVisionMetric> _parseVisionMetrics(
  Object? raw,
  String path,
  List<PluginIssue> issues,
) {
  final metricsPath = childPath(path, 'metrics');
  final list = asJsonList(raw);
  if (list == null) {
    issues.add(PluginIssue(metricsPath, 'metrics 必须是非空数组'));
    return const <PluginVisionMetric>[];
  }
  if (list.isEmpty) {
    issues.add(PluginIssue(metricsPath, 'metrics 必须是非空数组'));
    return const <PluginVisionMetric>[];
  }
  if (list.length > _maxVisionMetrics) {
    issues.add(PluginIssue(metricsPath, '一个观测点最多声明 $_maxVisionMetrics 个指标'));
  }
  final metrics = <PluginVisionMetric>[];
  final ids = <String>{};
  for (
    var index = 0;
    index < list.length && index < _maxVisionMetrics;
    index++
  ) {
    final map = asJsonMap(list[index]);
    if (map == null) {
      issues.add(PluginIssue(indexPath(metricsPath, index), '指标必须是对象'));
      continue;
    }
    final id = readString(
      map,
      'id',
      path: indexPath(metricsPath, index),
      issues: issues,
      required: true,
      maxRunes: 64,
    );
    if (id != null && !_visionMetricIdPattern.hasMatch(id)) {
      issues.add(
        PluginIssue(
          childPath(indexPath(metricsPath, index), 'id'),
          '指标 id「$id」不合法（小写字母开头，可含数字、下划线与点）',
        ),
      );
    }
    final label = readString(
      map,
      'label',
      path: indexPath(metricsPath, index),
      issues: issues,
      required: true,
      maxRunes: 40,
    );
    if (id == null || label == null) {
      continue;
    }
    if (!ids.add(id)) {
      issues.add(PluginIssue(indexPath(metricsPath, index), '指标 id「$id」重复'));
      continue;
    }
    final kind =
        readString(
          map,
          'kind',
          path: indexPath(metricsPath, index),
          issues: issues,
          maxRunes: 8,
        ) ??
        'number';
    if (kind != 'number' && kind != 'bool' && kind != 'text') {
      issues.add(
        PluginIssue(
          childPath(indexPath(metricsPath, index), 'kind'),
          '未知 kind「$kind」，只允许 number / bool / text',
        ),
      );
    }
    final role =
        readString(
          map,
          'role',
          path: indexPath(metricsPath, index),
          issues: issues,
          maxRunes: 8,
        ) ??
        'gauge';
    if (role != 'gauge' &&
        role != 'state' &&
        role != 'event' &&
        role != 'display') {
      issues.add(
        PluginIssue(
          childPath(indexPath(metricsPath, index), 'role'),
          '未知 role「$role」，只允许 gauge / state / event / display',
        ),
      );
    }
    final unit = readString(
      map,
      'unit',
      path: indexPath(metricsPath, index),
      issues: issues,
      maxRunes: 12,
    );
    final min = _readNumOrNull(map, 'min');
    final max = _readNumOrNull(map, 'max');
    if (min != null && max != null && min > max) {
      issues.add(PluginIssue(indexPath(metricsPath, index), 'min 不能大于 max'));
    }
    final polarity =
        readString(
          map,
          'polarity',
          path: indexPath(metricsPath, index),
          issues: issues,
          maxRunes: 16,
        ) ??
        'neutral';
    if (polarity != 'higherIsWorse' &&
        polarity != 'lowerIsWorse' &&
        polarity != 'neutral') {
      issues.add(
        PluginIssue(
          childPath(indexPath(metricsPath, index), 'polarity'),
          '未知 polarity「$polarity」，只允许 higherIsWorse / lowerIsWorse / neutral',
        ),
      );
    }
    final bands = _parseVisionBands(
      map['bands'],
      indexPath(metricsPath, index),
      issues,
    );
    final valueLabels = <String, String>{};
    final rawValueLabels = map['valueLabels'];
    if (rawValueLabels != null) {
      final labelsMap = asJsonMap(rawValueLabels);
      if (labelsMap == null) {
        issues.add(
          PluginIssue(
            childPath(indexPath(metricsPath, index), 'valueLabels'),
            'valueLabels 必须是对象',
          ),
        );
      } else {
        for (final entry in labelsMap.entries) {
          if (entry.value is String) {
            valueLabels[entry.key] = entry.value as String;
          } else {
            issues.add(
              PluginIssue(
                childPath(indexPath(metricsPath, index), 'valueLabels'),
                'valueLabels 的值必须是字符串',
              ),
            );
          }
        }
      }
    }
    final rawRuleable = map['ruleable'];
    bool? ruleable;
    if (rawRuleable is bool) {
      ruleable = rawRuleable;
    } else if (rawRuleable != null) {
      issues.add(
        PluginIssue(
          childPath(indexPath(metricsPath, index), 'ruleable'),
          'ruleable 必须是布尔值',
        ),
      );
    }
    warnUnknownKeys(
      map,
      const <String>{
        'id',
        'label',
        'kind',
        'role',
        'unit',
        'min',
        'max',
        'polarity',
        'bands',
        'valueLabels',
        'ruleable',
      },
      indexPath(metricsPath, index),
      issues,
    );
    metrics.add(
      PluginVisionMetric(
        id: id,
        label: label,
        kind: kind,
        role: role,
        unit: unit ?? '',
        min: min,
        max: max,
        polarity: polarity,
        bands: bands,
        valueLabels: valueLabels,
        ruleable: ruleable,
      ),
    );
  }
  return metrics;
}

List<PluginVisionBand> _parseVisionBands(
  Object? raw,
  String path,
  List<PluginIssue> issues,
) {
  final bands = <PluginVisionBand>[];
  if (raw == null) {
    return bands;
  }
  final list = asJsonList(raw);
  if (list == null) {
    issues.add(PluginIssue(childPath(path, 'bands'), 'bands 必须是数组'));
    return bands;
  }
  num previous = double.negativeInfinity;
  for (var index = 0; index < list.length; index++) {
    final map = asJsonMap(list[index]);
    final bandPath = childPath(childPath(path, 'bands'), '$index');
    if (map == null) {
      issues.add(PluginIssue(bandPath, 'band 必须是对象'));
      continue;
    }
    warnUnknownKeys(map, const <String>{'at', 'severity'}, bandPath, issues);
    final at = _readNumOrNull(map, 'at');
    final severity = readString(
      map,
      'severity',
      path: bandPath,
      issues: issues,
      required: true,
      maxRunes: 10,
    );
    if (at == null || severity == null) {
      continue;
    }
    if (severity != 'warning' && severity != 'critical') {
      issues.add(
        PluginIssue(
          childPath(bandPath, 'severity'),
          '未知 severity「$severity」，只允许 warning / critical',
        ),
      );
    }
    if (at <= previous) {
      issues.add(PluginIssue(childPath(bandPath, 'at'), 'bands 必须按 at 升序声明'));
    }
    previous = at;
    bands.add(PluginVisionBand(at: at, severity: severity));
  }
  return bands;
}

num? _readNumOrNull(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value is num) {
    return value;
  }
  return null;
}

/// 本文件本地版本的未知字段提示；与 manifest.dart 的 _warnUnknownKeys 同风格，
/// 但校验器文件里没有公开版本，不能跨库调用私有函数。
void warnUnknownKeys(
  Map<String, Object?> map,
  Set<String> known,
  String path,
  List<PluginIssue> issues,
) {
  for (final key in map.keys) {
    if (!known.contains(key)) {
      issues.add(
        PluginIssue(
          childPath(path, key),
          '未知字段「$key」，将被忽略',
          severity: PluginIssueSeverity.warning,
        ),
      );
    }
  }
}

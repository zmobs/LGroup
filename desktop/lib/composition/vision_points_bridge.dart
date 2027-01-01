import 'dart:async';
import 'dart:io';

import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:lgroup_vision_core/lgroup_vision_core.dart';

import 'package:lgroup_app_kit/modules/dashboard/application/vision_service.dart';

/// 把插件 manifest 的 `vision.points` 注册进常驻千里眼服务。
///
/// 数据大盘（千里眼的 UI 层）展示所有已注册有效观测点；插件声明走本桥接，
/// 与组合根迁移的旧大盘数据源观测点并存。桌面主终端之外不执行采集。
class PluginVisionPointBridge {
  PluginVisionPointBridge._();

  /// 本桥接登记的观测点 id；清理时只作用于自己登记的条目，避免误删
  /// vision_catalog 从旧大盘数据源迁移的观测点（owner 同为插件 id）。
  static final Set<String> _registeredIds = <String>{};

  /// 由组合根在 [buildVisionService] 里调用：注册当前已安装插件的观测点，
  /// 并监听目录变化（安装/卸载后增删对应观测点）。
  static void install({
    required VisionService vision,
    required Directory dataDirectory,
    required bool allowExecution,
  }) {
    if (!allowExecution) {
      // 非桌面主终端不注册执行器；观测点只读结果集（云端同步实施后再补）。
      return;
    }
    final catalog = PluginCatalogService.instance;
    void sync() {
      syncEntries(
        vision: vision,
        entries: catalog.entries,
        dataDirectory: dataDirectory,
      );
    }

    sync();
    catalog.addListener(sync);
  }

  /// 按给定插件条目同步观测点注册表；测试与工具可直接驱动，不依赖单例。
  static void syncEntries({
    required VisionService vision,
    required List<PluginHostEntry> entries,
    required Directory dataDirectory,
  }) {
    final desired = <String, PluginVisionPoint>{};
    final owners = <String, PluginHostEntry>{};
    final dependencyPoints = <String>{};
    for (final entry in entries) {
      if (!entry.enabled ||
          entry.missingComponents.isNotEmpty ||
          entry.missingCapabilities.isNotEmpty) {
        continue;
      }
      dependencyPoints.addAll(entry.manifest.visionDependsOn);
      for (final declared in entry.manifest.visionPoints) {
        final id = _globalPointId(entry.manifest.id, declared.id);
        desired[id] = declared;
        owners[id] = entry;
      }
    }
    vision.setDependencyPoints(dependencyPoints);

    // 卸载/禁用后清理不再声明的观测点；只清理本桥接登记过的条目，避免误删
    // vision_catalog 从旧大盘数据源迁移的观测点（owner 同为插件 id）。
    for (final id in _registeredIds.toList()) {
      if (!desired.containsKey(id)) {
        vision.unregisterPoint(id);
        _registeredIds.remove(id);
      }
    }

    for (final entry in desired.entries) {
      final declared = entry.value;
      final hostEntry = owners[entry.key]!;
      final issues = declared.metrics.isEmpty
          ? const <String>['观测点至少需要一个指标']
          : const <String>[];
      if (issues.isNotEmpty) {
        AppLogger.instance.warn(
          'Vision',
          '插件 ${hostEntry.manifest.id} 的观测点 ${entry.key} 无指标，已跳过',
        );
        continue;
      }
      final existing = vision.pointFor(entry.key);
      final point = _toObservationPoint(hostEntry, entry.key, declared);
      final validation = point.validate();
      if (validation.isNotEmpty) {
        AppLogger.instance.warn(
          'Vision',
          '插件 ${hostEntry.manifest.id} 的观测点 ${entry.key} 不合法：'
              '${validation.join('；')}',
        );
        continue;
      }
      if (existing != null) {
        if (_sameDefinition(existing, point)) {
          continue;
        }
        vision.unregisterPoint(entry.key);
        _registeredIds.remove(entry.key);
      }
      final missingDeps = hostEntry.manifest.visionDependsOn
          .where((id) => vision.pointFor(id) == null)
          .toList(growable: false);
      if (missingDeps.isNotEmpty) {
        AppLogger.instance.warn(
          'Vision',
          '插件 ${hostEntry.manifest.id} 的依赖观测点尚未注册：${missingDeps.join('、')}',
        );
      }
      final executor = PluginVisionPointExecutor(
        pluginId: hostEntry.manifest.id,
        dispatcherFactory: () => pluginDispatcherForEntry(
          entry: hostEntry,
          dataDirectory: dataDirectory,
        ),
      );
      vision.registerPoint(point, executor, alwaysOn: false);
      vision.registerPointData(entry.key, () => executor.data);
      _registeredIds.add(entry.key);
    }
  }

  /// 观测点 id 全局唯一：`<插件 id>.<声明 id>`；声明里已带插件前缀时不重复加。
  static String _globalPointId(String pluginId, String declaredId) {
    if (declaredId.startsWith('$pluginId.')) {
      return declaredId;
    }
    return '$pluginId.$declaredId';
  }

  static bool _sameDefinition(ObservationPoint a, ObservationPoint b) {
    return a.toJson().toString() == b.toJson().toString();
  }

  static ObservationPoint _toObservationPoint(
    PluginHostEntry entry,
    String pointId,
    PluginVisionPoint declared,
  ) {
    final schedule = RecurrenceSchedule.fromJson(declared.schedule.toJson());
    if (schedule == null) {
      throw ArgumentError('插件 ${entry.manifest.id} 的观测点 $pointId 周期不合法');
    }
    final intervalSeconds = declared.schedule.intervalSeconds;
    final interval = intervalSeconds != null
        ? Duration(seconds: intervalSeconds)
        : null;
    final stalenessTtl = declared.stalenessTtlSeconds != null
        ? Duration(seconds: declared.stalenessTtlSeconds!)
        : _stalenessFor(interval);
    final cacheTtl = declared.cacheTtlSeconds != null
        ? Duration(seconds: declared.cacheTtlSeconds!)
        : stalenessTtl;
    final scheduleEditable = switch (declared.scheduleEditable) {
      'free' => const ScheduleEditable.free(),
      'range'
          when declared.minIntervalSeconds != null &&
              declared.maxIntervalSeconds != null &&
              declared.minIntervalSeconds! <= declared.maxIntervalSeconds! =>
        ScheduleEditable.range(
          minInterval: Duration(seconds: declared.minIntervalSeconds!),
          maxInterval: Duration(seconds: declared.maxIntervalSeconds!),
        ),
      _ => const ScheduleEditable.none(),
    };

    return ObservationPoint(
      id: pointId,
      title: declared.title,
      owner: entry.manifest.id,
      description: declared.description,
      iconToken: 'dashboard',
      mode: ObservationMode.pull,
      metrics: <MetricDescriptor>[
        for (final metric in declared.metrics)
          MetricDescriptor(
            id: metric.id,
            label: metric.label,
            kind: MetricKind.fromWire(metric.kind),
            role: MetricRole.fromWire(metric.role),
            unit: metric.unit,
            min: metric.min,
            max: metric.max,
            polarity: MetricPolarity.fromWire(metric.polarity),
            bands: <MetricBand>[
              for (final band in metric.bands)
                MetricBand(
                  at: band.at,
                  severity: Severity.fromWire(band.severity),
                ),
            ],
          ),
      ],
      schedule: schedule,
      scheduleEditable: scheduleEditable,
      action: declared.action,
      timeout: Duration(seconds: declared.timeoutSeconds ?? 30),
      stalenessTtl: stalenessTtl,
      stalePolicy: StalePolicy.warn,
      cost: ObservationCost.fromWire(declared.cost),
      exposure: ObservationExposure.local,
      execution: ObservationExecution.primary,
      resultScope: declared.resultScope == 'device'
          ? ObservationResultScope.device
          : ObservationResultScope.account,
      cache: CachePolicy(
        scope: declared.cacheScope == 'account'
            ? CacheScope.account
            : CacheScope.device,
        ttl: cacheTtl,
        sensitive: declared.cacheSensitive,
      ),
      primaryMetricId: declared.primaryMetricId,
      priority: declared.priority,
      builtin: false,
      removable: true,
      disableable: true,
    );
  }

  static Duration _stalenessFor(Duration? interval) {
    if (interval == null) {
      return const Duration(minutes: 15);
    }
    final triple = interval * 3;
    return triple < const Duration(minutes: 5)
        ? const Duration(minutes: 5)
        : triple;
  }
}

/// 插件观测点执行器：把采集动作转发给插件调度器，把结果集归一化成快照。
///
/// 采集器只报原始值（number / bool / enum / text）；严重度由宿主按指标
/// bands 统一计算，规则、格子与 CLI 共用同一口径。
final class PluginVisionPointExecutor implements ObservationExecutor {
  PluginVisionPointExecutor({
    required this.pluginId,
    required this.dispatcherFactory,
  });

  final String pluginId;
  final PluginActionDispatcher Function() dispatcherFactory;

  PluginActionDispatcher? _dispatcher;
  Map<String, Object?>? _data;

  /// 最近一次采集返回的结构化附加数据（`state.data`），供依赖方读取。
  Map<String, Object?> get data => _data ?? const <String, Object?>{};

  PluginActionDispatcher get _dispatch {
    return _dispatcher ??= dispatcherFactory();
  }

  @override
  Future<void> start(ObservationPoint point) async {
    _dispatcher ??= dispatcherFactory();
  }

  @override
  Future<void> stop(ObservationPoint point) async {
    // 观测点没有插件页可依附，QuickJS 引擎由本执行器独占：停止即释放，
    // 下次 start 会重新 dispatcherFactory() 建一个新的。
    disposeDispatcher();
  }

  /// 桥接持有的调度器若实现 [DisposablePluginActionDispatcher]，
  /// 观测点注销时显式释放，避免 QuickJS 实例泄漏。
  void disposeDispatcher() {
    final dispatcher = _dispatcher;
    _dispatcher = null;
    if (dispatcher is DisposablePluginActionDispatcher) {
      dispatcher.dispose();
    }
  }

  @override
  Future<ObservationSnapshot> fetch(ObservationPoint point) async {
    final action = point.action;
    if (action == null || action.isEmpty) {
      return _errorSnapshot(point, '观测点没有声明采集动作');
    }
    final startedAt = DateTime.now();
    try {
      final result = await _dispatch
          .dispatch(action, <String, Object?>{})
          .timeout(point.timeout);
      if (!result.ok) {
        return ObservationSnapshot(
          pointId: point.id,
          observedAt: startedAt,
          metrics: const <String, MetricSample>{},
          freshness: Freshness.error,
          error: result.message ?? result.code ?? '采集动作执行失败',
        );
      }
      final rawData = result.state['data'];
      if (rawData is Map) {
        _data = <String, Object?>{
          for (final entry in rawData.entries)
            if (entry.key is String) entry.key as String: entry.value,
        };
      }
      return _snapshotFromState(point, startedAt, result.state);
    } on TimeoutException {
      return _errorSnapshot(point, '采集动作超时（${point.timeout.inSeconds}s）');
    } catch (error) {
      return _errorSnapshot(point, '采集动作异常：$error');
    }
  }

  ObservationSnapshot _snapshotFromState(
    ObservationPoint point,
    DateTime observedAt,
    Map<String, Object?> state,
  ) {
    final samples = <String, MetricSample>{};
    final rawMetrics = state['metrics'];
    if (rawMetrics is Map) {
      for (final entry in rawMetrics.entries) {
        final sample = _sampleFor(point, '${entry.key}', entry.value);
        if (sample != null) {
          samples['${entry.key}'] = sample;
        }
      }
    } else if (rawMetrics is List) {
      for (final item in rawMetrics) {
        if (item is! Map) {
          continue;
        }
        final id = item['id'];
        if (id is! String || id.isEmpty) {
          continue;
        }
        final sample = _sampleFor(point, id, item['value']);
        if (sample != null) {
          samples[id] = sample;
        }
      }
    }
    if (samples.isEmpty) {
      // 兜底约定：state 直接以指标局部 id 为键返回数值。
      for (final metric in point.metrics) {
        final value = state[metric.id];
        final sample = _sampleFor(point, metric.id, value);
        if (sample != null) {
          samples[metric.id] = sample;
        }
      }
    }
    if (samples.isEmpty) {
      return _errorSnapshot(point, '采集结果里没有可识别的指标值');
    }
    return ObservationSnapshot(
      pointId: point.id,
      observedAt: observedAt,
      metrics: Map<String, MetricSample>.unmodifiable(samples),
      freshness: Freshness.fresh,
    );
  }

  MetricSample? _sampleFor(
    ObservationPoint point,
    String metricId,
    Object? value,
  ) {
    if (value == null) {
      return null;
    }
    if (value is num) {
      return MetricSample(number: value);
    }
    if (value is bool) {
      return MetricSample(boolean: value);
    }
    if (value is String) {
      final descriptor = point.metric(metricId);
      final isEnum =
          descriptor != null && descriptor.kind == MetricKind.enumeration;
      return isEnum
          ? MetricSample(enumValue: value)
          : MetricSample(text: value);
    }
    return null;
  }

  ObservationSnapshot _errorSnapshot(ObservationPoint point, String message) {
    AppLogger.instance.warn('Vision', '插件 $pluginId 观测点 ${point.id}：$message');
    return ObservationSnapshot(
      pointId: point.id,
      observedAt: DateTime.now(),
      metrics: const <String, MetricSample>{},
      freshness: Freshness.error,
      error: message,
    );
  }
}

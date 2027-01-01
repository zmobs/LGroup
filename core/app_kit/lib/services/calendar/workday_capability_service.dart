import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import '../../core/app_logger.dart';
import '../plugins/plugin_catalog_service.dart';
import 'workday_calendar_service.dart';

/// 工作日能力（`calendar.workday`）的宿主注册表与快照缓存。
///
/// 业务规则由插件作为能力提供者实现（`manifest.provides`）；宿主只负责发现
/// 提供者、调用、校验快照、缓存并对外提供同步查询，避免逐日进 QuickJS。
final class WorkdayCapabilityService extends ChangeNotifier {
  WorkdayCapabilityService._();

  static final WorkdayCapabilityService instance = WorkdayCapabilityService._();

  static const String capabilityActionId = 'calendar.workday';
  static const String defaultCalendarId = 'cn-workday';

  final PluginCapabilityProviderRegistry _registry =
      PluginCapabilityProviderRegistry(
        entries: () => PluginCatalogService.instance.entries,
      );

  final Map<String, WorkdayCalendarSnapshot> _snapshots =
      <String, WorkdayCalendarSnapshot>{};
  final Map<String, PluginCapabilityProvider> _providers =
      <String, PluginCapabilityProvider>{};
  final Set<String> _refreshing = <String>{};

  bool isRefreshing(String calendarId) => _refreshing.contains(calendarId);

  /// 已缓存快照的日历 id。
  List<String> get calendarIds => _snapshots.keys.toList(growable: false);

  WorkdayCalendarSnapshot? snapshotFor(String calendarId) =>
      _snapshots[calendarId];

  /// 同步查询用的日历适配器；插件未提供时 `cn-workday` 回落到宿主内置数据。
  WorkdayCalendar? calendarFor(String calendarId) {
    final snapshot = _snapshots[calendarId];
    if (snapshot != null) {
      return _SnapshotWorkdayCalendar(snapshot);
    }
    if (calendarId == defaultCalendarId) {
      return WorkdayCalendarService.instance.data;
    }
    return null;
  }

  /// 发现并缓存提供指定日历的能力提供者。
  Future<PluginCapabilityProvider?> providerFor(String calendarId) async {
    final cached = _providers[calendarId];
    final available = _registry.providersFor(capabilityActionId);
    if (cached != null &&
        available.any(
          (p) =>
              p.pluginId == cached.pluginId && identical(p.entry, cached.entry),
        )) {
      return cached;
    }
    for (final provider in available) {
      final described = await _describe(provider);
      if (described.any((item) => item['calendarId'] == calendarId)) {
        _providers[calendarId] = provider;
        return provider;
      }
    }
    _providers.remove(calendarId);
    return null;
  }

  /// 当前可用（或可发现）的日历列表，供 `describe` 与调试使用。
  Future<List<Map<String, String>>> describeAll() async {
    final result = <Map<String, String>>[];
    final seen = <String>{};
    for (final provider in _registry.providersFor(capabilityActionId)) {
      for (final item in await _describe(provider)) {
        final calendarId = item['calendarId'];
        if (calendarId == null || calendarId.isEmpty) {
          continue;
        }
        if (seen.add(calendarId)) {
          result.add(item);
        }
      }
    }
    if (!seen.contains(defaultCalendarId)) {
      result.add(<String, String>{
        'calendarId': defaultCalendarId,
        'title': '中国大陆-法定工作日',
        'timezone': 'Asia/Shanghai',
        'source': 'builtin',
      });
    }
    return result;
  }

  Future<List<Map<String, String>>> _describe(
    PluginCapabilityProvider provider,
  ) async {
    try {
      final result = await _registry.invoke(
        provider,
        capabilityActionId,
        const <String, Object?>{'op': 'describe'},
        dataDirectory: PluginCatalogService.instance.dataDirectory ?? _tempDir,
      );
      if (!result.ok) {
        return const <Map<String, String>>[];
      }
      final raw = result.state['calendars'];
      if (raw is! List) {
        return const <Map<String, String>>[];
      }
      final items = <Map<String, String>>[];
      for (final entry in raw) {
        if (entry is! Map) {
          continue;
        }
        final calendarId = entry['calendarId'];
        if (calendarId is! String || calendarId.trim().isEmpty) {
          continue;
        }
        final title = entry['title'];
        final timezone = entry['timezone'];
        items.add(<String, String>{
          'calendarId': calendarId,
          'title': title is String ? title : calendarId,
          'timezone': timezone is String ? timezone : 'Asia/Shanghai',
          'source': 'plugin:${provider.pluginId}',
        });
      }
      return items;
    } catch (error) {
      AppLogger.instance.warn(
        'WorkdayCapability',
        '描述提供者 ${provider.pluginId} 失败：$error',
      );
      return const <Map<String, String>>[];
    }
  }

  /// 从插件提供者拉取并校验快照；失败保留旧快照并返回 null。
  Future<WorkdayCalendarSnapshot?> refresh(
    String calendarId, {
    bool force = false,
  }) async {
    if (!force && _snapshots.containsKey(calendarId)) {
      return _snapshots[calendarId];
    }
    if (!_refreshing.add(calendarId)) {
      return _snapshots[calendarId];
    }
    final provider = await providerFor(calendarId);
    if (provider == null) {
      _refreshing.remove(calendarId);
      if (_snapshots.remove(calendarId) != null) {
        notifyListeners();
      }
      return null;
    }
    try {
      final result = await _registry.invoke(
        provider,
        capabilityActionId,
        <String, Object?>{'op': 'snapshot', 'calendarId': calendarId},
        dataDirectory: PluginCatalogService.instance.dataDirectory ?? _tempDir,
      );
      if (!result.ok) {
        AppLogger.instance.warn(
          'WorkdayCapability',
          '提供者 ${provider.pluginId} 采集 $calendarId 失败：${result.message ?? result.code}',
        );
        return _snapshots[calendarId];
      }
      final snapshot = WorkdayCalendarSnapshot.fromJson(
        result.state,
        expectedCalendarId: calendarId,
      );
      if (snapshot == null) {
        AppLogger.instance.warn(
          'WorkdayCapability',
          '提供者 ${provider.pluginId} 返回的 $calendarId 快照字段不合法',
        );
        return _snapshots[calendarId];
      }
      final issues = snapshot.validateCoverage();
      if (issues.isNotEmpty) {
        AppLogger.instance.warn(
          'WorkdayCapability',
          '提供者 ${provider.pluginId} 返回的 $calendarId 快照不完整：${issues.join('；')}',
        );
        return _snapshots[calendarId];
      }
      _snapshots[calendarId] = snapshot;
      notifyListeners();
      return snapshot;
    } catch (error) {
      AppLogger.instance.warn(
        'WorkdayCapability',
        '调用提供者 ${provider.pluginId} 失败：$error',
      );
      return _snapshots[calendarId];
    } finally {
      _refreshing.remove(calendarId);
    }
  }

  /// 供 `calendar.workday` 的 snapshot 操作使用：返回快照 JSON。
  Future<Map<String, Object?>?> snapshotPayload(
    String calendarId, {
    bool refresh = false,
  }) async {
    final snapshot = refresh
        ? await this.refresh(calendarId, force: true)
        : (_snapshots[calendarId] ?? await this.refresh(calendarId));
    return snapshot?.toJson();
  }

  /// 按区间返回日期分类；插件不可用时 `cn-workday` 回落到宿主内置判定。
  Future<Map<String, String>?> classifyRange({
    required String calendarId,
    required String from,
    required String to,
    bool refresh = false,
  }) async {
    final snapshot = refresh
        ? await this.refresh(calendarId, force: true)
        : (_snapshots[calendarId] ?? await this.refresh(calendarId));
    if (snapshot != null) {
      return snapshot.classifyRange(from, to);
    }
    if (calendarId != defaultCalendarId) {
      return null;
    }
    return _classifyWithBuiltin(from, to);
  }

  Map<String, String>? _classifyWithBuiltin(String from, String to) {
    final start = DateTime.tryParse(from);
    final end = DateTime.tryParse(to);
    if (start == null || end == null || start.isAfter(end)) {
      return null;
    }
    final data = WorkdayCalendarService.instance.data;
    final result = <String, String>{};
    var cursor = DateTime.utc(start.year, start.month, start.day);
    final limit = DateTime.utc(end.year, end.month, end.day);
    var guard = 0;
    while (!cursor.isAfter(limit) && guard < 4000) {
      guard += 1;
      final key =
          '${cursor.year.toString().padLeft(4, '0')}-${cursor.month.toString().padLeft(2, '0')}-${cursor.day.toString().padLeft(2, '0')}';
      if (data.holidays.contains(key)) {
        result[key] = kWorkdayDayHoliday;
      } else if (data.isWorkdayDate(cursor.year, cursor.month, cursor.day)) {
        result[key] = kWorkdayDayWorkday;
      } else {
        result[key] = kWorkdayDayRest;
      }
      cursor = cursor.add(const Duration(days: 1));
    }
    return result;
  }

  @override
  void dispose() {
    _registry.dispose();
    super.dispose();
  }
}

final class _SnapshotWorkdayCalendar implements WorkdayCalendar {
  _SnapshotWorkdayCalendar(this.snapshot);

  final WorkdayCalendarSnapshot snapshot;

  @override
  String get id => snapshot.calendarId;

  @override
  String get version => snapshot.version;

  @override
  bool coversDate(int year, int month, int day) =>
      snapshot.coversDate(year, month, day);

  @override
  bool isWorkdayDate(int year, int month, int day) =>
      snapshot.isWorkdayDate(year, month, day);
}

final _tempDir = Directory.systemTemp;

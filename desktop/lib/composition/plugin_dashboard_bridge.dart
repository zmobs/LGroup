import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart' show IconData, Icons;

import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/dashboard_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_panel.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_card_registry.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_card_ui.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_catalog_service.dart';

import 'dashboard_catalog.dart';
import 'dashboard_contributions.dart';
import 'builtin_dashboard_cards.dart';

/// 把「已安装插件声明的面板」装配进数据大盘。
///
/// 插件安装/卸载后 [PluginCatalogService] 会通知这里：重新读 manifest 里的
/// `dashboard.panels`、按包内 `card.json` / `ui.json` 注册 DSL 卡片与配置界面，
/// 再把完整目录交给 [DashboardService.applyCatalog]。数据大盘本身不读插件包，
/// 也不反向依赖插件服务。
class PluginDashboardBridge {
  PluginDashboardBridge._();

  /// 已经由插件动态注册的卡片 id；卸载后用来清理旧绑定。
  static final Set<String> _ownedPanelIds = <String>{};

  static bool _installed = false;
  static bool _applying = false;
  static bool _pending = false;

  /// 由组合根在 `runApp` 之前调用一次。
  static Future<void> install({required Directory dataDirectory}) async {
    final catalog = PluginCatalogService.instance;
    await catalog.load(dataDirectory: dataDirectory);
    await _rebuild(catalog, dataDirectory);
    if (_installed) {
      return;
    }
    _installed = true;
    catalog.addListener(() {
      unawaited(_rebuild(catalog, dataDirectory));
    });
  }

  /// 目录变化时重建面板；重入时只标记待执行，避免安装/卸载风暴里叠加装配。
  static Future<void> _rebuild(
    PluginCatalogService catalog,
    Directory dataDirectory,
  ) async {
    if (_applying) {
      _pending = true;
      return;
    }
    _applying = true;
    try {
      do {
        _pending = false;
        try {
          await _apply(catalog, dataDirectory);
        } catch (error, stackTrace) {
          // 插件面板装配失败不能拖垮启动或后续安装：只记日志，保留已有目录。
          AppLogger.instance.error(
            'Dashboard',
            '装配插件面板失败',
            error: error,
            stackTrace: stackTrace,
          );
        }
      } while (_pending);
    } finally {
      _applying = false;
    }
  }

  /// 卡片动作调度器装配：与工具页 / 千里眼走同一份默认出口（网络、通知），
  /// 卡片 tick 里才能直接用 `plugin.network.*` / `plugin.notify`。
  /// [wrap] 用于旧版卡片的宿主动作包装，新版插件卡片不传。
  static PluginActionDispatcher dispatcherForEntry(
    PluginHostEntry entry,
    Directory dataDirectory, [
    PluginActionDispatcher Function(PluginActionDispatcher delegate)? wrap,
  ]) {
    final delegate = pluginDispatcherForEntry(
      entry: entry,
      dataDirectory: dataDirectory,
    );
    return wrap == null ? delegate : wrap(delegate);
  }

  static Future<void> _apply(
    PluginCatalogService catalog,
    Directory dataDirectory,
  ) async {
    final panels = <DashboardPanel>[...DashboardCatalog.panels];
    final seen = <String>{for (final panel in panels) panel.id};
    final dynamicIds = <String>{};
    for (final entry in catalog.entries) {
      if (!entry.enabled ||
          entry.missingComponents.isNotEmpty ||
          entry.missingCapabilities.isNotEmpty) {
        continue;
      }
      final declaredPanels = entry.dashboardPanels.isNotEmpty
          ? entry.dashboardPanels
          : PluginDashboardContributions.legacyPanelsByContributionId[entry
                    .manifest
                    .dashboardContributionId] ??
                const <PluginDashboardPanel>[];
      if (declaredPanels.isEmpty) {
        continue;
      }
      for (final declared in declaredPanels) {
        if (!seen.add(declared.id)) {
          AppLogger.instance.warn(
            'Dashboard',
            '插件 ${entry.manifest.id} 声明的面板 ${declared.id} 与现有面板重名，已跳过',
          );
          continue;
        }
        dynamicIds.add(declared.id);
        var card = declared.cardPath == null
            ? null
            : await _loadDocument(entry, declared.cardPath!, declared.id, '卡片');
        var usedFallback = false;
        if (card == null && declared.cardPath == null) {
          card = builtinFallbackCard(declared.id);
          usedFallback = card != null;
        }
        final settings = declared.settingsPath == null
            ? null
            : await _loadDocument(
                entry,
                declared.settingsPath!,
                declared.id,
                '配置界面',
              );
        if (card != null || settings != null) {
          final wrapper = usedFallback
              ? builtinFallbackDispatcherWrapper(declared.id)
              : null;
          final tick =
              declared.tick ??
              (usedFallback ? builtinFallbackTick(declared.id) : null);
          DashboardCardRegistry.registerDslForOwner(
            entry.manifest.id,
            declared.id,
            DashboardCardUiBinding(
              pluginId: entry.manifest.id,
              card: card,
              settings: settings,
              // 每块卡片各建一个 QuickJS 引擎，跟卡片生命周期一起释放。
              dispatcherFactory: () =>
                  dispatcherForEntry(entry, dataDirectory, wrapper),
              imageResolver: entry.assets.imageProvider,
              tick: tick,
            ),
          );
        }
        panels.add(_toPanel(entry, declared));
      }
    }

    for (final id in _ownedPanelIds) {
      if (!dynamicIds.contains(id)) {
        DashboardCardRegistry.unregisterDsl(id);
      }
    }
    _ownedPanelIds
      ..clear()
      ..addAll(dynamicIds);

    await DashboardService.instance.applyCatalog(
      panels: panels,
      dataSources: DashboardCatalog.dataSources,
    );
  }

  static DashboardPanel _toPanel(
    PluginHostEntry entry,
    PluginDashboardPanel declared,
  ) {
    final metricIds = <String>[];
    for (final metricId in declared.metricIds) {
      if (metricId.startsWith('${declared.id}.')) {
        metricIds.add(metricId);
        continue;
      }
      AppLogger.instance.warn(
        'Dashboard',
        '插件 ${entry.manifest.id} 的面板 ${declared.id} 声明了不属于自己的指标 '
            '$metricId，已忽略',
      );
    }
    return DashboardPanel(
      id: declared.id,
      title: declared.title,
      description: declared.description,
      icon: _iconFor(declared.icon),
      group: declared.group.isEmpty ? entry.manifest.name : declared.group,
      ownerId: entry.manifest.id,
      priority: declared.priority,
      display: _displayFor(declared.display),
      metricIds: metricIds,
      dataSourceId: _dataSourceFor(entry, declared),
      isReady: DashboardCatalog.pluginReadiness[entry.manifest.id],
    );
  }

  /// 面板声明的数据源必须由宿主注册过，或是插件自己声明的观测点
  /// （`<插件 id>.*`）；未知 id 退化为纯展示面板。
  static String? _dataSourceFor(
    PluginHostEntry entry,
    PluginDashboardPanel declared,
  ) {
    final dataSource = declared.dataSource;
    if (dataSource == null) {
      return null;
    }
    if (DashboardCatalog.dataSources.containsKey(dataSource)) {
      return dataSource;
    }
    if (dataSource.startsWith('${entry.manifest.id}.')) {
      return dataSource;
    }
    AppLogger.instance.warn(
      'Dashboard',
      '插件 ${entry.manifest.id} 的面板 ${declared.id} 引用了未注册的数据源 '
          '$dataSource，已按纯展示面板处理',
    );
    return null;
  }

  /// 插件只写 token（`schedule` / `memory`…），这里映射到宿主图标。
  static IconData _iconFor(String token) {
    return switch (token) {
      'schedule' || 'time' => Icons.schedule_rounded,
      'memory' => Icons.memory_outlined,
      'music' || 'music_note' => Icons.music_note_rounded,
      'quote' => Icons.format_quote_outlined,
      'timer' => Icons.timer_outlined,
      'calendar' => Icons.date_range_outlined,
      'calendar_month' => Icons.calendar_month_outlined,
      'speed' => Icons.speed_rounded,
      'storage' => Icons.storage_rounded,
      'cloud' => Icons.cloud_outlined,
      'network' => Icons.wifi_rounded,
      'warning' => Icons.warning_amber_rounded,
      'bookmark' => Icons.bookmark_outline_rounded,
      'chart' => Icons.insights_rounded,
      _ => Icons.dashboard_outlined,
    };
  }

  static DashboardDisplayKind _displayFor(PluginDashboardDisplay display) {
    return switch (display) {
      PluginDashboardDisplay.number => DashboardDisplayKind.number,
      PluginDashboardDisplay.progress => DashboardDisplayKind.progress,
      PluginDashboardDisplay.status => DashboardDisplayKind.status,
      // DSL 卡片由 DashboardCardRegistry 优先接管，这里只决定兜底形态。
      PluginDashboardDisplay.dsl ||
      PluginDashboardDisplay.text => DashboardDisplayKind.text,
    };
  }

  static Future<PluginUiDocument?> _loadDocument(
    PluginHostEntry entry,
    String path,
    String panelId,
    String kind,
  ) async {
    try {
      final raw = await entry.assets.readText(path);
      if (raw == null) {
        AppLogger.instance.warn(
          'Dashboard',
          '面板 $panelId 的$kind 文件 $path 不存在（插件 ${entry.manifest.id}）',
        );
        return null;
      }
      final allowed = <String>{
        ...entry.manifest.uses,
        ...entry.manifest.scriptActions,
        if (kind == '卡片') ...kDashboardHostActions,
      };
      final result = parsePluginUiDocument(
        jsonDecode(raw),
        allowedActions: allowed,
      );
      final document = result.value;
      if (document == null) {
        AppLogger.instance.error(
          'Dashboard',
          '面板 $panelId 的$kind 校验失败：${result.issues.join('; ')}',
        );
        return null;
      }
      return document;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Dashboard',
        '面板 $panelId 的$kind 加载失败',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }
}

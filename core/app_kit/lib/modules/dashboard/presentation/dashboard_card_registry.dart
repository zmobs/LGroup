import 'dart:async';

import 'package:flutter/material.dart';

import '../application/dashboard_service.dart';
import '../domain/dashboard_panel.dart';
import 'cards/dashboard_metric_card.dart';
import 'dashboard_card_ui.dart';

/// 面板 id → 卡片绑定。
///
/// 面板定义（`DashboardPanel`）在 domain 层，不含 Widget；组合根把插件与
/// 内置面板的 `ui.json` 卡注册到这里，展示层按 id 取卡片，避免数据契约和
/// Flutter 展示绑死。这里只接受声明式卡片，不再提供任意 Widget 构建器。
class DashboardCardRegistry {
  DashboardCardRegistry._();

  /// 由 ui.json 提供的卡片；所有自定义面板卡片都走这一条。
  static final Map<String, DashboardCardUiBinding> _dsl = {};

  /// 面板 id → 注册方（插件 id）；用于按来源整体卸载，避免插件之间互相清理。
  static final Map<String, String> _owners = {};

  static void registerDsl(String panelId, DashboardCardUiBinding binding) {
    _owners.remove(panelId);
    _dsl[panelId] = binding;
  }

  /// 以插件/目录为 owner 注册卡片：卸载该 owner 时只清理它自己的面板。
  static void registerDslForOwner(
    String ownerId,
    String panelId,
    DashboardCardUiBinding binding,
  ) {
    _owners[panelId] = ownerId;
    _dsl[panelId] = binding;
  }

  /// 插件卸载/停用后移除对应卡片绑定，避免继续引用已删除的包资源。
  static void unregisterDsl(String panelId) {
    _owners.remove(panelId);
    _dsl.remove(panelId);
  }

  /// 只卸载某个 owner 注册的卡片，不影响其他插件的面板。
  static void unregisterOwner(String ownerId) {
    final owned = _owners.entries
        .where((entry) => entry.value == ownerId)
        .map((entry) => entry.key)
        .toList();
    for (final panelId in owned) {
      _owners.remove(panelId);
      _dsl.remove(panelId);
    }
  }

  /// 面板当前注册方；原始内置注册返回 null。
  static String? ownerOf(String panelId) => _owners[panelId];

  /// 当前注册了 DSL 卡片的面板 id（组合层重建目录时用来清理旧绑定）。
  static Set<String> get dslPanelIds => _dsl.keys.toSet();

  static DashboardCardUiBinding? dslFor(String panelId) => _dsl[panelId];

  /// 该面板是否有可展示的配置界面（对应 Android widget 的 configure activity）。
  static bool hasSettings(String panelId) => _dsl[panelId]?.settings != null;

  /// 是否有可渲染的卡片；只提供配置界面的 DSL 绑定不算。
  static bool has(String panelId) => _dsl[panelId]?.card != null;

  /// 统一入口：ui.json 卡片优先，其余走通用指标卡片（四选一模板）。
  static Widget buildPanel(
    BuildContext context, {
    required DashboardPanel panel,
    required DashboardService service,
    bool compact = false,
  }) {
    final dsl = _dsl[panel.id];
    if (dsl?.card != null) {
      return DashboardCardUiHost(
        binding: dsl!,
        service: service,
        panel: panel,
        compact: compact,
        onOpenSettings: dsl.settings == null
            ? null
            : () => unawaited(
                showDashboardCardSettingsDialog(
                  context,
                  binding: dsl,
                  service: service,
                  panel: panel,
                ).then((_) {
                  service.notifyUiChanged();
                  final sourceId = panel.dataSourceId;
                  if (sourceId != null) {
                    unawaited(service.refreshDataSource(sourceId));
                  }
                }),
              ),
      );
    }
    return DashboardMetricCard(
      service: service,
      panel: panel,
      compact: compact,
    );
  }

  /// 卡片外层的鼠标悬停提示：标题 + 描述。
  ///
  /// 顶部实时面板只有 116px，卡片正文可能被截断；悬停时用 Tooltip 补全
  /// 面板标题与说明，桌面端（Windows / macOS / Linux）鼠标移入即触发。
  static Widget wrapWithTooltip({
    required DashboardPanel panel,
    required Widget child,
  }) {
    final description = panel.description.trim();
    final message = description.isEmpty
        ? panel.title
        : '${panel.title}\n$description';
    return Tooltip(
      message: message,
      waitDuration: const Duration(milliseconds: 350),
      child: child,
    );
  }
}

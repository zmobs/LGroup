import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/design_tokens.dart';
import '../../../../widgets/empty_state.dart';
import '../../../../widgets/page_header.dart';
import '../../../../widgets/pane_viewport.dart';
import '../application/dashboard_service.dart';
import '../domain/dashboard_card_size.dart';
import '../domain/dashboard_panel.dart';
import 'dashboard_card_registry.dart';
import 'dashboard_card_ui.dart';
import 'vision_point_grid.dart';

/// 数据大盘页：只负责数据面板的整理与展示。
///
/// 页面固定展示全部可用面板，按 priority 排序；不再做页面级勾选。顶部
/// 实时面板由「选择顶部面板」独立挑出最多 [DashboardService.maxWidgets]
/// 个。提醒相关能力已拆到「提醒中心」，本页不再持有提醒入口。
class DashboardPage extends StatefulWidget {
  const DashboardPage({
    super.key,
    required this.service,
    required this.isActive,
    required this.onOpenManager,
    this.focusPanelId,
    this.onFocusConsumed,
  });

  final DashboardService service;

  /// 由主壳按当前分区传入；只有大盘页激活时才参与刷新计时。
  final bool isActive;

  final VoidCallback onOpenManager;

  /// 从顶部面板跳过来时要定位并高亮的面板 id。
  final String? focusPanelId;

  /// 定位动作完成后通知主壳清理状态，便于再次点击同一块面板。
  final VoidCallback? onFocusConsumed;

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  final ScrollController _scrollController = ScrollController();
  final Map<String, GlobalKey> _cardKeys = <String, GlobalKey>{};
  bool _showAll = false;

  @override
  void initState() {
    super.initState();
    if (widget.isActive) {
      widget.service.attach();
    }
    if (widget.focusPanelId != null) {
      _showAll = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _focusPanel());
    }
  }

  @override
  void didUpdateWidget(DashboardPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, widget.service)) {
      if (oldWidget.isActive) {
        oldWidget.service.detach();
      }
      if (widget.isActive) {
        widget.service.attach();
      }
      return;
    }
    if (oldWidget.isActive != widget.isActive) {
      if (widget.isActive) {
        widget.service.attach();
      } else {
        widget.service.detach();
      }
    }
    if (oldWidget.focusPanelId != widget.focusPanelId &&
        widget.focusPanelId != null) {
      setState(() => _showAll = true);
      WidgetsBinding.instance.addPostFrameCallback((_) => _focusPanel());
    }
  }

  void _focusPanel() {
    final id = widget.focusPanelId;
    if (id == null || !mounted) {
      return;
    }
    final context = _cardKeys[id]?.currentContext;
    if (context == null) {
      return;
    }
    Scrollable.ensureVisible(
      context,
      duration: const Duration(milliseconds: 250),
      alignment: 0.2,
    );
    widget.onFocusConsumed?.call();
  }

  @override
  void dispose() {
    if (widget.isActive) {
      widget.service.detach();
    }
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.service,
      builder: (context, _) {
        final panels = widget.service.pagePanels;
        final metrics = PaneViewport.metricsOf(context);
        final compact = metrics.isCompact;
        final horizontal = metrics.pageHorizontalInset;
        return Padding(
          padding: EdgeInsets.fromLTRB(
            horizontal,
            compact ? AppSpacing.lg : AppSpacing.xl,
            horizontal,
            compact ? AppSpacing.md : AppSpacing.page,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageHeader(
                title: '千里眼',
                subtitle: compact
                    ? '全部面板与观测点集中展示；窄栏自动切换为单列。'
                    : '把值得关注的信息集中到这里：全部面板固定展示，'
                          '默认优先展示前 ${DashboardService.maxDashboardWidgets} 个；'
                          '顶部实时面板独立选择最多 ${DashboardService.maxWidgets} 个。',
                trailing: compact
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: '管理面板',
                            onPressed: widget.onOpenManager,
                            icon: const Icon(Icons.tune_rounded),
                          ),
                          _RefreshButton(
                            service: widget.service,
                            compact: true,
                          ),
                        ],
                      )
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          OutlinedButton.icon(
                            onPressed: widget.onOpenManager,
                            icon: const Icon(Icons.tune_rounded, size: 18),
                            label: const Text('管理面板'),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          _RefreshButton(service: widget.service),
                        ],
                      ),
              ),
              const SizedBox(height: AppSpacing.md),
              _DashboardMeta(service: widget.service, count: panels.length),
              const SizedBox(height: AppSpacing.lg),
              Expanded(
                child: SingleChildScrollView(
                  controller: _scrollController,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildVisionPoints(context),
                      _buildOverview(context, _panelsWithoutVisionSource()),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildVisionPoints(BuildContext context) {
    final vision = widget.service.vision;
    if (vision == null || vision.points.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '观测点',
          style: TextStyle(
            fontSize: AppTextSizes.title,
            fontWeight: FontWeight.w700,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '已注册观测点由千里眼统一采集，格子展示名称与任务来源；'
          '点击格子查看全部指标。',
          style: TextStyle(
            fontSize: AppTextSizes.caption,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        VisionPointGrid(vision: vision),
        const SizedBox(height: AppSpacing.lg),
        Text(
          '插件卡片',
          style: TextStyle(
            fontSize: AppTextSizes.title,
            fontWeight: FontWeight.w700,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
      ],
    );
  }

  /// 已经有观测点承接的数据源，不再重复渲染旧面板卡片；注册了 DSL 卡片
  /// 的插件面板保留兼容展示。
  List<DashboardPanel> _panelsWithoutVisionSource() {
    final vision = widget.service.vision;
    if (vision == null) {
      return widget.service.pagePanels;
    }
    final pointIds = {for (final point in vision.points) point.id};
    return [
      for (final panel in widget.service.pagePanels)
        if (panel.dataSourceId == null ||
            DashboardCardRegistry.has(panel.id) ||
            !pointIds.contains(panel.dataSourceId))
          panel,
    ];
  }

  Widget _buildOverview(BuildContext context, List<DashboardPanel> panels) {
    if (panels.isEmpty) {
      return const EmptyState(
        icon: Icons.space_dashboard_outlined,
        title: '千里眼还没有可用面板',
        message: '插件或内置能力注册面板后会出现在这里。',
      );
    }
    final hasMore = panels.length > DashboardService.maxDashboardWidgets;
    final visible = _showAll
        ? panels
        : panels.take(DashboardService.maxDashboardWidgets).toList();
    final metrics = PaneViewport.metricsOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            // 与顶部实时面板共用统一最小槽宽 240：窄栏固定单列，其余按
            // 240 基准求最大可容纳列数（上限 4）。
            final maxColumns = metrics.isCompact ? 1 : 4;
            final gap = metrics.isCompact ? 8.0 : 10.0;
            final targetWidth = DashboardCardSizeContract.minWidth;
            var columns = ((constraints.maxWidth + gap) / (targetWidth + gap))
                .floor();
            if (columns < 1) {
              columns = 1;
            }
            if (columns > maxColumns) {
              columns = maxColumns;
            }
            final cardWidth =
                (constraints.maxWidth - gap * (columns - 1)) / columns;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final panel in visible)
                  SizedBox(
                    width: cardWidth,
                    height: dashboardCardHeight(
                      context,
                      base: DashboardCardSizeContract.minHeight,
                    ),
                    child: _DashboardCard(
                      key: _cardKeys.putIfAbsent(
                        panel.id,
                        () => GlobalKey(debugLabel: 'dashboard-${panel.id}'),
                      ),
                      panel: panel,
                      service: widget.service,
                      focused: panel.id == widget.focusPanelId,
                    ),
                  ),
              ],
            );
          },
        ),
        if (hasMore)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Center(
              child: TextButton.icon(
                onPressed: () => setState(() => _showAll = !_showAll),
                icon: Icon(
                  _showAll
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: 16,
                ),
                label: Text(
                  _showAll
                      ? '收起，只看前 ${DashboardService.maxDashboardWidgets} 块'
                      : '显示全部 ${panels.length} 块面板',
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _DashboardMeta extends StatelessWidget {
  const _DashboardMeta({required this.service, required this.count});

  final DashboardService service;
  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final last = service.lastRefresh;
    final next = service.nextRefreshAt;
    final refreshed = last == null ? '尚未刷新' : '最近刷新 ${_clockText(last)}';
    final auto = service.autoRefresh
        ? (next == null
              ? '每 ${service.refreshMinutes} 分钟自动刷新'
              : '每 ${service.refreshMinutes} 分钟自动刷新 · 下次 ${_clockText(next)}')
        : '自动刷新已关闭';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.dashboard_outlined, size: 16, color: scheme.primary),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            '全部 $count 块 · 顶部 ${service.homePanelIds.length}/'
            '${DashboardService.maxWidgets} · $refreshed · $auto',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  static String _clockText(DateTime time) {
    return '${time.hour.toString().padLeft(2, '0')}:'
        '${time.minute.toString().padLeft(2, '0')}';
  }
}

class _RefreshButton extends StatelessWidget {
  const _RefreshButton({required this.service, this.compact = false});

  final DashboardService service;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final refreshing = service.refreshing;
        final icon = refreshing
            ? const SizedBox(
                width: 15,
                height: 15,
                child: CircularProgressIndicator(strokeWidth: 1.8),
              )
            : const Icon(Icons.refresh_rounded, size: 18);
        if (compact) {
          return IconButton(
            tooltip: refreshing ? '刷新中' : '立即刷新',
            onPressed: refreshing
                ? null
                : () => unawaited(service.refreshNow()),
            icon: icon,
          );
        }
        return OutlinedButton.icon(
          onPressed: refreshing ? null : () => unawaited(service.refreshNow()),
          icon: icon,
          label: Text(refreshing ? '刷新中' : '立即刷新'),
        );
      },
    );
  }
}

class _DashboardCard extends StatelessWidget {
  const _DashboardCard({
    super.key,
    required this.panel,
    required this.service,
    this.focused = false,
  });

  final DashboardPanel panel;
  final DashboardService service;
  final bool focused;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DashboardCardRegistry.wrapWithTooltip(
      panel: panel,
      child: Material(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: focused
                  ? scheme.primary
                  : scheme.outlineVariant.withValues(alpha: 0.5),
              width: focused ? 2 : 1,
            ),
          ),
          child: DashboardCardRegistry.buildPanel(
            context,
            panel: panel,
            service: service,
          ),
        ),
      ),
    );
  }
}

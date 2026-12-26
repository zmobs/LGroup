import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/design_tokens.dart';
import '../domain/dashboard_panel.dart';
import 'dashboard_card_registry.dart';
import 'dashboard_card_ui.dart';
import 'dashboard_manager_dialog.dart';
import '../application/dashboard_service.dart';

/// 快捷入口上方的主界面实时信息面板。
///
/// 展示用户在「数据大盘」里独立选择的顶部面板，最多
/// [DashboardService.maxWidgets] 个；不足时保留空位，不自动补位。全部
/// 面板在「数据大盘」分区固定展示，选择入口由该页提供。
class DashboardHomePanel extends StatefulWidget {
  const DashboardHomePanel({
    super.key,
    required this.service,
    this.onOpenPanel,
  });

  final DashboardService service;

  /// 点击顶部卡片时回到数据大盘并定位到该面板。
  final ValueChanged<String>? onOpenPanel;

  @override
  State<DashboardHomePanel> createState() => _DashboardHomePanelState();
}

class _DashboardHomePanelState extends State<DashboardHomePanel> {
  DashboardService get _service => widget.service;

  @override
  void initState() {
    super.initState();
    _service.attach();
  }

  @override
  void didUpdateWidget(DashboardHomePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, _service)) {
      oldWidget.service.detach();
      _service.attach();
    }
  }

  @override
  void dispose() {
    _service.detach();
    super.dispose();
  }

  /// 顶部槽位最小宽度：窗口再窄时不再硬挤成 4 列，而是减少列数换行。
  static const double _minSlotWidth = 170;
  static const double _slotGap = 10;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: _service,
      builder: (context, _) {
        final panels = _service.homePanels;
        // 116px 是「标题行 + 紧凑正文」的最小高度预算；系统放大字体时再按
        // 文字缩放比整体加高（上限 1.5 倍），避免无障碍字号下溢出。
        final cardHeight = dashboardCardHeight(context, base: 116);
        return LayoutBuilder(
          builder: (context, constraints) {
            final maxWidth = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : 0.0;
            final available = (maxWidth - AppSpacing.md * 2).clamp(
              0.0,
              double.infinity,
            );
            final columns = available <= 0
                ? 1
                : ((available + _slotGap) / (_minSlotWidth + _slotGap))
                      .floor()
                      .clamp(1, DashboardService.maxWidgets);
            final rows = (DashboardService.maxWidgets / columns).ceil();
            final slotWidth = ((available - _slotGap * (columns - 1)) / columns)
                .floorToDouble();
            final slotHeight = cardHeight - AppSpacing.sm * 2;
            final panelHeight =
                slotHeight * rows + _slotGap * (rows - 1) + AppSpacing.sm * 2;
            return Container(
              height: panelHeight,
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.sm,
                AppSpacing.md,
                AppSpacing.sm,
              ),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                border: Border(
                  bottom: BorderSide(
                    color: scheme.outlineVariant.withValues(alpha: 0.4),
                  ),
                ),
              ),
              child: panels.isEmpty
                  ? _EmptyDashboard(
                      onManage: () => unawaited(
                        showDashboardManagerDialog(context, _service),
                      ),
                    )
                  : Wrap(
                      spacing: _slotGap,
                      runSpacing: _slotGap,
                      children: [
                        for (
                          var index = 0;
                          index < DashboardService.maxWidgets;
                          index++
                        )
                          SizedBox(
                            width: slotWidth,
                            height: slotHeight,
                            child: index < panels.length
                                ? _DashboardSlot(
                                    panel: panels[index],
                                    service: _service,
                                    onOpen: widget.onOpenPanel == null
                                        ? null
                                        : () => widget.onOpenPanel!(
                                            panels[index].id,
                                          ),
                                  )
                                : _EmptySlot(
                                    onManage: () => unawaited(
                                      showDashboardManagerDialog(
                                        context,
                                        _service,
                                      ),
                                    ),
                                  ),
                          ),
                      ],
                    ),
            );
          },
        );
      },
    );
  }
}

class _EmptyDashboard extends StatelessWidget {
  const _EmptyDashboard({required this.onManage});

  final VoidCallback onManage;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onManage,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.35),
            ),
          ),
          child: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.add_chart_outlined,
                  size: 15,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
                const SizedBox(width: 6),
                Text(
                  '暂无实时信息面板，点击选择要展示的面板',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DashboardSlot extends StatelessWidget {
  const _DashboardSlot({
    required this.panel,
    required this.service,
    this.onOpen,
  });

  final DashboardPanel panel;
  final DashboardService service;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DashboardCardRegistry.wrapWithTooltip(
      panel: panel,
      child: Material(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onOpen,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
            child: DashboardCardRegistry.buildPanel(
              context,
              panel: panel,
              service: service,
              compact: true,
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptySlot extends StatelessWidget {
  const _EmptySlot({required this.onManage});

  final VoidCallback onManage;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface.withValues(alpha: 0.45),
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onManage,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.3),
            ),
          ),
          child: Center(
            child: Tooltip(
              message: '选择实时面板',
              waitDuration: const Duration(milliseconds: 350),
              child: Icon(
                Icons.add_chart_outlined,
                size: 15,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.45),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

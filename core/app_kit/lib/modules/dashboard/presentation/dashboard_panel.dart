import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/app_text_styles.dart';
import '../../../../core/design_tokens.dart';
import '../domain/dashboard_card_size.dart';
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

  /// 顶部槽位最小宽度：与千里眼页面共用统一尺寸契约（240×140）。
  static const double _minSlotWidth = DashboardCardSizeContract.minWidth;
  static const double _slotGap = DashboardCardSizeContract.slotGap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: _service,
      builder: (context, _) {
        final panels = _service.homePanels;
        // 与千里眼页面卡同一份最小高度预算；系统放大字体时按同一比例加高。
        final slotHeight = dashboardCardHeight(
          context,
          base: DashboardCardSizeContract.minHeight,
        );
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
            final slotWidth = ((available - _slotGap * (columns - 1)) / columns)
                .floorToDouble();
            final panelHeight = slotHeight + AppSpacing.sm * 2;
            final collapseCount = panels.length > columns;
            // 放不下时按用户已选顺序保留前 N 个，尾部收起成 +N 提示格；
            // 只有 1 列时保留 1 个面板，收起数量用角标提示，避免整行只剩提示格。
            final visibleCount = collapseCount
                ? (columns > 1 ? columns - 1 : 1)
                : panels.length;
            final hiddenCount = panels.length - visibleCount;
            final hiddenTarget = hiddenCount > 0
                ? panels[visibleCount].id
                : null;
            final tiles = <Widget>[];
            for (var index = 0; index < visibleCount; index++) {
              final slot = _DashboardSlot(
                panel: panels[index],
                service: _service,
                onOpen: widget.onOpenPanel == null
                    ? null
                    : () => widget.onOpenPanel!(panels[index].id),
              );
              tiles.add(
                SizedBox(
                  width: slotWidth,
                  height: slotHeight,
                  child: hiddenCount > 0 && columns == 1
                      ? Stack(
                          children: <Widget>[
                            Positioned.fill(child: slot),
                            Positioned(
                              top: 6,
                              right: 6,
                              child: _CollapsedSlotsBadge(
                                count: hiddenCount,
                                onTap: () => _openHidden(context, hiddenTarget),
                              ),
                            ),
                          ],
                        )
                      : slot,
                ),
              );
            }
            if (hiddenCount > 0 && columns > 1) {
              tiles.add(
                SizedBox(
                  width: slotWidth,
                  height: slotHeight,
                  child: _CollapsedSlotsTile(
                    count: hiddenCount,
                    onTap: () => _openHidden(context, hiddenTarget),
                  ),
                ),
              );
            }
            if (hiddenCount == 0) {
              for (var index = panels.length; index < columns; index++) {
                tiles.add(
                  SizedBox(
                    width: slotWidth,
                    height: slotHeight,
                    child: _EmptySlot(
                      onManage: () => unawaited(
                        showDashboardManagerDialog(context, _service),
                      ),
                    ),
                  ),
                );
              }
            }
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
                      children: tiles,
                    ),
            );
          },
        );
      },
    );
  }

  void _openHidden(BuildContext context, String? targetId) {
    if (targetId != null && widget.onOpenPanel != null) {
      widget.onOpenPanel!(targetId);
      return;
    }
    unawaited(showDashboardManagerDialog(context, _service));
  }
}

/// 放不下的实时面板：保留提示格，点击定位到第一块被收起的面板。
class _CollapsedSlotsTile extends StatelessWidget {
  const _CollapsedSlotsTile({required this.count, required this.onTap});

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: '还有 $count 个实时面板，点击查看',
      waitDuration: const Duration(milliseconds: 350),
      child: Material(
        color: scheme.surface.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: 0.4),
              ),
            ),
            child: Center(
              child: Text(
                '+$count',
                style: AppTextStyles.small(scheme)
                    .copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 只有 1 列时叠在面板右上角的收起角标。
class _CollapsedSlotsBadge extends StatelessWidget {
  const _CollapsedSlotsBadge({required this.count, required this.onTap});

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: '还有 $count 个实时面板，点击查看',
      waitDuration: const Duration(milliseconds: 350),
      child: Material(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Text(
              '+$count',
              style: AppTextStyles.caption(scheme)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ),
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

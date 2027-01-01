import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import 'help_tip.dart';
import 'pane_chrome.dart';
import 'pane_viewport.dart';

/// 页头动作模型：由 [PageHeader] 统一按分栏宽度渲染成按钮或收进「更多」菜单。
class PageHeaderAction {
  const PageHeaderAction({
    required this.label,
    required this.onPressed,
    this.icon,
    this.primary = false,
    this.showLabel = true,
  });

  final String label;
  final VoidCallback? onPressed;
  final Widget? icon;
  final bool primary;
  final bool showLabel;

  bool get enabled => onPressed != null;
}

/// 统一页头：标题/副标题、帮助、宿主操作与响应式动作区。
///
/// 宽度按 [PaneViewport] 的单一阈值三档处理：
/// - 宽屏（>= [kPaneNarrowBreakpoint]）：标题与搜索/动作同行；
/// - 中/窄屏：标题独占一行，搜索与动作另起一行并自动换行；
/// - 极窄（< [kPaneCompactBreakpoint]）：只保留主操作，其余动作收进「更多」菜单。
///
/// 旧调用方可继续使用 [trailing]，[actions] 与 [search] 为新统一入口。
class PageHeader extends StatelessWidget {
  /// 宽屏同行时标题区的最小可读宽度，低于该宽度宁可降级成窄屏分行布局。
  static const double _minTitleWidth = 220;

  const PageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.actions,
    this.search,
    this.helpTooltip,
    this.onHelp,
  });

  final String title;
  final String? subtitle;
  final Widget? leading;

  /// 兼容旧调用方的任意控件区；新页面优先用 [actions] + [search]。
  final Widget? trailing;

  /// 结构化动作区：自动按宽度切换全量按钮 / 换行 / 主操作+更多菜单。
  final List<PageHeaderAction>? actions;

  /// 可选搜索框：宽屏与动作同行，窄屏另起一行。
  final Widget? search;

  final String? helpTooltip;
  final VoidCallback? onHelp;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final paneMetrics = PaneViewport.maybeOf(context);
    final titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: AppTextSizes.display,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.3,
            color: scheme.onSurface,
          ),
        ),
        if (subtitle != null && subtitle!.isNotEmpty) ...[
          const SizedBox(height: 5),
          Text(
            subtitle!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: AppTextSizes.bodyLarge,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
        ],
      ],
    );
    final actionItems = actions ?? const <PageHeaderAction>[];
    return LayoutBuilder(
      builder: (context, constraints) {
        final paneWidth = paneMetrics?.width ?? constraints.maxWidth;
        // 分栏上报宽度可能与实际可用宽度不一致（例如内嵌侧栏后），
        // 决定是否同行时以实际约束为准，避免标题区被压成逐字竖排。
        final actualWidth = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : paneWidth;
        final narrow =
            isPaneNarrowWidth(paneWidth) || isPaneNarrowWidth(actualWidth);
        final compact =
            paneMetrics?.isCompact ?? actualWidth < kPaneCompactBreakpoint;
        final hasActions = actionItems.isNotEmpty;
        final leadingEstimate = leading == null ? 0.0 : 48 + AppSpacing.md;
        final rightEstimate = <double>[
          if (helpTooltip != null && onHelp != null) 12 + 36,
          if (search != null) AppSpacing.lg + 190,
          if (trailing != null) 20 + 160,
          if (hasActions)
            20 +
                actionItems.length * 104 +
                (actionItems.length - 1) * AppSpacing.sm,
          48,
        ].fold<double>(0, (sum, value) => sum + value);
        final canWide =
            !narrow &&
            actualWidth >= _minTitleWidth + leadingEstimate + rightEstimate;
        if (canWide) {
          final rightMaxWidth = (actualWidth - leadingEstimate - _minTitleWidth)
              .clamp(0.0, double.infinity);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (leading != null) ...[
                leading!,
                const SizedBox(width: AppSpacing.md),
              ],
              Expanded(child: titleBlock),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: rightMaxWidth),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: AppSpacing.md,
                  runSpacing: AppSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (helpTooltip != null && onHelp != null)
                      HelpTip(tooltip: helpTooltip!, onTap: onHelp!),
                    if (search != null) SizedBox(width: 190, child: search!),
                    ?trailing,
                    ..._inlineActionButtons(scheme, actionItems),
                    const PaneHostActionButtons(),
                  ],
                ),
              ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (leading != null) ...[
                  leading!,
                  const SizedBox(width: AppSpacing.md),
                ],
                Expanded(child: titleBlock),
                if (helpTooltip != null && onHelp != null) ...[
                  const SizedBox(width: 12),
                  HelpTip(tooltip: helpTooltip!, onTap: onHelp!),
                ],
                const PaneHostActionButtons(),
              ],
            ),
            if (search != null) ...[
              const SizedBox(height: AppSpacing.sm),
              search!,
            ],
            if (hasActions) ...[
              const SizedBox(height: AppSpacing.sm),
              if (compact)
                _compactActionRow(scheme, actionItems)
              else
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: _inlineActionButtons(scheme, actionItems),
                ),
            ],
            if (trailing != null) ...[
              const SizedBox(height: AppSpacing.sm),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: trailing!,
              ),
            ],
          ],
        );
      },
    );
  }

  List<Widget> _inlineActionButtons(
    ColorScheme scheme,
    List<PageHeaderAction> items,
  ) {
    return <Widget>[
      for (final action in items) _actionButton(action, compact: false),
    ];
  }

  Widget _actionButton(PageHeaderAction action, {required bool compact}) {
    if (!action.showLabel) {
      return IconButton(
        tooltip: action.label,
        onPressed: action.onPressed,
        icon: action.icon ?? const Icon(Icons.circle_outlined, size: 18),
        visualDensity: VisualDensity.compact,
      );
    }
    final icon = action.icon;
    if (action.primary) {
      return icon != null
          ? FilledButton.icon(
              onPressed: action.onPressed,
              icon: icon,
              label: Text(action.label),
            )
          : FilledButton(
              onPressed: action.onPressed,
              child: Text(action.label),
            );
    }
    return icon != null
        ? OutlinedButton.icon(
            onPressed: action.onPressed,
            icon: icon,
            label: Text(action.label),
          )
        : OutlinedButton(
            onPressed: action.onPressed,
            child: Text(action.label),
          );
  }

  Widget _compactActionRow(ColorScheme scheme, List<PageHeaderAction> items) {
    var visible = items.where((action) => action.primary).toList();
    if (visible.isEmpty) {
      visible = <PageHeaderAction>[items.first];
    }
    final overflow = items
        .where((action) => !visible.contains(action))
        .toList();
    return Row(
      children: [
        ...visible.map((action) => _actionButton(action, compact: true)),
        if (overflow.isNotEmpty) ...[
          const SizedBox(width: AppSpacing.sm),
          PopupMenuButton<PageHeaderAction>(
            tooltip: '更多操作',
            icon: const Icon(Icons.more_horiz_rounded),
            onSelected: (action) => action.onPressed?.call(),
            itemBuilder: (context) => <PopupMenuEntry<PageHeaderAction>>[
              for (final action in overflow)
                PopupMenuItem<PageHeaderAction>(
                  value: action,
                  enabled: action.enabled,
                  child: Row(
                    children: [
                      if (action.icon != null) ...[
                        IconTheme(
                          data: IconThemeData(
                            size: 18,
                            color: action.enabled
                                ? scheme.onSurfaceVariant
                                : scheme.onSurface.withValues(alpha: 0.38),
                          ),
                          child: action.icon!,
                        ),
                        const SizedBox(width: AppSpacing.sm),
                      ],
                      Text(action.label),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

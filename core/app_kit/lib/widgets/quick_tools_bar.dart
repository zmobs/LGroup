import 'package:flutter/material.dart';

import 'app_loading.dart';

import '../core/app_colors.dart';
import '../core/app_surfaces.dart';
import '../core/design_tokens.dart';
import '../core/nav_sections.dart';
import '../core/quick_tool_icons.dart';
import 'status_light.dart';
import '../models/quick_tool.dart';

/// 顶部快捷入口条：左侧快捷工具，右侧「运行中」、内置功能入口与状态灯。
///
/// 只负责渲染，动作全部由 [HomeShell] 注入，便于单独测试与复用。
///
/// 顶栏整体是一层轻量面板表面：左侧工具区与右侧运行/状态区用细分隔线隔开，
/// 工具按钮统一尺寸圆角与 hover 反馈；右侧的计数胶囊与状态胶囊共用同一套
/// 高度、圆角、内边距和字重，视觉重量与工具组匹配。
class QuickToolsBar extends StatelessWidget {
  const QuickToolsBar({
    super.key,
    required this.tools,
    required this.runningCount,
    required this.onToolTap,
    required this.onOpenRuns,
    this.countIndicators = const [],
    this.statusIndicators = const [],
    this.activeSectionId,
  });

  final List<QuickTool> tools;
  final int runningCount;
  final ValueChanged<QuickTool> onToolTap;
  final VoidCallback onOpenRuns;

  /// 当前主区显示的分区 id：指向该分区的快捷入口高亮为选中态。
  final NavSectionId? activeSectionId;

  /// 顶部栏右侧第一组：计数组指示器（提醒、任务中心这类可进入模块的入口）。
  final List<TopBarCountIndicator> countIndicators;

  /// 顶部栏右侧第二组：状态组指示器（LLM / 保险箱 / 云端）。
  ///
  /// 与 [countIndicators] 之间用一条竖线分隔，保持在最右。
  final List<TopBarStatusIndicator> statusIndicators;

  /// 固定入口与普通入口是否同时存在：只有两组都有时才画分隔线。
  static bool _hasBothGroups(List<QuickTool> tools) {
    var hasPinned = false;
    var hasRegular = false;
    for (final tool in tools) {
      if (tool.pinned) {
        hasPinned = true;
      } else {
        hasRegular = true;
      }
    }
    return hasPinned && hasRegular;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    bool isActive(QuickTool tool) =>
        activeSectionId != null &&
        tool.kind == QuickToolKind.section &&
        tool.sectionId == activeSectionId!.name;
    final hasRightContent =
        runningCount > 0 ||
        countIndicators.isNotEmpty ||
        statusIndicators.isNotEmpty;
    final barTop = AppSurfaces.panel(scheme);
    final barBottom = Color.lerp(barTop, AppSurfaces.inset(scheme), 0.16)!;
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[barTop, barBottom],
        ),
        border: Border(bottom: BorderSide(color: AppSurfaces.border(scheme))),
        boxShadow: AppSurfaces.cardShadow(scheme.brightness),
      ),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final tool in tools)
                    if (tool.pinned)
                      _QuickToolButton(
                        tool: tool,
                        selected: isActive(tool),
                        onTap: () => onToolTap(tool),
                      ),
                  if (_hasBothGroups(tools))
                    Container(
                      key: const ValueKey('quick-tools-pinned-divider'),
                      width: 1,
                      height: 18,
                      margin: const EdgeInsets.symmetric(horizontal: 8),
                      color: scheme.outlineVariant.withValues(alpha: 0.55),
                    ),
                  for (final tool in tools)
                    if (!tool.pinned)
                      _QuickToolButton(
                        tool: tool,
                        selected: isActive(tool),
                        onTap: () => onToolTap(tool),
                      ),
                ],
              ),
            ),
          ),
          if (hasRightContent)
            Container(
              width: 1,
              height: 20,
              margin: const EdgeInsets.symmetric(horizontal: 10),
              color: scheme.outlineVariant.withValues(alpha: 0.45),
            ),
          if (runningCount > 0)
            _QuickBarAction(
              icon: null,
              label: '运行中 $runningCount',
              onTap: onOpenRuns,
              leading: const AppLoadingIndicator(
                size: AppLoadingSize.xs,
                strokeWidth: 2,
              ),
            ),
          if (runningCount > 0 &&
              (countIndicators.isNotEmpty || statusIndicators.isNotEmpty))
            Container(
              width: 1,
              height: 18,
              margin: const EdgeInsets.symmetric(horizontal: 8),
              color: scheme.outlineVariant.withValues(alpha: 0.35),
            ),
          for (final indicator in countIndicators)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: _TopBarCountPill(indicator: indicator),
            ),
          if (countIndicators.isNotEmpty)
            if (statusIndicators.isNotEmpty)
              Container(
                key: const ValueKey('top-bar-group-divider'),
                width: 1,
                height: 18,
                margin: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                color: scheme.outlineVariant.withValues(alpha: 0.55),
              ),
          for (final indicator in statusIndicators)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: _TopBarStatusPill(indicator: indicator),
            ),
        ],
      ),
    );
  }
}

class _QuickToolButton extends StatefulWidget {
  const _QuickToolButton({
    required this.tool,
    required this.selected,
    required this.onTap,
  });

  final QuickTool tool;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_QuickToolButton> createState() => _QuickToolButtonState();
}

class _QuickToolButtonState extends State<_QuickToolButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tool = widget.tool;
    final enabled = tool.available;
    final active = enabled && widget.selected;
    final reason = tool.unavailableReason.trim();
    final tooltip = !enabled && reason.isNotEmpty
        ? '${tool.label}（不可用：$reason）'
        : tool.label;

    final background = active
        ? Color.alphaBlend(
            scheme.primary.withValues(alpha: 0.14),
            AppSurfaces.raised(scheme),
          )
        : _hovered && enabled
        ? AppSurfaces.hover(scheme)
        : AppSurfaces.inset(scheme).withValues(alpha: 0.35);
    final borderColor = active
        ? scheme.primary.withValues(alpha: 0.35)
        : _hovered && enabled
        ? AppSurfaces.highlightBorder(scheme)
        : AppSurfaces.border(scheme).withValues(alpha: 0.6);
    final iconColor = !enabled
        ? scheme.outline
        : active
        ? scheme.primary
        : _hovered
        ? scheme.onSurface
        : scheme.onSurfaceVariant;

    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 300),
      child: Semantics(
        key: ValueKey('quick-tool-semantics-${tool.id}'),
        selected: active,
        enabled: enabled,
        child: Opacity(
          opacity: enabled ? 1 : 0.4,
          child: MouseRegion(
            cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
            onEnter: (_) {
              if (!_hovered) {
                setState(() => _hovered = true);
              }
            },
            onExit: (_) {
              if (_hovered) {
                setState(() => _hovered = false);
              }
            },
            child: AnimatedContainer(
              duration: AppMotion.fast,
              curve: AppMotion.standardCurve,
              width: 34,
              height: 34,
              margin: const EdgeInsets.symmetric(horizontal: 2),
              decoration: BoxDecoration(
                border: Border.all(color: borderColor),
                borderRadius: BorderRadius.circular(AppRadii.md),
                color: background,
              ),
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  onTap: enabled ? widget.onTap : null,
                  hoverColor: Colors.transparent,
                  borderRadius: BorderRadius.circular(AppRadii.md),
                  child: Center(
                    child: Icon(
                      quickToolIconFor(tool.iconKey),
                      size: 19,
                      color: iconColor,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 右侧指示胶囊的公共外壳：统一高度、圆角、内边距、字重与 hover 反馈。
class _TopBarPill extends StatefulWidget {
  const _TopBarPill({
    super.key,
    required this.leading,
    required this.label,
    required this.tooltip,
    required this.onClick,
    this.trailing,
  });

  final Widget leading;
  final String label;
  final String? tooltip;
  final VoidCallback? onClick;
  final Widget? trailing;

  @override
  State<_TopBarPill> createState() => _TopBarPillState();
}

class _TopBarPillState extends State<_TopBarPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = widget.onClick != null;
    final interactiveHover = enabled && _hovered;
    final child = AnimatedContainer(
      duration: AppMotion.fast,
      curve: AppMotion.standardCurve,
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: interactiveHover
            ? AppSurfaces.hover(scheme)
            : AppSurfaces.raised(scheme),
        borderRadius: BorderRadius.circular(AppRadii.pill),
        border: Border.all(
          color: interactiveHover
              ? AppSurfaces.highlightBorder(scheme)
              : AppSurfaces.border(scheme).withValues(alpha: 0.75),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          widget.leading,
          const SizedBox(width: AppSpacing.xs),
          Text(
            widget.label,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              fontWeight: FontWeight.w500,
              color: enabled
                  ? scheme.onSurfaceVariant
                  : scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
          if (widget.trailing != null) ...[
            const SizedBox(width: AppSpacing.xs),
            widget.trailing!,
          ],
        ],
      ),
    );
    final Widget result = enabled
        ? MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) {
              if (!_hovered) {
                setState(() => _hovered = true);
              }
            },
            onExit: (_) {
              if (_hovered) {
                setState(() => _hovered = false);
              }
            },
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: widget.onClick,
                hoverColor: Colors.transparent,
                customBorder: const StadiumBorder(),
                child: child,
              ),
            ),
          )
        : child;
    if (widget.tooltip == null) {
      return result;
    }
    return Tooltip(
      message: widget.tooltip!,
      waitDuration: const Duration(milliseconds: 300),
      child: result,
    );
  }
}

/// 顶部栏「计数组」胶囊：图标 + 标签 + 可选计数徽标。
class _TopBarCountPill extends StatelessWidget {
  const _TopBarCountPill({required this.indicator});

  final TopBarCountIndicator indicator;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = indicator.onClick != null;
    final accent = indicator.highlight
        ? AppColors.warning(scheme)
        : scheme.onSurfaceVariant;
    final badgeAccent = indicator.highlight
        ? AppColors.warning(scheme)
        : scheme.primary;
    return _TopBarPill(
      key: ValueKey('top-bar-${indicator.id}'),
      label: indicator.label,
      tooltip: indicator.tooltip,
      onClick: indicator.onClick,
      leading: SizedBox(
        width: 14,
        height: 14,
        child: indicator.busy
            ? Padding(
                padding: const EdgeInsets.all(1.5),
                child: AppLoadingIndicator(
                  size: AppLoadingSize.xs,
                  strokeWidth: 2,
                  color: scheme.primary,
                ),
              )
            : Center(
                child: Icon(
                  indicator.icon,
                  size: 14,
                  color: enabled ? accent : accent.withValues(alpha: 0.7),
                ),
              ),
      ),
      trailing: indicator.count > 0
          ? Container(
              constraints: const BoxConstraints(minWidth: 16),
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: badgeAccent.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(AppRadii.pill),
              ),
              child: Text(
                '${indicator.count}',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  height: 1.2,
                  fontWeight: FontWeight.w700,
                  color: badgeAccent,
                ),
              ),
            )
          : null,
    );
  }
}

/// 顶部栏「状态组」胶囊：带淡色光晕的小圆点 + 短标签。
class _TopBarStatusPill extends StatelessWidget {
  const _TopBarStatusPill({required this.indicator});

  final TopBarStatusIndicator indicator;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = _statusColor(scheme, indicator.status);
    return _TopBarPill(
      key: ValueKey('top-bar-${indicator.id}'),
      label: indicator.label,
      tooltip: indicator.tooltip,
      onClick: indicator.onClick,
      leading: SizedBox(
        width: 12,
        height: 12,
        child: indicator.busy
            ? Padding(
                padding: const EdgeInsets.all(2),
                child: AppLoadingIndicator(
                  size: AppLoadingSize.xs,
                  strokeWidth: 2,
                  color: color,
                ),
              )
            : Center(
                child: Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: color.withValues(alpha: 0.4),
                        blurRadius: 4,
                        spreadRadius: 1,
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  static Color _statusColor(ColorScheme scheme, TopBarStatus status) {
    return switch (status) {
      TopBarStatus.ok => AppColors.success(scheme),
      TopBarStatus.warn => AppColors.warning(scheme),
      TopBarStatus.error => AppColors.danger(scheme),
      TopBarStatus.unknown => scheme.outline,
    };
  }
}

class _QuickBarAction extends StatefulWidget {
  const _QuickBarAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.leading,
  });

  final IconData? icon;
  final String label;
  final VoidCallback? onTap;
  final Widget? leading;

  @override
  State<_QuickBarAction> createState() => _QuickBarActionState();
}

class _QuickBarActionState extends State<_QuickBarAction> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = widget.onTap != null;
    final color = !enabled
        ? scheme.onSurfaceVariant.withValues(alpha: 0.5)
        : _hovered
        ? scheme.onSurface
        : scheme.onSurfaceVariant;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) {
        if (enabled && !_hovered) {
          setState(() => _hovered = true);
        }
      },
      onExit: (_) {
        if (_hovered) {
          setState(() => _hovered = false);
        }
      },
      child: AnimatedContainer(
        duration: AppMotion.fast,
        curve: AppMotion.standardCurve,
        decoration: BoxDecoration(
          color: _hovered && enabled
              ? AppSurfaces.hover(scheme)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadii.md),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: widget.onTap,
            hoverColor: Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadii.md),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.leading != null)
                    widget.leading!
                  else if (widget.icon != null)
                    Icon(widget.icon, size: 16, color: color),
                  const SizedBox(width: 4),
                  Text(
                    widget.label,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      fontWeight: FontWeight.w500,
                      color: color,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

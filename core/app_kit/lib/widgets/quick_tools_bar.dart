import 'package:flutter/material.dart';

import 'app_loading.dart';

import '../core/design_tokens.dart';
import '../core/nav_sections.dart';
import '../core/quick_tool_icons.dart';
import 'status_light.dart';
import '../models/quick_tool.dart';

/// 顶部快捷入口条：左侧快捷工具，右侧「运行中」、内置功能入口与状态灯。
///
/// 只负责渲染，动作全部由 [HomeShell] 注入，便于单独测试与复用。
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
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(
          bottom: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.4),
          ),
        ),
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
                      height: 20,
                      margin: const EdgeInsets.symmetric(horizontal: 6),
                      color: scheme.outlineVariant.withValues(alpha: 0.6),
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
          if (countIndicators.isNotEmpty) ...[
            for (final indicator in countIndicators)
              CountIndicator(indicator: indicator),
            if (statusIndicators.isNotEmpty)
              Container(
                key: const ValueKey('top-bar-group-divider'),
                width: 1,
                height: 18,
                margin: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                color: scheme.outlineVariant.withValues(alpha: 0.6),
              ),
          ],
          for (final indicator in statusIndicators)
            StatusIndicator(indicator: indicator),
        ],
      ),
    );
  }
}

class _QuickToolButton extends StatelessWidget {
  const _QuickToolButton({
    required this.tool,
    required this.selected,
    required this.onTap,
  });

  final QuickTool tool;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = tool.available;
    final active = enabled && selected;
    final reason = tool.unavailableReason.trim();
    final tooltip = !enabled && reason.isNotEmpty
        ? '${tool.label}（不可用：$reason）'
        : tool.label;
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 300),
      child: Semantics(
        key: ValueKey('quick-tool-semantics-${tool.id}'),
        selected: active,
        enabled: enabled,
        child: Opacity(
          opacity: enabled ? 1 : 0.4,
          child: Container(
            width: 40,
            height: 40,
            margin: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              border: Border.all(
                color: active
                    ? scheme.primary.withValues(alpha: 0.55)
                    : scheme.outlineVariant.withValues(alpha: 0.55),
              ),
              borderRadius: BorderRadius.circular(8),
              color: active
                  ? scheme.primary.withValues(alpha: 0.14)
                  : scheme.surfaceContainerLow,
            ),
            child: InkWell(
              onTap: enabled ? onTap : null,
              borderRadius: BorderRadius.circular(8),
              child: Center(
                child: Icon(
                  quickToolIconFor(tool.iconKey),
                  size: 20,
                  color: enabled ? scheme.primary : scheme.outline,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _QuickBarAction extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = onTap == null
        ? scheme.onSurfaceVariant.withValues(alpha: 0.5)
        : scheme.onSurfaceVariant;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (leading != null)
              leading!
            else if (icon != null)
              Icon(icon, size: 16, color: color),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(fontSize: AppTextSizes.body, color: color),
            ),
          ],
        ),
      ),
    );
  }
}

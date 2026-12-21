import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../core/quick_tool_icons.dart';
import '../models/quick_tool.dart';

/// 顶部快捷入口条：左侧快捷工具，右侧「运行中」与状态灯。
///
/// 只负责渲染，动作全部由 [HomeShell] 注入，便于单独测试与复用。
class QuickToolsBar extends StatelessWidget {
  const QuickToolsBar({
    super.key,
    required this.tools,
    required this.runningCount,
    required this.onToolTap,
    required this.onOpenRuns,
    this.statusLights = const [],
  });

  final List<QuickTool> tools;
  final int runningCount;
  final ValueChanged<QuickTool> onToolTap;
  final VoidCallback onOpenRuns;

  /// 顶部栏右侧的状态灯（与左侧快捷入口对应），在「运行中」之后渲染到最右。
  final List<Widget> statusLights;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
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
                    _QuickToolButton(tool: tool, onTap: () => onToolTap(tool)),
                ],
              ),
            ),
          ),
          if (runningCount > 0)
            _QuickBarAction(
              icon: null,
              label: '运行中 $runningCount',
              onTap: onOpenRuns,
              leading: const SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          for (final light in statusLights) light,
        ],
      ),
    );
  }
}

class _QuickToolButton extends StatelessWidget {
  const _QuickToolButton({required this.tool, required this.onTap});

  final QuickTool tool;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tool.label,
      waitDuration: const Duration(milliseconds: 300),
      child: Container(
        width: 40,
        height: 40,
        margin: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.55),
          ),
          borderRadius: BorderRadius.circular(8),
          color: scheme.surfaceContainerLow,
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Center(
            child: Icon(
              quickToolIconFor(tool.iconKey),
              size: 20,
              color: scheme.primary,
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

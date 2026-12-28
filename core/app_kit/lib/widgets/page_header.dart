import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import 'help_tip.dart';
import 'pane_chrome.dart';

class PageHeader extends StatelessWidget {
  const PageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.helpTooltip,
    this.onHelp,
  });

  final String title;
  final String? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final String? helpTooltip;
  final VoidCallback? onHelp;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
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
            style: TextStyle(
              fontSize: AppTextSizes.bodyLarge,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
        ],
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // 窄栏（副屏）放不下标题与操作按钮并排：标题独占一行，操作另起一行，
        // 避免标题被挤成逐字换行。
        final stacked = constraints.maxWidth < 560;
        if (stacked) {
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
              if (trailing != null) ...[
                const SizedBox(height: AppSpacing.sm),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: trailing!,
                ),
              ],
            ],
          );
        }
        return Row(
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
            if (trailing != null) ...[const SizedBox(width: 20), trailing!],
            const PaneHostActionButtons(),
          ],
        );
      },
    );
  }
}

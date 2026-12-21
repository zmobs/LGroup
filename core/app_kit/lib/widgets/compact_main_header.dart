import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../core/file_icons.dart';
import '../core/nav_sections.dart';
import '../core/workspace_layout.dart';

/// 内容区高度不足时覆盖在顶部的紧凑标题：图标 + 当前分区或标签标题。
class CompactMainHeader extends StatelessWidget {
  const CompactMainHeader({
    super.key,
    required this.workspace,
    required this.section,
    required this.isDiary,
  });

  final WorkspaceController workspace;
  final NavSection section;

  /// 当前是否处于日记分区；是的话标题跟随当前标签。
  final bool isDiary;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: workspace,
      builder: (context, _) {
        final tab = workspace.activeGroup?.activeTab;
        final title = isDiary && tab != null ? tab.title : section.title;
        final icon = isDiary && tab != null
            ? (tab.isDiary
                  ? Icons.auto_stories_outlined
                  : attachmentIconFor(tab.path ?? tab.title))
            : section.outlinedIcon;
        return ColoredBox(
          color: scheme.surface,
          child: Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.page,
                AppSpacing.md,
                AppSpacing.page,
                0,
              ),
              child: Row(
                children: [
                  Icon(icon, size: 18, color: scheme.primary),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.titleLarge,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

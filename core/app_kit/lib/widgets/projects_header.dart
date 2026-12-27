import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import 'pane_chrome.dart';

/// 工程页顶部：标题概览 + 操作区。
///
/// 左侧常驻页面标题与工程数量，右侧保留刷新与低频入口；「一键推送」这类
/// 需要露出的提示条放在标题下方，不再挤占同一行。标题、副标题、计数等
/// 元信息集中在顶部，让列表有明确的视觉起点。
class ProjectsHeader extends StatelessWidget {
  const ProjectsHeader({
    super.key,
    required this.refreshing,
    required this.loading,
    required this.picking,
    required this.onRefresh,
    required this.onPick,
    required this.onCreateGroup,
    required this.onAbout,
    this.leading,
    this.projectCount = 0,
    this.pendingCount = 0,
  });

  final bool refreshing;
  final bool loading;
  final bool picking;
  final VoidCallback onRefresh;
  final VoidCallback onPick;
  final VoidCallback onCreateGroup;
  final VoidCallback onAbout;

  /// 标题下方的提示条；为空时不占位。
  final Widget? leading;

  /// 工程总数，用于副标题。
  final int projectCount;

  /// 待推送工程数；大于 0 时在副标题里提示。
  final int pendingCount;

  String get _subtitle {
    final parts = <String>['$projectCount 个工程'];
    if (pendingCount > 0) {
      parts.add('$pendingCount 个待推送');
    }
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '工程',
                    style: TextStyle(
                      fontSize: AppTextSizes.headline,
                      fontWeight: FontWeight.w700,
                      height: 1.15,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    _subtitle,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.78),
                    ),
                  ),
                ],
              ),
            ),
            PopupMenuButton<_ProjectsHeaderAction>(
              tooltip: '更多操作',
              icon: const Icon(Icons.more_horiz_rounded),
              onSelected: (action) => switch (action) {
                _ProjectsHeaderAction.pick => onPick(),
                _ProjectsHeaderAction.createGroup => onCreateGroup(),
                _ProjectsHeaderAction.about => onAbout(),
              },
              itemBuilder: (context) => [
                PopupMenuItem(
                  enabled: !picking,
                  value: _ProjectsHeaderAction.pick,
                  child: _HeaderItem(
                    icon: Icons.create_new_folder_outlined,
                    label: picking ? '打开工程中…' : '打开工程',
                  ),
                ),
                const PopupMenuItem(
                  value: _ProjectsHeaderAction.createGroup,
                  child: _HeaderItem(
                    icon: Icons.playlist_add_outlined,
                    label: '新建分组',
                  ),
                ),
                const PopupMenuDivider(),
                const PopupMenuItem(
                  value: _ProjectsHeaderAction.about,
                  child: _HeaderItem(
                    icon: Icons.info_outline_rounded,
                    label: '关于本页',
                  ),
                ),
              ],
            ),
            const SizedBox(width: AppSpacing.xxs),
            IconButton(
              tooltip: '刷新：Git 状态、构建能力、GitHub 产物与线上版本对比',
              onPressed: refreshing || loading ? null : onRefresh,
              icon: refreshing
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: scheme.onSurfaceVariant,
                      ),
                    )
                  : const Icon(Icons.refresh_rounded, size: 20),
            ),
            const PaneHostActionButtons(),
          ],
        ),
        if (leading != null) ...[
          const SizedBox(height: AppSpacing.sm),
          leading!,
        ],
      ],
    );
  }
}

enum _ProjectsHeaderAction { pick, createGroup, about }

class _HeaderItem extends StatelessWidget {
  const _HeaderItem({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 18, color: scheme.onSurfaceVariant),
        const SizedBox(width: 10),
        Text(label),
      ],
    );
  }
}

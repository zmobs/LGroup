import 'package:flutter/material.dart';

import '../models/git_status.dart';
import 'git_sync_badge.dart';
import '../core/design_tokens.dart';
import 'pane_chrome.dart';

class ProjectWorkspaceHeader extends StatelessWidget {
  const ProjectWorkspaceHeader({
    super.key,
    required this.projectName,
    required this.projectPath,
    required this.gitStatus,
    required this.refreshing,
    required this.onBack,
    required this.onRevealInExplorer,
    required this.onOpenTerminal,
    required this.onRefresh,
    this.onToggleCapabilities,
    this.showingCapabilities = false,
    this.hasCapabilities = false,
    this.onToggleMemory,
    this.showingMemory = false,
    this.memoryCount = 0,
  });

  final String projectName;
  final String projectPath;
  final GitStatus? gitStatus;
  final bool refreshing;
  final VoidCallback onBack;
  final VoidCallback onRevealInExplorer;
  final VoidCallback onOpenTerminal;
  final VoidCallback onRefresh;

  /// 能力面板入口；未注入能力服务时不显示。
  final VoidCallback? onToggleCapabilities;
  final bool showingCapabilities;

  /// 工程是否已在 `.dobuilder/capabilities.json` 注册了能力。
  final bool hasCapabilities;

  /// 工程记忆面板入口；未注入记忆服务时不显示。
  final VoidCallback? onToggleMemory;
  final bool showingMemory;

  /// 已记住的条数，用于入口的高亮提示。
  final int memoryCount;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final git = gitStatus;

    return Row(
      children: [
        IconButton(
          onPressed: onBack,
          icon: const Icon(Icons.arrow_back_rounded, size: 20),
          style: IconButton.styleFrom(
            backgroundColor: scheme.surfaceContainerHigh,
            foregroundColor: scheme.onSurfaceVariant,
          ),
          tooltip: '返回工程列表',
        ),
        const SizedBox(width: 14),
        Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(7),
          ),
          child: Icon(
            Icons.folder_open_rounded,
            size: 21,
            color: scheme.primary,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                projectName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppTextSizes.headline,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.4,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 3),
              Tooltip(
                message: projectPath,
                child: Text(
                  projectPath,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        if (git != null) ...[
          _buildGitChip(scheme, git),
          const SizedBox(width: 12),
        ],
        IconButton(
          onPressed: onRevealInExplorer,
          icon: const Icon(Icons.folder_copy_outlined, size: 19),
          tooltip: '在资源管理器中打开',
          visualDensity: VisualDensity.compact,
        ),
        IconButton(
          onPressed: onOpenTerminal,
          icon: const Icon(Icons.terminal_rounded, size: 19),
          tooltip: '在工程位置打开命令行',
          visualDensity: VisualDensity.compact,
        ),
        if (onToggleCapabilities != null) ...[
          TextButton.icon(
            onPressed: onToggleCapabilities,
            icon: Icon(
              showingCapabilities
                  ? Icons.edit_note_rounded
                  : Icons.extension_rounded,
              size: 18,
            ),
            label: Text(showingCapabilities ? '编辑文件' : '能力'),
            style: TextButton.styleFrom(
              foregroundColor: hasCapabilities ? scheme.primary : null,
            ),
          ),
          const SizedBox(width: 6),
        ],
        if (onToggleMemory != null) ...[
          TextButton.icon(
            onPressed: onToggleMemory,
            icon: Icon(
              showingMemory
                  ? Icons.edit_note_rounded
                  : Icons.psychology_alt_outlined,
              size: 18,
            ),
            label: Text(showingMemory ? '编辑文件' : '记忆'),
            style: TextButton.styleFrom(
              foregroundColor: memoryCount > 0 ? scheme.primary : null,
            ),
          ),
          const AppGap.xs(),
        ],
        TextButton.icon(
          onPressed: refreshing ? null : onRefresh,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('刷新文件'),
        ),
        const PaneHostActionButtons(),
      ],
    );
  }

  Widget _buildGitChip(ColorScheme scheme, GitStatus status) {
    final dirty = status.isDirty;
    final color = dirty ? scheme.tertiary : scheme.onSurfaceVariant;
    final tooltip = StringBuffer('分支 ${status.branchLabel}');
    if (status.upstream != null) {
      tooltip.write('\n跟踪 ${status.upstream}');
    }
    if (status.ahead > 0) {
      tooltip.write('\n领先 ${status.ahead} 个提交');
    }
    if (status.behind > 0) {
      tooltip.write('\n落后 ${status.behind} 个提交');
    }
    if (status.stagedCount > 0) {
      tooltip.write('\n已暂存 ${status.stagedCount}');
    }
    if (status.unstagedCount > 0) {
      tooltip.write('\n未暂存 ${status.unstagedCount}');
    }
    if (status.untrackedCount > 0) {
      tooltip.write('\n未跟踪 ${status.untrackedCount}');
    }
    if (status.conflictedCount > 0) {
      tooltip.write('\n冲突 ${status.conflictedCount}');
    }
    if (!dirty) {
      tooltip.write('\n工作区干净');
    }

    return Tooltip(
      message: tooltip.toString(),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              status.detached ? Icons.call_split_rounded : Icons.commit_rounded,
              size: 14,
              color: color,
            ),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 160),
              child: Text(
                status.branchLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ),
            if (status.ahead > 0 || status.behind > 0) ...[
              const SizedBox(width: 6),
              GitSyncBadge(ahead: status.ahead, behind: status.behind),
            ],
            if (dirty) ...[
              const SizedBox(width: 8),
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: scheme.tertiary,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                '${status.changedCount}',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  fontWeight: FontWeight.w700,
                  color: scheme.tertiary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

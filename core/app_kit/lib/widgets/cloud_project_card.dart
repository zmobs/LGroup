import 'package:flutter/material.dart';

import 'app_loading.dart';

import '../core/design_tokens.dart';
import 'git_provider_badge.dart';

/// 账号里存在、但本机还没下载的工程卡片。
///
/// 与 [ProjectCard] 的区别：没有本地路径、没有 Git 状态，只能下载或手动
/// 关联一个已有目录，因此单独成一个轻量卡片，避免把「未下载」伪装成本地工程。
class CloudProjectCard extends StatelessWidget {
  const CloudProjectCard({
    super.key,
    required this.name,
    required this.remoteUrl,
    required this.downloading,
    required this.canDownload,
    required this.onDownload,
    required this.onBindLocal,
    required this.onSetAlias,
    required this.onRemoveFromAccount,
    this.presentCount = 0,
    this.onMoveToGroup,
    this.gitProviderLabel,
  });

  /// 展示名：已优先使用别名。
  final String name;
  final String remoteUrl;
  final bool downloading;

  /// Git 可用且工程有远程地址时才允许下载。
  final bool canDownload;
  final VoidCallback onDownload;
  final VoidCallback onBindLocal;
  final VoidCallback onSetAlias;
  final VoidCallback onRemoveFromAccount;

  /// 已经下载过该工程的设备数量（含本机以外的设备）。
  final int presentCount;

  /// 移动到其它分组；为空时菜单不显示入口。
  final VoidCallback? onMoveToGroup;

  /// Git 服务商标识名称；无远程地址时为空。
  final String? gitProviderLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasRemote = remoteUrl.trim().isNotEmpty;
    return Card(
      elevation: 0,
      color: scheme.surfaceContainerLow.withValues(alpha: 0.6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.md,
          AppSpacing.md,
          AppSpacing.md,
        ),
        child: Row(
          children: [
            Icon(
              Icons.cloud_download_outlined,
              size: 20,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTextSizes.title,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      if ((gitProviderLabel ?? '').trim().isNotEmpty) ...[
                        const SizedBox(width: AppSpacing.xs),
                        GitProviderBadge(label: gitProviderLabel!),
                      ],
                      const SizedBox(width: AppSpacing.sm),
                      _StatusChip(
                        scheme: scheme,
                        label: '未下载',
                        icon: Icons.cloud_off_outlined,
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    hasRemote ? remoteUrl : '没有远程地址，无法在其它设备获取',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                    ),
                  ),
                  if (presentCount > 0) ...[
                    const SizedBox(height: 3),
                    Text(
                      '已在 $presentCount 台设备下载',
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            if (downloading)
              const AppLoadingIndicator(size: AppLoadingSize.md, strokeWidth: 2)
            else
              FilledButton.tonalIcon(
                onPressed: canDownload ? onDownload : null,
                icon: const Icon(Icons.download_rounded, size: 16),
                label: const Text('下载'),
              ),
            PopupMenuButton<_CloudMenuAction>(
              tooltip: '更多',
              icon: Icon(
                Icons.more_horiz_rounded,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
              onSelected: (action) => switch (action) {
                _CloudMenuAction.bindLocal => onBindLocal(),
                _CloudMenuAction.alias => onSetAlias(),
                _CloudMenuAction.moveToGroup => onMoveToGroup?.call(),
                _CloudMenuAction.remove => onRemoveFromAccount(),
              },
              itemBuilder: (context) => [
                const PopupMenuItem(
                  value: _CloudMenuAction.bindLocal,
                  child: _MenuRow(
                    icon: Icons.folder_open_outlined,
                    label: '设置本地路径',
                  ),
                ),
                const PopupMenuItem(
                  value: _CloudMenuAction.alias,
                  child: _MenuRow(
                    icon: Icons.drive_file_rename_outline_rounded,
                    label: '设置别名',
                  ),
                ),
                if (onMoveToGroup != null)
                  const PopupMenuItem(
                    value: _CloudMenuAction.moveToGroup,
                    child: _MenuRow(
                      icon: Icons.drive_file_move_outline,
                      label: '移动到分组',
                    ),
                  ),
                const PopupMenuItem(
                  value: _CloudMenuAction.remove,
                  child: _MenuRow(
                    icon: Icons.delete_outline_rounded,
                    label: '从账号移除',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

enum _CloudMenuAction { bindLocal, alias, moveToGroup, remove }

class _StatusChip extends StatelessWidget {
  const _StatusChip({
    required this.scheme,
    required this.label,
    required this.icon,
  });

  final ColorScheme scheme;
  final String label;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 1,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: scheme.onSurfaceVariant),
          const SizedBox(width: AppSpacing.xxs),
          Text(
            label,
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({required this.icon, required this.label});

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

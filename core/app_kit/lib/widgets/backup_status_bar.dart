import 'package:flutter/material.dart';

import '../core/backup_status.dart';
import '../core/design_tokens.dart';
import 'backup_widgets.dart';

/// 备份页顶部状态条：一句话状态 + 同步进度 + 「立即备份」。
///
/// 取代原先在概览卡里重复出现的两处状态展示，把「当前状态」与
/// 主动作收敛到页头下方的唯一位置，滚动内容在其下方。
class BackupStatusBar extends StatelessWidget {
  const BackupStatusBar({
    super.key,
    required this.status,
    required this.busy,
    required this.syncingNow,
    required this.onSyncNow,
  });

  final BackupDisplayStatus status;
  final bool busy;
  final bool syncingNow;
  final VoidCallback onSyncNow;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = backupStatusToneColor(status.tone, scheme);
    final isSyncing = status.kind == BackupStatusKind.syncing;
    final canStart = status.canSyncNow && !busy;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(backupStatusIcon(status.kind), size: 18, color: color),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      status.title,
                      style: TextStyle(
                        fontSize: AppTextSizes.body,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      status.detail,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        height: 1.4,
                        color: status.tone == BackupStatusTone.error
                            ? scheme.error
                            : scheme.onSurfaceVariant.withValues(alpha: 0.8),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.icon(
                onPressed: canStart ? onSyncNow : null,
                icon: syncingNow
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.backup_outlined, size: 18),
                label: Text(syncingNow ? '备份中…' : '立即备份'),
              ),
            ],
          ),
          if (isSyncing) ...[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                minHeight: 5,
                value: status.progress,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

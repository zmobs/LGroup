import 'package:flutter/material.dart';

import '../core/backup_destination_text.dart';
import '../models/backup_models.dart';
import 'backup_widgets.dart';
import '../core/design_tokens.dart';

class BackupDestinationTile extends StatelessWidget {
  const BackupDestinationTile({
    super.key,
    required this.destination,
    required this.busy,
    required this.showBaiduDetails,
    required this.authorizing,
    required this.baiduProviderName,
    required this.details,
    this.quotaInfo,
    required this.onToggleEnabled,
    required this.onToggleDetails,
    required this.onChangeDirectory,
    required this.onRemoveDirectory,
    required this.onEditCapacity,
    required this.onDisconnect,
    required this.onConnect,
  });

  final BackupDestinationSnapshot destination;
  final bool busy;
  final bool showBaiduDetails;
  final bool authorizing;
  final String baiduProviderName;
  final Widget details;
  final Widget? quotaInfo;
  final ValueChanged<bool> onToggleEnabled;
  final VoidCallback onToggleDetails;
  final VoidCallback onChangeDirectory;
  final VoidCallback onRemoveDirectory;
  final VoidCallback onEditCapacity;
  final VoidCallback onDisconnect;
  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isLocal = destination.kind.isLocal;
    final color = destination.enabled
        ? _phaseColor(destination.phase, scheme)
        : scheme.onSurfaceVariant;
    final path = destination.path;
    final canToggle = !busy && (isLocal || destination.configured);
    final error = destination.error;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: destination.enabled
              ? color.withValues(alpha: 0.25)
              : scheme.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Icon(
                  isLocal ? Icons.folder_rounded : Icons.cloud_rounded,
                  size: 20,
                  color: color,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            destination.name,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: AppTextSizes.bodyLarge,
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        BackupStatusPill(
                          label: backupDestinationStatusLabel(destination),
                          color: color,
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      backupDestinationDescription(destination),
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        height: 1.45,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                      ),
                    ),
                    if (isLocal && path != null && path.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        path,
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          height: 1.4,
                          color: scheme.onSurfaceVariant.withValues(
                            alpha: 0.65,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Switch(
                value: destination.enabled,
                onChanged: canToggle ? onToggleEnabled : null,
              ),
            ],
          ),
          if (destination.enabled &&
              destination.phase == BackupPhase.syncing) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                minHeight: 4,
                value: () {
                  final total =
                      destination.uploaded + destination.pendingUploads;
                  return total > 0 ? destination.uploaded / total : null;
                }(),
              ),
            ),
          ],
          if (destination.enabled && error != null && error.isNotEmpty) ...[
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.error_outline_rounded,
                  size: 15,
                  color: scheme.error,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    error,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      height: 1.45,
                      color: scheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (quotaInfo != null) ...[const SizedBox(height: 10), quotaInfo!],
          if (!isLocal) ...[
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: busy ? null : onToggleDetails,
                icon: Icon(
                  showBaiduDetails
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: 18,
                ),
                label: Text(showBaiduDetails ? '收起应用信息' : '应用信息'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
            ),
            if (showBaiduDetails) ...[const SizedBox(height: 6), details],
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.end,
            children: [
              if (isLocal) ...[
                TextButton.icon(
                  onPressed: busy ? null : onChangeDirectory,
                  icon: const Icon(Icons.drive_file_move_outline, size: 17),
                  label: const Text('更换目录'),
                ),
                TextButton.icon(
                  onPressed: busy ? null : onEditCapacity,
                  icon: const Icon(Icons.storage_rounded, size: 17),
                  label: const Text('容量上限'),
                ),
                TextButton.icon(
                  onPressed: busy ? null : onRemoveDirectory,
                  icon: const Icon(Icons.remove_circle_outline, size: 17),
                  label: const Text('移除'),
                ),
              ] else if (destination.connected)
                TextButton.icon(
                  onPressed: busy ? null : onDisconnect,
                  icon: const Icon(Icons.link_off_rounded, size: 17),
                  label: const Text('断开连接'),
                )
              else
                FilledButton.tonalIcon(
                  onPressed: destination.configured && !busy ? onConnect : null,
                  icon: authorizing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.link_rounded, size: 18),
                  label: Text(authorizing ? '等待授权…' : '连接$baiduProviderName'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

Color _phaseColor(BackupPhase phase, ColorScheme scheme) => switch (phase) {
  BackupPhase.success || BackupPhase.syncing => scheme.primary,
  BackupPhase.error => scheme.error,
  BackupPhase.unconfigured ||
  BackupPhase.disconnected ||
  BackupPhase.idle => scheme.onSurfaceVariant,
};

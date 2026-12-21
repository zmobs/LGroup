import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/formatters.dart';
import '../core/backup_status.dart';
import '../models/backup_models.dart';
import '../core/design_tokens.dart';

class BackupItemDetailsDialog extends StatelessWidget {
  const BackupItemDetailsDialog({
    super.key,
    required this.title,
    required this.items,
    required this.isDiary,
  });

  final String title;
  final List<BackupItem> items;
  final bool isDiary;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 560,
        height: 420,
        child: items.isEmpty
            ? const Center(child: Text('本地没有可备份的文件'))
            : ListView.separated(
                itemCount: items.length,
                separatorBuilder: (context, index) => Divider(
                  height: 1,
                  color: scheme.outlineVariant.withValues(alpha: 0.35),
                ),
                itemBuilder: (context, index) {
                  final item = items[index];
                  final dateKey = item.dateKey;
                  final date = dateKey == null
                      ? null
                      : DateTime.tryParse(dateKey);
                  final empty = item.size == 0;
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      isDiary
                          ? Icons.event_note_rounded
                          : Icons.attach_file_rounded,
                      size: 20,
                      color: scheme.primary,
                    ),
                    title: Text(
                      isDiary && date != null
                          ? '${formatChineseDate(date)} · ${weekdayLabel(date)}'
                          : p.basename(item.localPath),
                      style: TextStyle(
                        fontSize: AppTextSizes.bodyLarge,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                    subtitle: Text(
                      [
                        if (!isDiary && dateKey != null) dateKey,
                        formatBytes(item.size),
                        '修改于 ${formatDateTime(item.modifiedAt)}',
                        if (empty) '空文件',
                      ].join(' · '),
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: empty
                            ? scheme.error
                            : scheme.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                    ),
                  );
                },
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class BackupStatTile extends StatelessWidget {
  const BackupStatTile({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.unit,
    required this.detail,
  });

  final IconData icon;
  final String label;
  final String value;
  final String unit;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                icon,
                size: 15,
                color: scheme.primary.withValues(alpha: 0.85),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              // 统计卡片会随窗口宽度收缩到很窄，数值与明细都必须可以省略，
              // 否则 Row 会溢出（800 宽窗口下 4 列约 190 就装不下长明细）。
              Flexible(
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.display,
                    height: 1,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: 3),
              Text(
                unit,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  detail,
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class BackupPanel extends StatelessWidget {
  const BackupPanel({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: child,
    );
  }
}

class BackupSectionTitle extends StatelessWidget {
  const BackupSectionTitle({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Icon(icon, size: 18, color: scheme.primary),
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: AppTextSizes.title,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  height: 1.45,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.78),
                ),
              ),
            ],
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 8), trailing!],
      ],
    );
  }
}

class BackupLabeledField extends StatelessWidget {
  const BackupLabeledField({
    super.key,
    required this.label,
    required this.child,
  });

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: AppTextSizes.small,
            fontWeight: FontWeight.w600,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
          ),
        ),
        const SizedBox(height: 6),
        child,
      ],
    );
  }
}

class BackupStatusPill extends StatelessWidget {
  const BackupStatusPill({super.key, required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

/// 备份页状态语义 → 图标。概览卡与页头状态条共用，保证同一状态同一图标。
IconData backupStatusIcon(BackupStatusKind kind) => switch (kind) {
  BackupStatusKind.syncing => Icons.sync_rounded,
  BackupStatusKind.notEnabled => Icons.pause_circle_outline_rounded,
  BackupStatusKind.failed => Icons.error_outline_rounded,
  BackupStatusKind.notReady => Icons.link_off_rounded,
  BackupStatusKind.pending => Icons.sync_problem_rounded,
  BackupStatusKind.upToDate => Icons.check_circle_outline_rounded,
};

/// 备份页状态语义色 → 主题颜色。
Color backupStatusToneColor(BackupStatusTone tone, ColorScheme scheme) =>
    switch (tone) {
      BackupStatusTone.error => scheme.error,
      BackupStatusTone.attention => scheme.tertiary,
      BackupStatusTone.normal => scheme.primary,
      BackupStatusTone.muted => scheme.onSurfaceVariant,
    };

class BackupInfoRow extends StatelessWidget {
  const BackupInfoRow({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          icon,
          size: 15,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 68,
          child: Text(
            label,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              fontSize: AppTextSizes.body,
              height: 1.4,
              color: scheme.onSurface.withValues(alpha: 0.9),
            ),
          ),
        ),
      ],
    );
  }
}

class BackupNoteLine extends StatelessWidget {
  const BackupNoteLine({super.key, required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: scheme.primary.withValues(alpha: 0.8)),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              height: 1.6,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
            ),
          ),
        ),
      ],
    );
  }
}

import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../core/formatters.dart';
import '../models/backup_models.dart';

/// 百度网盘容量条：总容量 / 已用 / 剩余，以及 7 天内到期提醒。
class BackupQuotaCard extends StatelessWidget {
  const BackupQuotaCard({
    super.key,
    required this.quota,
    required this.loading,
    required this.error,
    required this.onRefresh,
    this.title = '备份仓容量',
  });

  final BaiduDriveQuota? quota;
  final bool loading;
  final String? error;
  final VoidCallback? onRefresh;
  final String title;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.storage_rounded, size: 16, color: scheme.primary),
              const SizedBox(width: 8),
              Text(
                title,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const Spacer(),
              if (onRefresh != null)
                IconButton(
                  tooltip: '刷新容量',
                  visualDensity: VisualDensity.compact,
                  onPressed: loading ? null : onRefresh,
                  icon: loading
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          Icons.refresh_rounded,
                          size: 16,
                          color: scheme.onSurfaceVariant,
                        ),
                ),
            ],
          ),
          if (loading && quota == null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '正在查询容量…',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          if (error != null && error!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '容量查询失败：$error',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.error,
                ),
              ),
            ),
          if (quota != null) ...[
            const SizedBox(height: 6),
            Text(
              '已用 ${formatBytes(quota!.used)} / 共 ${formatBytes(quota!.total)}'
              ' · 剩余 ${formatBytes(quota!.free)}',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: quota!.usedFraction,
                minHeight: 6,
              ),
            ),
            if (quota!.expireSoon)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '7 天内有容量到期',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.error,
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

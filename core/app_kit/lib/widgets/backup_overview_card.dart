import 'package:flutter/material.dart';

import '../core/formatters.dart';
import '../models/backup_models.dart';
import 'backup_widgets.dart';
import '../core/design_tokens.dart';

class BackupOverviewCard extends StatelessWidget {
  const BackupOverviewCard({
    super.key,
    required this.summary,
    required this.onShowDiaryDetails,
    required this.onShowAttachmentDetails,
  });

  final BackupSummary summary;
  final VoidCallback onShowDiaryDetails;
  final VoidCallback onShowAttachmentDetails;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return BackupPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const BackupSectionTitle(
            icon: Icons.inventory_2_outlined,
            title: '备份内容',
            subtitle: '日记、附件、音乐曲库、资料库（相册/视频库/文档库/其他附件）、网址收藏、软件安装包和密码库都会纳入备份。',
          ),
          const SizedBox(height: 14),
          Text(
            '共 ${summary.totalCount} 个文件 · ${formatBytes(summary.totalBytes)}',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final tiles = [
                BackupStatTile(
                  icon: Icons.auto_stories_rounded,
                  label: '日记',
                  value: '${summary.diaryCount}',
                  unit: '篇',
                  detail: formatBytes(summary.diaryBytes),
                ),
                BackupStatTile(
                  icon: Icons.attach_file_rounded,
                  label: '日记附件',
                  value: '${summary.attachmentCount}',
                  unit: '个',
                  detail: formatBytes(summary.attachmentBytes),
                ),
                BackupStatTile(
                  icon: Icons.audiotrack_outlined,
                  label: '音乐',
                  value: '${summary.musicCount}',
                  unit: '首',
                  detail: formatBytes(summary.musicBytes),
                ),
                BackupStatTile(
                  icon: Icons.photo_library_outlined,
                  label: '资料库',
                  value: '${summary.libraryCount}',
                  unit: '个',
                  detail: formatBytes(summary.libraryBytes),
                ),
                BackupStatTile(
                  icon: Icons.bookmarks_outlined,
                  label: '网址收藏',
                  value: summary.hasWebBookmarks ? '1' : '0',
                  unit: '份',
                  detail: summary.hasWebBookmarks
                      ? formatBytes(summary.webBookmarksBytes)
                      : '尚未添加',
                ),
                BackupStatTile(
                  icon: Icons.folder_special_outlined,
                  label: '托管文件',
                  value: '${summary.vaultFolderCount}',
                  unit: '个',
                  detail: summary.vaultFolderCount > 0
                      ? formatBytes(summary.vaultFolderBytes)
                      : '尚未添加',
                ),
                BackupStatTile(
                  icon: Icons.install_desktop_outlined,
                  label: '软件安装包',
                  value: '${summary.installerCount}',
                  unit: '个',
                  detail: summary.installerCount > 0
                      ? formatBytes(summary.installerBytes)
                      : '尚未归档',
                ),
                BackupStatTile(
                  icon: Icons.key_rounded,
                  label: '密码库',
                  value: summary.hasDatabase ? '1' : '0',
                  unit: '个',
                  detail: summary.hasDatabase
                      ? formatBytes(summary.databaseBytes)
                      : '尚未创建',
                ),
              ];
              // 8 个统计卡片曾是「单行 8 个 Expanded」，窗口在 780 附近时每格
              // 只剩 ~70px，数值行直接溢出。改成按宽度的网格：窄窗口一列、
              // 中等两列、常规四列（两行）。
              final columns = constraints.maxWidth >= 780
                  ? 4
                  : (constraints.maxWidth >= 480 ? 2 : 1);
              const gap = 12.0;
              final tileWidth =
                  (constraints.maxWidth - gap * (columns - 1)) / columns;
              return Wrap(
                spacing: gap,
                runSpacing: 10,
                children: [
                  for (final tile in tiles)
                    SizedBox(width: tileWidth, child: tile),
                ],
              );
            },
          ),
          if (summary.diaryCount > 0 || summary.attachmentCount > 0) ...[
            const SizedBox(height: 6),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                if (summary.diaryCount > 0)
                  TextButton.icon(
                    onPressed: onShowDiaryDetails,
                    icon: const Icon(
                      Icons.format_list_bulleted_rounded,
                      size: 16,
                    ),
                    label: Text('查看 ${summary.diaryCount} 篇日记明细'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                if (summary.attachmentCount > 0)
                  TextButton.icon(
                    onPressed: onShowAttachmentDetails,
                    icon: const Icon(Icons.attach_file_rounded, size: 16),
                    label: Text('查看 ${summary.attachmentCount} 个附件明细'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

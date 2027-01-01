import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../core/app_text_styles.dart';
import '../core/design_tokens.dart';
import '../core/file_icons.dart';
import '../models/library_bucket.dart';
import '../models/library_item.dart';

/// 资料库首页的类型总览：照片 / 视频 / 文档 / 其他文件 四张卡片。
///
/// 只负责展示与转发「进入某个类型」；条目加载、计数与最近条目都由页面提供。
class LibraryTypeOverview extends StatelessWidget {
  const LibraryTypeOverview({
    super.key,
    required this.counts,
    required this.recentByBucket,
    required this.pathOf,
    required this.onOpenBucket,
    this.thumbnailOf,
  });

  final Map<LibraryBucket, int> counts;

  /// 每个类型最近导入的几条（按 `importedAt` 倒序，页面取前 3）。
  final Map<LibraryBucket, List<LibraryItem>> recentByBucket;

  final String Function(LibraryItem item) pathOf;
  final ValueChanged<LibraryBucket> onOpenBucket;

  /// 视频缩略图；为空时视频只显示类型图标。
  final Future<Uint8List?> Function(LibraryItem item)? thumbnailOf;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final columns = width >= 1040 ? 4 : (width >= 680 ? 2 : 1);
        final spacing = AppSpacing.md;
        final cardWidth = (width - spacing * (columns - 1)) / columns;
        return SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: AppSpacing.md),
          child: Wrap(
            spacing: spacing,
            runSpacing: spacing,
            children: [
              for (final bucket in LibraryBucket.values)
                SizedBox(
                  width: cardWidth < 0 ? 0 : cardWidth,
                  child: _TypeCard(
                    bucket: bucket,
                    count: counts[bucket] ?? 0,
                    recent: recentByBucket[bucket] ?? const <LibraryItem>[],
                    pathOf: pathOf,
                    thumbnailOf: thumbnailOf,
                    onTap: () => onOpenBucket(bucket),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _TypeCard extends StatelessWidget {
  const _TypeCard({
    required this.bucket,
    required this.count,
    required this.recent,
    required this.pathOf,
    required this.thumbnailOf,
    required this.onTap,
  });

  final LibraryBucket bucket;
  final int count;
  final List<LibraryItem> recent;
  final String Function(LibraryItem item) pathOf;
  final Future<Uint8List?> Function(LibraryItem item)? thumbnailOf;
  final VoidCallback onTap;

  IconData _iconFor(LibraryBucket bucket) => switch (bucket) {
    LibraryBucket.photo => Icons.photo_library_outlined,
    LibraryBucket.video => Icons.video_library_outlined,
    LibraryBucket.document => Icons.description_outlined,
    LibraryBucket.attachment => Icons.attach_file_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
      borderRadius: BorderRadius.circular(AppRadii.md),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(_iconFor(bucket), size: 20, color: scheme.primary),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      bucket.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodyStrong(scheme)
                          .copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  Text(
                    '$count',
                    style: AppTextStyles.bodyStrong(scheme).copyWith(
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              if (recent.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  child: Text('暂无文件', style: AppTextStyles.bodyMuted(scheme)),
                )
              else
                Row(
                  children: [
                    for (var i = 0; i < recent.length && i < 3; i++) ...[
                      if (i > 0) const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: _RecentTile(
                          item: recent[i],
                          pathOf: pathOf,
                          thumbnailOf: thumbnailOf,
                        ),
                      ),
                    ],
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RecentTile extends StatelessWidget {
  const _RecentTile({
    required this.item,
    required this.pathOf,
    required this.thumbnailOf,
  });

  final LibraryItem item;
  final String Function(LibraryItem item) pathOf;
  final Future<Uint8List?> Function(LibraryItem item)? thumbnailOf;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadii.sm),
          child: SizedBox(
            height: 56,
            child: ColoredBox(
              color: scheme.surfaceContainerHighest,
              child: _buildPreview(scheme),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          item.fileName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTextStyles.caption(scheme),
        ),
      ],
    );
  }

  Widget _buildPreview(ColorScheme scheme) {
    if (item.isImage) {
      return Image.file(
        File(pathOf(item)),
        fit: BoxFit.cover,
        cacheWidth: 160,
        errorBuilder: (context, error, stackTrace) => _iconPreview(scheme),
      );
    }
    if (item.isVideo && thumbnailOf != null) {
      return FutureBuilder<Uint8List?>(
        future: thumbnailOf!(item),
        builder: (context, snapshot) {
          final bytes = snapshot.data;
          if (bytes != null && bytes.isNotEmpty) {
            return Image.memory(
              bytes,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (context, error, stackTrace) =>
                  _iconPreview(scheme),
            );
          }
          return _iconPreview(scheme);
        },
      );
    }
    return _iconPreview(scheme);
  }

  Widget _iconPreview(ColorScheme scheme) {
    return Center(
      child: Icon(
        attachmentIconFor(item.fileName),
        size: 24,
        color: scheme.primary.withValues(alpha: 0.8),
      ),
    );
  }
}

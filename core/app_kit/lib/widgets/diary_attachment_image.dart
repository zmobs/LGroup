import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../data/diary_attachment_markdown.dart';
import '../core/design_tokens.dart';

class DiaryAttachmentImage extends StatelessWidget {
  const DiaryAttachmentImage({
    super.key,
    required this.uri,
    required this.alt,
    required this.dataDirectory,
    required this.dateKey,
    required this.onOpenPath,
    this.libraryPaths = const <String, String>{},
  });

  final Uri uri;
  final String? alt;
  final String dataDirectory;

  /// 正文所属日期：附件链接相对当天的日期目录解析。
  final String dateKey;
  final Future<void> Function(String path) onOpenPath;

  /// `library://item/<id>` → 本地绝对路径；由日记页从已解析引用里传入。
  final Map<String, String> libraryPaths;

  @override
  Widget build(BuildContext context) {
    if (uri.scheme == 'http' || uri.scheme == 'https') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 420),
          child: Image.network(
            uri.toString(),
            fit: BoxFit.contain,
            errorBuilder: (context, error, stackTrace) =>
                _ImagePlaceholder(label: alt ?? uri.toString()),
          ),
        ),
      );
    }

    final libraryId = DiaryAttachmentMarkdown.parseLibraryItemId(
      uri.toString(),
    );
    final path = libraryId != null
        ? libraryPaths[libraryId]
        : DiaryAttachmentMarkdown.resolveLocalPath(
            dataDirectory,
            dateKey,
            uri.toString(),
          );
    final file = path == null ? null : File(path);
    if (file == null || !file.existsSync()) {
      return _ImagePlaceholder(
        label: libraryId != null ? '文件已不在资料库' : (alt ?? uri.toString()),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: GestureDetector(
        onTap: () => unawaited(onOpenPath(file.path)),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 420),
            child: Image.file(
              file,
              fit: BoxFit.contain,
              errorBuilder: (context, error, stackTrace) =>
                  _ImagePlaceholder(label: alt ?? p.basename(file.path)),
            ),
          ),
        ),
      ),
    );
  }
}

class _ImagePlaceholder extends StatelessWidget {
  const _ImagePlaceholder({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.broken_image_outlined,
              size: 16,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                '图片不可用：$label',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../models/web_bookmark.dart';
import '../services/plugins/bookmark_service.dart';

/// 网址收藏的站点图标：优先显示缓存在本地的 favicon，没有时退回首字母方块。
///
/// 组件自己订阅 [BookmarkService] 并在第一次构建时触发后台抓取，图标到手后原地
/// 刷新，父列表不需要为「图标晚一点才到」做额外处理。站点抓不到图标属于正常情况，
/// 保持首字母方块即可，不弹任何提示。
class BookmarkIconAvatar extends StatefulWidget {
  const BookmarkIconAvatar({
    super.key,
    required this.bookmark,
    required this.service,
    this.size = 26,
  });

  final WebBookmark bookmark;
  final BookmarkService service;
  final double size;

  @override
  State<BookmarkIconAvatar> createState() => _BookmarkIconAvatarState();
}

class _BookmarkIconAvatarState extends State<BookmarkIconAvatar> {
  late WebBookmark _bookmark = widget.bookmark;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_onServiceChanged);
    unawaited(widget.service.ensureIcon(_bookmark));
  }

  @override
  void didUpdateWidget(BookmarkIconAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      oldWidget.service.removeListener(_onServiceChanged);
      widget.service.addListener(_onServiceChanged);
    }
    if (oldWidget.bookmark.id != widget.bookmark.id ||
        oldWidget.bookmark.iconFileName != widget.bookmark.iconFileName ||
        oldWidget.bookmark.title != widget.bookmark.title ||
        oldWidget.bookmark.url != widget.bookmark.url) {
      _bookmark = widget.bookmark;
      unawaited(widget.service.ensureIcon(_bookmark));
    }
  }

  @override
  void dispose() {
    widget.service.removeListener(_onServiceChanged);
    super.dispose();
  }

  void _onServiceChanged() {
    final latest = _latest();
    if (latest == null ||
        (latest.iconFileName == _bookmark.iconFileName &&
            latest.title == _bookmark.title &&
            latest.url == _bookmark.url)) {
      return;
    }
    setState(() => _bookmark = latest);
  }

  WebBookmark? _latest() {
    for (final item in widget.service.bookmarks) {
      if (item.id == _bookmark.id) {
        return item;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final size = widget.size;
    final file = widget.service.iconFileFor(_bookmark);
    final fallback = _buildFallback(scheme, size);
    if (file == null) {
      return fallback;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadii.sm),
      child: Container(
        width: size,
        height: size,
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        child: Image.file(
          file,
          width: size,
          height: size,
          fit: BoxFit.contain,
          cacheWidth: (size * 3).round(),
          errorBuilder: (_, _, _) => fallback,
        ),
      ),
    );
  }

  Widget _buildFallback(ColorScheme scheme, double size) {
    final title = _bookmark.title.trim();
    final hasLetter = title.isNotEmpty;
    final letter = hasLetter ? String.fromCharCode(title.runes.first) : '';
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: hasLetter
          ? Text(
              letter.toUpperCase(),
              style: TextStyle(
                fontSize: size * 0.5,
                fontWeight: FontWeight.w700,
                height: 1,
                color: scheme.primary,
              ),
            )
          : Icon(
              Icons.language_rounded,
              size: size * 0.6,
              color: scheme.primary,
            ),
    );
  }
}

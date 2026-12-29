import 'dart:async';

import 'package:flutter/material.dart';

import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_app_kit/data/diary_search.dart';

/// 日记搜索弹窗：关键词跨天搜索当天正文与资料条目的额外文档。
///
/// 输入防抖 250ms，结果由 [DiarySearchService] 给出；点一条结果返回该
/// [DiarySearchHit]，由日记页负责跳日期并打开对应资料条目。
class DiarySearchDialog extends StatefulWidget {
  const DiarySearchDialog({super.key, required this.service});

  final DiarySearchService service;

  @override
  State<DiarySearchDialog> createState() => _DiarySearchDialogState();
}

class _DiarySearchDialogState extends State<DiarySearchDialog> {
  final TextEditingController _controller = TextEditingController();
  Timer? _debounce;
  List<DiarySearchHit> _hits = const <DiarySearchHit>[];
  bool _busy = false;
  bool _searched = false;
  String? _error;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(
      const Duration(milliseconds: 250),
      () => unawaited(_run(value)),
    );
  }

  Future<void> _run(String value) async {
    final query = value.trim();
    if (query.isEmpty) {
      setState(() {
        _hits = const <DiarySearchHit>[];
        _searched = false;
        _busy = false;
        _error = null;
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final hits = await widget.service.search(query);
      if (!mounted || _controller.text.trim() != query) {
        return;
      }
      setState(() {
        _hits = hits;
        _searched = true;
        _busy = false;
      });
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'DiarySearch',
        '搜索日记失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted || _controller.text.trim() != query) {
        return;
      }
      setState(() {
        _error = error.toString();
        _hits = const <DiarySearchHit>[];
        _searched = true;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      title: Row(
        children: [
          Icon(Icons.search_rounded, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          const Text('搜索日记'),
          const Spacer(),
          if (_busy)
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else if (_searched && _hits.isNotEmpty)
            Text(
              '${_hits.length} 条',
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
      content: SizedBox(
        width: 680,
        height: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              onChanged: _onChanged,
              onSubmitted: (value) => unawaited(_run(value)),
              textInputAction: TextInputAction.search,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                isDense: true,
                prefixIcon: Icon(Icons.search_rounded, size: 18),
                hintText: '搜索所有日记与资料文档…',
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Expanded(child: _buildResults(scheme)),
          ],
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

  Widget _buildResults(ColorScheme scheme) {
    if (_error != null) {
      return Center(
        child: Text(
          '搜索失败：$_error',
          style: TextStyle(fontSize: AppTextSizes.small, color: scheme.error),
        ),
      );
    }
    if (!_searched) {
      return Center(
        child: Text(
          '输入关键词搜索所有日记；资料条目的额外文档也会一起搜。',
          style: TextStyle(
            fontSize: AppTextSizes.small,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
          ),
        ),
      );
    }
    if (_hits.isEmpty) {
      return Center(
        child: Text(
          '没有找到包含「${_controller.text.trim()}」的内容。',
          style: TextStyle(
            fontSize: AppTextSizes.small,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
          ),
        ),
      );
    }
    return ListView.separated(
      itemCount: _hits.length,
      separatorBuilder: (_, _) => Divider(
        height: 1,
        color: scheme.outlineVariant.withValues(alpha: 0.35),
      ),
      itemBuilder: (context, index) => _buildHit(context, _hits[index]),
    );
  }

  /// 日期键 → 中文日期；解析失败时原样显示。
  String _dateLabel(String dateKey) {
    final date = DateTime.tryParse(dateKey);
    return date == null ? dateKey : formatChineseDate(date);
  }

  Widget _buildHit(BuildContext context, DiarySearchHit hit) {
    final scheme = Theme.of(context).colorScheme;
    final isDoc = hit.kind == DiarySearchHitKind.doc;
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      leading: Icon(
        isDoc ? Icons.description_outlined : Icons.article_outlined,
        size: 18,
        color: isDoc ? scheme.tertiary : scheme.onSurfaceVariant,
      ),
      title: Row(
        children: [
          Expanded(
            child: Text(
              hit.title.trim().isEmpty ? '未命名' : hit.title.trim(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
          ),
          if (isDoc && hit.docFileName != null) ...[
            const SizedBox(width: 6),
            Flexible(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: scheme.tertiary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadii.pill),
                ),
                child: Text(
                  hit.docFileName!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.tertiary,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _dateLabel(hit.dateKey),
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
              ),
            ),
            Text(
              hit.snippet,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      onTap: () => Navigator.of(context).pop(hit),
    );
  }
}

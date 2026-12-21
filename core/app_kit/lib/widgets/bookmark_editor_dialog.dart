import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../models/web_bookmark.dart';

/// 打开「添加 / 编辑网址」弹窗；用户取消时返回 null。
///
/// 新增与编辑共用同一个表单：传 [initial] 就是编辑已保存的书签（保留 id 与本地
/// 图标），不传就是新增。表单只负责校验与产出数据，落盘由调用方决定。
Future<WebBookmark?> showBookmarkEditorDialog(
  BuildContext context, {
  WebBookmark? initial,
}) {
  return showDialog<WebBookmark>(
    context: context,
    builder: (_) => BookmarkEditorDialog(initial: initial),
  );
}

/// 网址收藏的新增／编辑表单。
class BookmarkEditorDialog extends StatefulWidget {
  const BookmarkEditorDialog({super.key, this.initial});

  /// 为空表示新增；否则是正在编辑的书签。
  final WebBookmark? initial;

  @override
  State<BookmarkEditorDialog> createState() => _BookmarkEditorDialogState();
}

class _BookmarkEditorDialogState extends State<BookmarkEditorDialog> {
  late final TextEditingController _titleController = TextEditingController(
    text: widget.initial?.title ?? '',
  );
  late final TextEditingController _urlController = TextEditingController(
    text: widget.initial?.url ?? '',
  );

  String? _urlError;

  bool get _editing => widget.initial != null;

  @override
  void dispose() {
    _titleController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  void _submit() {
    final uri = normalizeWebUrl(_urlController.text);
    if (uri == null) {
      setState(() => _urlError = '请输入有效的网址，例如 https://example.com');
      return;
    }
    final title = _titleController.text.trim();
    final initial = widget.initial;
    final hostChanged =
        initial != null && normalizeWebUrl(initial.url)?.host != uri.host;
    Navigator.of(context).pop(
      WebBookmark(
        id: initial?.id ?? WebBookmark.newId(),
        title: title.isEmpty ? uri.host : title,
        url: uri.toString(),
        // 换了站点就不再沿用旧图标，交给 BookmarkService 重新抓。
        iconFileName: hostChanged ? null : initial?.iconFileName,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          Icon(
            _editing ? Icons.edit_outlined : Icons.add_link_rounded,
            size: 22,
          ),
          const SizedBox(width: AppSpacing.sm),
          Text(_editing ? '编辑网址' : '添加网址'),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _titleController,
              decoration: const InputDecoration(
                labelText: '名称（可选）',
                hintText: '例如：项目文档',
                helperText: '留空时自动使用域名',
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            TextField(
              controller: _urlController,
              autofocus: true,
              decoration: InputDecoration(
                labelText: '网址',
                hintText: 'example.com 或 https://example.com',
                errorText: _urlError,
                helperText: '保存后自动从网站抓取图标并缓存到本地',
                helperMaxLines: 2,
              ),
              onChanged: (_) {
                if (_urlError != null) {
                  setState(() => _urlError = null);
                }
              },
              onSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: _submit,
          icon: const Icon(Icons.check_rounded, size: 18),
          label: const Text('保存'),
        ),
      ],
    );
  }
}

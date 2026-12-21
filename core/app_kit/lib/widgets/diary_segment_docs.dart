import 'dart:io';

import 'package:flutter/material.dart';

import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../core/design_tokens.dart';
import '../core/file_icons.dart';
import '../core/formatters.dart';
import '../data/diary_segment_docs.dart';
import '../data/diary_repository.dart';

/// 资料条目的文档区：主文档 + 额外 Markdown 文档，像打开文件夹一样管理。
///
/// 资料条目是一个目录，`content.md` 是主文档（标题/状态/标签/主题挂在它头上，
/// 正文区编辑它），同目录下的其它 `*.md` 是额外文档。这里只负责额外文档的
/// 新建/打开/重命名/删除，以及「在文件夹中打开」；主文档的编辑入口仍然是
/// 弹窗顶部的正文输入框，避免两处同时改同一份文件。
class DiarySegmentDocs extends StatefulWidget {
  const DiarySegmentDocs({
    super.key,
    required this.segmentId,
    required this.repository,
    this.onChanged,
  });

  final String segmentId;
  final DiaryRepository repository;

  /// 文档增删改后回调，让编辑弹窗重建参考资料区（它要重新扫所有文档）。
  final VoidCallback? onChanged;

  @override
  State<DiarySegmentDocs> createState() => _DiarySegmentDocsState();
}

class _DiarySegmentDocsState extends State<DiarySegmentDocs> {
  String? _dateKey;
  List<DiarySegmentDoc> _docs = const [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(DiarySegmentDocs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.segmentId != widget.segmentId) {
      _load();
    }
  }

  Future<void> _load() async {
    final dateKey = await widget.repository.dateKeyForSegment(widget.segmentId);
    if (!mounted) {
      return;
    }
    if (dateKey == null) {
      setState(() {
        _dateKey = null;
        _docs = const <DiarySegmentDoc>[];
      });
      return;
    }
    final docs = await widget.repository.segmentDocs(dateKey, widget.segmentId);
    if (!mounted) {
      return;
    }
    setState(() {
      _dateKey = dateKey;
      _docs = docs;
    });
  }

  Future<void> _createDoc() async {
    final dateKey = _dateKey;
    if (dateKey == null || _busy) {
      return;
    }
    final name = await _promptName(
      title: '新建文档',
      initial: DiarySegmentDocNames.defaultStem,
      confirmLabel: '新建',
    );
    if (name == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final doc = await widget.repository.createSegmentDoc(
        dateKey,
        widget.segmentId,
        name: name,
      );
      if (!mounted) {
        return;
      }
      await _load();
      widget.onChanged?.call();
      if (!mounted) {
        return;
      }
      await _openDoc(doc);
    } on DiarySegmentDocException catch (error) {
      if (mounted) {
        context.showAppError(error.message);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _renameDoc(DiarySegmentDoc doc) async {
    final dateKey = _dateKey;
    if (dateKey == null || doc.isPrimary || _busy) {
      return;
    }
    final name = await _promptName(
      title: '重命名文档',
      initial: _stemOf(doc.fileName),
      confirmLabel: '重命名',
    );
    if (name == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.repository.renameSegmentDoc(
        dateKey,
        widget.segmentId,
        doc.fileName,
        name,
      );
      if (!mounted) {
        return;
      }
      await _load();
      widget.onChanged?.call();
    } on DiarySegmentDocException catch (error) {
      if (mounted) {
        context.showAppError(error.message);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _deleteDoc(DiarySegmentDoc doc) async {
    final dateKey = _dateKey;
    if (dateKey == null || doc.isPrimary || _busy) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '删除文档？',
      message: '将从这条资料里删除「${doc.title}」，文件本身会被移除，无法恢复。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.repository.deleteSegmentDoc(
        dateKey,
        widget.segmentId,
        doc.fileName,
      );
      if (!mounted) {
        return;
      }
      await _load();
      widget.onChanged?.call();
    } on DiarySegmentDocException catch (error) {
      if (mounted) {
        context.showAppError(error.message);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openDoc(DiarySegmentDoc doc) async {
    final dateKey = _dateKey;
    if (dateKey == null || doc.isPrimary || !mounted) {
      return;
    }
    String text;
    try {
      text = await widget.repository.readSegmentDoc(
        dateKey,
        widget.segmentId,
        doc.fileName,
      );
    } on DiarySegmentDocException catch (error) {
      if (mounted) {
        context.showAppError(error.message);
      }
      return;
    }
    if (!mounted) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => _DocEditorDialog(
        title: doc.title,
        initialText: text,
        repository: widget.repository,
        dateKey: dateKey,
        segmentId: widget.segmentId,
        doc: doc,
      ),
    );
    // 编辑器关闭后一律刷新：保存成功会改标题，取消则重新读一遍也无副作用。
    if (mounted) {
      await _load();
      widget.onChanged?.call();
    }
  }

  /// 在系统文件管理器里打开资料条目目录。
  Future<void> _openFolder() async {
    final dateKey = _dateKey;
    if (dateKey == null) {
      return;
    }
    final path = await widget.repository.segmentDirectoryPath(
      dateKey,
      widget.segmentId,
    );
    if (path == null || !mounted) {
      return;
    }
    try {
      if (Platform.isWindows) {
        await Process.run('explorer', <String>[path]);
      } else if (Platform.isMacOS) {
        await Process.run('open', <String>[path]);
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', <String>[path]);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Diary',
        '打开资料条目目录失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('无法打开文件夹：$error');
      }
    }
  }

  Future<String?> _promptName({
    required String title,
    required String initial,
    required String confirmLabel,
  }) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 360,
          child: TextField(
            controller: controller,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: '文件名',
              suffixText: '.md',
              helperText: '只用文件名，不支持子目录；重名会自动编号',
            ),
            onSubmitted: (_) =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
  }

  String _stemOf(String fileName) {
    if (fileName.toLowerCase().endsWith(DiarySegmentDocNames.extension)) {
      return fileName.substring(
        0,
        fileName.length - DiarySegmentDocNames.extension.length,
      );
    }
    return fileName;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final extraCount = _docs.where((doc) => !doc.isPrimary).length;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.folder_open_rounded, size: 15, color: scheme.primary),
              const SizedBox(width: 6),
              Text(
                '资料文档',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                extraCount == 0 ? '仅主文档' : '主文档 + $extraCount 份',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: '在文件夹中打开',
                onPressed: _busy || _dateKey == null ? null : _openFolder,
                icon: const Icon(Icons.drive_file_move_outline, size: 16),
                visualDensity: VisualDensity.compact,
              ),
              TextButton.icon(
                onPressed: _busy || _dateKey == null ? null : _createDoc,
                icon: const Icon(Icons.note_add_outlined, size: 16),
                label: const Text('新建文档'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
            ],
          ),
          if (_dateKey == null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '这个碎片还没有落盘，保存后即可新建文档。',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ),
            )
          else ...[
            for (final doc in _docs) _buildDocRow(context, doc),
            if (extraCount == 0)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '额外文档和主文档放在同一个文件夹里；图片、PDF 请用「参考资料」引用资料库，不复制进来。',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildDocRow(BuildContext context, DiarySegmentDoc doc) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Icon(
            doc.isPrimary
                ? Icons.article_outlined
                : attachmentIconFor(doc.fileName),
            size: 15,
            color: doc.isPrimary ? scheme.primary : scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: InkWell(
              onTap: doc.isPrimary ? null : () => _openDoc(doc),
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      doc.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        fontWeight: doc.isPrimary
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                  if (doc.isPrimary) ...[
                    const SizedBox(width: 6),
                    _DocChip(label: '主文档', scheme: scheme),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            formatBytes(doc.size),
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
          if (!doc.isPrimary)
            PopupMenuButton<String>(
              tooltip: '文档操作',
              icon: Icon(
                Icons.more_horiz_rounded,
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
              onSelected: (value) {
                if (value == 'rename') {
                  _renameDoc(doc);
                } else if (value == 'delete') {
                  _deleteDoc(doc);
                }
              },
              itemBuilder: (context) => const [
                PopupMenuItem<String>(value: 'rename', child: Text('重命名')),
                PopupMenuItem<String>(value: 'delete', child: Text('删除')),
              ],
            ),
        ],
      ),
    );
  }
}

class _DocChip extends StatelessWidget {
  const _DocChip({required this.label, required this.scheme});

  final String label;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          fontWeight: FontWeight.w600,
          color: scheme.primary,
        ),
      ),
    );
  }
}

/// 额外文档的编辑器：纯 Markdown，保存走原子写。
///
/// 主文档不在这里编辑——它的 segment 头由弹窗正文区维护，避免同一份文件
/// 出现两个编辑入口。
class _DocEditorDialog extends StatefulWidget {
  const _DocEditorDialog({
    required this.title,
    required this.initialText,
    required this.repository,
    required this.dateKey,
    required this.segmentId,
    required this.doc,
  });

  final String title;
  final String initialText;
  final DiaryRepository repository;
  final String dateKey;
  final String segmentId;
  final DiarySegmentDoc doc;

  @override
  State<_DocEditorDialog> createState() => _DocEditorDialogState();
}

class _DocEditorDialogState extends State<_DocEditorDialog> {
  late final TextEditingController _controller;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) {
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.repository.saveSegmentDoc(
        widget.dateKey,
        widget.segmentId,
        widget.doc.fileName,
        _controller.text,
      );
      if (mounted) {
        Navigator.of(context).pop();
      }
    } on DiarySegmentDocException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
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
          Icon(Icons.description_outlined, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Text(
            widget.doc.fileName,
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 680,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: TextField(
                controller: _controller,
                autofocus: true,
                expands: true,
                maxLines: null,
                textAlignVertical: TextAlignVertical.top,
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  height: 1.5,
                  fontFamily: 'Consolas',
                ),
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  hintText: '用 Markdown 写这份文档…',
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 6),
              Text(
                _error!,
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

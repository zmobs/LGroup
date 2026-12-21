import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../core/design_tokens.dart';
import '../core/file_icons.dart';
import '../data/diary_attachment_markdown.dart';
import '../data/diary_repository.dart';
import '../models/diary_library_reference.dart';
import '../services/library_service.dart';
import 'image_viewer_dialog.dart';

/// 碎片里的资料库引用区：列出这个碎片正文引用的文件，可以导入、打开、移除。
///
/// 文件本体都在资料库，碎片只保存 `library://item/<id>` 引用行；碎片被删，
/// 引用跟着消失，文件不受影响。
class DiarySegmentAttachments extends StatefulWidget {
  const DiarySegmentAttachments({
    super.key,
    required this.segmentId,
    required this.repository,
    required this.onAddReference,
    this.onRemoveLibraryReference,
  });

  final String segmentId;
  final DiaryRepository repository;

  /// 新增引用后把引用行交给调用方写进碎片正文。
  final Future<void> Function(String referenceLine) onAddReference;

  /// 移除资料库引用时传 target，由调用方删除正文里的那一行。
  final void Function(String target)? onRemoveLibraryReference;

  @override
  State<DiarySegmentAttachments> createState() =>
      _DiarySegmentAttachmentsState();
}

class _DiarySegmentAttachmentsState extends State<DiarySegmentAttachments> {
  String? _dateKey;
  List<DiaryLibraryReference> _libraryReferences = const [];
  bool _busy = false;

  /// 资料库根：仓储目录的上一级（`<数据目录>/library`）。
  late final LibraryService _library = LibraryService.sharedFor(
    widget.repository.dataDirectory.parent,
  );

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(DiarySegmentAttachments oldWidget) {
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
    setState(() => _dateKey = dateKey);
    if (dateKey == null) {
      setState(() {
        _libraryReferences = const [];
      });
      return;
    }
    final references = await _loadLibraryReferences(dateKey);
    if (!mounted) {
      return;
    }
    setState(() => _libraryReferences = references);
  }

  Future<List<DiaryLibraryReference>> _loadLibraryReferences(
    String dateKey,
  ) async {
    // 资料条目可以有多份文档：参考资料要从所有文档里扫，不能只看主文档。
    final texts = await widget.repository.segmentDocTexts(
      dateKey,
      widget.segmentId,
    );
    final body = texts.values.join('\n');
    if (!body.contains('library://item/')) {
      return const <DiaryLibraryReference>[];
    }
    try {
      await _library.ensureReady();
      final references = <DiaryLibraryReference>[];
      for (final line in body.split('\n')) {
        final parsed = DiaryAttachmentMarkdown.parseReferenceLine(line);
        if (parsed == null) {
          continue;
        }
        final itemId = DiaryAttachmentMarkdown.parseLibraryItemId(
          parsed.target,
        );
        if (itemId == null) {
          continue;
        }
        final item = await _library.itemById(itemId);
        references.add(
          DiaryLibraryReference(
            itemId: itemId,
            label: parsed.label,
            target: parsed.target,
            item: item,
          ),
        );
      }
      return references;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Diary',
        '读取碎片资料库引用失败',
        error: error,
        stackTrace: stackTrace,
      );
      return const <DiaryLibraryReference>[];
    }
  }

  Future<void> _addAttachments() async {
    final dateKey = _dateKey;
    if (_busy || dateKey == null) {
      return;
    }
    FilePickerResult? result;
    try {
      result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        dialogTitle: '选择碎片附件',
      );
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '打开碎片附件选择器失败',
        error: error,
        stackTrace: stackTrace,
      );
      _showError('无法打开文件选择器：$error');
      return;
    }
    if (result == null || result.files.isEmpty || !mounted) {
      return;
    }

    setState(() => _busy = true);
    final errors = <String>[];
    final newReferences = <DiaryLibraryReference>[];
    var added = 0;
    try {
      final paths = <String>[];
      for (final file in result.files) {
        final path = file.path;
        if (path == null) {
          errors.add('${file.name}：无法读取文件路径');
        } else {
          paths.add(path);
        }
      }
      if (paths.isNotEmpty) {
        final imported = await _library.importForDiary(paths);
        errors.addAll(imported.errors);
        for (final item in imported.items) {
          final target = DiaryAttachmentMarkdown.libraryTarget(item.id);
          await widget.onAddReference(
            DiaryAttachmentMarkdown.libraryReference(
              item.id,
              label: item.fileName,
              isImage: item.isImage,
            ),
          );
          newReferences.add(
            DiaryLibraryReference(
              itemId: item.id,
              label: item.fileName,
              target: target,
              item: item,
            ),
          );
          added++;
        }
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '添加碎片资料库附件失败',
        error: error,
        stackTrace: stackTrace,
      );
      errors.add('$error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
    if (mounted && newReferences.isNotEmpty) {
      setState(() {
        _libraryReferences = [..._libraryReferences, ...newReferences];
      });
    }
    if (!mounted) {
      return;
    }
    if (errors.isNotEmpty) {
      _showError(
        errors.length == 1
            ? errors.first
            : '有 ${errors.length} 个文件未能添加：${errors.first}',
      );
    } else if (added > 0) {
      _showMessage('已添加 $added 个资料库引用');
    }
  }

  Future<void> _removeLibraryReference(DiaryLibraryReference reference) async {
    if (_busy) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '移除资料库引用？',
      message: '只移除这个碎片里的一处引用，文件仍保留在${reference.item?.bucket.label ?? '资料库'}。',
      actionLabel: '移除引用',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    widget.onRemoveLibraryReference?.call(reference.target);
    setState(() {
      _libraryReferences = [
        for (final item in _libraryReferences)
          if (item.target != reference.target) item,
      ];
    });
    _showMessage('已移除引用，文件仍保留在资料库');
  }

  Future<void> _openLibraryReference(DiaryLibraryReference reference) async {
    final item = reference.item;
    if (item == null) {
      _showError('文件已不在资料库');
      return;
    }
    final path = _library.absolutePathOf(item);
    if (item.isImage) {
      await ImageViewerDialog.show(
        context,
        path: path,
        title: item.fileName,
        onOpenExternally: _openWithSystemApp,
      );
      return;
    }
    await _openWithSystemApp(path);
  }

  /// 用系统默认的打开方式处理文件，作为图片查看器的兜底出口。
  Future<void> _openWithSystemApp(String path) async {
    try {
      if (Platform.isWindows) {
        await Process.start('explorer.exe', [
          path,
        ], mode: ProcessStartMode.detached);
      } else if (Platform.isMacOS) {
        await Process.start('open', [path], mode: ProcessStartMode.detached);
      } else {
        await Process.start('xdg-open', [
          path,
        ], mode: ProcessStartMode.detached);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '用系统默认程序打开碎片附件失败',
        error: error,
        stackTrace: stackTrace,
      );
      _showError('无法打开文件：$error');
    }
  }

  /// 失败提示：走统一反馈入口，带错误色。
  void _showError(String message) {
    if (!mounted) {
      return;
    }
    context.showAppError(message);
  }

  /// 成功提示：走统一反馈入口。
  void _showMessage(String message) {
    if (!mounted) {
      return;
    }
    context.showAppMessage(message);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final totalCount = _libraryReferences.length;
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
              Icon(Icons.link_rounded, size: 15, color: scheme.primary),
              const SizedBox(width: 6),
              Text(
                '文件与引用',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                totalCount == 0 ? '暂无' : '$totalCount 个',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: _busy || _dateKey == null ? null : _addAttachments,
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('导入'),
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
                '这个碎片还没有落盘，保存后即可引用文件。',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ),
            )
          else if (totalCount == 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '文件都存放在资料库，这里只保存引用。',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ),
            )
          else ...[
            for (final reference in _libraryReferences)
              _buildLibraryRow(context, reference),
          ],
        ],
      ),
    );
  }

  Widget _buildLibraryRow(
    BuildContext context,
    DiaryLibraryReference reference,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final item = reference.item;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Icon(
            attachmentIconFor(item?.fileName ?? reference.label),
            size: 15,
            color: scheme.primary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: InkWell(
              onTap: item == null
                  ? null
                  : () => _openLibraryReference(reference),
              child: Text(
                reference.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: item == null ? scheme.error : scheme.onSurface,
                ),
              ),
            ),
          ),
          Text(
            item == null ? '缺失' : item.bucket.label,
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
          IconButton(
            tooltip: '移除引用',
            icon: const Icon(Icons.close_rounded, size: 15),
            color: scheme.onSurfaceVariant,
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: _busy ? null : () => _removeLibraryReference(reference),
          ),
        ],
      ),
    );
  }
}

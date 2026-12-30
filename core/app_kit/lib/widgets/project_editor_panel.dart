import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../data/editor_preferences.dart';
import '../core/formatters.dart';
import '../models/git_status.dart';
import 'app_loading.dart';
import 'code_editor.dart';
import 'empty_state.dart';
import 'git_file_badge.dart';
import '../core/design_tokens.dart';

class ProjectEditorPanel extends StatefulWidget {
  const ProjectEditorPanel({
    super.key,
    required this.selectedFile,
    required this.isImage,
    required this.selectedGitFile,
    required this.isDirty,
    required this.saving,
    required this.fileLoading,
    required this.fileError,
    required this.imageBytes,
    required this.controller,
    required this.focusNode,
    required this.onOpenHistory,
    required this.onReload,
    required this.onClose,
    required this.onSave,
    required this.onRefreshTree,
    required this.onTextChanged,
  });

  final String? selectedFile;
  final bool isImage;
  final GitFileStatus? selectedGitFile;
  final bool isDirty;
  final bool saving;
  final bool fileLoading;
  final String? fileError;
  final Uint8List? imageBytes;
  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onOpenHistory;
  final VoidCallback onReload;
  final VoidCallback onClose;
  final VoidCallback onSave;
  final VoidCallback onRefreshTree;
  final VoidCallback onTextChanged;

  @override
  State<ProjectEditorPanel> createState() => _ProjectEditorPanelState();
}

class _ProjectEditorPanelState extends State<ProjectEditorPanel> {
  late final ValueNotifier<bool> _showLineNumbers = ValueNotifier<bool>(
    EditorPreferences.instance.showLineNumbers,
  );

  String? get selectedFile => widget.selectedFile;
  bool get isImage => widget.isImage;
  GitFileStatus? get selectedGitFile => widget.selectedGitFile;
  bool get isDirty => widget.isDirty;
  bool get saving => widget.saving;
  bool get fileLoading => widget.fileLoading;
  String? get fileError => widget.fileError;
  Uint8List? get imageBytes => widget.imageBytes;
  TextEditingController get controller => widget.controller;
  FocusNode get focusNode => widget.focusNode;
  VoidCallback get onOpenHistory => widget.onOpenHistory;
  VoidCallback get onReload => widget.onReload;
  VoidCallback get onClose => widget.onClose;
  VoidCallback get onSave => widget.onSave;
  VoidCallback get onRefreshTree => widget.onRefreshTree;
  VoidCallback get onTextChanged => widget.onTextChanged;

  @override
  void dispose() {
    _showLineNumbers.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final path = widget.selectedFile;
    final hasFile = path != null;

    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 10, 10, 10),
            child: Row(
              children: [
                Icon(
                  hasFile
                      ? (isImage
                            ? Icons.image_outlined
                            : Icons.description_outlined)
                      : Icons.edit_note_rounded,
                  size: 17,
                  color: hasFile ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    hasFile ? p.basename(path) : '编辑器',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.bodyLarge,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                if (hasFile && selectedGitFile != null) ...[
                  const SizedBox(width: 8),
                  GitFileBadge(status: selectedGitFile!),
                ],
                if (hasFile) ...[
                  if (!isImage) ...[
                    const SizedBox(width: 4),
                    LineNumberToggleButton(controller: _showLineNumbers),
                    Text(
                      isDirty ? '未保存' : '已保存',
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        fontWeight: FontWeight.w500,
                        color: isDirty
                            ? scheme.tertiary
                            : scheme.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  IconButton(
                    onPressed: onOpenHistory,
                    icon: const Icon(Icons.history_rounded, size: 18),
                    tooltip: '查看文件历史',
                    visualDensity: VisualDensity.compact,
                  ),
                  IconButton(
                    onPressed: fileLoading ? null : onReload,
                    icon: const Icon(Icons.restart_alt_rounded, size: 18),
                    tooltip: '重新加载文件',
                    visualDensity: VisualDensity.compact,
                  ),
                  IconButton(
                    onPressed: fileLoading ? null : onClose,
                    icon: const Icon(Icons.close_rounded, size: 18),
                    tooltip: '关闭文件',
                    visualDensity: VisualDensity.compact,
                  ),
                  if (!isImage) ...[
                    const SizedBox(width: 4),
                    FilledButton.icon(
                      onPressed: isDirty && !saving ? onSave : null,
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 11,
                        ),
                      ),
                      icon: saving
                          ? SizedBox(
                              width: 14,
                              height: 14,
                              child: AppLoadingIndicator(
                                strokeWidth: 1.8,
                                color: scheme.onPrimary,
                              ),
                            )
                          : const Icon(Icons.save_outlined, size: 16),
                      label: const Text('保存'),
                    ),
                  ],
                ],
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(child: _buildBody(scheme)),
          if (hasFile && fileError == null && !fileLoading) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 8),
              child: Row(
                children: [
                  Text(
                    isImage
                        ? '图片 · ${formatBytes(imageBytes?.length ?? 0)}'
                        : '${_lineCount(controller.text)} 行 · '
                              '${controller.text.length} 字符',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                    ),
                  ),
                  const Spacer(),
                  Text(
                    isImage ? '滚轮缩放，拖动平移' : 'Ctrl + S 保存',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBody(ColorScheme scheme) {
    if (selectedFile == null) {
      return EmptyState(
        icon: Icons.text_snippet_outlined,
        title: '选择一个文件开始编辑',
        message: '在左侧文件树中选择文本文件或图片，内容会显示在这里。文本支持 Markdown、代码、配置等格式，图片支持 PNG、JPEG、GIF、WebP、BMP。',
        action: OutlinedButton.icon(
          onPressed: onRefreshTree,
          icon: const Icon(Icons.refresh_rounded, size: 17),
          label: const Text('刷新文件列表'),
        ),
      );
    }

    if (fileLoading) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: AppLoadingIndicator(size: AppLoadingSize.md, strokeWidth: 2.4),
        ),
      );
    }

    final error = fileError;
    if (error != null) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.insert_drive_file_outlined,
                  size: 34,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
                ),
                const SizedBox(height: 12),
                Text(
                  error,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    height: 1.6,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (isImage) {
      return _buildImagePreview(scheme);
    }

    return CodeEditor(
      controller: controller,
      focusNode: focusNode,
      showLineNumbersController: _showLineNumbers,
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
      style: TextStyle(
        fontSize: AppTextSizes.bodyLarge,
        height: 1.65,
        fontFamily: 'Consolas',
        fontFamilyFallback: const ['Microsoft YaHei', 'Segoe UI'],
        color: scheme.onSurface,
      ),
      onChanged: (_) => onTextChanged(),
    );
  }

  Widget _buildImagePreview(ColorScheme scheme) {
    final bytes = imageBytes;
    if (bytes == null) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: AppLoadingIndicator(size: AppLoadingSize.md, strokeWidth: 2.4),
        ),
      );
    }

    return ColoredBox(
      color: scheme.surfaceContainerLowest,
      child: InteractiveViewer(
        minScale: 0.2,
        maxScale: 8,
        child: SizedBox.expand(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Image.memory(
              bytes,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              errorBuilder: (context, error, stackTrace) {
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.broken_image_outlined,
                        size: 34,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '无法解码该图片格式',
                        style: TextStyle(
                          fontSize: AppTextSizes.body,
                          color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  int _lineCount(String text) {
    if (text.isEmpty) {
      return 0;
    }
    return '\n'.allMatches(text).length + 1;
  }
}

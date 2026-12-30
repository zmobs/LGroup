import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/app_feedback.dart';
import '../core/app_shortcuts.dart';
import '../core/design_tokens.dart';
import '../data/editor_preferences.dart';
import 'app_loading.dart';
import 'file_editor_session.dart';
import '../core/formatters.dart';
import 'code_editor.dart';

/// 外部文件查看与编辑面板，标签页与弹窗共用。
///
/// 面板只负责渲染 [FileEditorSession] 的状态，真正的内容与未保存标记
/// 留在会话里，标签被拖到别的分屏时也不会丢失。
class FileViewerPanel extends StatefulWidget {
  const FileViewerPanel({
    super.key,
    required this.session,
    this.onClose,
    this.onRequestMaximize,
    this.closeIcon = Icons.close_rounded,
    this.closeTooltip = '关闭',
    this.headerPadding = const EdgeInsets.fromLTRB(18, 12, 10, 10),
    this.showHeader = true,
    this.onDirtyChanged,
    this.onAddToLibrary,
    this.isPathInLibrary,
  });

  /// 当前面板对应的文件会话。
  final FileEditorSession session;

  final VoidCallback? onClose;

  /// 请求把当前文件移到主显示区域展示，回调参数为文件路径。
  final ValueChanged<String>? onRequestMaximize;
  final IconData closeIcon;
  final String closeTooltip;
  final EdgeInsetsGeometry headerPadding;

  /// 标签页里已经显示文件名时，可以隐藏顶栏只保留内容区。
  final bool showHeader;

  /// 未保存状态变化时的回调，标签页用它显示小圆点。
  final ValueChanged<bool>? onDirtyChanged;

  /// 右键菜单里的「加入资料库」；为空时不显示。
  final ValueChanged<String>? onAddToLibrary;

  /// 判断文件是否已经在资料库里，用于隐藏「加入资料库」；为空时按未加入处理。
  final Future<bool> Function(String path)? isPathInLibrary;

  @override
  State<FileViewerPanel> createState() => FileViewerPanelState();
}

class FileViewerPanelState extends State<FileViewerPanel> {
  bool _reportedDirty = false;
  bool _inLibrary = false;
  late final ValueNotifier<bool> _showLineNumbers = ValueNotifier<bool>(
    EditorPreferences.instance.showLineNumbers,
  );

  FileEditorSession get _session => widget.session;

  @override
  void initState() {
    super.initState();
    _session.addListener(_handleSessionChanged);
    _reportedDirty = _session.isDirty;
    unawaited(_session.load());
    unawaited(_refreshLibraryStatus());
  }

  @override
  void didUpdateWidget(FileViewerPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      oldWidget.session.removeListener(_handleSessionChanged);
      widget.session.addListener(_handleSessionChanged);
      _reportedDirty = widget.session.isDirty;
      unawaited(widget.session.load());
      unawaited(_refreshLibraryStatus());
    }
  }

  @override
  void dispose() {
    _session.removeListener(_handleSessionChanged);
    _showLineNumbers.dispose();
    // 这里不上报「已保存」：标签在分屏之间搬家时面板会重建，
    // 未保存状态由会话本身负责保留。
    super.dispose();
  }

  void _handleSessionChanged() {
    if (!mounted) {
      return;
    }
    setState(() {});
    _reportDirty();
  }

  void _reportDirty() {
    final dirty = _session.isDirty;
    if (dirty == _reportedDirty) {
      return;
    }
    _reportedDirty = dirty;
    widget.onDirtyChanged?.call(dirty);
  }

  Future<void> _save() async {
    final succeeded = await _session.save();
    if (!mounted) {
      return;
    }
    final error = _session.lastError;
    if (!succeeded || error != null) {
      context.showAppError(error ?? '保存失败');
    }
  }

  Future<void> _maximize() async {
    final onRequestMaximize = widget.onRequestMaximize;
    if (onRequestMaximize == null) {
      return;
    }
    if (_session.isDirty) {
      await _save();
      if (!mounted || _session.isDirty) {
        return;
      }
    }
    onRequestMaximize(_session.path);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return saveShortcut(
      onSave: _save,
      child: Focus(
        autofocus: false,
        child: Column(
          children: [
            if (widget.showHeader) ...[
              Padding(
                padding: widget.headerPadding,
                child: Row(
                  children: [
                    Icon(
                      _session.isImage
                          ? Icons.image_outlined
                          : Icons.description_outlined,
                      size: 18,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        p.basename(_session.path),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: AppTextSizes.title,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (_session.isText) ...[
                      Text(
                        _session.isDirty ? '未保存' : '已保存',
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          color: _session.isDirty
                              ? scheme.tertiary
                              : scheme.onSurfaceVariant.withValues(alpha: 0.7),
                        ),
                      ),
                      const SizedBox(width: 4),
                      LineNumberToggleButton(controller: _showLineNumbers),
                      const SizedBox(width: 4),
                      FilledButton.icon(
                        onPressed: _session.isDirty && !_session.saving
                            ? _save
                            : null,
                        icon: _session.saving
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
                      const SizedBox(width: 4),
                    ],
                    if (widget.onRequestMaximize != null)
                      IconButton(
                        onPressed: _session.loading || _session.saving
                            ? null
                            : () => unawaited(_maximize()),
                        icon: const Icon(Icons.open_in_full_rounded, size: 18),
                        tooltip: '在主显示区域打开',
                      ),
                    if (widget.onClose != null)
                      IconButton(
                        onPressed: widget.onClose,
                        icon: Icon(widget.closeIcon, size: 18),
                        tooltip: widget.closeTooltip,
                      ),
                  ],
                ),
              ),
              const Divider(height: 1),
            ],
            Expanded(child: _buildBody(scheme)),
            if (!_session.loading && _session.error == null) ...[
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 8),
                child: Row(
                  children: [
                    Text(
                      _session.isImage
                          ? '图片 · ${formatBytes(_session.imageBytes?.length ?? 0)}'
                          : '${_lineCount(_session.controller.text)} 行 · '
                                '${_session.controller.text.length} 字符',
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      _session.isImage ? '滚轮缩放，拖动平移' : 'Ctrl+S 保存，写入原文件',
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
      ),
    );
  }

  /// 图片区域的右键菜单：复制文件路径、加入资料库。
  Future<void> _showImageMenu(Offset position) async {
    final overlay = Overlay.of(context).context.findRenderObject();
    if (overlay is! RenderBox) {
      return;
    }
    final path = _session.path;
    final onAddToLibrary = widget.onAddToLibrary;
    // 已在资料库里的文件不再重复给出「加入资料库」。
    final inLibrary = onAddToLibrary != null && await _isPathInLibrary(path);
    if (!mounted) {
      return;
    }
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        position & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        const PopupMenuItem<String>(
          value: 'copy',
          child: Row(
            children: [
              Icon(Icons.content_copy_rounded, size: 16),
              SizedBox(width: 8),
              Text('复制文件路径'),
            ],
          ),
        ),
        if (onAddToLibrary != null && !inLibrary)
          const PopupMenuItem<String>(
            value: 'library',
            child: Row(
              children: [
                Icon(Icons.library_add_outlined, size: 16),
                SizedBox(width: 8),
                Text('加入资料库'),
              ],
            ),
          ),
      ],
    );
    if (!mounted || action == null) {
      return;
    }
    switch (action) {
      case 'copy':
        await _copyPath();
        break;
      case 'library':
        onAddToLibrary?.call(path);
        break;
      default:
        break;
    }
  }

  Future<bool> _isPathInLibrary(String path) async {
    final check = widget.isPathInLibrary;
    if (check == null) {
      return false;
    }
    return await check(path);
  }

  /// 判断当前文件是否已在资料库里，用于隐藏「加入资料库」。
  Future<void> _refreshLibraryStatus() async {
    final check = widget.isPathInLibrary;
    if (check == null) {
      return;
    }
    final inLibrary = await check(_session.path);
    if (!mounted || inLibrary == _inLibrary) {
      return;
    }
    setState(() => _inLibrary = inLibrary);
  }

  Future<void> _copyPath() async {
    final path = _session.path;
    await Clipboard.setData(ClipboardData(text: path));
    if (mounted) {
      context.showAppMessage('已复制路径：$path');
    }
  }

  /// 文本内容区的右键菜单，与图片区的菜单保持一致。
  List<CodeEditorMenuItem> get _textMenuItems => [
    CodeEditorMenuItem(
      label: '复制文件路径',
      onPressed: () => unawaited(_copyPath()),
    ),
    if (widget.onAddToLibrary != null && !_inLibrary)
      CodeEditorMenuItem(
        label: '加入资料库',
        onPressed: () => widget.onAddToLibrary?.call(_session.path),
      ),
  ];

  Widget _buildBody(ColorScheme scheme) {
    if (_session.loading) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: AppLoadingIndicator(size: AppLoadingSize.md, strokeWidth: 2.4),
        ),
      );
    }

    final error = _session.error;
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            error,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: AppTextSizes.body,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
            ),
          ),
        ),
      );
    }

    if (_session.isImage) {
      final bytes = _session.imageBytes;
      if (bytes == null) {
        return const Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: AppLoadingIndicator(
              size: AppLoadingSize.md,
              strokeWidth: 2.4,
            ),
          ),
        );
      }
      return GestureDetector(
        onSecondaryTapDown: (details) =>
            unawaited(_showImageMenu(details.globalPosition)),
        child: ColoredBox(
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
                ),
              ),
            ),
          ),
        ),
      );
    }

    return CodeEditor(
      controller: _session.controller,
      focusNode: _session.focusNode,
      showLineNumbersController: _showLineNumbers,
      contextMenuItems: _textMenuItems,
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
      style: TextStyle(
        fontSize: AppTextSizes.bodyLarge,
        height: 1.65,
        fontFamily: 'Consolas',
        fontFamilyFallback: const ['Microsoft YaHei', 'Segoe UI'],
        color: scheme.onSurface,
      ),
      onChanged: (_) {},
    );
  }

  int _lineCount(String text) {
    if (text.isEmpty) {
      return 0;
    }
    return '\n'.allMatches(text).length + 1;
  }
}

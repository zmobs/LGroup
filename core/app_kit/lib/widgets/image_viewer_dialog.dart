import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../core/design_tokens.dart';
import '../core/formatters.dart';
import '../services/project_file_service.dart';

/// 应用内置的图片查看器。
///
/// 以弹窗形式展示本地图片：滚轮缩放、拖动平移、一键还原，
/// 不再跳转系统默认的看图程序。仍然保留「用系统应用打开」作为兜底，
/// 方便用户用外部工具编辑或查看原图。
class ImageViewerDialog extends StatefulWidget {
  const ImageViewerDialog({
    super.key,
    required this.path,
    this.title,
    this.onOpenExternally,
  });

  /// 本地图片的绝对路径。
  final String path;

  /// 标题栏显示的名字，缺省时用文件名。
  final String? title;

  /// 回退到系统默认程序的回调；为空时不显示该按钮。
  final Future<void> Function(String path)? onOpenExternally;

  /// 打开内置图片查看器。
  static Future<void> show(
    BuildContext context, {
    required String path,
    String? title,
    Future<void> Function(String path)? onOpenExternally,
  }) {
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.72),
      builder: (context) => ImageViewerDialog(
        path: path,
        title: title,
        onOpenExternally: onOpenExternally,
      ),
    );
  }

  @override
  State<ImageViewerDialog> createState() => _ImageViewerDialogState();
}

class _ImageViewerDialogState extends State<ImageViewerDialog> {
  static const double _minScale = 0.2;
  static const double _maxScale = 8;

  final TransformationController _transformController =
      TransformationController();

  Uint8List? _bytes;
  String? _error;
  bool _loading = true;
  double _scale = 1;

  @override
  void initState() {
    super.initState();
    _transformController.addListener(_handleTransformChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    _transformController.removeListener(_handleTransformChanged);
    _transformController.dispose();
    super.dispose();
  }

  void _handleTransformChanged() {
    final scale = _transformController.value.getMaxScaleOnAxis();
    if ((scale - _scale).abs() < 0.001) {
      return;
    }
    setState(() => _scale = scale);
  }

  Future<void> _load() async {
    try {
      final bytes = await ProjectFileService.readImageFile(widget.path);
      if (!mounted) {
        return;
      }
      setState(() {
        _bytes = bytes;
        _loading = false;
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'ImageViewer',
        '读取图片失败：${widget.path}',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  void _zoomBy(double factor) {
    final matrix = _transformController.value.clone();
    final current = matrix.getMaxScaleOnAxis();
    if (current <= 0) {
      return;
    }
    final next = (current * factor).clamp(_minScale, _maxScale);
    final ratio = next / current;
    matrix.scaleByDouble(ratio, ratio, 1, 1);
    _transformController.value = matrix;
  }

  void _resetZoom() {
    _transformController.value = Matrix4.identity();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final media = MediaQuery.of(context);
    // 留出 40 的边距，窗口很小时也保证弹窗不会溢出屏幕。
    final width = math.min(1100.0, math.max(1.0, media.size.width - 80));
    final height = math.min(820.0, math.max(1.0, media.size.height - 80));
    final name = widget.title ?? p.basename(widget.path);

    return Dialog(
      backgroundColor: scheme.surfaceContainerLowest,
      insetPadding: const EdgeInsets.all(40),
      child: SizedBox(
        width: width,
        height: height,
        child: Column(
          children: [
            _buildHeader(scheme, name),
            const Divider(height: 1),
            Expanded(child: _buildBody(scheme)),
            const Divider(height: 1),
            _buildFooter(scheme),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(ColorScheme scheme, String name) {
    final bytes = _bytes;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
      child: Row(
        children: [
          Icon(Icons.image_outlined, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: AppTextSizes.title,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (bytes != null)
            Text(
              formatBytes(bytes.length),
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
              ),
            ),
          const SizedBox(width: 12),
          IconButton(
            onPressed: _loading ? null : () => _zoomBy(1 / 1.25),
            icon: const Icon(Icons.zoom_out_rounded, size: 18),
            tooltip: '缩小',
          ),
          IconButton(
            onPressed: _loading ? null : () => _zoomBy(1.25),
            icon: const Icon(Icons.zoom_in_rounded, size: 18),
            tooltip: '放大',
          ),
          IconButton(
            onPressed: _loading ? null : _resetZoom,
            icon: const Icon(Icons.fit_screen_rounded, size: 18),
            tooltip: '还原大小',
          ),
          const SizedBox(width: 4),
          if (widget.onOpenExternally != null)
            TextButton.icon(
              onPressed: () => unawaited(widget.onOpenExternally!(widget.path)),
              icon: const Icon(Icons.open_in_new_rounded, size: 16),
              label: const Text('用系统应用打开'),
            ),
          IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close_rounded, size: 18),
            tooltip: '关闭',
          ),
        ],
      ),
    );
  }

  Widget _buildBody(ColorScheme scheme) {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      );
    }

    final error = _error;
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.broken_image_outlined,
                size: 28,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
              ),
              const SizedBox(height: 10),
              Text(
                error,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
                ),
              ),
              if (widget.onOpenExternally != null) ...[
                const SizedBox(height: 12),
                TextButton.icon(
                  onPressed: () =>
                      unawaited(widget.onOpenExternally!(widget.path)),
                  icon: const Icon(Icons.open_in_new_rounded, size: 16),
                  label: const Text('用系统应用打开'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    final bytes = _bytes;
    if (bytes == null) {
      return const SizedBox.shrink();
    }

    return ColoredBox(
      color: scheme.surfaceContainerLowest,
      child: InteractiveViewer(
        transformationController: _transformController,
        minScale: _minScale,
        maxScale: _maxScale,
        child: SizedBox.expand(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Image.memory(
              bytes,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              errorBuilder: (context, error, stackTrace) => Center(
                child: Text(
                  '图片无法显示',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFooter(ColorScheme scheme) {
    final percent = (_scale * 100).round();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Row(
        children: [
          Text(
            '滚轮缩放，拖动平移',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
            ),
          ),
          const Spacer(),
          Text(
            '缩放 $percent%',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }
}

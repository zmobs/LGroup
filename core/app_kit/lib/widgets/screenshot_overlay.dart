import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_colors.dart';
import '../core/design_tokens.dart';

/// 截图浮层里点「完成」后要做的动作。
enum ScreenshotOverlayAction { save, copy }

/// 截图浮层的结果：原图像素坐标的选区 + 用户选择的动作。
@immutable
class ScreenshotOverlayResult {
  const ScreenshotOverlayResult({required this.crop, required this.action});

  /// 原图像素坐标的选区。
  final Rect crop;

  final ScreenshotOverlayAction action;
}

/// 打开 QQ 风格的整屏截图选区浮层。
///
/// 返回选区和动作；按 Esc / 右键 / 取消返回 null。
Future<ScreenshotOverlayResult?> showScreenshotOverlay(
  BuildContext context, {
  required ui.Image image,
}) {
  return Navigator.of(context, rootNavigator: true).push(
    PageRouteBuilder<ScreenshotOverlayResult>(
      opaque: true,
      barrierDismissible: false,
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (context, animation, secondaryAnimation) =>
          ScreenshotOverlay(image: image),
    ),
  );
}

/// 截图浮层的坐标换算：画面铺满整个浮层，显示坐标按比例折回原图像素。
///
/// 单独抽出来是为了便于单测（见 `test/screenshot_overlay_test.dart`）。
@immutable
class ScreenshotOverlayGeometry {
  const ScreenshotOverlayGeometry({
    required this.imageSize,
    required this.viewSize,
  });

  final Size imageSize;
  final Size viewSize;

  /// 显示坐标 1 像素对应多少原图像素。
  double get scaleX =>
      viewSize.width <= 0 ? 1 : imageSize.width / viewSize.width;

  double get scaleY =>
      viewSize.height <= 0 ? 1 : imageSize.height / viewSize.height;

  Offset toSourcePoint(Offset point) =>
      Offset(point.dx * scaleX, point.dy * scaleY);

  /// 把点夹到浮层范围内。
  Offset clampToView(Offset point) => Offset(
    point.dx.clamp(0.0, math.max(0.0, viewSize.width)).toDouble(),
    point.dy.clamp(0.0, math.max(0.0, viewSize.height)).toDouble(),
  );

  /// 把一个可能反向/越界的矩形整理成浮层内的正向矩形。
  Rect clampToViewRect(Rect rect) {
    final left = math.min(rect.left, rect.right);
    final top = math.min(rect.top, rect.bottom);
    final right = math.max(rect.left, rect.right);
    final bottom = math.max(rect.top, rect.bottom);
    return Rect.fromLTRB(
      left.clamp(0.0, math.max(0.0, viewSize.width)).toDouble(),
      top.clamp(0.0, math.max(0.0, viewSize.height)).toDouble(),
      right.clamp(0.0, math.max(0.0, viewSize.width)).toDouble(),
      bottom.clamp(0.0, math.max(0.0, viewSize.height)).toDouble(),
    );
  }

  /// 显示坐标的选区 → 原图像素矩形，向外取整、至少 1×1、不越过图片边界。
  Rect toSourceRect(Rect selection) {
    final maxX = imageSize.width.round();
    final maxY = imageSize.height.round();
    if (maxX <= 0 || maxY <= 0) {
      return Rect.zero;
    }
    final left = (selection.left * scaleX).floor();
    final top = (selection.top * scaleY).floor();
    final right = (selection.right * scaleX).ceil();
    final bottom = (selection.bottom * scaleY).ceil();
    final x0 = math.max(0, math.min(left, maxX - 1));
    final y0 = math.max(0, math.min(top, maxY - 1));
    final x1 = math.max(x0 + 1, math.min(right, maxX));
    final y1 = math.max(y0 + 1, math.min(bottom, maxY));
    return Rect.fromLTRB(
      x0.toDouble(),
      y0.toDouble(),
      x1.toDouble(),
      y1.toDouble(),
    );
  }
}

/// 截图选区浮层：拖拽框选、移动、八向缩放，带尺寸提示和工具条。
class ScreenshotOverlay extends StatefulWidget {
  const ScreenshotOverlay({super.key, required this.image});

  final ui.Image image;

  @override
  State<ScreenshotOverlay> createState() => _ScreenshotOverlayState();
}

/// 拖拽的语义：新建选区、整体移动，或抓住某条边/某个角。
enum _DragMode {
  none,
  create,
  move,
  top,
  bottom,
  left,
  right,
  topLeft,
  topRight,
  bottomLeft,
  bottomRight,
}

class _ScreenshotOverlayState extends State<ScreenshotOverlay> {
  /// 手柄的命中半径（显示像素）。
  static const double _handleHitRadius = 9;

  /// 选区最小边长（显示像素），再小就没法抓了。
  static const double _minSelection = 8;

  Rect? _selection;
  _DragMode _mode = _DragMode.none;
  Offset? _anchor;
  Rect? _selectionAtStart;
  Offset? _hover;
  late ScreenshotOverlayGeometry _geometry;

  /// 正在拖拽的指针；同时只处理一个。
  int? _activePointer;

  /// 本次按下是否真的拖动过（用来区分单击和拖拽）。
  bool _moved = false;

  /// 上一次单击的时间与位置，用于手动判双击。
  DateTime? _lastClickTime;
  Offset? _lastClickPosition;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF000000),
      child: LayoutBuilder(
        builder: (context, constraints) {
          _geometry = ScreenshotOverlayGeometry(
            imageSize: Size(
              widget.image.width.toDouble(),
              widget.image.height.toDouble(),
            ),
            viewSize: constraints.biggest,
          );
          final selection = _selection;
          return Focus(
            autofocus: true,
            onKeyEvent: _handleKey,
            child: MouseRegion(
              cursor: _cursorFor(selection, _hover),
              onHover: (event) => _setHover(event.localPosition),
              onExit: (_) => _setHover(null),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // 选区手势垫在最底层：工具条是上面的兄弟节点，点在工具条上
                  // 不会命中这里，避免点按钮时把选区重置掉。
                  Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: _handlePointerDown,
                    onPointerMove: _handlePointerMove,
                    onPointerUp: _handlePointerUp,
                    onPointerCancel: (_) => _finishDrag(),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        RawImage(
                          image: widget.image,
                          fit: BoxFit.fill,
                          filterQuality: FilterQuality.medium,
                        ),
                        IgnorePointer(
                          child: CustomPaint(
                            painter: _SelectionPainter(selection: selection),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (selection == null && _hover != null)
                    _buildMagnifier(_hover!),
                  if (selection != null)
                    ..._buildSelectionChrome(selection, constraints.biggest),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 拖拽
  // ---------------------------------------------------------------------------

  void _handlePointerDown(PointerDownEvent event) {
    if (event.buttons == kSecondaryMouseButton) {
      _cancel();
      return;
    }
    if (event.buttons != kPrimaryMouseButton || _activePointer != null) {
      return;
    }
    final point = _geometry.clampToView(event.localPosition);
    // 手动判双击：已有选区时双击直接保存（QQ 行为）。不用 onDoubleTap 是
    // 因为双击识别器会和紧接着的下一次拖拽抢手势。
    final lastTime = _lastClickTime;
    final lastPosition = _lastClickPosition;
    if (_selection != null &&
        lastTime != null &&
        lastPosition != null &&
        DateTime.now().difference(lastTime) <
            const Duration(milliseconds: 350) &&
        (point - lastPosition).distance < 24) {
      _confirm(ScreenshotOverlayAction.save);
      return;
    }
    _activePointer = event.pointer;
    _moved = false;
    final selection = _selection;
    if (selection == null) {
      setState(() {
        _mode = _DragMode.create;
        _anchor = point;
        _selection = Rect.fromPoints(point, point);
      });
      return;
    }
    final hit = _hitTest(selection, point);
    setState(() {
      _mode = hit ?? _DragMode.create;
      _anchor = point;
      _selectionAtStart = hit == null ? null : selection;
      if (hit == null) {
        // 点在选区外：直接开始新的框选，和 QQ 一致。
        _selection = Rect.fromPoints(point, point);
      }
    });
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointer) {
      return;
    }
    final anchor = _anchor;
    final mode = _mode;
    if (anchor == null || mode == _DragMode.none) {
      return;
    }
    final point = _geometry.clampToView(event.localPosition);
    if (!_moved && (point - anchor).distance > 3) {
      _moved = true;
    }
    final start = _selectionAtStart;
    setState(() {
      switch (mode) {
        case _DragMode.create:
          _selection = Rect.fromPoints(anchor, point);
        case _DragMode.move:
          if (start != null) {
            _selection = _clampRect(start.shift(point - anchor));
          }
        default:
          if (start != null) {
            _selection = _resizeRect(start, mode, point);
          }
      }
    });
  }

  void _handlePointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointer) {
      return;
    }
    if (!_moved) {
      _lastClickTime = DateTime.now();
      _lastClickPosition = event.localPosition;
    }
    _finishDrag();
  }

  void _finishDrag() {
    final selection = _selection;
    setState(() {
      _activePointer = null;
      _mode = _DragMode.none;
      _anchor = null;
      _selectionAtStart = null;
      // 手抖点一下不算选区，免得留下 1×1 的碎片。
      if (selection != null && (selection.width < 4 || selection.height < 4)) {
        _selection = null;
      }
    });
  }

  Rect _clampRect(Rect rect) {
    final view = _geometry.viewSize;
    final width = math.min(rect.width, view.width);
    final height = math.min(rect.height, view.height);
    final left = rect.left
        .clamp(0.0, math.max(0.0, view.width - width))
        .toDouble();
    final top = rect.top
        .clamp(0.0, math.max(0.0, view.height - height))
        .toDouble();
    return Rect.fromLTWH(left.toDouble(), top.toDouble(), width, height);
  }

  Rect _resizeRect(Rect start, _DragMode mode, Offset point) {
    var left = start.left;
    var top = start.top;
    var right = start.right;
    var bottom = start.bottom;
    switch (mode) {
      case _DragMode.left:
      case _DragMode.topLeft:
      case _DragMode.bottomLeft:
        left = math.min(point.dx, right - _minSelection);
      default:
        break;
    }
    switch (mode) {
      case _DragMode.right:
      case _DragMode.topRight:
      case _DragMode.bottomRight:
        right = math.max(point.dx, left + _minSelection);
      default:
        break;
    }
    switch (mode) {
      case _DragMode.top:
      case _DragMode.topLeft:
      case _DragMode.topRight:
        top = math.min(point.dy, bottom - _minSelection);
      default:
        break;
    }
    switch (mode) {
      case _DragMode.bottom:
      case _DragMode.bottomLeft:
      case _DragMode.bottomRight:
        bottom = math.max(point.dy, top + _minSelection);
      default:
        break;
    }
    return _geometry.clampToViewRect(Rect.fromLTRB(left, top, right, bottom));
  }

  /// 命中测试：角 > 边 > 选区内部。
  _DragMode? _hitTest(Rect selection, Offset point) {
    const radius = _handleHitRadius;
    final nearLeft = (point.dx - selection.left).abs() <= radius;
    final nearRight = (point.dx - selection.right).abs() <= radius;
    final nearTop = (point.dy - selection.top).abs() <= radius;
    final nearBottom = (point.dy - selection.bottom).abs() <= radius;
    final spanX =
        point.dx >= selection.left - radius &&
        point.dx <= selection.right + radius;
    final spanY =
        point.dy >= selection.top - radius &&
        point.dy <= selection.bottom + radius;
    if (nearLeft && nearTop) {
      return _DragMode.topLeft;
    }
    if (nearRight && nearTop) {
      return _DragMode.topRight;
    }
    if (nearLeft && nearBottom) {
      return _DragMode.bottomLeft;
    }
    if (nearRight && nearBottom) {
      return _DragMode.bottomRight;
    }
    if (nearTop && spanX) {
      return _DragMode.top;
    }
    if (nearBottom && spanX) {
      return _DragMode.bottom;
    }
    if (nearLeft && spanY) {
      return _DragMode.left;
    }
    if (nearRight && spanY) {
      return _DragMode.right;
    }
    if (selection.contains(point)) {
      return _DragMode.move;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // 鼠标、键盘
  // ---------------------------------------------------------------------------

  void _setHover(Offset? position) {
    if (_hover == position) {
      return;
    }
    setState(() => _hover = position);
  }

  MouseCursor _cursorFor(Rect? selection, Offset? hover) {
    if (selection == null || hover == null) {
      return SystemMouseCursors.precise;
    }
    return switch (_hitTest(selection, hover)) {
      _DragMode.topLeft ||
      _DragMode.bottomRight => SystemMouseCursors.resizeUpLeftDownRight,
      _DragMode.topRight ||
      _DragMode.bottomLeft => SystemMouseCursors.resizeUpRightDownLeft,
      _DragMode.top || _DragMode.bottom => SystemMouseCursors.resizeUpDown,
      _DragMode.left || _DragMode.right => SystemMouseCursors.resizeLeftRight,
      _DragMode.move => SystemMouseCursors.move,
      _ => SystemMouseCursors.precise,
    };
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      _cancel();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _confirm(ScreenshotOverlayAction.save);
      return KeyEventResult.handled;
    }
    if (HardwareKeyboard.instance.isControlPressed) {
      if (key == LogicalKeyboardKey.keyC) {
        _confirm(ScreenshotOverlayAction.copy);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyS) {
        _confirm(ScreenshotOverlayAction.save);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  /// 已经关掉浮层：防止「按钮 + 快捷键」在同一事件里 pop 两次。
  bool _closed = false;

  void _cancel() {
    if (_closed) {
      return;
    }
    _closed = true;
    Navigator.of(context).pop();
  }

  void _confirm(ScreenshotOverlayAction action) {
    final selection = _selection;
    if (selection == null || _closed) {
      return;
    }
    _closed = true;
    Navigator.of(context).pop(
      ScreenshotOverlayResult(
        crop: _geometry.toSourceRect(selection),
        action: action,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 辅助界面
  // ---------------------------------------------------------------------------

  List<Widget> _buildSelectionChrome(Rect selection, Size viewSize) {
    final source = _geometry.toSourceRect(selection);
    final label = '${source.width.round()} × ${source.height.round()}';
    final labelTop = selection.top >= 28
        ? selection.top - 26
        : selection.top + 6;
    final labelLeft = selection.left
        .clamp(0.0, math.max(0.0, viewSize.width - 120))
        .toDouble();
    final toolbarBelow = selection.bottom + 12 <= viewSize.height - 44;
    final toolbarTop = toolbarBelow
        ? selection.bottom + 8
        : math.max(8.0, selection.top - 44);
    final alignX = viewSize.width <= 0
        ? 0.0
        : (selection.center.dx / viewSize.width) * 2 - 1;
    return [
      Positioned(
        left: labelLeft,
        top: labelTop,
        child: IgnorePointer(
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xxs,
            ),
            decoration: BoxDecoration(
              color: AppColors.screenshotToolbar,
              borderRadius: BorderRadius.circular(AppRadii.xs),
            ),
            child: Text(
              label,
              style: const TextStyle(
                color: AppColors.screenshotToolbarText,
                fontSize: AppTextSizes.small,
              ),
            ),
          ),
        ),
      ),
      Positioned(
        left: AppSpacing.sm,
        right: AppSpacing.sm,
        top: toolbarTop,
        child: Align(alignment: Alignment(alignX, 0), child: _buildToolbar()),
      ),
    ];
  }

  Widget _buildToolbar() {
    return Material(
      color: AppColors.screenshotToolbar,
      elevation: 8,
      borderRadius: BorderRadius.circular(AppRadii.sm),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _OverlayToolButton(
              icon: Icons.content_copy_rounded,
              label: '复制',
              onPressed: () => _confirm(ScreenshotOverlayAction.copy),
            ),
            _OverlayToolButton(
              icon: Icons.check_rounded,
              label: '保存到资料库',
              onPressed: () => _confirm(ScreenshotOverlayAction.save),
            ),
            _OverlayToolButton(
              icon: Icons.close_rounded,
              label: '取消',
              onPressed: _cancel,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMagnifier(Offset hover) {
    const size = 108.0;
    const gap = 18.0;
    final view = _geometry.viewSize;
    var left = hover.dx + gap;
    if (left + size > view.width) {
      left = hover.dx - size - gap;
    }
    left = left.clamp(0.0, math.max(0.0, view.width - size)).toDouble();
    var top = hover.dy + gap;
    if (top + size > view.height) {
      top = hover.dy - size - gap;
    }
    top = top.clamp(0.0, math.max(0.0, view.height - size)).toDouble();
    final source = _geometry.toSourcePoint(hover);
    return Positioned(
      left: left,
      top: top,
      child: IgnorePointer(
        child: Container(
          width: size,
          decoration: BoxDecoration(
            color: AppColors.screenshotToolbar,
            border: Border.all(color: AppColors.screenshotHandle),
            borderRadius: BorderRadius.circular(AppRadii.xs),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: size,
                height: size,
                child: CustomPaint(
                  painter: _MagnifierPainter(
                    image: widget.image,
                    source: source,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
                child: Text(
                  '${source.dx.round()}, ${source.dy.round()}',
                  style: const TextStyle(
                    color: AppColors.screenshotToolbarText,
                    fontSize: AppTextSizes.small,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OverlayToolButton extends StatelessWidget {
  const _OverlayToolButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 16),
      label: Text(label),
      style: TextButton.styleFrom(
        foregroundColor: AppColors.screenshotToolbarText,
        textStyle: const TextStyle(fontSize: AppTextSizes.body),
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }
}

/// 选区外的压暗、选区边框与八个手柄。
class _SelectionPainter extends CustomPainter {
  const _SelectionPainter({required this.selection});

  final Rect? selection;

  @override
  void paint(Canvas canvas, Size size) {
    final selected = selection;
    if (selected == null || selected.isEmpty) {
      return;
    }
    final outside = Path.combine(
      PathOperation.difference,
      Path()..addRect(Offset.zero & size),
      Path()..addRect(selected),
    );
    canvas.drawPath(outside, Paint()..color = AppColors.screenshotScrim);
    canvas.drawRect(
      selected,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = AppColors.screenshotAccent,
    );
    for (final point in _handlePoints(selected)) {
      final handle = Rect.fromCenter(center: point, width: 8, height: 8);
      canvas.drawRect(handle, Paint()..color = AppColors.screenshotHandle);
      canvas.drawRect(
        handle,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = AppColors.screenshotAccent,
      );
    }
  }

  List<Offset> _handlePoints(Rect rect) => [
    rect.topLeft,
    Offset(rect.center.dx, rect.top),
    rect.topRight,
    Offset(rect.left, rect.center.dy),
    Offset(rect.right, rect.center.dy),
    rect.bottomLeft,
    Offset(rect.center.dx, rect.bottom),
    rect.bottomRight,
  ];

  @override
  bool shouldRepaint(_SelectionPainter oldDelegate) =>
      oldDelegate.selection != selection;
}

/// 光标处的像素放大镜。
class _MagnifierPainter extends CustomPainter {
  const _MagnifierPainter({required this.image, required this.source});

  final ui.Image image;

  /// 光标对应的原图像素坐标。
  final Offset source;

  static const double _zoom = 8;

  @override
  void paint(Canvas canvas, Size size) {
    final imageSize = Size(image.width.toDouble(), image.height.toDouble());
    final sampleSize = Size(size.width / _zoom, size.height / _zoom);
    var left = source.dx - sampleSize.width / 2;
    var top = source.dy - sampleSize.height / 2;
    left = left
        .clamp(0.0, math.max(0.0, imageSize.width - sampleSize.width))
        .toDouble();
    top = top
        .clamp(0.0, math.max(0.0, imageSize.height - sampleSize.height))
        .toDouble();
    final sample = Rect.fromLTWH(
      left,
      top,
      math.min(sampleSize.width, imageSize.width),
      math.min(sampleSize.height, imageSize.height),
    );
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF10131A),
    );
    if (sample.isEmpty) {
      return;
    }
    canvas.drawImageRect(
      image,
      sample,
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.none,
    );
    final crossX = (source.dx - sample.left) / sample.width * size.width;
    final crossY = (source.dy - sample.top) / sample.height * size.height;
    final line = Paint()
      ..color = AppColors.screenshotAccent.withValues(alpha: 0.85)
      ..strokeWidth = 1;
    canvas.drawLine(Offset(crossX, 0), Offset(crossX, size.height), line);
    canvas.drawLine(Offset(0, crossY), Offset(size.width, crossY), line);
  }

  @override
  bool shouldRepaint(_MagnifierPainter oldDelegate) =>
      oldDelegate.source != source || oldDelegate.image != image;
}

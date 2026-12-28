import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/dual_pane_keys.dart';

/// 应用级左右双屏的容器：左栏始终存在，右栏为空时退化成单屏。
///
/// 外层必须**一直**挂在主内容树里（单屏时 [right] 传 null），这样开关双屏
/// 时左栏子树的父级结构不变，已访问分区的状态不会被整体重建。
/// 中间分隔条可左右拖动。
///
/// 右栏是**固定基准宽的辅助窄栏**：默认 [rightWidth]（420），可在
/// `[minRightWidth]`（360，对齐插件页最小视窗）与 `[maxRightWidth]`（460，
/// 保证右栏始终落在 `viewportClass == xs`）之间拖动；窗口变宽/变窄时右栏
/// 宽度不变，由左栏吸收，插件因此只需针对一个确定的副屏形态适配。
class DualPaneFrame extends StatefulWidget {
  const DualPaneFrame({
    super.key,
    required this.left,
    this.right,
    this.rightWidth = 420,
    this.minRightWidth = 360,
    this.maxRightWidth = 460,
  });

  final Widget left;

  /// 右栏；null 表示单屏，只渲染 [left]。
  final Widget? right;

  /// 右栏默认宽度；默认 420，落在紧凑档（< 480）。
  final double rightWidth;

  /// 右栏最小宽度；默认 360，位于插件最小视窗，不触发横向滚动兜底。
  final double minRightWidth;

  /// 右栏最大宽度；默认 460，保证右栏始终是 `compact / xs` 档。
  final double maxRightWidth;

  @override
  State<DualPaneFrame> createState() => _DualPaneFrameState();
}

class _DualPaneFrameState extends State<DualPaneFrame> {
  static const double _dividerWidth = 6;
  static const double _minLeftWidth = 320;

  late double _rightWidth = widget.rightWidth.clamp(
    widget.minRightWidth,
    widget.maxRightWidth,
  );

  double _effectiveRightWidth(double maxWidth) {
    final availableMax = math.min(
      widget.maxRightWidth,
      maxWidth - _dividerWidth - _minLeftWidth,
    );
    final upper = math.max(widget.minRightWidth, availableMax);
    return _rightWidth
        .clamp(widget.minRightWidth, upper)
        .clamp(0.0, maxWidth)
        .toDouble();
  }

  void _onDrag(double delta, double maxWidth) {
    if (maxWidth <= 0) {
      return;
    }
    final availableMax = math.min(
      widget.maxRightWidth,
      maxWidth - _dividerWidth - _minLeftWidth,
    );
    final upper = math.max(widget.minRightWidth, availableMax);
    // 分隔条向右拖（delta > 0）压缩右栏，向左拖放大右栏。
    final next = (_rightWidth - delta).clamp(widget.minRightWidth, upper);
    if (next == _rightWidth) {
      return;
    }
    setState(() => _rightWidth = next);
  }

  @override
  Widget build(BuildContext context) {
    final right = widget.right;
    if (right == null) {
      return widget.left;
    }
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : widget.rightWidth + _minLeftWidth + _dividerWidth;
        final rightWidth = _effectiveRightWidth(maxWidth);
        return Row(
          key: const ValueKey('dual-pane-frame'),
          children: [
            Expanded(
              child: SizedBox(key: dualPaneLeftSlotKey, child: widget.left),
            ),
            Tooltip(
              message: '拖动调整右栏宽度',
              waitDuration: const Duration(milliseconds: 400),
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeLeftRight,
                child: GestureDetector(
                  key: const ValueKey('dual-pane-divider'),
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragUpdate: (details) =>
                      _onDrag(details.delta.dx, maxWidth),
                  child: SizedBox(
                    width: _dividerWidth,
                    child: Center(
                      child: Container(
                        width: 1,
                        color: scheme.outlineVariant.withValues(alpha: 0.6),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            SizedBox(
              key: dualPaneRightSlotKey,
              width: rightWidth,
              child: KeyedSubtree(
                key: const ValueKey('dual-pane-right-slot'),
                child: right,
              ),
            ),
          ],
        );
      },
    );
  }
}

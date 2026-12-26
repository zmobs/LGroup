import 'package:flutter/material.dart';

/// 应用级左右双屏的容器：左栏始终存在，右栏为空时退化成单屏。
///
/// 外层必须**一直**挂在主内容树里（单屏时 [right] 传 null），这样开关双屏
/// 时左栏子树的父级结构不变，已访问分区的状态不会被整体重建。
/// 中间分隔条可左右拖动，比例限制在 [minRatio] 与 [maxRatio] 之间。
/// 默认左宽右窄（左 62% / 右 38%）。
class DualPaneFrame extends StatefulWidget {
  const DualPaneFrame({
    super.key,
    required this.left,
    this.right,
    this.initialRatio = 0.62,
    this.minRatio = 0.45,
    this.maxRatio = 0.78,
  });

  final Widget left;

  /// 右栏；null 表示单屏，只渲染 [left]。
  final Widget? right;

  /// 初始左栏占比；默认左大右小。
  final double initialRatio;

  final double minRatio;
  final double maxRatio;

  @override
  State<DualPaneFrame> createState() => _DualPaneFrameState();
}

class _DualPaneFrameState extends State<DualPaneFrame> {
  static const int _flexBase = 1000;
  static const double _dividerWidth = 6;

  late double _ratio = widget.initialRatio.clamp(
    widget.minRatio,
    widget.maxRatio,
  );

  void _onDrag(double delta, double maxWidth) {
    if (maxWidth <= 0) {
      return;
    }
    final next = (_ratio + delta / maxWidth).clamp(
      widget.minRatio,
      widget.maxRatio,
    );
    if (next == _ratio) {
      return;
    }
    setState(() => _ratio = next);
  }

  @override
  Widget build(BuildContext context) {
    final right = widget.right;
    if (right == null) {
      return widget.left;
    }
    final scheme = Theme.of(context).colorScheme;
    final ratio = _ratio.clamp(widget.minRatio, widget.maxRatio);
    final leftFlex = (ratio * _flexBase).round();
    final rightFlex = _flexBase - leftFlex;

    return LayoutBuilder(
      builder: (context, constraints) {
        return Row(
          key: const ValueKey('dual-pane-frame'),
          children: [
            Expanded(flex: leftFlex, child: widget.left),
            Tooltip(
              message: '拖动调整左右宽度',
              waitDuration: const Duration(milliseconds: 400),
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeLeftRight,
                child: GestureDetector(
                  key: const ValueKey('dual-pane-divider'),
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragUpdate: (details) =>
                      _onDrag(details.delta.dx, constraints.maxWidth),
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
            Expanded(flex: rightFlex, child: right),
          ],
        );
      },
    );
  }
}

import 'package:flutter/widgets.dart';

/// 左右分栏槽位的全局定位点：供 CLI 截图按「左屏 / 右屏」裁剪区域。
final GlobalKey dualPaneLeftSlotKey = GlobalKey(
  debugLabel: 'dual-pane-left-slot-boundary',
);
final GlobalKey dualPaneRightSlotKey = GlobalKey(
  debugLabel: 'dual-pane-right-slot-boundary',
);

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';

/// 响应式矩阵测试的默认高度。
const double kPaneMatrixHeight = 720;

/// 副屏（右栏）固定基准窄栏的宽度集合：360–460，恒为 compact 档。
const List<double> kPaneSideTestWidths = <double>[360, 420, 460];

/// 按副屏窄栏宽度逐个泵入页面（`PaneRole.side`），断言无布局异常。
Future<void> expectSidePaneMatrix(
  WidgetTester tester,
  Widget Function(double width) build, {
  List<double> widths = kPaneSideTestWidths,
  double height = kPaneMatrixHeight,
  bool settle = false,
}) async {
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  for (final width in widths) {
    tester.view.physicalSize = Size(width, height);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PaneViewport(paneRole: PaneRole.side, child: build(width)),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
    expect(tester.takeException(), isNull, reason: '副屏宽度 $width 下出现布局异常');
  }
}

/// 按 [kPaneTestWidths] 逐个宽度泵入页面，断言无布局异常（overflow 等）。
///
/// 用法：
/// ```dart
/// await expectPaneLayoutMatrix(
///   tester,
///   (width) => PaneViewport(child: SomePage(key: ValueKey(width))),
/// );
/// ```
Future<void> expectPaneLayoutMatrix(
  WidgetTester tester,
  Widget Function(double width) build, {
  List<double> widths = kPaneTestWidths,
  double height = kPaneMatrixHeight,
  bool settle = false,
}) async {
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  for (final width in widths) {
    tester.view.physicalSize = Size(width, height);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: build(width))));
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
    expect(tester.takeException(), isNull, reason: '分栏宽度 $width 下出现布局异常');
  }
}

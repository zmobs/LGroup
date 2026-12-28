import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/theme.dart';

/// golden 截图的固定画布 Key：只截取该边界内的内容，排除窗口系统装饰。
const Key kGoldenSurfaceKey = ValueKey('golden-surface');

/// 常用视口：主屏常规 / 主屏宽屏 / 副屏窄栏（420）。
class GoldenViewport {
  const GoldenViewport(this.name, this.size);

  final String name;
  final Size size;
}

const GoldenViewport kGoldenMainWide = GoldenViewport(
  'main_wide',
  Size(1440, 900),
);
const GoldenViewport kGoldenMainMedium = GoldenViewport(
  'main_medium',
  Size(1000, 800),
);
const GoldenViewport kGoldenSideNarrow = GoldenViewport(
  'side_narrow',
  Size(420, 900),
);

/// golden 目前只在 Windows 维护：字体与字形渲染跨平台差异较大。
bool goldenPlatformSupported() => Platform.isWindows;

/// 以固定尺寸、固定主题、关闭动画的方式泵入被测界面，保证截图可复现。
///
/// 用法：
/// ```dart
/// await pumpGoldenSurface(
///   tester,
///   viewport: kGoldenSideNarrow,
///   child: PaneViewport(paneRole: PaneRole.side, child: MyPage()),
/// );
/// await expectGolden(tester, 'my_page_side_narrow.png');
/// ```
Future<void> pumpGoldenSurface(
  WidgetTester tester, {
  required Widget child,
  required GoldenViewport viewport,
  Brightness brightness = Brightness.light,
  double devicePixelRatio = 1.0,
}) async {
  final size = viewport.size;
  tester.view.physicalSize = Size(
    size.width * devicePixelRatio,
    size.height * devicePixelRatio,
  );
  tester.view.devicePixelRatio = devicePixelRatio;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  final theme = buildAppTheme(brightness);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          devicePixelRatio: devicePixelRatio,
          disableAnimations: true,
        ),
        child: Scaffold(
          backgroundColor: theme.scaffoldBackgroundColor,
          body: SizedBox(
            width: size.width,
            height: size.height,
            child: RepaintBoundary(
              key: kGoldenSurfaceKey,
              child: ColoredBox(
                color: theme.scaffoldBackgroundColor,
                child: child,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  // 不用 pumpAndSettle：页面可能包含持续动画；固定泵两帧避开入场动画。
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
  expect(tester.takeException(), isNull, reason: 'golden 渲染出现异常');
}

/// 断言当前 golden 画布与基线图一致；`--update-goldens` 时更新基线。
Future<void> expectGolden(WidgetTester tester, String fileName) {
  return expectLater(
    find.byKey(kGoldenSurfaceKey),
    matchesGoldenFile('goldens/ui/$fileName'),
  );
}

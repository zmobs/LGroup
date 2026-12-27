import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';

void main() {
  test('按分栏宽度切档位', () {
    expect(resolvePaneLayoutClass(360), PaneLayoutClass.compact);
    expect(resolvePaneLayoutClass(479.9), PaneLayoutClass.compact);
    expect(resolvePaneLayoutClass(480), PaneLayoutClass.medium);
    expect(resolvePaneLayoutClass(759.9), PaneLayoutClass.medium);
    expect(resolvePaneLayoutClass(760), PaneLayoutClass.expanded);
  });

  test('拖动分隔条时档位切换带迟滞', () {
    // 从 medium 往窄拖：需低于 480-30 才回 compact。
    expect(
      resolvePaneLayoutClass(460, previous: PaneLayoutClass.medium),
      PaneLayoutClass.medium,
    );
    expect(
      resolvePaneLayoutClass(440, previous: PaneLayoutClass.medium),
      PaneLayoutClass.compact,
    );
    // 从 compact 往宽拖：需到 480 才进 medium。
    expect(
      resolvePaneLayoutClass(460, previous: PaneLayoutClass.compact),
      PaneLayoutClass.compact,
    );
    expect(
      resolvePaneLayoutClass(480, previous: PaneLayoutClass.compact),
      PaneLayoutClass.medium,
    );
    // expanded 同理。
    expect(
      resolvePaneLayoutClass(740, previous: PaneLayoutClass.expanded),
      PaneLayoutClass.expanded,
    );
    expect(
      resolvePaneLayoutClass(720, previous: PaneLayoutClass.expanded),
      PaneLayoutClass.medium,
    );
  });

  testWidgets('PaneViewport 按局部约束暴露档位并随尺寸更新', (tester) async {
    PaneMetrics? readMetrics;
    Widget build(double width) => MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: 300,
            child: PaneViewport(
              child: Builder(
                builder: (context) {
                  readMetrics = PaneViewport.maybeOf(context);
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(build(380));
    expect(readMetrics!.isCompact, isTrue);
    expect(readMetrics!.width, 380);
    expect(readMetrics!.pageHorizontalInset, lessThan(30));
    expect(readMetrics!.paneRole, PaneRole.single);
    expect(readMetrics!.toPluginEnv()['pane'], 'single');

    await tester.pumpWidget(build(600));
    expect(readMetrics!.isMedium, isTrue);

    await tester.pumpWidget(build(820));
    expect(readMetrics!.isExpanded, isTrue);
  });

  testWidgets('metricsOf 无 PaneViewport 时按窗口尺寸降级', (tester) async {
    tester.view.physicalSize = const Size(520, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    PaneMetrics? readMetrics;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            readMetrics = PaneViewport.metricsOf(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(readMetrics!.isMedium, isTrue);
    expect(readMetrics!.layoutClassName, 'medium');
    expect(readMetrics!.toPluginEnv()['layoutClass'], 'medium');
  });

  testWidgets('PaneViewport 透传 paneRole 到 env.pane', (tester) async {
    PaneMetrics? readMetrics;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 420,
            height: 300,
            child: PaneViewport(
              paneRole: PaneRole.side,
              child: Builder(
                builder: (context) {
                  readMetrics = PaneViewport.maybeOf(context);
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      ),
    );
    expect(readMetrics!.paneRole, PaneRole.side);
    expect(readMetrics!.layoutClassName, 'compact');
    expect(readMetrics!.toPluginEnv()['pane'], 'side');
    expect(readMetrics!.toPluginEnv()['compact'], isTrue);
  });

  testWidgets('无 PaneViewport 时 maybeOf 返回 null', (tester) async {
    PaneMetrics? readMetrics;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            readMetrics = PaneViewport.maybeOf(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(readMetrics, isNull);
  });
}

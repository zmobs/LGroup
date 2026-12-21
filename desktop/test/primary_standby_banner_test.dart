import 'package:do_builder/screens/primary_standby_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('待机横幅提示移动主终端在线，并可手动进入分身模式', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PrimaryStandbyBanner(onEnterSatellite: () => taps++),
        ),
      ),
    );

    expect(find.textContaining('移动主终端在线并控制中'), findsOneWidget);
    expect(find.textContaining('待机主终端'), findsOneWidget);
    expect(find.text('进入分身模式'), findsOneWidget);

    await tester.tap(find.text('进入分身模式'));
    expect(taps, 1);
  });

  testWidgets('切换中或不允许进入时按钮禁用', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PrimaryStandbyBanner(
            onEnterSatellite: () => taps++,
            canEnter: false,
          ),
        ),
      ),
    );
    expect(find.text('进入分身模式'), findsNothing);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PrimaryStandbyBanner(
            onEnterSatellite: () => taps++,
            entering: true,
          ),
        ),
      ),
    );
    expect(find.text('切换中…'), findsOneWidget);
    await tester.tap(find.text('切换中…'));
    expect(taps, 0);
  });
}

import 'dart:io';

import 'package:do_builder/screens/brain_page.dart';
import 'package:dobuilder_app_kit/data/app_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;
  late AppConfig previousConfig;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('dobuilder_brain_page_');
    previousConfig = AppConfig.instance;
    // 配置指到临时目录：否则会读到开发机上的真实 config.json，
    // 已配好的源会让界面出现与断言无关的卡片。
    AppConfig.instance = AppConfig(
      rootDirectory: Directory(p.join(temp.path, 'config')),
    );
  });

  tearDown(() async {
    AppConfig.instance = previousConfig;
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  testWidgets('智能代理列出槽位与代理源区块', (tester) async {
    tester.view.physicalSize = const Size(1280, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: BrainPage(onRequestUnlock: () async => true)),
      ),
    );
    // 页面首屏读配置走真实文件 IO，加载态里有转圈动画；
    // pumpAndSettle 会一直有新帧而超时，改为让真实 IO 落地后再推帧。
    for (var i = 0; i < 30; i++) {
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    if (find.byType(CircularProgressIndicator).evaluate().isNotEmpty) {
      fail('页面停在加载态，未渲染出槽位与代理源');
    }

    expect(find.text('智能代理'), findsOneWidget);
    // 上部槽位网格：两个内置 agent 各一张卡，各带「请求记录」入口。
    expect(find.text('槽位'), findsOneWidget);
    expect(find.text('聊天理解'), findsOneWidget);
    expect(find.text('命令审核'), findsOneWidget);
    expect(find.text('请求记录'), findsNWidgets(2));
    // 下部代理源网格：空态提示 + 新增入口。
    expect(find.text('代理源'), findsOneWidget);
    expect(find.text('新增代理源'), findsOneWidget);
    // 没有源时不显示任何已绑定状态。
    expect(find.textContaining('已绑定'), findsNothing);
  });
}

import 'dart:io';

import 'package:lgroup/screens/brain_page.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/models/llm_source.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';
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

  void setViewport(WidgetTester tester) {
    tester.view.physicalSize = const Size(1280, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  /// 首屏读配置走真实文件 IO，加载态里有转圈动画；pumpAndSettle 会一直
  /// 有新帧而超时，改为让真实 IO 落地后再推帧。
  Future<void> pumpBrainPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PaneViewport(
            child: BrainPage(onRequestUnlock: () async => true),
          ),
        ),
      ),
    );
    for (var i = 0; i < 30; i++) {
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
        return;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    fail('页面停在加载态，未渲染出槽位与代理源');
  }

  testWidgets('智能代理列出槽位与代理源区块', (tester) async {
    setViewport(tester);
    await pumpBrainPage(tester);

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

  testWidgets('代理源以紧凑行展示在容器卡里，不再用等宽卡片网格', (tester) async {
    setViewport(tester);
    // 写配置走真实文件 IO，testWidgets 的 fake async 不会推进真实事件循环，
    // 必须放进 runAsync，否则整个用例会卡在这一步直到超时。
    await tester.runAsync(() async {
      await AppConfig.instance.writeLlmSource(
        const LlmSource(
          id: 'src-test-1',
          name: '测试源',
          baseUrl: 'https://api.example.com/v1',
          model: 'glm-5.3',
        ),
      );
      await AppConfig.instance.writeLlmSource(
        const LlmSource(
          id: 'src-test-2',
          name: '',
          baseUrl: 'http://localhost:8000',
          model: 'qwen2.5',
        ),
      );
    });
    await pumpBrainPage(tester);

    expect(find.text('测试源'), findsOneWidget);
    // 无名源按序号展示。
    expect(find.text('源 2'), findsOneWidget);
    expect(find.textContaining('api.example.com'), findsOneWidget);
    expect(find.textContaining('localhost:8000'), findsOneWidget);
    // 未配置 Key 的已填源展示为本地模型态。
    expect(find.textContaining('已配置'), findsNWidgets(2));
    // 空态提示不再出现。
    expect(find.textContaining('还没有代理源'), findsNothing);
    // 未绑定任何槽位时不显示绑定计数。
    expect(find.textContaining('已绑'), findsNothing);
  });

  testWidgets('智能代理在窄栏宽度下不溢出', (tester) async {
    tester.view.physicalSize = const Size(380, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await AppConfig.instance.writeLlmSource(
        const LlmSource(
          id: 'src-narrow-1',
          name: '窄栏代理源',
          baseUrl: 'https://api.example.com/v1',
          model: 'glm-5.3',
        ),
      );
    });
    await pumpBrainPage(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('智能代理'), findsOneWidget);
    expect(find.text('窄栏代理源'), findsOneWidget);
    expect(find.text('聊天理解'), findsOneWidget);
  });
}

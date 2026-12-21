import 'dart:io';

import 'package:dobuilder_app_kit/models/chat_models.dart';
import 'package:do_builder/screens/agent/agent_pairing_view.dart';
import 'package:dobuilder_app_kit/services/agent/agent_runtime.dart';
import 'package:dobuilder_app_kit/services/agent/agent_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/temp_dir.dart';

/// 分身首配面板的渲染守卫：粘贴框、按钮与「只贴码」的明确报错。
///
/// 这里不触发真实网络：解析失败的分支在调用服务前就返回，所以可以纯界面验证。
void main() {
  late Directory directory;
  late AgentRuntime runtime;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('agent_pairing_view_');
    runtime = AgentRuntime(settings: AgentSettings(directory));
  });

  tearDown(() async {
    await deleteTempDirectory(directory);
  });

  Future<void> pumpView(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentPairingView(runtime: runtime, onPaired: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('首配面板给出 6 位配对码入口与说明', (tester) async {
    await pumpView(tester);

    expect(find.text('绑定主终端'), findsOneWidget);
    expect(find.text('服务器地址'), findsOneWidget);
    expect(find.text('6 位配对码'), findsOneWidget);
    expect(find.text('粘贴'), findsOneWidget);
    expect(find.text('配对'), findsOneWidget);
    // 文案必须说清配对码从哪来：主力端的「终端」，不再指向已下线的设置路径。
    // 「终端」单独匹配会撞上标题「绑定主终端」，这里用完整句子锚定。
    expect(find.textContaining('在主力端的「终端」里找到这台设备'), findsOneWidget);
    // 分身也不配大模型：这段话解释了「为什么这里没有大模型设置」。
    expect(find.textContaining('任务由主终端解析后下发'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('默认预填服务器地址，日常只需输入 6 位数字', (tester) async {
    await pumpView(tester);

    final server = tester.widget<TextField>(find.byType(TextField).at(0));
    expect(server.controller?.text, kDefaultChatServerUrl);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('清空服务器地址后只贴 6 位码，明确提示缺少地址且不发起请求', (tester) async {
    await pumpView(tester);

    await tester.enterText(find.byType(TextField).at(0), '');
    await tester.enterText(find.byType(TextField).at(1), '123456');
    await tester.tap(find.text('配对'));
    await tester.pump();

    expect(find.textContaining('缺少服务器地址'), findsOneWidget);
    // 解析失败时不应进入「配对中」，按钮仍可用。
    expect(find.text('配对'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('乱填的内容给出格式提示', (tester) async {
    await pumpView(tester);

    await tester.enterText(
      find.byType(TextField).at(1),
      'https://example.com/pair',
    );
    await tester.tap(find.text('配对'));
    await tester.pump();

    expect(find.textContaining('配对码格式无法识别'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });
}

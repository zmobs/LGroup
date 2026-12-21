import 'package:dobuilder_app_kit/core/theme.dart';
import 'package:dobuilder_app_kit/models/llm_usage.dart';
import 'package:do_builder/screens/llm_trace_page.dart';
import 'package:dobuilder_app_kit/services/llm/llm_trace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

LlmTraceEntry _entry() {
  return LlmTraceEntry(
    id: 'trace_1',
    groupId: 'session-1',
    startedAt: DateTime(2026, 12, 7, 10, 30),
    durationMs: 812,
    source: '远程机器人',
    model: 'test-model',
    endpoint: 'https://api.example.com/v1/chat/completions',
    messages: const <Map<String, dynamic>>[
      {'role': 'system', 'content': '你是设备助手'},
      {'role': 'user', 'content': '这台机器的内存多大？'},
    ],
    tools: const <Map<String, dynamic>>[
      <String, dynamic>{
        'type': 'function',
        'function': <String, dynamic>{
          'name': 'device_info',
          'description': '读取设备信息',
          'parameters': <String, dynamic>{'type': 'object'},
        },
      },
    ],
    content: '本机内存 32 GB。',
    usage: const LlmUsage(
      inputTokens: 1200,
      outputTokens: 300,
      totalTokens: 1500,
    ),
  );
}

Future<void> _pumpPage(WidgetTester tester) async {
  // 默认 800x600 放不下整页详情，放大画布让「模型返回」等区块也参与布局。
  tester.view.physicalSize = const Size(1440, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: Scaffold(body: LlmTracePage(onBack: () {})),
    ),
  );
}

void main() {
  setUp(() async {
    await LlmTraceStore.instance.clear();
  });

  testWidgets('没有记录时展示空态', (tester) async {
    await _pumpPage(tester);
    await tester.pumpAndSettle();

    expect(find.text('还没有请求记录'), findsOneWidget);
  });

  testWidgets('选中记录后能看到 prompt、工具与模型返回', (tester) async {
    LlmTraceStore.instance.add(_entry());
    await _pumpPage(tester);
    await tester.pumpAndSettle();

    // 列表项：来源 + 模型 + 工具数
    expect(find.text('远程机器人'), findsOneWidget);
    expect(find.textContaining('test-model'), findsWidgets);

    // 详情：系统提示与用户指令原样展示
    expect(find.text('你是设备助手'), findsOneWidget);
    expect(find.text('这台机器的内存多大？'), findsOneWidget);
    expect(find.text('可用工具（1）'), findsOneWidget);
    expect(find.text('本机内存 32 GB。'), findsOneWidget);
    // 状态行与列表项都标出耗时
    expect(find.text('812 ms'), findsWidgets);
    // token 消耗：详情里的输入 / 输出 / 合计，以及列表项与汇总条
    expect(find.textContaining('输入 1.2k'), findsWidgets);
    expect(find.textContaining('输出 300'), findsWidgets);
    expect(find.textContaining('合计 1.5k'), findsOneWidget);
    expect(find.textContaining('1 次请求'), findsOneWidget);
  });

  testWidgets('失败记录展示错误原因', (tester) async {
    LlmTraceStore.instance.add(
      LlmTraceEntry(
        id: 'trace_failed',
        groupId: 'session-2',
        startedAt: DateTime(2026, 12, 7, 10, 31),
        durationMs: 20,
        source: '聊天室机器人',
        model: 'test-model',
        endpoint: 'https://api.example.com/v1/chat/completions',
        messages: const <Map<String, dynamic>>[
          {'role': 'user', 'content': '你好'},
        ],
        tools: const <Map<String, dynamic>>[],
        statusCode: 401,
        error: '大模型接口返回 401：invalid api key',
      ),
    );
    await _pumpPage(tester);
    await tester.pumpAndSettle();

    expect(find.textContaining('invalid api key'), findsWidgets);
    expect(find.text('成功'), findsNothing);
  });
}

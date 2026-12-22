import 'package:dobuilder_app_kit/models/agent_task_record.dart';
import 'package:dobuilder_app_kit/models/chat_models.dart';
import 'package:do_builder/screens/satellite_mode_console.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('分身控制台：空任务时显示等待提示与受控状态', (tester) async {
    final state = ValueNotifier<ChatPrimaryState>(
      const ChatPrimaryState(
        selfKind: ChatPrimaryState.kindDesktop,
        selfTerminalId: 'win_term',
        controllerKind: ChatPrimaryState.kindMobile,
        controllerTerminalId: 'harmony_term',
        mobileOnline: true,
        mode: ChatPrimaryState.modeSatellite,
        followState: 'satellite',
      ),
    );
    final feed = ValueNotifier<List<AgentTaskRecord>>(
      const <AgentTaskRecord>[],
    );
    addTearDown(() {
      state.dispose();
      feed.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: SatelliteModeConsole(primaryState: state, taskFeed: feed),
      ),
    );

    expect(find.text('分身模式'), findsOneWidget);
    expect(find.textContaining('受控于移动主终端'), findsOneWidget);
    expect(find.textContaining('不占分身实例'), findsOneWidget);
    expect(find.text('等待移动主终端下发任务…'), findsOneWidget);
  });

  testWidgets('分身控制台：只展示收到的任务与执行结果', (tester) async {
    final state = ValueNotifier<ChatPrimaryState>(
      const ChatPrimaryState(
        selfKind: ChatPrimaryState.kindDesktop,
        mode: ChatPrimaryState.modeSatellite,
        mobileOnline: true,
      ),
    );
    final feed = ValueNotifier<List<AgentTaskRecord>>(<AgentTaskRecord>[
      AgentTaskRecord(
        taskId: 'tsk_1',
        actionId: 'system.metrics',
        instruction: '看看内存',
        requesterId: 'term_mobile',
        status: AgentTaskStatus.success,
        note: '已完成',
        result: '{"ok":true,"memory":{"usedPercent":42}}',
        updatedAt: DateTime(2026, 12, 16, 10, 30),
        retryable: false,
      ),
    ]);
    addTearDown(() {
      state.dispose();
      feed.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: SatelliteModeConsole(primaryState: state, taskFeed: feed),
      ),
    );

    expect(find.text('system.metrics'), findsOneWidget);
    expect(find.text('已完成'), findsWidgets);
    expect(find.textContaining('"usedPercent":42'), findsOneWidget);
    // 分身控制台不展示聊天输入框与主终端导航。
    expect(find.byType(TextField), findsNothing);
    expect(find.text('聊天室'), findsNothing);
  });

  testWidgets('分身控制台：二次确认后可本地退出分身模式', (tester) async {
    var exitCalls = 0;
    final state = ValueNotifier<ChatPrimaryState>(
      const ChatPrimaryState(
        selfKind: ChatPrimaryState.kindDesktop,
        mode: ChatPrimaryState.modeSatellite,
        mobileOnline: true,
      ),
    );
    final feed = ValueNotifier<List<AgentTaskRecord>>(
      const <AgentTaskRecord>[],
    );
    addTearDown(() {
      state.dispose();
      feed.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: SatelliteModeConsole(
          primaryState: state,
          taskFeed: feed,
          onExit: () => exitCalls++,
        ),
      ),
    );

    await tester.tap(find.text('退出分身模式'));
    await tester.pumpAndSettle();
    expect(find.text('退出分身模式？'), findsOneWidget);
    expect(exitCalls, 0);

    await tester.tap(find.widgetWithText(FilledButton, '退出分身模式'));
    await tester.pumpAndSettle();
    expect(exitCalls, 1);
    // 等服务端响应兜底计时器触发，避免测试结束时还有挂起 timer。
    await tester.pump(const Duration(seconds: 5));
  });
}

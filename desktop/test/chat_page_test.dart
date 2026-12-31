import 'dart:io';

import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup/screens/chat_page.dart';
import 'package:lgroup_app_kit/services/chat/chat_credentials_store.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/app_catalog_host.dart';
import 'support/fake_chat_server.dart';
import 'support/temp_dir.dart';

/// 消息列表的 finder：左侧群组栏也是一个 ListView，用 key 把两者区分开。
final Finder _messageList = find.byKey(
  const ValueKey<String>('chatMessageList'),
);

void main() {
  setUpAll(() {
    // 聊天页测试连接本机假 Worker（真实 loopback WebSocket），
    // 不能用 flutter_test 默认的 HttpOverrides 假响应。
    HttpOverrides.global = null;
  });

  testWidgets('回车发送消息', (tester) async {
    final env = await _ChatTestEnv.create(tester);

    await tester.enterText(find.byType(TextField), '你好');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);

    expect(env.server.messageFrames, hasLength(1));
    expect(env.server.messageFrames.first['text'], '你好');
    await _finish(tester);
  });

  testWidgets('机器人结果卡按字段渲染，不显示原始键值文本', (tester) async {
    final env = await _ChatTestEnv.create(tester);
    env.server.pushMessage(
      text: '应用状态\n应用：workbuddy\n安装：已安装',
      fromId: 'bot_term_mac',
      fromName: 'Mac mini',
      kind: 'bot',
      isBot: true,
      card: {
        'type': 'app_status',
        'title': '应用状态',
        'subtitle': 'workbuddy',
        'tone': 'success',
        'fields': [
          {'label': '安装', 'value': '已安装'},
          {'label': '位置', 'value': '/Applications/WorkBuddy.app', 'mono': true},
        ],
      },
    );
    await _settle(tester);

    expect(find.text('应用状态'), findsOneWidget);
    expect(find.text('安装'), findsOneWidget);
    expect(find.text('已安装'), findsOneWidget);
    expect(find.text('/Applications/WorkBuddy.app'), findsOneWidget);
    expect(find.textContaining('应用：workbuddy'), findsNothing);
    await _finish(tester);
  });

  testWidgets('分身对话：群组作为根级分组常驻，默认群不可删除', (tester) async {
    final env = await _ChatTestEnv.create(tester, satelliteDialog: true);
    final now = DateTime.now().millisecondsSinceEpoch;
    env.server.pushTopics([
      {
        'id': 'top_1',
        'name': '发布 1.2',
        'status': 'open',
        'origin': 'manual',
        'nameSource': 'user',
        'appId': 'workbuddy',
        'actionId': 'workbuddy.run',
        'scopeType': 'project',
        'scopeId': 'prj_1',
        'projectId': 'prj_1',
        'participants': ['term_a'],
        'createdBy': 'term_a',
        'createdAt': now,
        'lastActiveAt': now,
      },
    ]);
    await _settle(tester);

    expect(find.text('执行目标'), findsOneWidget);
    expect(find.text('任务群'), findsOneWidget);
    expect(find.text('发布 1.2'), findsOneWidget);
    // 分身任务不展示大厅：大厅只在「智能对话」里。
    expect(find.text('大厅'), findsNothing);
    await _finish(tester);
  });

  testWidgets('群列表只显示任务群，自动主题不再出现', (tester) async {
    final env = await _ChatTestEnv.create(tester, satelliteDialog: true);
    final now = DateTime.now().millisecondsSinceEpoch;
    env.server.pushTopics([
      {
        'id': 'top_1',
        'name': '部署 mac mini',
        'status': 'open',
        'origin': 'auto',
        'nameSource': 'auto',
        'appId': '',
        'participants': ['term_a'],
        'createdBy': 'term_a',
        'createdAt': now,
        'lastActiveAt': now,
      },
      {
        'id': 'top_2',
        'name': '整理归档目录与旧备份',
        'status': 'open',
        'origin': 'manual',
        'nameSource': 'user',
        'appId': 'workbuddy',
        'actionId': 'workbuddy.run',
        'scopeType': 'project',
        'scopeId': 'prj_1',
        'projectId': 'prj_1',
        'participants': ['term_a'],
        'createdBy': 'term_a',
        'createdAt': now,
        'lastActiveAt': now,
      },
    ]);
    await _settle(tester);

    // 手工群进主列表；自动主题已退役，即使服务端还下发历史数据也不展示。
    expect(find.text('任务群'), findsOneWidget);
    expect(find.text('整理归档目录与旧备份'), findsOneWidget);
    expect(find.text('部署 mac mini'), findsNothing);
    expect(find.text('自动主题'), findsNothing);
    expect(find.text('展开'), findsNothing);

    // 窄窗口下顶部目标条收起，仍可从会话列表弹层切到任务群。
    tester.view.physicalSize = const Size(700, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('整理归档目录与旧备份'), findsOneWidget);
    await _finish(tester);
  });

  testWidgets('大厅可以随时 @ 分身（任务群的群内补全另测）', (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _ChatTestEnv.create(
      tester,
      topics: [
        {
          'id': 'top_1',
          'name': '发布 1.2',
          'status': 'open',
          'origin': 'manual',
          'nameSource': 'user',
          'appId': '',
          'participants': ['term_a'],
          'createdBy': 'term_a',
          'createdAt': now,
          'lastActiveAt': now,
        },
      ],
      bots: [
        {
          'id': 'bot_term_mac',
          'name': 'Mac mini',
          'type': 'remote',
          'ownerTerminalId': 'term_mac',
          'kind': 'satellite',
          'capabilities': <String>['device.info'],
          'online': true,
        },
      ],
    );

    // 大厅没有群名单限制：点一下 @ 就能补全分身。
    await tester.enterText(find.byType(TextField), '@');
    await _settle(tester);
    expect(find.text('@Mac mini'), findsOneWidget);

    await tester.tap(find.text('@Mac mini'));
    await _settle(tester);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '@Mac mini ',
    );

    await _finish(tester);
  });

  testWidgets('任务群只补全群内助手', (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _ChatTestEnv.create(
      tester,
      satelliteDialog: true,
      devices: [
        {
          'terminalId': 'sat_1',
          'botId': 'bot_sat',
          'name': 'Mac mini',
          'kind': 'satellite',
          'online': true,
          'ready': true,
          'capabilities': ['app.invoke'],
        },
      ],
      bots: [
        {
          'id': 'bot_term_mac',
          'name': 'Mac mini',
          'type': 'remote',
          'ownerTerminalId': 'term_mac',
          'kind': 'satellite',
          'capabilities': <String>['device.info'],
          'online': true,
        },
      ],
      topics: [
        {
          'id': 'top_1',
          'name': '发布 1.2',
          'status': 'open',
          'origin': 'manual',
          'nameSource': 'user',
          'appId': 'workbuddy',
          'actionId': 'workbuddy.run',
          'scopeType': 'project',
          'scopeId': 'prj_1',
          'projectId': 'prj_1',
          'participants': ['term_a'],
          'createdBy': 'term_a',
          'createdAt': now,
          'lastActiveAt': now,
        },
      ],
    );
    await _settle(tester);

    await tester.tap(find.text('发布 1.2'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField), '@');
    await _settle(tester);
    // Mac mini 不在群名单里：补全候选不出现。
    expect(find.text('@Mac mini'), findsNothing);
    await _finish(tester);
  });

  testWidgets('新建任务群：智能应用、动作与工程/分组必填', (tester) async {
    final env = await _ChatTestEnv.create(
      tester,
      satelliteDialog: true,
      devices: [
        {
          'terminalId': 'sat_1',
          'botId': 'bot_sat',
          'name': 'Mac mini',
          'kind': 'satellite',
          'online': true,
          'ready': true,
          'capabilities': ['app.invoke'],
          'capabilitySpecs': [
            {
              'id': 'app.invoke',
              'write': true,
              'risk': 'standard',
              'parameters': {'type': 'object'},
              'actions': [
                {
                  'id': 'workbuddy.run',
                  'description': 'WorkBuddy · 执行任务',
                  'remoteSession': true,
                  'sessionResume': true,
                  'projectDirectory': true,
                  'parameters': {
                    'type': 'object',
                    'required': ['instruction'],
                    'properties': {
                      'instruction': {'type': 'string'},
                    },
                  },
                },
              ],
            },
          ],
        },
      ],
    );

    await tester.tap(find.byTooltip('新建会话'));
    await _settle(tester);
    await tester.tap(find.text('任务群').last);
    await _settle(tester, rounds: 10);
    expect(find.byType(AlertDialog), findsOneWidget);

    expect(find.text('智能应用'), findsOneWidget);
    expect(find.text('动作'), findsOneWidget);
    expect(find.text('工程分组'), findsOneWidget);
    expect(find.text('工程'), findsOneWidget);
    expect(find.text('参与分身（至少一个）'), findsOneWidget);

    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '发布 1.2',
    );
    await tester.tap(find.text('创建'));
    await _settle(tester);
    // 默认勾选的是本机 self（term_a），假环境里没有它的能力清单，所以先卡在应用。
    expect(find.textContaining('任务群必须选择'), findsOneWidget);
    expect(env.server.topicCreateFrames, isEmpty);

    await tester.tap(find.text('取消'));
    await _settle(tester);
    await _finish(tester);
  });

  testWidgets('任务群未完成绑定时提示先编辑，不能发送', (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _ChatTestEnv.create(
      tester,
      satelliteDialog: true,
      topics: [
        {
          'id': 'top_1',
          'name': '历史群',
          'status': 'open',
          'origin': 'manual',
          'nameSource': 'user',
          'appId': '',
          'participants': ['term_a'],
          'createdBy': 'term_a',
          'createdAt': now,
          'lastActiveAt': now,
        },
      ],
    );
    await _settle(tester);

    await tester.tap(find.text('历史群'));
    await _settle(tester);
    expect(find.textContaining('任务群未完成绑定'), findsWidgets);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.enabled, isFalse);
    await _finish(tester);
  });

  testWidgets('新建远程应用会话：只选一台执行终端，应用与项目必填', (tester) async {
    final env = await _ChatTestEnv.create(
      tester,
      satelliteDialog: true,
      devices: [
        {
          'terminalId': 'sat_1',
          'botId': 'bot_sat',
          'name': 'Mac mini',
          'kind': 'satellite',
          'online': true,
          'ready': true,
          'capabilities': ['app.invoke'],
          'capabilitySpecs': [
            {
              'id': 'app.invoke',
              'write': true,
              'risk': 'standard',
              'parameters': {'type': 'object'},
              'actions': [
                {
                  'id': 'workbuddy.run',
                  'description': 'WorkBuddy · 执行任务',
                  'remoteSession': true,
                  'sessionResume': true,
                  'projectDirectory': true,
                  'parameters': {
                    'type': 'object',
                    'required': ['instruction'],
                    'properties': {
                      'instruction': {'type': 'string'},
                    },
                  },
                },
              ],
            },
          ],
        },
      ],
    );

    await tester.tap(find.byTooltip('新建会话'));
    await _settle(tester);
    await tester.tap(find.text('分身任务').last);
    await _settle(tester, rounds: 10);

    expect(find.text('新建分身任务'), findsOneWidget);
    // 复杂任务只有一台执行终端，没有多选成员；也不再让用户选动作与参数。
    expect(find.text('执行终端（一台）'), findsOneWidget);
    expect(find.text('应用'), findsOneWidget);
    expect(find.text('动作'), findsNothing);
    expect(find.text('运行参数'), findsNothing);
    expect(find.text('可对话'), findsWidgets);
    expect(find.text('参与终端（至少一个）'), findsNothing);

    // 没有可绑定项目时不允许创建，提示的是项目缺失而不是终端/应用。
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '修 workbuddy 的 bug',
    );
    await tester.tap(find.text('创建'));
    await _settle(tester);
    expect(find.text('分身任务必须选择工程或分组'), findsOneWidget);
    expect(env.server.topicCreateFrames, isEmpty);
    // 对话框留在原地（校验失败），先关掉再收尾，避免挂起的路由动画计时器。
    await tester.tap(find.text('取消'));
    await _settle(tester);
    await _finish(tester);
  });

  testWidgets('新建远程应用会话：任务名称是可选的，排在绑定项之后', (tester) async {
    await _ChatTestEnv.create(
      tester,
      satelliteDialog: true,
      devices: [
        {
          'terminalId': 'sat_1',
          'botId': 'bot_sat',
          'name': 'Mac mini',
          'kind': 'satellite',
          'online': true,
          'ready': true,
          'capabilities': ['app.invoke'],
          'capabilitySpecs': [
            {
              'id': 'app.invoke',
              'write': true,
              'risk': 'standard',
              'parameters': {'type': 'object'},
              'actions': [
                {
                  'id': 'workbuddy.run',
                  'description': 'WorkBuddy · 执行任务',
                  'remoteSession': true,
                  'sessionResume': true,
                  'projectDirectory': true,
                  'parameters': {
                    'type': 'object',
                    'required': ['instruction'],
                    'properties': {
                      'instruction': {'type': 'string'},
                    },
                  },
                },
              ],
            },
          ],
        },
      ],
    );

    await tester.tap(find.byTooltip('新建会话'));
    await _settle(tester);
    await tester.tap(find.text('分身任务').last);
    await _settle(tester, rounds: 10);

    // 名称明确写成可选，并说明留空会怎么生成。
    expect(find.text('任务名称（可选）'), findsOneWidget);
    expect(find.text('留空自动按「应用 · 项目」生成'), findsOneWidget);
    expect(find.text('任务名称（可留空）'), findsNothing);

    // 能力卡片展示动作中文名与对话参数，不暴露 workbuddy.run 这种 id。
    expect(find.text('执行 WorkBuddy 任务'), findsOneWidget);
    expect(find.text('workbuddy.run'), findsNothing);
    expect(find.text('可对话'), findsOneWidget);
    expect(find.textContaining('instruction'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await _settle(tester);
    await _finish(tester);
  });

  testWidgets('新建远程应用会话：没有可用执行终端时说明原因并禁用创建', (tester) async {
    final env = await _ChatTestEnv.create(tester, satelliteDialog: true);

    await tester.tap(find.byTooltip('新建会话'));
    await _settle(tester);
    await tester.tap(find.text('分身任务').last);
    await _settle(tester, rounds: 10);

    // 不再摆一张只剩名称输入框的表单：直接说清卡在哪一层。
    expect(find.text('现在还不能创建分身任务'), findsOneWidget);
    expect(find.textContaining('还没有分身接入'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      findsNothing,
    );
    // 建不出来就别让用户点了再报「必须选择执行终端、应用和动作」。
    final create = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '创建'),
    );
    expect(create.onPressed, isNull);
    expect(env.server.topicCreateFrames, isEmpty);

    await tester.tap(find.text('取消'));
    await _settle(tester);
    await _finish(tester);
  });

  testWidgets('新建远程应用会话：在线分身没有调用应用时点名设备与原因', (tester) async {
    // 真实场景：终端显示 Mac mini 在线，但它跑的是无头 Agent，没有 app.invoke。
    // 空态必须说清「在线 ≠ 能执行复杂任务」，而不是笼统地说没有终端。
    await _ChatTestEnv.create(
      tester,
      satelliteDialog: true,
      devices: <Map<String, dynamic>>[
        <String, dynamic>{
          'terminalId': 'term_mac',
          'botId': 'bot_slot_mac',
          'slotId': 'slot_mac',
          'name': 'Mac mini',
          'kind': 'satellite',
          'online': true,
          'ready': true,
          'capabilities': <String>['tasks.list'],
          'version': '0.1.0+15d3123.20261214',
        },
      ],
    );

    await tester.tap(find.byTooltip('新建会话'));
    await _settle(tester);
    await tester.tap(find.text('分身任务').last);
    await _settle(tester, rounds: 10);

    expect(find.text('现在还不能创建分身任务'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('Mac mini'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('未开放「调用应用」'), findsOneWidget);
    expect(find.textContaining('无头 Agent'), findsOneWidget);

    final create = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '创建'),
    );
    expect(create.onPressed, isNull);

    await tester.tap(find.text('取消'));
    await _settle(tester);
    await _finish(tester);
  });

  testWidgets('新建远程应用会话：弹窗不等工程清单就先出来', (tester) async {
    await _ChatTestEnv.create(tester, satelliteDialog: true);

    await tester.tap(find.byTooltip('新建会话'));
    await _settle(tester, rounds: 1);
    await tester.tap(find.text('分身任务').last);
    // 只泵一帧：工程清单要打网络和 Git，不等它弹窗就该已经出现。
    await tester.pump();

    expect(find.text('新建分身任务'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await _settle(tester);
    await _finish(tester);
  });

  testWidgets('分身对话：离线分身可展开应用并只读查看历史', (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _ChatTestEnv.create(
      tester,
      satelliteDialog: true,
      devices: [
        {
          'terminalId': 'sat_1',
          'botId': 'bot_slot_a',
          'slotId': 'slot_a',
          'name': 'Mac mini',
          'kind': 'satellite',
          'online': false,
          'ready': false,
          'apps': [
            {'id': 'workbuddy', 'installed': true},
          ],
        },
      ],
      topics: [
        {
          'id': 'top_sat',
          'name': '修复登录',
          'kind': 'complex',
          'status': 'open',
          'origin': 'manual',
          'nameSource': 'user',
          'dialogMode': 'remote_agent',
          'instanceId': 'slot_a',
          'appId': 'workbuddy',
          'participants': ['sat_1'],
          'createdBy': 'term_a',
          'createdAt': now,
          'lastActiveAt': now,
        },
      ],
    );
    await _settle(tester);

    expect(find.text('执行目标'), findsOneWidget);
    expect(find.text('Mac mini'), findsOneWidget);
    expect(find.textContaining('离线 · 仅可查看历史任务'), findsOneWidget);
    expect(find.text('WorkBuddy'), findsOneWidget);
    expect(find.text('修复登录'), findsOneWidget);

    // 离线分身的任务仍可从顶部任务胶囊进入只读历史。
    await tester.tap(find.text('修复登录'));
    await _settle(tester);

    // 历史可进，但不能发：输入框禁用并给出离线提示。
    expect(find.text('分身离线，仅可查看历史'), findsWidgets);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.enabled, isFalse);
    await _finish(tester);
  });

  testWidgets('分身任务在副屏窄栏（420）可展开并选择执行目标', (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _ChatTestEnv.create(
      tester,
      satelliteDialog: true,
      viewSize: const Size(420, 720),
      paneRole: PaneRole.side,
      devices: [
        {
          'terminalId': 'sat_1',
          'botId': 'bot_slot_a',
          'slotId': 'slot_a',
          'name': 'Mac mini',
          'kind': 'satellite',
          'online': true,
          'ready': true,
          'apps': [
            {'id': 'workbuddy', 'installed': true},
          ],
        },
      ],
      topics: [
        {
          'id': 'top_sat',
          'name': '修复登录',
          'kind': 'complex',
          'status': 'open',
          'origin': 'manual',
          'nameSource': 'user',
          'dialogMode': 'remote_agent',
          'instanceId': 'slot_a',
          'appId': 'workbuddy',
          'participants': ['sat_1'],
          'createdBy': 'term_a',
          'createdAt': now,
          'lastActiveAt': now,
        },
      ],
    );
    await _settle(tester);

    // 窄栏默认折叠为一行摘要，核心入口仍在。
    expect(find.text('执行目标'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('satellite-target-summary')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('satellite-compact-status')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    // 展开后能看到设备、智能应用与任务，且不溢出。
    await tester.tap(find.byKey(const ValueKey('satellite-target-summary')));
    await _settle(tester);
    expect(find.text('Mac mini'), findsOneWidget);
    expect(find.text('WorkBuddy'), findsOneWidget);
    expect(find.text('修复登录'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 选任务后自动收起，标题与状态切到所选任务。
    await tester.tap(find.text('修复登录'));
    await _settle(tester);
    expect(find.text('WorkBuddy'), findsNothing);
    expect(tester.takeException(), isNull);

    // 窄栏的「更多」菜单里，分身任务也不提供表情入口，但仍可上传文件。
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('表情'), findsNothing);
    expect(find.text('上传文件'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    // 右栏可拖动区间两端（360 / 460）同样不溢出。
    for (final width in <double>[360, 460]) {
      tester.view.physicalSize = Size(width, 720);
      await tester.pump();
      await _settle(tester, rounds: 1);
      expect(tester.takeException(), isNull, reason: '副屏宽度 $width 下出现布局异常');
    }
    await _finish(tester);
  });

  testWidgets('分身对话：本机作为独立一组出现，可新建本机应用会话', (tester) async {
    // 桌面主终端本身也是 executor：本机应该和分身一样能承接 remote_agent 会话，
    // 但必须单独一组并带「本机」徽标，不能和分身混排。
    await _ChatTestEnv.create(
      tester,
      satelliteDialog: true,
      devices: [
        {
          'terminalId': 'term_a',
          'botId': 'bot_slot_self',
          'slotId': 'slot_self',
          'name': '工作站',
          'kind': 'primary',
          'platform': 'windows',
          'online': true,
          'ready': true,
          'capabilities': ['app.invoke'],
          'apps': [
            {'id': 'workbuddy', 'installed': true},
          ],
          'capabilitySpecs': [
            {
              'id': 'app.invoke',
              'actions': [
                {
                  'id': 'workbuddy.run',
                  'description': 'WorkBuddy',
                  'remoteSession': true,
                  'sessionResume': true,
                  'projectDirectory': true,
                  'parameters': {
                    'type': 'object',
                    'required': ['instruction'],
                    'properties': {
                      'instruction': {'type': 'string'},
                    },
                  },
                },
              ],
            },
          ],
        },
      ],
    );
    await _settle(tester);

    expect(find.text('执行目标'), findsOneWidget);
    expect(find.textContaining('本机'), findsWidgets);
    expect(find.textContaining('在线'), findsWidgets);

    // 本机默认选中，能看到已安装的智能应用与新建任务入口。
    expect(find.text('WorkBuddy'), findsOneWidget);

    await tester.tap(find.text('新建任务'));
    await _settle(tester, rounds: 10);

    expect(find.text('新建分身任务'), findsOneWidget);
    expect(find.text('工作站（本机）'), findsWidgets);

    await tester.tap(find.text('取消'));
    await _settle(tester);
    await _finish(tester);
  });

  testWidgets('分身对话：点应用「+」新建会话时预选该应用而非默认对话', (tester) async {
    Map<String, dynamic> action(String id) => <String, dynamic>{
      'id': id,
      'description': id,
      'remoteSession': true,
      'sessionResume': true,
      'projectDirectory': true,
      'parameters': {
        'type': 'object',
        'required': ['instruction'],
        'properties': {
          'instruction': {'type': 'string'},
        },
      },
    };
    await _ChatTestEnv.create(
      tester,
      satelliteDialog: true,
      devices: [
        {
          'terminalId': 'sat_1',
          'botId': 'bot_slot_a',
          'slotId': 'slot_a',
          'name': 'Mac mini',
          'kind': 'satellite',
          'online': true,
          'ready': true,
          'apps': [
            {'id': 'workbuddy', 'installed': true},
          ],
          'capabilities': ['app.invoke'],
          'capabilitySpecs': [
            {
              'id': 'app.invoke',
              'write': true,
              'risk': 'standard',
              'parameters': {'type': 'object'},
              'actions': [action('dialog.dispatch'), action('workbuddy.run')],
            },
          ],
        },
      ],
    );
    await _settle(tester);

    await tester.tap(find.text('WorkBuddy'));
    await _settle(tester);
    await tester.tap(find.text('新建任务'));
    await _settle(tester, rounds: 10);

    final dialog = find.byType(AlertDialog);
    expect(
      find.descendant(of: dialog, matching: find.text('新建分身任务')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('WorkBuddy')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('执行 WorkBuddy 任务')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('默认对话')),
      findsNothing,
    );
    await tester.tap(find.text('取消'));
    await _settle(tester);
    await _finish(tester);
  });

  testWidgets('分身对话：没有可执行动作的应用不落到默认对话', (tester) async {
    await _ChatTestEnv.create(
      tester,
      satelliteDialog: true,
      devices: [
        {
          'terminalId': 'sat_1',
          'botId': 'bot_slot_a',
          'slotId': 'slot_a',
          'name': 'Mac mini',
          'kind': 'satellite',
          'online': true,
          'ready': true,
          'apps': [
            {'id': 'workbuddy', 'installed': true},
          ],
          'capabilities': ['app.invoke'],
          'capabilitySpecs': [
            {
              'id': 'app.invoke',
              'write': true,
              'risk': 'standard',
              'parameters': {'type': 'object'},
              'actions': [
                {
                  'id': 'dialog.dispatch',
                  'description': '默认对话',
                  'remoteSession': true,
                  'sessionResume': true,
                  'projectDirectory': true,
                  'parameters': {
                    'type': 'object',
                    'required': ['instruction'],
                    'properties': {
                      'instruction': {'type': 'string'},
                    },
                  },
                },
              ],
            },
          ],
        },
      ],
    );
    await _settle(tester);

    // 默认对话仍可显式新建；WorkBuddy 未上报可对话动作时不可新建并说明原因。
    await tester.tap(find.text('默认对话'));
    await _settle(tester);
    expect(find.text('新建任务'), findsOneWidget);
    await tester.tap(find.text('WorkBuddy'));
    await _settle(tester);
    expect(find.text('暂不能新建任务'), findsOneWidget);
    expect(find.byTooltip('「WorkBuddy」尚未上报可执行的远程会话动作，暂不能新建任务'), findsOneWidget);
    await _finish(tester);
  });

  testWidgets('任务群只显示群内消息，发送时带上当前群', (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final env = await _ChatTestEnv.create(
      tester,
      satelliteDialog: true,
      topics: [
        {
          'id': 'top_1',
          'name': '发布 1.2',
          'status': 'open',
          'origin': 'manual',
          'nameSource': 'user',
          'appId': 'workbuddy',
          'actionId': 'workbuddy.run',
          'scopeType': 'project',
          'scopeId': 'prj_1',
          'projectId': 'prj_1',
          'participants': ['term_a'],
          'createdBy': 'term_a',
          'createdAt': now,
          'lastActiveAt': now,
        },
      ],
      history: [
        {
          'id': 'h_lobby',
          'room': 'lobby',
          'from': {'id': 'term_b', 'name': '终端 B'},
          'kind': 'text',
          'text': '大厅消息',
          'createdAt': now - 2000,
          'seq': 1,
        },
        {
          'id': 'h_group',
          'room': 'lobby',
          'topicId': 'top_1',
          'from': {'id': 'term_b', 'name': '终端 B'},
          'kind': 'text',
          'text': '群内消息',
          'createdAt': now - 1000,
          'seq': 2,
        },
      ],
    );

    // 分身对话未选群时显示占位，不把大厅消息当成会话内容。
    expect(find.text('大厅消息'), findsNothing);

    await tester.tap(find.text('发布 1.2'));
    await _settle(tester);

    // 切到任务群后只看该群时间线。
    expect(find.text('群内消息'), findsOneWidget);
    expect(find.text('大厅消息'), findsNothing);

    await tester.enterText(find.byType(TextField), '在群里说一句');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);

    expect(env.server.messageFrames.last['text'], '在群里说一句');
    expect(env.server.messageFrames.last['topicId'], 'top_1');
    await _finish(tester);
  });

  testWidgets('Shift+回车不发送消息', (tester) async {
    final env = await _ChatTestEnv.create(tester);

    await tester.enterText(find.byType(TextField), '第一行');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await _settle(tester);

    expect(env.server.messageFrames, isEmpty);
    await _finish(tester);
  });

  testWidgets('成员抽屉里改显示名称会发 rename 帧并落盘', (tester) async {
    final env = await _ChatTestEnv.create(tester);

    await tester.tap(find.byIcon(Icons.people_alt_outlined));
    await tester.pumpAndSettle();
    expect(find.text('我的终端名称'), findsOneWidget);

    await tester.tap(find.text('修改'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '书房电脑',
    );
    await tester.tap(find.text('保存'));
    await _settle(tester);

    expect(env.server.renameFrames, hasLength(1));
    expect(env.server.renameFrames.first['displayName'], '书房电脑');

    final saved = await tester.runAsync(env.store.read);
    expect(saved?.displayName, '书房电脑');
    await _finish(tester);
  });

  testWidgets('成员抽屉里选头像会发 avatar 帧并落盘', (tester) async {
    final env = await _ChatTestEnv.create(tester);

    await tester.tap(find.byIcon(Icons.people_alt_outlined));
    await tester.pumpAndSettle();

    // 点头像打开头像选择面板。
    await tester.tap(find.byIcon(Icons.edit_rounded));
    await tester.pumpAndSettle();
    expect(find.text('选择头像'), findsOneWidget);

    // 选择面板只列像素头像；先滚动到目标再点。
    await tester.ensureVisible(find.byTooltip('勇者'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('勇者'));
    await _settle(tester);

    expect(env.server.avatarFrames, hasLength(1));
    expect(env.server.avatarFrames.first['avatar'], 'px_hero');

    final saved = await tester.runAsync(env.store.read);
    expect(saved?.avatar, 'px_hero');
    await _finish(tester);
  });

  testWidgets('成员抽屉只列成员与我的资料，设备统一走「终端」', (tester) async {
    await _ChatTestEnv.create(
      tester,
      bots: [
        {
          'id': 'bot_term_a',
          'name': '书房电脑',
          'type': 'remote',
          'ownerTerminalId': 'term_a',
          'capabilities': ['notify'],
          'allowedRequesters': ['term_a'],
          'online': true,
          'source': 'device',
        },
      ],
      members: [
        {'id': 'term_b', 'name': '客厅平板', 'avatar': ''},
      ],
    );

    await tester.tap(find.byIcon(Icons.people_alt_outlined));
    await tester.pumpAndSettle();

    expect(find.text('我的终端名称'), findsOneWidget);
    expect(find.text('在线终端'), findsOneWidget);
    expect(find.text('客厅平板'), findsOneWidget);
    // 名额、配对码与派发都在「终端」，这里不再出现设备操作。
    expect(find.text('机器人'), findsNothing);
    expect(find.text('书房电脑'), findsNothing);
    expect(find.text('管理终端与机器人'), findsNothing);

    Navigator.of(tester.element(find.text('我的终端名称'))).pop();
    await tester.pumpAndSettle();
    await _finish(tester);
  });

  testWidgets('「更多」菜单不再提供终端跳转、重新连接与断开连接', (tester) async {
    var opened = 0;
    await _ChatTestEnv.create(
      tester,
      ownerTerminalId: 'term_a',
      onOpenTerminalPlatforms: () => opened++,
    );
    // 设备与名额管理只有「终端」一个入口，聊天室顶栏不再重复。
    expect(find.byTooltip('终端与机器人'), findsNothing);
    expect(find.byTooltip('在线终端'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();
    expect(find.text('终端（实例与配对码）'), findsNothing);
    expect(find.text('重新连接'), findsNothing);
    expect(find.text('断开连接'), findsNothing);
    expect(opened, 0);

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await _finish(tester);
  });

  testWidgets('输入 @ 时列出机器人并可点选补全', (tester) async {
    await _ChatTestEnv.create(
      tester,
      bots: [
        {
          'id': 'bot_term_a',
          'name': '书房电脑',
          'type': 'remote',
          'ownerTerminalId': 'term_a',
          'capabilities': ['notify'],
          'allowedRequesters': ['term_a'],
          'online': true,
          'source': 'device',
        },
      ],
    );

    await tester.enterText(find.byType(TextField), '@');
    await _settle(tester);
    expect(find.text('@书房电脑'), findsOneWidget);

    await tester.tap(find.text('@书房电脑'));
    await _settle(tester);

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, '@书房电脑 ');
    await _finish(tester);
  });

  testWidgets('离线的分身不能被 @ 补全选中', (tester) async {
    await _ChatTestEnv.create(
      tester,
      bots: [
        {
          'id': 'bot_slot_mac',
          'name': 'Mac mini',
          'type': 'remote',
          'kind': 'satellite',
          'ownerTerminalId': 'term_mac',
          'capabilities': ['git.status'],
          'online': false,
          'source': 'device',
          'slotId': 'slot_mac',
        },
      ],
    );

    await tester.enterText(find.byType(TextField), '@');
    await _settle(tester);
    expect(find.text('@Mac mini'), findsOneWidget);

    await tester.tap(find.text('@Mac mini'));
    await _settle(tester);

    // 离线设备补全不生效：输入框仍只有 @，并给出离线提示。
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, '@');
    expect(find.textContaining('当前离线'), findsWidgets);
    await _finish(tester);
  });

  testWidgets('@ 离线分身时消息不发出', (tester) async {
    final env = await _ChatTestEnv.create(
      tester,
      bots: [
        {
          'id': 'bot_slot_mac',
          'name': 'Mac mini',
          'type': 'remote',
          'kind': 'satellite',
          'ownerTerminalId': 'term_mac',
          'capabilities': ['git.status'],
          'online': false,
          'source': 'device',
          'slotId': 'slot_mac',
        },
      ],
    );

    await tester.enterText(find.byType(TextField), '@Mac mini 查一下 git 状态');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);

    // 消息没有发出去，输入内容还留在框里，改完可以直接重发。
    expect(env.server.messageFrames, isEmpty);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, contains('查一下 git 状态'));
    expect(find.textContaining('当前离线'), findsWidgets);
    await _finish(tester);
  });

  testWidgets('表情面板里的表情会插进输入框', (tester) async {
    final env = await _ChatTestEnv.create(tester);

    await tester.tap(find.byIcon(Icons.emoji_emotions_outlined));
    await tester.pumpAndSettle();
    expect(find.text('表情'), findsOneWidget);

    await tester.tap(find.text('😀'));
    await _settle(tester);

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, '😀');
    // 只是插进输入框，还没发送。
    expect(env.server.messageFrames, isEmpty);
    await _finish(tester);
  });

  testWidgets('聊天室只有一个房间：没有切换入口，且始终连默认房间', (tester) async {
    final env = await _ChatTestEnv.create(tester, room: '旧房间');

    // 页面不再提供切换房间的按钮。
    expect(find.byIcon(Icons.meeting_room_outlined), findsNothing);
    // 凭据里存着的房间名不生效，握手用的还是默认房间。
    expect(env.server.authFrames.last['room'], 'lobby');
    await _finish(tester);
  });

  testWidgets('往上翻阅时新消息也会自动回到底部', (tester) async {
    final env = await _ChatTestEnv.create(
      tester,
      history: FakeChatServer.buildHistory(40),
    );

    // 往上翻，脱离底部。
    await tester.drag(_messageList, const Offset(0, 600));
    await tester.pumpAndSettle();

    env.server.pushMessage(text: '刚来的消息');
    // 先让 socket 把消息送进来并触发贴底，再让 180ms 的滚动动画走完。
    await _settle(tester);
    await tester.pumpAndSettle();

    final controller = tester.widget<ListView>(_messageList).controller!;
    expect(
      controller.position.pixels,
      moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1),
    );
    // 已经自动贴底，不再保留「N 条新消息」提示。
    expect(find.text('1 条新消息'), findsNothing);
    await _finish(tester);
  });

  testWidgets('往上翻阅时发送消息会自动回到底部', (tester) async {
    await _ChatTestEnv.create(tester, history: FakeChatServer.buildHistory(40));

    // 先离开底部，进入阅读历史的状态。
    await tester.drag(_messageList, const Offset(0, 600));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '看最新消息');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    final controller = tester.widget<ListView>(_messageList).controller!;
    expect(
      controller.position.pixels,
      moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1),
    );
    // 自己发消息不应该再留下「N 条新消息」提示。
    expect(find.text('1 条新消息'), findsNothing);
    await _finish(tester);
  });

  testWidgets('首次只加载最新一页，滚到顶部会自动翻页', (tester) async {
    final env = await _ChatTestEnv.create(
      tester,
      history: FakeChatServer.buildHistory(120),
      pageSize: 50,
    );

    // 初次只装最新一页，不会把全部历史一次性拉下来。
    expect(env.server.historyFrames, isEmpty);

    // 等初次「滚到底部」的动画走完，再从底部拖到顶部。
    await tester.pumpAndSettle();
    await tester.drag(_messageList, const Offset(0, 6000));
    await _settle(tester);

    expect(env.server.historyFrames, isNotEmpty);
    await _finish(tester);
  });

  testWidgets('自己的消息收到他人已读后显示「已读」角标', (tester) async {
    final env = await _ChatTestEnv.create(tester);
    // 让服务端回播自发消息，拿到 seq 才算已确认。
    env.server.echoMessages = true;

    await tester.enterText(find.byType(TextField), '看我看我');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);

    // 还没有他人读到，不显示角标。
    expect(find.textContaining('已读'), findsNothing);

    env.server.pushRead(readerId: 'term_b', lastSeq: 999);
    await _settle(tester);

    expect(find.text('已读 1'), findsOneWidget);
    await _finish(tester);
  });

  testWidgets('点「已读」角标打开已读/未读名单浮层', (tester) async {
    final env = await _ChatTestEnv.create(tester);
    env.server.echoMessages = true;

    await tester.enterText(find.byType(TextField), '一条已读消息');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);

    env.server.pushRead(readerId: 'term_b', lastSeq: 999, name: '终端 B');
    await _settle(tester);
    expect(find.text('已读 1'), findsOneWidget);

    await tester.tap(find.text('已读 1'));
    await tester.pumpAndSettle();

    // 抽屉打开（常驻标题，无需 IO 即可断言）。
    expect(find.text('已读 / 未读'), findsOneWidget);

    // 点开角标会把 readStatus 请求发到服务端。
    for (var i = 0; i < 20 && env.server.readStatusFrames.isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    expect(env.server.readStatusFrames, isNotEmpty);
    expect(env.server.readStatusFrames.first['type'], 'readStatus');

    // 关掉浮层再收尾：用浮层自己的 context 弹出该 modal 路由。
    final sheetContext = tester.element(find.text('已读 / 未读'));
    Navigator.of(sheetContext).pop();
    await tester.pumpAndSettle();
    await _finish(tester);
  });

  testWidgets('远程 bot 不在本机触发，避免和 owner 设备重复执行', (tester) async {
    final env = await _ChatTestEnv.create(
      tester,
      bots: [
        {
          'id': 'bot_mac',
          'name': 'Mac助手',
          'type': 'remote',
          'ownerTerminalId': 'term_mac',
          'capabilities': ['notify'],
        },
      ],
    );

    await tester.enterText(find.byType(TextField), '@Mac助手 看一下项目');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);

    expect(env.server.messageFrames, hasLength(1));
    // 本地触发会先弹同意框，这里不应弹。
    expect(find.text('使用聊天助手'), findsNothing);
    expect(env.server.botResponseFrames, isEmpty);
    await _finish(tester);
  });

  testWidgets('远程任务不需要本机授权开关：菜单里已移除', (tester) async {
    await _ChatTestEnv.create(
      tester,
      bots: [
        {
          'id': 'bot_mac',
          'name': 'Mac助手',
          'type': 'remote',
          'ownerTerminalId': 'term_mac',
          'capabilities': ['notify'],
        },
      ],
    );

    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();

    // 权限由服务端固定（分身只接受主终端调用），不再提供本机开关。
    expect(find.text('允许远程助手使用本机'), findsNothing);

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await _finish(tester);
  });

  testWidgets('本机设备 bot 存在时菜单提供本机助手设置', (tester) async {
    await _ChatTestEnv.create(
      tester,
      // 本机是主终端：弹窗说明的是「主终端不接收别人的任务」这条规则。
      ownerTerminalId: 'term_a',
      bots: [
        {
          'id': 'bot_term_a',
          'name': '书房电脑',
          'type': 'remote',
          'ownerTerminalId': 'term_a',
          'capabilities': ['notify'],
          'allowedRequesters': ['term_a'],
          'online': true,
        },
      ],
    );

    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();
    expect(find.text('本机助手'), findsOneWidget);

    await tester.tap(find.text('本机助手'));
    await tester.pumpAndSettle();
    // 助手身份锁定：弹窗里只有权限配置，没有改名输入框。
    expect(find.text('助手名称'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      findsNothing,
    );
    expect(find.text('允许其他成员使用'), findsNothing);
    expect(find.textContaining('主终端不接收其他终端的任务'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    await _finish(tester);
  });

  testWidgets('本机助手弹窗不再有成员白名单，也不发 device_config', (tester) async {
    final env = await _ChatTestEnv.create(
      tester,
      members: [
        {'id': 'term_b', 'name': 'MacBook', 'avatar': ''},
      ],
      bots: [
        {
          'id': 'bot_term_a',
          'name': '书房电脑',
          'type': 'remote',
          'ownerTerminalId': 'term_a',
          'capabilities': ['notify'],
          'allowedRequesters': ['term_a'],
          'online': true,
          'source': 'device',
        },
      ],
    );

    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('本机助手'));
    await tester.pumpAndSettle();

    // 派发权限是固定规则：弹窗只剩能力开关与写操作权限。
    expect(find.text('允许其他成员使用'), findsNothing);
    expect(find.text('MacBook'), findsNothing);
    expect(find.text('能力设置'), findsOneWidget);
    expect(find.text('写操作权限'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await _settle(tester);
    expect(env.server.deviceConfigFrames, isEmpty);
    await _finish(tester);
  });

  testWidgets('菜单不再提供设备助手移除入口', (tester) async {
    await _ChatTestEnv.create(
      tester,
      bots: [
        {
          'id': 'bot_ghost',
          'name': '旧电脑',
          'type': 'remote',
          'ownerTerminalId': 'term_old',
          'capabilities': ['notify'],
          'allowedRequesters': ['term_old'],
          'online': false,
          'source': 'device',
        },
        {
          'id': 'bot_term_a',
          'name': '书房电脑',
          'type': 'remote',
          'ownerTerminalId': 'term_a',
          'capabilities': ['notify'],
          'allowedRequesters': ['term_a'],
          'online': true,
          'source': 'device',
        },
      ],
    );

    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();
    expect(find.text('设备助手'), findsNothing);
    expect(find.text('本机助手'), findsOneWidget);

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await _finish(tester);
  });

  testWidgets('分身凭据文件读不出时提示「已配对但无法解密」，不再要配对码', (tester) async {
    final directory = await tester.runAsync(
      () => Directory.systemTemp.createTemp('dobuilder_chat_unreadable_'),
    );
    expect(directory, isNotNull);
    addTearDown(() async {
      final dir = directory;
      if (dir != null) {
        await deleteTempDirectory(dir);
      }
    });
    final credentialsFile = File(
      p.join(directory!.path, 'chat', 'credentials.json'),
    );
    await tester.runAsync(() async {
      await credentialsFile.parent.create(recursive: true);
      // 文件在、内容坏了：钥匙串不可用或写盘被截断时就是这个形态。
      await credentialsFile.writeAsString('{ broken');
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatPage(
            dataDirectory: directory,
            autoProvision: false,
            config: AppConfig(
              rootDirectory: Directory(p.join(directory.path, 'config')),
            ),
            noCredentialsView: const Text('配对占位'),
          ),
        ),
      ),
    );
    await _settle(tester);

    expect(
      (await tester.runAsync(
        () => ChatCredentialsStore(directory).readWithSource(),
      ))?.fileExists,
      isTrue,
      reason: '凭据文件应该已经落盘，读不出来应该走「无法解密」而不是「未配对」',
    );
    expect(find.text('已配对，但本机凭据无法解密'), findsOneWidget);
    // 关键：不能把「读不出凭据」渲染成「没配对」。
    expect(find.text('配对占位'), findsNothing);

    // 凭据读不出时必须有重新配对入口：清掉损坏文件后回到配对视图。
    expect(find.text('重新配对'), findsOneWidget);
    await tester.tap(find.text('重新配对'));
    await tester.pumpAndSettle();
    expect(find.text('清除损坏的凭据并重新配对？'), findsOneWidget);
    await tester.tap(find.text('清除并重配'));
    await tester.pumpAndSettle();
    // 清文件 + 重新 bootstrap 都是真异步 I/O，测试里要多泵几轮让它们落地；
    // 固定 6 次零延迟在全量并发跑时不够，这里改成轮询到占位视图出现。
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (find.text('配对占位').evaluate().isNotEmpty) {
        break;
      }
    }
    expect(find.text('配对占位'), findsOneWidget);
    final stillExists = await tester.runAsync(() => credentialsFile.exists());
    expect(stillExists, isFalse);
    await _finish(tester);
  });

  testWidgets('窄栏（副屏）隐藏左侧群列表，改由会话列表弹层切换', (tester) async {
    tester.view.physicalSize = const Size(380, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final now = DateTime.now().millisecondsSinceEpoch;
    await _ChatTestEnv.create(
      tester,
      satelliteDialog: true,
      topics: [
        {
          'id': 'top_1',
          'name': '整理归档目录与旧备份',
          'status': 'open',
          'origin': 'manual',
          'nameSource': 'user',
          'appId': 'workbuddy',
          'actionId': 'workbuddy.run',
          'scopeType': 'project',
          'scopeId': 'prj_1',
          'projectId': 'prj_1',
          'participants': ['term_a'],
          'createdBy': 'term_a',
          'createdAt': now,
          'lastActiveAt': now,
        },
      ],
    );
    expect(find.byKey(const ValueKey('chat-topics-button')), findsOneWidget);
    expect(find.byTooltip('表情'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('chat-topics-button')));
    await tester.pumpAndSettle();
    final sheet = find.byType(BottomSheet);
    expect(sheet, findsOneWidget);
    final sheetTopic = find.descendant(
      of: sheet,
      matching: find.text('整理归档目录与旧备份'),
    );
    expect(sheetTopic, findsOneWidget);

    await tester.tap(sheetTopic);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);

    await _finish(tester);
  });
}

/// 一次测试要用的环境：假 Worker + 临时数据目录 + 已落盘的终端凭据。
class _ChatTestEnv {
  _ChatTestEnv({
    required this.server,
    required this.store,
    required this.directory,
  });

  final FakeChatServer server;
  final ChatCredentialsStore store;
  final Directory directory;

  static Future<_ChatTestEnv> create(
    WidgetTester tester, {
    List<Map<String, dynamic>> history = const [],
    String room = 'lobby',
    int pageSize = 50,
    List<Map<String, dynamic>> bots = const [],
    List<Map<String, dynamic>> members = const [],
    List<Map<String, dynamic>> devices = const [],
    List<Map<String, dynamic>> topics = const [],
    String? ownerTerminalId,
    VoidCallback? onOpenTerminalPlatforms,
    bool satelliteDialog = false,
    Size? viewSize,
    PaneRole paneRole = PaneRole.single,
  }) async {
    if (viewSize != null) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = viewSize;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }
    final server = await tester.runAsync(
      () => FakeChatServer.start(
        history: history,
        pageSize: pageSize,
        bots: bots,
        members: members,
        devices: devices,
        topics: topics,
        ownerTerminalId: ownerTerminalId,
      ),
    );
    final directory = await tester.runAsync(
      () => Directory.systemTemp.createTemp('dobuilder_chat_page_'),
    );
    addTearDown(() async {
      await server?.close();
      final dir = directory;
      if (dir != null) {
        await deleteTempDirectory(dir);
      }
    });
    if (server == null || directory == null) {
      throw StateError('测试环境初始化失败');
    }
    final store = ChatCredentialsStore(directory);
    await tester.runAsync(
      () => store.write(
        ChatCredentials(
          serverUrl: server.url,
          terminalId: 'term_a',
          token: 'tk',
          room: room,
        ),
      ),
    );
    final catalog = (await tester.runAsync(
      () => TestAppCatalogHost.create(
        subscribedAppIds: const <String>['workbuddy'],
      ),
    ))!;
    addTearDown(() async => catalog.dispose());
    await tester.pumpWidget(
      catalog.wrap(
        MaterialApp(
          home: Scaffold(
            body: PaneViewport(
              paneRole: paneRole,
              child: ChatPage(
                dataDirectory: directory,
                satelliteDialog: satelliteDialog,
                onOpenTerminalPlatforms: onOpenTerminalPlatforms,
                // 换成指向临时目录的配置，避免读到本机的 config.json。
                config: AppConfig(
                  rootDirectory: Directory(p.join(directory.path, 'config')),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    // 等连上假 Worker：状态标签变成「已连接」才算进入聊天界面。
    for (var i = 0; i < 40; i++) {
      if (find.text('已连接').evaluate().isNotEmpty) {
        break;
      }
      await _settle(tester, rounds: 1);
    }
    expect(find.text('已连接'), findsOneWidget);
    return _ChatTestEnv(server: server, store: store, directory: directory);
  }
}

/// 让页面读配置、读凭据、建连这些真实 IO 在测试里跑完。
Future<void> _settle(WidgetTester tester, {int rounds = 6}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

/// 测试收尾：把提示条动画与 socket 关闭的强制关闭定时器都跑完。
///
/// 页面卸载时会释放自建连接（共享连接归首页所有，不在页面里销毁）。
/// 不做这一步的话，测试框架会在结尾报「Pending timers」。
Future<void> _finish(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 6));
}

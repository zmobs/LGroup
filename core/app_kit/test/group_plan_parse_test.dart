import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/chat/remote_bot_agent.dart';
import 'package:lgroup_chat_core/lgroup_chat_core.dart';

void main() {
  final targets = <RemoteBotPlanTarget>[
    const RemoteBotPlanTarget(
      terminalId: 'term_a',
      botId: 'bot_a',
      botName: 'Mac mini',
      platform: 'macos',
      online: true,
    ),
    const RemoteBotPlanTarget(
      terminalId: 'term_b',
      botId: 'bot_b',
      botName: 'Linux build',
      platform: 'linux',
      online: false,
    ),
  ];

  test('parseGroupPlanItems：解析 JSON、过滤未知目标与重复目标', () {
    final online = targets.where((target) => target.online).toList();
    final items = parseGroupPlanItems(
      '```json\n{"items":['
      '{"targetTerminalId":"term_a","instruction":"检查 macOS 构建"},'
      '{"targetTerminalId":"term_b","instruction":"离线目标不在白名单"},'
      '{"targetTerminalId":"term_x","instruction":"未知目标"},'
      '{"targetTerminalId":"term_a","instruction":"重复目标"}'
      ']}\n```',
      online,
    );
    expect(items, isNotNull);
    expect(items!.length, 1);
    expect(items.first['targetTerminalId'], 'term_a');
    expect(items.first['instruction'], '检查 macOS 构建');
  });

  test('parseGroupPlanItems：非法或空计划返回 null', () {
    expect(parseGroupPlanItems('没有 JSON', targets), isNull);
    expect(parseGroupPlanItems('{"items":[]}', targets), isNull);
    expect(
      parseGroupPlanItems('{"items":[{"targetTerminalId":"x"}]}', targets),
      isNull,
    );
  });

  test('groupPlanSystemPrompt：写明绑定、目标列表与离线不可选', () {
    final prompt = groupPlanSystemPrompt(
      RemoteBotPlanRequest(
        planId: 'pl_1',
        topicId: 'tp_1',
        topicName: '发布检查',
        instruction: '检查两个平台的构建',
        appId: 'opencode',
        actionId: 'opencode.run',
        projectId: 'proj_1',
        scopeType: 'project',
        targets: targets,
      ),
    );
    expect(prompt, contains('发布检查'));
    expect(prompt, contains('opencode.run'));
    expect(prompt, contains('term_a'));
    expect(prompt, contains('Mac mini'));
    expect(prompt, contains('[离线，不要选]'));
    expect(prompt, contains('"items"'));
  });
}

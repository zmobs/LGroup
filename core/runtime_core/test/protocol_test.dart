import 'package:lgroup_runtime_core/lgroup_runtime_core.dart';
import 'package:test/test.dart';

/// 原 `agent/test/protocol_test.dart` 的平移：帧语义与地址/配对口径必须一致。
void main() {
  const endpoint = RuntimeEndpointInfo(
    version: '0.1.0+abc1234.20261218',
    artifact: 'satellite',
    platform: 'linux',
  );

  group('Worker 地址', () {
    test('补协议、去尾斜杠', () {
      expect(
        normalizeChatServerUrl(' chat.test.dev/prefix/ '),
        'https://chat.test.dev/prefix',
      );
      expect(normalizeChatServerUrl(''), '');
    });

    test('旧部署域名换成现在的域名', () {
      expect(
        normalizeChatServerUrl('https://dobuilder.inputstory.com/'),
        'https://chat.laizutuan.com',
      );
    });

    test('WS 地址按 http/https 切换并带房间', () {
      expect(
        agentWsUrl(serverUrl: 'https://chat.test.dev', room: 'lobby'),
        'wss://chat.test.dev/ws?room=lobby',
      );
      expect(
        agentWsUrl(serverUrl: 'http://localhost:8787', room: 'r'),
        'ws://localhost:8787/ws?room=r',
      );
    });
  });

  group('配对串', () {
    test('解析并还原 dobuilder://pair', () {
      final link = PairingLink.tryParse(
        '「dobuilder://pair?u=https%3A%2F%2Fchat.test.dev&c=123456」',
      );
      expect(link, isNotNull);
      expect(link!.serverUrl, 'https://chat.test.dev');
      expect(link.code, '123456');
      expect(
        link.encode(),
        'dobuilder://pair?u=https%3A%2F%2Fchat.test.dev&c=123456',
      );
    });

    test('非配对串与坏码返回 null', () {
      expect(PairingLink.tryParse('123456'), isNull);
      expect(PairingLink.tryParse('dobuilder://pair?c=123456'), isNull);
    });

    test('全角数字归一为 6 位', () {
      expect(normalizePairingCode('１２３４５６'), '123456');
      expect(normalizePairingCode('123'), isEmpty);
    });
  });

  test('解析 bot_task 帧', () {
    final task = AgentTask.tryParse(<String, dynamic>{
      'type': 'bot_task',
      'taskId': 'tsk_1',
      'botId': 'bot_1',
      'actionId': 'tasks.list',
      'instruction': '看看任务',
      'args': <String, dynamic>{'limit': 5},
      'script': 'return 1 + 1;',
    });
    expect(task, isNotNull);
    expect(task!.actionId, 'tasks.list');
    expect(task.args['limit'], 5);
    expect(task.script, 'return 1 + 1;');
    expect(AgentTask.tryParse(<String, dynamic>{'taskId': 'x'}), isNull);
  });

  test('解析凭据轮换帧', () {
    final rotation = AgentTokenRotation.tryParse(<String, dynamic>{
      'type': 'token_rotated',
      'terminalId': 'term_1',
      'slotId': 'slot_1',
      'token': 'abcdef0123456789abcdef0123456789',
    });
    expect(rotation, isNotNull);
    expect(rotation!.terminalId, 'term_1');
    expect(rotation.slotId, 'slot_1');
    expect(rotation.token.length, 32);

    expect(
      AgentTokenRotation.tryParse(<String, dynamic>{
        'terminalId': 'term_1',
        'token': 'short',
      }),
      isNull,
    );
  });

  test('握手帧按 agent 角色注册并上报能力', () {
    final frame = buildAuthFrame(
      terminalId: 'term_1',
      token: 'secret',
      room: 'lobby',
      displayName: 'debian',
      endpoint: endpoint,
      capabilities: const <String>['tasks.list'],
      capabilitySpecs: const <Map<String, dynamic>>[
        <String, dynamic>{'id': 'tasks.list', 'write': false},
      ],
      hostname: 'debian-box',
      ips: const <String>['192.168.1.8'],
      apps: const <Map<String, Object?>>[
        <String, Object?>{'id': 'opencode', 'installed': true},
        <String, Object?>{'id': 'workbuddy', 'installed': false},
      ],
      runtimePolicy: const <String, Object?>{
        'roots': <String>['/srv/app'],
        'commands': <String>['git'],
      },
      dialogDefaultEngineEnabled: false,
    );
    expect(frame['type'], 'auth');
    expect(frame['role'], 'agent');
    final device = frame['device'] as Map<String, dynamic>;
    expect(device['artifact'], 'satellite');
    // 版本标签由宿主注入，内核不写死构建常量。
    expect(device['version'], endpoint.version);
    expect(device['capabilities'], <String>['tasks.list']);
    expect(device['writeCapabilities'], isEmpty);
    // 默认对话回滚开关随帧上报：主终端据此区分「已关闭」与「无可对话动作」。
    expect(device['dialogDefaultEngineEnabled'], isFalse);
    // 运行时策略快照只给复核器当事实。
    expect((device['runtimePolicy'] as Map)['roots'], <String>['/srv/app']);
    // 主机名 / IP 只用于主终端展示设备信息；缺省是空串 / 空列表。
    expect(device['hostname'], 'debian-box');
    expect(device['ips'], <String>['192.168.1.8']);
    expect((device['apps'] as List).first, <String, Object?>{
      'id': 'opencode',
      'installed': true,
    });
    expect(
      buildTaskStatusFrame(taskId: 't', status: 'failed')['status'],
      'failed',
    );
    expect(
      buildTaskStatusFrame(taskId: 't', status: 'waiting_input')['status'],
      'waiting_input',
    );
    expect(
      buildTaskStatusFrame(taskId: 't', status: 'waiting_approval')['status'],
      'waiting_approval',
    );
    expect(kBotTaskInteractionExpiredType, 'bot_task_interaction_expired');
    expect(
      buildInteractionExpiredFrame(taskId: 'tsk_1', interactionId: 'int_1'),
      <String, dynamic>{
        'type': 'bot_task_interaction_expired',
        'taskId': 'tsk_1',
        'interactionId': 'int_1',
      },
    );
    // §6.2：progress 可带 phase/seq；缺省时不写这两个键。
    final progress = buildTaskStatusFrame(
      taskId: 't',
      status: 'progress',
      note: 'bash',
      phase: 'tool_call',
      seq: 2,
    );
    expect(progress['phase'], 'tool_call');
    expect(progress['seq'], 2);
    final plain = buildTaskStatusFrame(taskId: 't', status: 'running');
    expect(plain.containsKey('phase'), isFalse);
    expect(plain.containsKey('seq'), isFalse);
    // 远端应用授权：登录链接字段只在非空时随进度帧下发。
    final auth = buildTaskStatusFrame(
      taskId: 't',
      status: 'progress',
      note: '等待 WorkBuddy 授权登录…',
      authAppId: 'workbuddy',
      authAppName: 'WorkBuddy',
      authUrl: 'https://www.workbuddy.cn/login?state=s1',
      authStatus: 'required',
    );
    expect(auth['authAppId'], 'workbuddy');
    expect(auth['authAppName'], 'WorkBuddy');
    expect(auth['authUrl'], contains('state=s1'));
    expect(auth['authStatus'], 'required');
    expect(plain.containsKey('authUrl'), isFalse);
  });

  test('成功终态走 bot_response，带会话 id 时一起回传', () {
    final frame = buildBotResponseFrame(
      botId: 'bot_1',
      taskId: 'tsk_1',
      replyToId: 'm_1',
      text: '{"ok":true}',
      sessionId: 'ses_1',
    );
    expect(frame['type'], 'bot_response');
    expect(frame['taskId'], 'tsk_1');
    expect(frame['fullText'], '{"ok":true}');
    expect(frame['sessionId'], 'ses_1');
    expect(
      buildBotResponseFrame(
        botId: 'bot_1',
        taskId: 'tsk_1',
        replyToId: 'm_1',
        text: 'ok',
      ).containsKey('sessionId'),
      isFalse,
    );
    expect(
      () => buildBotResponseFrame(
        botId: 'b',
        taskId: 't',
        replyToId: '',
        text: ' ',
      ),
      throwsArgumentError,
    );
  });

  test('坏 JSON 帧安全忽略', () {
    expect(decodeFrame('not json'), isNull);
    expect(decodeFrame('<html>'), isNull);
    expect(decodeFrame(123), isNull);
  });
}

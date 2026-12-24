import 'package:lgroup_bot_parser/lgroup_bot_parser.dart';
import 'package:lgroup_chat_core/protocol.dart';
import 'package:test/test.dart';

RemoteBotParseRequest _request({
  List<ChatCapabilitySpec> capabilities = const <ChatCapabilitySpec>[],
  List<String> context = const <String>[],
  List<RemoteAccountProject> accountProjects = const <RemoteAccountProject>[],
  List<RemoteAccountProjectGroup> accountProjectGroups =
      const <RemoteAccountProjectGroup>[],
  String targetPlatform = '',
}) {
  return RemoteBotParseRequest(
    parseId: 'prs_1',
    targetBotId: 'bot_1',
    targetName: 'Mac mini',
    instruction: '查一下 git 状态',
    context: context,
    capabilities: capabilities,
    accountProjects: accountProjects,
    accountProjectGroups: accountProjectGroups,
    targetPlatform: targetPlatform,
  );
}

void main() {
  const specs = <ChatCapabilitySpec>[
    ChatCapabilitySpec(
      id: 'git.status',
      description: '读取 Git 状态',
      parameters: <String, dynamic>{'type': 'object'},
    ),
    ChatCapabilitySpec(
      id: 'fs.write',
      description: '写文件',
      write: true,
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'path': <String, dynamic>{'type': 'string'},
        },
      },
    ),
  ];

  group('BotParsePrompts', () {
    test('列出动作与写操作标记，并带上聊天上下文', () {
      final messages = BotParsePrompts.build(
        _request(capabilities: specs, context: <String>['阿豆：在吗']),
      );
      expect(messages.system, contains('git.status'));
      expect(messages.system, contains('fs.write（写操作）'));
      expect(messages.system, contains('参数 Schema'));
      expect(messages.user, contains('指令：查一下 git 状态'));
      expect(messages.user, contains('阿豆：在吗'));
      expect(messages.messages, hasLength(2));
      expect(messages.messages.first['role'], 'system');
    });

    test('账号工程目录按 id/别名/可克隆标记列出', () {
      final messages = BotParsePrompts.build(
        _request(
          capabilities: const <ChatCapabilitySpec>[
            ChatCapabilitySpec(
              id: 'project.clone',
              description: '克隆账号工程',
              write: true,
            ),
          ],
          accountProjects: const <RemoteAccountProject>[
            RemoteAccountProject(
              id: 'prj_1',
              name: 'LGroup',
              alias: '主力工程',
              group: '默认',
              cloneable: true,
            ),
            RemoteAccountProject(id: 'prj_2', name: 'notes'),
          ],
        ),
      );
      expect(messages.system, contains('账号里的工程'));
      expect(messages.system, contains('LGroup（id: prj_1，别名：主力工程，分组：默认）：可克隆'));
      expect(messages.system, contains('notes（id: prj_2）：无远程地址，不可克隆'));
      expect(messages.system, contains('不要自己拼 git clone'));
    });

    test('账号分组目录提示整组下载动作与 groupId', () {
      final messages = BotParsePrompts.build(
        _request(
          capabilities: const <ChatCapabilitySpec>[
            ChatCapabilitySpec(
              id: 'project.group.clone',
              description: '下载整个工程分组',
              write: true,
            ),
          ],
          accountProjectGroups: const <RemoteAccountProjectGroup>[
            RemoteAccountProjectGroup(
              id: 'pg_1',
              name: '生态',
              projectIds: <String>['prj_1', 'prj_2'],
            ),
          ],
        ),
      );
      expect(messages.system, contains('账号里的工程分组'));
      expect(messages.system, contains('生态（groupId: pg_1，2 个工程）'));
      expect(messages.system, contains('project.group.clone'));
    });

    test('元动作的子动作按条打印，各自带参数 Schema', () {
      final messages = BotParsePrompts.build(
        _request(
          capabilities: const <ChatCapabilitySpec>[
            ChatCapabilitySpec(
              id: 'app.invoke',
              description: '调用已注册应用动作',
              parameters: <String, dynamic>{'type': 'object'},
              actions: <ChatCapabilityAction>[
                ChatCapabilityAction(
                  id: 'workbuddy.run',
                  description: 'WorkBuddy · 执行任务',
                  parameters: <String, dynamic>{
                    'type': 'object',
                    'required': <String>['instruction'],
                    'properties': <String, dynamic>{
                      'instruction': <String, dynamic>{'type': 'string'},
                    },
                  },
                ),
              ],
            ),
          ],
        ),
      );
      expect(messages.system, contains('· workbuddy.run'));
      expect(messages.system, contains('"required":["instruction"]'));
      expect(messages.system, contains('子动作 id 填进它约定的参数键'));
    });

    test('提示词带上目标平台，解析时拒绝不支持目标平台的动作', () {
      final messages = BotParsePrompts.build(
        _request(capabilities: specs, targetPlatform: 'linux'),
      );
      expect(messages.system, contains('目标平台：linux'));

      final unknown = BotParsePrompts.build(_request(capabilities: specs));
      expect(unknown.system, contains('目标平台：未知'));

      final linuxOnly = _request(
        capabilities: const <ChatCapabilitySpec>[
          ChatCapabilitySpec(
            id: 'git.status',
            description: '读取 Git 状态',
            platforms: <String>['linux'],
          ),
        ],
        targetPlatform: 'windows',
      );
      expect(
        () => BotParseParser.parse(
          '{"actionId":"git.status","args":{}}',
          request: linuxOnly,
        ),
        throwsA(
          isA<BotParseException>().having(
            (error) => error.message,
            'message',
            contains('不支持目标平台 windows'),
          ),
        ),
      );
      // 未声明平台或目标平台未知时保持兼容。
      final accepted = BotParseParser.parse(
        '{"actionId":"git.status","args":{}}',
        request: _request(capabilities: specs, targetPlatform: 'linux'),
      );
      expect(accepted.actionId, 'git.status');
    });

    test('没有动作时直接报错', () {
      expect(
        () => BotParsePrompts.build(_request()),
        throwsA(isA<BotParseException>()),
      );
    });

    test('审批 prompt 标明只读/写操作与脚本事实', () {
      final messages = BotParsePrompts.buildReview(
        instruction: '把构建产物写进 dist',
        targetName: 'Mac mini',
        actionId: 'fs.write',
        args: <String, dynamic>{'path': 'a.txt'},
        write: true,
        allowWriteAuto: false,
        allowMediumAuto: true,
        script: 'await app.fs.write({path: "a.txt", text: "x"})',
        scriptMode: 'write',
        scriptOps: <String>['fs.write'],
        scriptRisks: <String>['write: fs.write'],
        runtimePolicy: <String, Object?>{
          'roots': <String>['/srv/app'],
          'commands': <String>['git'],
          'allowForcePush': false,
        },
        preflight: <String, Object?>{
          'ok': true,
          'checkOk': false,
          'checkError': 'syntax error',
          'git': <Map<String, Object?>>[
            <String, Object?>{
              'project': 'demo',
              'clean': false,
              'dirtyCount': 2,
            },
          ],
          'dryRun': <String, Object?>{
            'ok': true,
            'grade': 'L1',
            'summary': '写 1 个文件（可回滚）',
            'ops': <Object?>[],
          },
        },
      );
      expect(messages.system, contains('任务审批器'));
      expect(messages.system, contains('自动批准写操作'));
      expect(messages.user, contains('（写操作）'));
      expect(messages.user, contains('a.txt'));
      expect(messages.user, contains('write: fs.write'));
      expect(messages.user, contains('脚本模式：write'));
      expect(messages.user, contains('自动批准写操作：不允许'));
      expect(messages.user, contains('自动批准 L2：允许'));
      expect(messages.user, contains('目标运行时策略'));
      expect(messages.user, contains('/srv/app'));
      expect(messages.user, contains('预检结果'));
      expect(messages.user, contains('syntax error'));
      expect(messages.user, contains('预检 git'));
      expect(messages.user, contains('dirtyCount'));
      expect(messages.user, contains('预检预演'));
      expect(messages.user, contains('写 1 个文件（可回滚）'));
    });
  });

  group('BotParseParser.parse', () {
    final request = _request(capabilities: specs);

    test('动作 + 参数 + 理由', () {
      final decision = BotParseParser.parse(
        '{"actionId":"git.status","args":{},"reason":"用户要看状态"}',
        request: request,
      );
      expect(decision.isAction, isTrue);
      expect(decision.actionId, 'git.status');
      expect(decision.reason, '用户要看状态');
    });

    test('从 Markdown 围栏里也能解析', () {
      final decision = BotParseParser.parse(
        '```json\n{"actionId":"git.status","args":{}}\n```',
        request: request,
      );
      expect(decision.actionId, 'git.status');
    });

    test('问询直接回答', () {
      final decision = BotParseParser.parse(
        '{"reply":"我能读 Git 状态，不能改文件。"}',
        request: request,
      );
      expect(decision.isReply, isTrue);
      expect(decision.reply, contains('Git'));
    });

    test('模型明确报错转异常', () {
      expect(
        () => BotParseParser.parse('{"error":"指令不清晰"}', request: request),
        throwsA(
          isA<BotParseException>().having(
            (error) => error.message,
            'message',
            '指令不清晰',
          ),
        ),
      );
    });

    test('不可用动作被拒', () {
      expect(
        () => BotParseParser.parse(
          '{"actionId":"rm.rf","args":{}}',
          request: request,
        ),
        throwsA(isA<BotParseException>()),
      );
    });

    test('没有 JSON 或既无动作也无回答时报错', () {
      expect(
        () => BotParseParser.parse('随便说说', request: request),
        throwsA(isA<BotParseException>()),
      );
      expect(
        () => BotParseParser.parse('{"reason":"x"}', request: request),
        throwsA(isA<BotParseException>()),
      );
    });
  });

  group('BotParseParser.parseReview', () {
    test('approve / reject / confirm 与缺省', () {
      expect(
        BotParseParser.parseReview(
          '{"verdict":"approve","risk":"low","reason":"只读"}',
        ),
        (verdict: 'approve', risk: 'low', reason: '只读'),
      );
      expect(BotParseParser.parseReview('{"verdict":"reject","reason":"越权"}'), (
        verdict: 'reject',
        risk: '',
        reason: '越权',
      ));
      expect(BotParseParser.parseReview('{"verdict":"whatever"}'), (
        verdict: 'confirm',
        risk: '',
        reason: '',
      ));
      expect(BotParseParser.parseReview('not json'), (
        verdict: 'confirm',
        risk: '',
        reason: '审批结果无法解析，转人工确认',
      ));
    });
  });

  group('scanBotScript', () {
    test('区分只读、写与危险 op', () {
      final scan = scanBotScript(
        'await app.fs.read({path: "a"});\n'
        'await app.fs.write({path: "a", text: "x"});\n'
        'await app.exec.run({command: "rm"});\n'
        'await app.git.push({});',
      );
      expect(
        scan.ops,
        containsAll(<String>['fs.read', 'fs.write', 'exec.run']),
      );
      expect(scan.risks, contains('write: fs.write'));
      expect(scan.risks, contains('danger: exec.run'));
      expect(scan.risks, contains('danger: git.push'));
    });

    test('不认识的 op 不猜风险', () {
      final scan = scanBotScript('await app.whatever.run({});');
      expect(scan.ops, isEmpty);
      expect(scan.risks, isEmpty);
    });
  });
}

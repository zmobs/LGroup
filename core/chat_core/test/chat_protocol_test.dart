import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:test/test.dart';

/// 出站帧的金样本：字段名、缺省（必须省略而不是 null）、裁剪规则都钉死。
///
/// 改这里的期望值等于改协议，必须同步服务端 `server/src/room.ts`。
void main() {
  group('auth', () {
    test('chat 身份不带设备档案与项目清单', () {
      final frame = ChatProtocol.auth(
        terminalId: 't1',
        token: 'tok',
        room: 'lobby',
        role: 'chat',
        displayName: '阿豆',
        avatar: 'a1',
      );
      expect(frame, <String, dynamic>{
        'type': 'auth',
        'terminalId': 't1',
        'token': 'tok',
        'room': 'lobby',
        'displayName': '阿豆',
        'avatar': 'a1',
        'role': 'chat',
      });
    });

    test('agent 身份带设备档案与项目清单', () {
      final frame = ChatProtocol.auth(
        terminalId: 't1',
        token: 'tok',
        room: 'lobby',
        role: 'agent',
        displayName: '',
        avatar: '',
        device: <String, dynamic>{
          'hostname': 'mac',
          'ips': <String>['10.0.0.2'],
        },
        projects: <Map<String, dynamic>>[
          <String, dynamic>{'name': 'LGroup', 'remoteUrl': 'git@x:y.git'},
        ],
      );
      expect(frame['displayName'], '');
      expect(frame['device'], isA<Map<String, dynamic>>());
      expect(frame['projects'], hasLength(1));
    });

    test('合并角色是单角色字段之外的 roles 数组，兼容旧字段', () {
      final merged = ChatProtocol.auth(
        terminalId: 't1',
        token: 'tok',
        room: 'lobby',
        role: 'chat',
        roles: const <String>['agent', 'chat'],
        displayName: 'DESKTOP',
        avatar: '',
        device: <String, dynamic>{'hostname': 'win'},
      );
      expect(merged['role'], 'chat');
      expect(merged['roles'], <String>['agent', 'chat']);
      expect(merged['device'], isA<Map<String, dynamic>>());

      final single = ChatProtocol.auth(
        terminalId: 't1',
        token: 'tok',
        room: 'lobby',
        role: 'chat',
        displayName: '阿豆',
        avatar: '',
      );
      expect(single.containsKey('roles'), isFalse);
    });
  });

  test('ping 只有 type', () {
    expect(ChatProtocol.ping(), <String, dynamic>{'type': 'ping'});
  });

  group('message', () {
    test('默认群不带 topicId', () {
      expect(ChatProtocol.message(text: 'hi', id: 'm1'), <String, dynamic>{
        'type': 'message',
        'text': 'hi',
        'id': 'm1',
      });
    });

    test('任务群带上 topicId', () {
      expect(
        ChatProtocol.message(text: 'hi', id: 'm1', topicId: 'g1')['topicId'],
        'g1',
      );
      expect(
        ChatProtocol.message(text: 'hi', id: 'm1', topicId: '   ')['topicId'],
        isNull,
      );
    });
  });

  test('bot_response 省略空的 taskId / file / preview / fullText', () {
    expect(
      ChatProtocol.botResponse(botId: 'b', replyToId: 'r', text: 't'),
      <String, dynamic>{
        'type': 'bot_response',
        'botId': 'b',
        'replyToId': 'r',
        'text': 't',
      },
    );
    final full = ChatProtocol.botResponse(
      botId: 'b',
      replyToId: 'r',
      text: 't',
      taskId: 'k',
      file: <String, dynamic>{'url': '/f'},
      preview: 'p',
      fullText: 'full',
    );
    expect(
      full.keys,
      containsAll(<String>['taskId', 'file', 'preview', 'fullText']),
    );
  });

  test('bot_task_status 的 note 去空白后为空则省略', () {
    expect(
      ChatProtocol.botTaskStatus(taskId: 'k', status: 'accepted'),
      <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': 'k',
        'status': 'accepted',
      },
    );
    expect(
      ChatProtocol.botTaskStatus(taskId: 'k', status: 'progress', note: '  '),
      isNot(contains('note')),
    );
    expect(
      ChatProtocol.botTaskStatus(
        taskId: 'k',
        status: 'progress',
        note: ' 跑 ',
      )['note'],
      '跑',
    );
  });

  test('bot_preflight 带请求 id、动作、参数与脚本模式', () {
    final frame = ChatProtocol.botPreflight(
      requestId: 'pf_1',
      botId: 'bot_mac',
      actionId: 'runtime.run',
      args: <String, dynamic>{'mode': 'write'},
      script: ' return 1; ',
      mode: 'write',
    );
    expect(frame['type'], 'bot_preflight');
    expect(frame['requestId'], 'pf_1');
    expect(frame['botId'], 'bot_mac');
    expect(frame['actionId'], 'runtime.run');
    expect(frame['args'], <String, dynamic>{'mode': 'write'});
    expect(frame['script'], ' return 1; ');
    expect(frame['mode'], 'write');
  });

  test('bot_task_dispatch 默认 args 为空 map，可选字段省略', () {
    expect(
      ChatProtocol.botTaskDispatch(botId: 'b', actionId: 'a', taskId: 'k'),
      <String, dynamic>{
        'type': 'bot_task_dispatch',
        'botId': 'b',
        'actionId': 'a',
        'args': <String, dynamic>{},
        'taskId': 'k',
      },
    );
    final full = ChatProtocol.botTaskDispatch(
      botId: 'b',
      actionId: 'a',
      taskId: 'k',
      instruction: ' 做 ',
      script: ' s ',
      topicId: 'g',
      appId: 'app',
      verdict: 'approve',
      risk: 'low',
      reviewReason: '只读',
    );
    expect(full['instruction'], '做');
    expect(full['script'], 's');
    expect(full['topicId'], 'g');
    expect(full['appId'], 'app');
    expect(full['verdict'], 'approve');
    expect(full['risk'], 'low');
    expect(full['reason'], '只读');
  });

  group('bot_parse_result', () {
    test('解析成功时带动作与参数，不带 error / reply', () {
      final frame = ChatProtocol.botParseResult(
        parseId: 'p',
        actionId: 'app.invoke',
        args: <String, dynamic>{'appId': 'x'},
        script: '  s  ',
        reason: 'r',
        verdict: 'allow',
        risk: 'low',
      );
      expect(frame, <String, dynamic>{
        'type': 'bot_parse_result',
        'parseId': 'p',
        'actionId': 'app.invoke',
        'args': <String, dynamic>{'appId': 'x'},
        'script': '  s  ',
        'reason': 'r',
        'verdict': 'allow',
        'risk': 'low',
      });
    });

    test('error 优先，成功字段一个都不带', () {
      final frame = ChatProtocol.botParseResult(parseId: 'p', error: '炸了');
      expect(frame, <String, dynamic>{
        'type': 'bot_parse_result',
        'parseId': 'p',
        'error': '炸了',
      });
    });

    test('直接回话时只带 reply', () {
      final frame = ChatProtocol.botParseResult(parseId: 'p', reply: '好的');
      expect(frame, <String, dynamic>{
        'type': 'bot_parse_result',
        'parseId': 'p',
        'reply': '好的',
      });
    });

    test('接手多步循环时只带 accepted + runId', () {
      final frame = ChatProtocol.botParseResult(
        parseId: 'p',
        runId: 'run1',
        accepted: true,
      );
      expect(frame, <String, dynamic>{
        'type': 'bot_parse_result',
        'parseId': 'p',
        'accepted': true,
        'runId': 'run1',
      });
    });
  });

  group('bot_agent_step / finish / cancel', () {
    test('步骤帧带 runId / stepId 与复核结论', () {
      expect(
        ChatProtocol.botAgentStep(
          runId: 'run1',
          stepId: 'stp1',
          botId: 'bot1',
          actionId: 'runtime.run',
          args: <String, dynamic>{'mode': 'write'},
          script: 'return 1',
          instruction: '列目录',
          reason: 'r',
          verdict: 'approve',
          risk: 'low',
          grade: 'L1',
        ),
        <String, dynamic>{
          'type': 'bot_agent_step',
          'runId': 'run1',
          'stepId': 'stp1',
          'botId': 'bot1',
          'actionId': 'runtime.run',
          'args': <String, dynamic>{'mode': 'write'},
          'script': 'return 1',
          'instruction': '列目录',
          'reason': 'r',
          'verdict': 'approve',
          'risk': 'low',
          'grade': 'L1',
        },
      );
    });

    test('finish 只带 runId 与结论', () {
      expect(
        ChatProtocol.botAgentFinish(runId: 'run1', text: '搞定了'),
        <String, dynamic>{
          'type': 'bot_agent_finish',
          'runId': 'run1',
          'text': '搞定了',
        },
      );
    });

    test('cancel 带可选原因', () {
      expect(ChatProtocol.botAgentCancel(runId: 'run1'), <String, dynamic>{
        'type': 'bot_agent_cancel',
        'runId': 'run1',
      });
      expect(
        ChatProtocol.botAgentCancel(runId: 'run1', reason: '超时'),
        <String, dynamic>{
          'type': 'bot_agent_cancel',
          'runId': 'run1',
          'reason': '超时',
        },
      );
    });

    test('步骤结果只在结束态带 output', () {
      final accepted = RemoteBotAgentStepResult.tryParse(<String, dynamic>{
        'stepId': 'stp1',
        'taskId': 't1',
        'status': 'dispatched',
      })!;
      expect(accepted.isAccepted, isTrue);
      expect(accepted.isSettled, isFalse);
      final done = RemoteBotAgentStepResult.tryParse(<String, dynamic>{
        'stepId': 'stp1',
        'status': 'success',
        'output': 'total 0',
        'truncated': true,
      })!;
      expect(done.isSettled, isTrue);
      expect(done.isSuccess, isTrue);
      expect(done.output, 'total 0');
      expect(done.truncated, isTrue);
      expect(
        RemoteBotAgentStepResult.tryParse(<String, dynamic>{
          'stepId': 'stp1',
          'status': 'success',
        })!.truncated,
        isFalse,
      );
      expect(RemoteBotAgentStepResult.tryParse(<String, dynamic>{}), isNull);
    });
  });

  test('bot_confirm_request / response 字段固定', () {
    expect(
      ChatProtocol.botConfirmRequest(
        confirmId: 'c',
        botId: 'b',
        taskId: 'k',
        actionLabel: '运行',
        target: 'x',
        requesterId: 'r',
        requesterName: '人',
      ),
      <String, dynamic>{
        'type': 'bot_confirm_request',
        'id': 'c',
        'botId': 'b',
        'taskId': 'k',
        'actionLabel': '运行',
        'target': 'x',
        'requesterId': 'r',
        'requesterName': '人',
      },
    );
    expect(
      ChatProtocol.botConfirmResponse(confirmId: 'c', approved: true),
      <String, dynamic>{
        'type': 'bot_confirm_response',
        'id': 'c',
        'approved': true,
      },
    );
  });

  test('简单帧：recall / history / read / readStatus / rename / avatar', () {
    expect(ChatProtocol.recall(id: 'm'), <String, dynamic>{
      'type': 'recall',
      'id': 'm',
    });
    expect(ChatProtocol.history(before: 3), <String, dynamic>{
      'type': 'history',
      'before': 3,
    });
    expect(ChatProtocol.read(lastSeq: 9), <String, dynamic>{
      'type': 'read',
      'lastSeq': 9,
    });
    expect(ChatProtocol.readStatus(seq: 4), <String, dynamic>{
      'type': 'readStatus',
      'seq': 4,
    });
    expect(ChatProtocol.rename(displayName: '名字'), <String, dynamic>{
      'type': 'rename',
      'displayName': '名字',
    });
    expect(ChatProtocol.avatar(avatar: 'a'), <String, dynamic>{
      'type': 'avatar',
      'avatar': 'a',
    });
  });

  test('projects_report 原样带清单', () {
    final projects = <Map<String, dynamic>>[
      <String, dynamic>{'name': 'p', 'remoteUrl': 'u'},
    ];
    expect(ChatProtocol.projectsReport(projects: projects), <String, dynamic>{
      'type': 'projects_report',
      'projects': projects,
    });
  });

  test('topic_create 名称与绑定去空白，participants 原样', () {
    expect(
      ChatProtocol.topicCreate(
        name: ' 群 ',
        appId: ' app ',
        actionId: ' app.run ',
        projectId: ' p ',
        participants: <String>['t1'],
      ),
      <String, dynamic>{
        'type': 'topic_create',
        'name': '群',
        'kind': 'group',
        'appId': 'app',
        'actionId': 'app.run',
        'projectId': 'p',
        'participants': <String>['t1'],
      },
    );
  });

  test('topic_update 只带传入的字段', () {
    expect(ChatProtocol.topicUpdate(topicId: 'g'), <String, dynamic>{
      'type': 'topic_update',
      'topicId': 'g',
    });
    final partial = ChatProtocol.topicUpdate(
      topicId: 'g',
      appId: ' a ',
      participants: <String>['t1'],
    );
    expect(partial['appId'], 'a');
    expect(partial['participants'], <String>['t1']);
    expect(partial.containsKey('projectId'), isFalse);
  });

  test('topic_archive 与 topic_rename', () {
    expect(ChatProtocol.topicArchive(topicId: 'g'), <String, dynamic>{
      'type': 'topic_update',
      'topicId': 'g',
      'status': 'archived',
    });
    expect(
      ChatProtocol.topicRename(topicId: 'g', name: ' 新名 ', byUser: true),
      <String, dynamic>{
        'type': 'topic_rename',
        'topicId': 'g',
        'name': '新名',
        'byUser': true,
      },
    );
  });

  test('topic_list 带 includeArchived', () {
    expect(ChatProtocol.topicList(includeArchived: false), <String, dynamic>{
      'type': 'topic_list',
      'includeArchived': false,
    });
  });

  test('topic_messages 只有传了游标才带 before', () {
    expect(ChatProtocol.topicMessages(topicId: 'g'), <String, dynamic>{
      'type': 'topic_messages',
      'topicId': 'g',
    });
    expect(ChatProtocol.topicMessages(topicId: 'g', before: 12)['before'], 12);
  });

  test('task_output 夹住 offset 与 limit', () {
    expect(
      ChatProtocol.taskOutput(taskId: 'k', offset: -5, limit: 0),
      <String, dynamic>{
        'type': 'task_output',
        'taskId': 'k',
        'offset': 0,
        'limit': 1,
      },
    );
    expect(
      ChatProtocol.taskOutput(taskId: 'k', limit: 999999)['limit'],
      32 * 1024,
    );
  });

  group('数据查询应答', () {
    test('统一带 domain', () {
      expect(
        ChatProtocol.dataQueryResult(
          domain: 'diary',
          queryId: 'q',
          payload: <String, Object?>{'ok': true},
        ),
        <String, dynamic>{
          'type': 'diary.query.result',
          'domain': 'diary',
          'queryId': 'q',
          'ok': true,
        },
      );
    });

    test('错误帧带 ok=false 与 code，缺 queryId 时省略', () {
      expect(
        ChatProtocol.dataQueryError(domain: 'diary', code: 'unavailable'),
        <String, dynamic>{
          'type': 'diary.query.result',
          'domain': 'diary',
          'ok': false,
          'code': 'unavailable',
        },
      );
    });
  });

  group('control 帧', () {
    test('接管 / 让出 / 查询的帧形状', () {
      expect(ChatProtocol.controlReclaim(), <String, dynamic>{
        'type': 'control.takeover',
      });
      expect(ChatProtocol.controlTakeover(epoch: 3), <String, dynamic>{
        'type': 'control.takeover',
        'epoch': 3,
      });
      expect(ChatProtocol.controlRelease(), <String, dynamic>{
        'type': 'control.release',
      });
      expect(ChatProtocol.controlRevoke(), <String, dynamic>{
        'type': 'control.release',
      });
      expect(
        ChatProtocol.controlHandoff(targetTerminalId: 'term_b', epoch: 4),
        <String, dynamic>{
          'type': 'control.handoff',
          'targetTerminalId': 'term_b',
          'epoch': 4,
        },
      );
      expect(ChatProtocol.controlStateRequest(), <String, dynamic>{
        'type': 'control.state',
      });
    });

    test('ChatControlLease 解析服务端 control 块', () {
      final lease = ChatControlLease.tryParse(<String, dynamic>{
        'holder': 'primary',
        'holderTerminalId': 'term_b',
        'holderOnline': true,
        'epoch': 7,
        'updatedAt': 1766000000000,
        'deviceLabel': 'HarmonyOS · 手机',
      });
      expect(lease, isNotNull);
      expect(lease!.holderTerminalId, 'term_b');
      expect(lease.hasHolder, isTrue);
      expect(lease.holderOnline, isTrue);
      expect(lease.isHeldBy('term_b'), isTrue);
      expect(lease.isHeldBy('term_a'), isFalse);
      expect(lease.epoch, 7);
      expect(lease.deviceLabel, 'HarmonyOS · 手机');
      expect(lease.updatedAt, isNotNull);
    });

    test('ChatControlLease 空 / 未知字段按无人持权兜底', () {
      expect(ChatControlLease.tryParse(null), isNull);
      final empty = ChatControlLease.tryParse(<String, dynamic>{});
      expect(empty, isNotNull);
      expect(empty!.hasHolder, isFalse);
      expect(empty.holderOnline, isFalse);
      expect(empty.isHeldBy('term_a'), isFalse);
      final idle = ChatControlLease.tryParse(<String, dynamic>{
        'holderTerminalId': '',
        'holderOnline': true,
        'epoch': 3,
      });
      expect(idle!.hasHolder, isFalse);
      expect(idle.epoch, 3);
      expect(idle.updatedAt, isNull);
    });
  });

  group('能力风险级别', () {
    test('缺省 standard，sensitive 被识别', () {
      final standard = ChatCapabilitySpec.tryParse(<String, dynamic>{
        'id': 'git.status',
      });
      expect(standard, isNotNull);
      expect(standard!.isSensitive, isFalse);

      final sensitive = ChatCapabilitySpec.tryParse(<String, dynamic>{
        'id': 'system.processes',
        'risk': 'sensitive',
      });
      expect(sensitive, isNotNull);
      expect(sensitive!.isSensitive, isTrue);
    });

    test('平台声明解析并规范化，空列表视为不限制平台', () {
      final spec = ChatCapabilitySpec.tryParse(<String, dynamic>{
        'id': 'app.status',
        'platforms': <dynamic>[' Windows ', 'macos', '', 42, 'windows'],
      });
      expect(spec, isNotNull);
      expect(spec!.platforms, <String>['windows', 'macos', 'windows']);
      expect(spec.supportsPlatform('windows'), isTrue);
      expect(spec.supportsPlatform(' WINDOWS '), isTrue);
      expect(spec.supportsPlatform('linux'), isFalse);
      expect(spec.supportsPlatform(''), isTrue, reason: '旧服务端不下发平台时放行');

      final legacy = ChatCapabilitySpec.tryParse(<String, dynamic>{
        'id': 'git.status',
      });
      expect(legacy!.platforms, isEmpty);
      expect(legacy.supportsPlatform('linux'), isTrue);
    });

    test('设备与名额的平台统一归一化，兼容 macOS/darwin/Win32 写法', () {
      ChatDeviceStatus? device(Object? platform) => ChatDeviceStatus.tryParse(
        <String, dynamic>{'terminalId': 'term_mac', 'platform': platform},
      );
      expect(device(' macOS ')!.platform, 'macos');
      expect(device('darwin')!.platform, 'macos');
      expect(device('Mac')!.platform, 'macos');
      expect(device('Win32')!.platform, 'windows');
      expect(device(' WINDOWS ')!.platform, 'windows');
      expect(device('Linux')!.platform, 'linux');
      expect(device('freebsd')!.platform, 'freebsd');
      expect(device(42)!.platform, '');
      expect(device(null)!.platform, '');

      final slot = ChatSlotInfo.tryParse(<String, dynamic>{
        'id': 'slot_1',
        'platform': 'Darwin',
      });
      expect(slot!.platform, 'macos');

      final spec = ChatCapabilitySpec.tryParse(<String, dynamic>{
        'id': 'app.status',
        'platforms': <dynamic>['macOS', 'darwin', 'Win32'],
      });
      expect(spec!.platforms, <String>['macos', 'macos', 'windows']);
      expect(spec.supportsPlatform('darwin'), isTrue);
      expect(spec.supportsPlatform('WINDOWS'), isTrue);

      final request = RemoteBotParseRequest.tryParse(<String, dynamic>{
        'parseId': 'prs_3',
        'targetBotId': 'bot_mac',
        'instruction': '查状态',
        'targetPlatform': ' Darwin ',
      });
      expect(request!.targetPlatform, 'macos');
    });

    test('解析请求携带目标平台，旧服务端缺省为空串', () {
      final request = RemoteBotParseRequest.tryParse(<String, dynamic>{
        'parseId': 'prs_1',
        'targetBotId': 'bot_1',
        'instruction': '查状态',
        'targetPlatform': ' Linux ',
        'capabilities': <dynamic>[
          <String, dynamic>{
            'id': 'git.status',
            'platforms': <String>['linux'],
          },
        ],
      });
      expect(request, isNotNull);
      expect(request!.targetPlatform, 'linux');
      expect(request.capabilities.single.platforms, <String>['linux']);
      expect(request.capabilities.single.supportsPlatform('linux'), isTrue);

      final legacy = RemoteBotParseRequest.tryParse(<String, dynamic>{
        'parseId': 'prs_2',
        'targetBotId': 'bot_2',
        'instruction': '查状态',
      });
      expect(legacy!.targetPlatform, '');
    });

    test('元动作的子动作清单随能力一起解析，缺字段时为旧格式', () {
      final spec = ChatCapabilitySpec.tryParse(<String, dynamic>{
        'id': 'app.invoke',
        'parameters': <String, dynamic>{
          'type': 'object',
          'required': <String>['app', 'action'],
        },
        'actions': <dynamic>[
          <String, dynamic>{
            'id': 'workbuddy.run',
            'description': 'WorkBuddy · 执行任务',
            'parameters': <String, dynamic>{
              'type': 'object',
              'required': <String>['instruction'],
            },
          },
          <String, dynamic>{'id': ''},
        ],
      });
      expect(spec, isNotNull);
      expect(spec!.hasActions, isTrue);
      expect(spec.actions, hasLength(1));
      expect(spec.actionFor('workbuddy.run')!.required, <String>[
        'instruction',
      ]);
      expect(spec.actionFor('git.status'), isNull);

      final legacy = ChatCapabilitySpec.tryParse(<String, dynamic>{
        'id': 'git.status',
      });
      expect(legacy!.hasActions, isFalse);
    });

    test('子动作的远程应用会话标志随清单解析', () {
      final action = ChatCapabilityAction.tryParse(<String, dynamic>{
        'id': 'opencode.run',
        'description': 'OpenCode',
        'parameters': <String, dynamic>{
          'type': 'object',
          'required': <String>['instruction'],
        },
        'remoteSession': true,
        'sessionResume': true,
        'projectDirectory': true,
      });
      expect(action, isNotNull);
      expect(action!.remoteSession, isTrue);
      expect(action.sessionResume, isTrue);
      expect(action.projectDirectory, isTrue);

      final legacy = ChatCapabilityAction.tryParse(<String, dynamic>{
        'id': 'git.status',
      });
      expect(legacy!.remoteSession, isFalse);
      expect(legacy.sessionResume, isFalse);
      expect(legacy.projectDirectory, isFalse);
    });
  });

  group('会话帧', () {
    test('新建任务群：kind 缺省 group，动作留空', () {
      expect(
        ChatProtocol.topicCreate(name: ' 联调 ', participants: <String>['t2']),
        <String, dynamic>{
          'type': 'topic_create',
          'name': '联调',
          'kind': 'group',
          'appId': '',
          'actionId': '',
          'projectId': '',
          'participants': <String>['t2'],
        },
      );
    });

    test('新建复杂任务：kind/动作/项目一起上报', () {
      final frame = ChatProtocol.topicCreate(
        name: 'workbuddy 修 bug',
        kind: ChatTopicKind.complex,
        appId: 'workbuddy',
        actionId: 'workbuddy.run',
        projectId: 'p1',
        participants: <String>['t2'],
      );
      expect(frame['kind'], 'complex');
      expect(frame['actionId'], 'workbuddy.run');
      expect(frame['projectId'], 'p1');
      expect(frame['participants'], <String>['t2']);
    });

    test('远程会话可绑定工程分组并上报稳定范围 id', () {
      final frame = ChatProtocol.topicCreate(
        name: '生态维护',
        kind: ChatTopicKind.complex,
        appId: 'opencode',
        actionId: 'opencode.run',
        scopeType: 'group',
        scopeId: 'pg_1',
        participants: <String>['t2'],
      );
      expect(frame['projectId'], '');
      expect(frame['scopeType'], 'group');
      expect(frame['scopeId'], 'pg_1');
    });

    test('修改会话：只带需要改的字段', () {
      expect(
        ChatProtocol.topicUpdate(topicId: 'g1', actionId: 'workbuddy.run'),
        <String, dynamic>{
          'type': 'topic_update',
          'topicId': 'g1',
          'actionId': 'workbuddy.run',
        },
      );
    });

    test('运行参数随创建/修改上报，空参数创建时省略', () {
      final created = ChatProtocol.topicCreate(
        name: '远程会话',
        kind: ChatTopicKind.complex,
        appId: 'workbuddy',
        actionId: 'workbuddy.run',
        projectId: 'p1',
        participants: <String>['t2'],
        invokeArgs: <String, dynamic>{
          'allowedTools': <String>['Read', 'Grep'],
        },
      );
      expect(created['invokeArgs'], <String, dynamic>{
        'allowedTools': <String>['Read', 'Grep'],
      });
      expect(ChatProtocol.topicCreate(name: '任务群')['invokeArgs'], isNull);
      expect(
        ChatProtocol.topicUpdate(
          topicId: 'g1',
          invokeArgs: <String, dynamic>{},
        )['invokeArgs'],
        <String, dynamic>{},
      );
    });

    test('主题解析保留运行参数，旧数据缺省为空对象', () {
      final parsed = ChatTopic.tryParse(<String, dynamic>{
        'id': 'tp1',
        'name': '远程会话',
        'kind': 'complex',
        'invokeArgs': <String, dynamic>{
          'model': 'provider/model',
          'allowedTools': <String>['Read'],
        },
      });
      expect(parsed!.invokeArgs, <String, dynamic>{
        'model': 'provider/model',
        'allowedTools': <String>['Read'],
      });
      final legacy = ChatTopic.tryParse(<String, dynamic>{
        'id': 'tp2',
        'name': '旧会话',
      });
      expect(legacy!.invokeArgs, isEmpty);
    });

    test('主题解析保留分组范围，旧项目范围自动兼容', () {
      final grouped = ChatTopic.tryParse(<String, dynamic>{
        'id': 'tp_group',
        'name': '分组会话',
        'scopeType': 'group',
        'scopeId': 'pg_1',
      });
      expect(grouped!.scopeType, 'group');
      expect(grouped.scopeId, 'pg_1');

      final legacy = ChatTopic.tryParse(<String, dynamic>{
        'id': 'tp_project',
        'name': '旧工程会话',
        'projectId': 'pj_1',
      });
      expect(legacy!.projectId, 'pj_1');
    });

    test('复杂任务判定与执行终端', () {
      ChatTopic? parse(Map<String, dynamic> map) => ChatTopic.tryParse(map);
      final complex = parse(<String, dynamic>{
        'id': 'tp1',
        'name': '修 bug',
        'kind': 'complex',
        'participants': <String>['sat-1'],
        'actionId': 'workbuddy.run',
        'appId': 'workbuddy',
        'projectId': 'p1',
      });
      expect(complex!.isComplex, isTrue);
      expect(complex.executorTerminalId, 'sat-1');
      expect(complex.actionId, 'workbuddy.run');

      // 旧数据没有 kind：按任务群处理，不会误判成「单终端执行」。
      final legacy = parse(<String, dynamic>{
        'id': 'tp2',
        'name': '旧群',
        'participants': <String>['a', 'b'],
      });
      expect(legacy!.isComplex, isFalse);
      expect(legacy.kind, ChatTopicKind.group);
      expect(legacy.executorTerminalId, '');
    });
  });

  test('bot_task_status 进度帧带 phase/seq，缺省时省略', () {
    expect(
      ChatProtocol.botTaskStatus(
        taskId: 'tsk_1',
        status: 'progress',
        note: 'bash',
        phase: 'tool_call',
        seq: 3,
      ),
      <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': 'tsk_1',
        'status': 'progress',
        'note': 'bash',
        'phase': 'tool_call',
        'seq': 3,
      },
    );
    expect(
      ChatProtocol.botTaskStatus(taskId: 'tsk_1', status: 'running'),
      <String, dynamic>{
        'type': 'bot_task_status',
        'taskId': 'tsk_1',
        'status': 'running',
      },
    );
  });

  test('topic_handoff_list 只带 topicId；topic_handoff_create 省略空字段', () {
    expect(ChatProtocol.topicHandoffList(topicId: 'topic_1'), <String, dynamic>{
      'type': 'topic_handoff_list',
      'topicId': 'topic_1',
    });
    expect(
      ChatProtocol.topicHandoffCreate(
        topicId: 'topic_1',
        toTerminalId: 'term_studio',
        summary: '交接说明',
        fromTaskId: 'tsk_1',
        artifacts: <String>['handoff.md'],
      ),
      <String, dynamic>{
        'type': 'topic_handoff_create',
        'topicId': 'topic_1',
        'toTerminalId': 'term_studio',
        'summary': '交接说明',
        'fromTaskId': 'tsk_1',
        'artifacts': <String>['handoff.md'],
      },
    );
    expect(
      ChatProtocol.topicHandoffCreate(
        topicId: 'topic_1',
        toTerminalId: 'term_studio',
        summary: '   ',
      ),
      <String, dynamic>{
        'type': 'topic_handoff_create',
        'topicId': 'topic_1',
        'toTerminalId': 'term_studio',
      },
    );
  });

  test('任务群编排帧：submit / finish 构造与请求 / 完成帧解析', () {
    expect(
      ChatProtocol.botPlanSubmit(
        planId: 'pl_1',
        items: <Map<String, dynamic>>[
          <String, dynamic>{
            'targetTerminalId': 'term_a',
            'instruction': '修构建脚本',
          },
        ],
      ),
      <String, dynamic>{
        'type': 'bot_plan_submit',
        'planId': 'pl_1',
        'items': <Map<String, dynamic>>[
          <String, dynamic>{
            'targetTerminalId': 'term_a',
            'instruction': '修构建脚本',
          },
        ],
      },
    );
    expect(
      ChatProtocol.botPlanFinish(planId: 'pl_1', text: ' 都完成了 '),
      <String, dynamic>{
        'type': 'bot_plan_finish',
        'planId': 'pl_1',
        'text': '都完成了',
      },
    );
    final request = RemoteBotPlanRequest.tryParse(<String, dynamic>{
      'planId': 'pl_1',
      'topicId': 'tp_1',
      'topicName': '发布检查',
      'instruction': '检查两个平台的构建',
      'appId': 'opencode',
      'actionId': 'opencode.run',
      'projectId': 'proj_1',
      'scopeType': 'project',
      'scopeId': 'proj_1',
      'targets': <Map<String, dynamic>>[
        <String, dynamic>{
          'terminalId': 'term_a',
          'botId': 'bot_a',
          'botName': 'Mac mini',
          'platform': 'macos',
          'online': true,
        },
      ],
      'context': <String>['用户：检查两个平台的构建'],
    });
    expect(request, isNotNull);
    expect(request!.targets.single.botName, 'Mac mini');
    expect(request.targets.single.online, isTrue);
    expect(request.invokeArgs, isEmpty);

    final complete = RemoteBotPlanComplete.tryParse(<String, dynamic>{
      'planId': 'pl_1',
      'topicId': 'tp_1',
      'instruction': '检查两个平台的构建',
      'items': <Map<String, dynamic>>[
        <String, dynamic>{
          'itemId': 'itm_1',
          'targetTerminalId': 'term_a',
          'botName': 'Mac mini',
          'status': 'success',
          'output': '构建通过',
        },
      ],
    });
    expect(complete, isNotNull);
    expect(complete!.items.single.status, 'success');
    expect(complete.items.single.output, '构建通过');
    expect(
      RemoteBotPlanRequest.tryParse(<String, dynamic>{'planId': 'x'}),
      isNull,
    );
  });

  test('ChatHandoff 解析交接记录与产物，缺 id 返回 null', () {
    final parsed = ChatHandoff.tryParse(<String, dynamic>{
      'id': 'hof_1',
      'topicId': 'topic_1',
      'fromTaskId': 'tsk_1',
      'fromBotName': 'Mac mini',
      'toTerminalId': 'term_studio',
      'toBotName': 'Studio',
      'summary': '交接说明',
      'status': 'accepted',
      'hops': 2,
      'dispatchTaskId': 'tsk_2',
      'artifacts': [
        {'kind': 'file', 'ref': 'f_1', 'label': '交接文档', 'url': '/files/f_1'},
      ],
      'createdAt': 1700000000000,
      'updatedAt': 1700000001000,
    });
    expect(parsed, isNotNull);
    expect(parsed!.fromBotName, 'Mac mini');
    expect(parsed.toBotName, 'Studio');
    expect(parsed.statusLabel, '已被接管');
    expect(parsed.hops, 2);
    expect(parsed.artifacts.single.ref, 'f_1');
    expect(ChatHandoff.tryParse(<String, dynamic>{'topicId': 'x'}), isNull);
  });

  test('入站帧清单 42 项且不重复，查询应答单列 3 项', () {
    expect(ChatFrame.inbound, hasLength(42));
    expect(ChatFrame.inbound.toSet(), hasLength(42));
    expect(ChatFrame.inbound, contains('bot_plan_parse'));
    expect(ChatFrame.inbound, contains('bot_plan_accepted'));
    expect(ChatFrame.inbound, contains('bot_plan_complete'));
    expect(ChatFrame.inbound, contains('primary.state'));
    expect(ChatFrame.inbound, isNot(contains('vault.query')));
    expect(ChatFrame.inbound, contains('control.available'));
    expect(ChatFrame.inbound, contains('control.revoked'));
    expect(ChatFrame.inbound, isNot(contains('vault.query.result')));

    expect(ChatFrame.queryResults, hasLength(3));
    expect(ChatFrame.queryResults, isNot(contains('vault.query.result')));
    expect(ChatFrame.queryResults, contains('library.query.result'));
  });
}

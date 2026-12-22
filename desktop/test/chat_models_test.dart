import 'package:lgroup_app_kit/core/agent_platforms.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_app_kit/models/terminal_slot.dart';
import 'package:lgroup_app_kit/widgets/chat_avatar_presets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('normalizeGitRemoteUrl 对齐不同写法的远程仓库', () {
    const expected = 'gitee.com/dqq/do-builder';
    expect(
      normalizeGitRemoteUrl('https://gitee.com/dqq/do-builder.git'),
      expected,
    );
    expect(normalizeGitRemoteUrl('git@gitee.com:dqq/do-builder.git'), expected);
    expect(
      normalizeGitRemoteUrl('ssh://git@gitee.com/dqq/do-builder/'),
      expected,
    );
    // 账号清单下发的 remoteUrl 已是 host/path，规范化必须幂等，
    // 否则工程列表会把已下载的工程全部误判成「未下载」。
    expect(normalizeGitRemoteUrl('gitee.com/dqq/do-builder'), expected);
    expect(
      normalizeGitRemoteUrl('github.com/zmobs/inputstorycreator'),
      'github.com/zmobs/inputstorycreator',
    );
    // 本地路径与空串没有远程仓库，必须返回空串（铁规则）。
    expect(normalizeGitRemoteUrl(r'D:\code\do-builder'), '');
    expect(normalizeGitRemoteUrl('file:///d/code/do-builder'), '');
    expect(normalizeGitRemoteUrl('  '), '');
  });

  test('ChatTopic 解析项目与参与终端', () {
    final topic = ChatTopic.tryParse(<String, dynamic>{
      'id': 'tp_1',
      'name': '修登录',
      'appId': 'workbuddy',
      'projectId': 'pj_1',
      'participants': <String>['t1', 't2'],
    });
    expect(topic, isNotNull);
    expect(topic!.projectId, 'pj_1');
    expect(topic.participants, <String>['t1', 't2']);
    // 缺省字段按「未绑定」处理，旧服务端仍然可用。
    final legacy = ChatTopic.tryParse(<String, dynamic>{
      'id': 'tp_2',
      'name': '旧主题',
    });
    expect(legacy!.projectId, '');
    expect(legacy.participants, isEmpty);
  });

  test('ChatTopic 解析服务端下发的轮次执行态 run（§4.4）', () {
    final topic = ChatTopic.tryParse(<String, dynamic>{
      'id': 'tp_run',
      'name': '远程执行',
      'dialogMode': 'remote_agent',
      'instanceId': 'slot_ab12',
      'run': <String, dynamic>{
        'taskId': 'tsk_1',
        'state': 'tool_call',
        'phase': 'tool_call',
        'label': '读取中',
        'updatedAt': 1700000000000,
      },
    });
    expect(topic!.run, isNotNull);
    expect(topic.run!.taskId, 'tsk_1');
    expect(topic.run!.state, 'tool_call');
    expect(topic.run!.isActive, isTrue);
    expect(chatRunStateLabel(topic.run!.state), '调用工具');
    final noRun = ChatTopic.tryParse(<String, dynamic>{
      'id': 'tp_old',
      'name': '无轮次',
    });
    expect(noRun!.run, isNull);
  });

  test('RemoteProject 只保留名称与远程地址', () {
    final project = RemoteProject.tryParse(<String, dynamic>{
      'id': 'pj_1',
      'name': 'LGroup',
      'remoteUrl': 'gitee.com/dqq/do-builder',
      'terminals': <String>['t1'],
    });
    expect(project, isNotNull);
    expect(project!.isReportedBy('t1'), isTrue);
    expect(project.isReportedBy('t2'), isFalse);
    expect(RemoteProject.tryParse(<String, dynamic>{'id': 'pj_2'}), isNull);
  });

  test('normalizeChatServerUrl adds scheme and trims trailing slash', () {
    expect(
      normalizeChatServerUrl('chat.example.workers.dev/'),
      'https://chat.example.workers.dev',
    );
    expect(
      normalizeChatServerUrl('http://127.0.0.1:8787///'),
      'http://127.0.0.1:8787',
    );
    expect(normalizeChatServerUrl('  '), '');
  });

  test('normalizeChatServerUrl 把已解绑的旧部署域名换成现在的域名', () {
    expect(
      normalizeChatServerUrl('https://dobuilder.inputstory.com'),
      'https://chat.laizutuan.com',
    );
    expect(
      normalizeChatServerUrl('dobuilder.inputstory.com/api/version'),
      'https://chat.laizutuan.com/api/version',
    );
  });

  test('wss/ws 地址归一后不会降级为明文', () {
    expect(
      normalizeChatServerUrl('wss://chat.example.com/'),
      'https://chat.example.com',
    );
    expect(
      normalizeChatServerUrl('ws://127.0.0.1:8787/'),
      'http://127.0.0.1:8787',
    );
    const secure = ChatCredentials(
      serverUrl: 'wss://chat.example.com',
      terminalId: 'term_a',
      token: 'secret',
    );
    expect(secure.wsUrl, startsWith('wss://chat.example.com/ws'));
    expect(insecureChatServerError('ws://chat.example.com'), isNotNull);
    expect(insecureChatServerError('wss://chat.example.com'), isNull);
  });

  test('insecureChatServerError 只放行本机回环的明文 http', () {
    expect(insecureChatServerError('https://chat.example.workers.dev'), isNull);
    expect(insecureChatServerError('http://127.0.0.1:8787'), isNull);
    expect(insecureChatServerError('http://localhost:8787'), isNull);
    expect(insecureChatServerError('http://[::1]:8787'), isNull);
    expect(insecureChatServerError('http://192.168.1.10:8787'), isNotNull);
    expect(insecureChatServerError('http://example.com'), isNotNull);
  });

  test('wsUrl switches scheme and carries room', () {
    const secure = ChatCredentials(
      serverUrl: 'https://chat.example.workers.dev/',
      terminalId: 'term_a',
      token: 'secret',
      room: '大厅',
    );
    expect(
      secure.wsUrl,
      'wss://chat.example.workers.dev/ws?room=%E5%A4%A7%E5%8E%85',
    );

    const local = ChatCredentials(
      serverUrl: 'http://127.0.0.1:8787',
      terminalId: 'term_b',
      token: 'secret',
    );
    expect(local.wsUrl, 'ws://127.0.0.1:8787/ws?room=lobby');
  });

  test('ChatCredentials round-trips through json', () {
    const credentials = ChatCredentials(
      serverUrl: 'https://chat.example.workers.dev',
      terminalId: 'term_a',
      token: 'secret',
      room: 'team',
      displayName: '台式机',
      avatar: 'rocket',
    );
    final parsed = ChatCredentials.tryParse(credentials.toJson());
    expect(parsed, isNotNull);
    expect(parsed!.terminalId, 'term_a');
    expect(parsed.room, 'team');
    expect(parsed.displayName, '台式机');
    expect(parsed.avatar, 'rocket');
    expect(ChatCredentials.tryParse({'terminalId': 'term_a'}), isNull);
  });

  test('ChatCredentials 没有头像时按空串处理', () {
    final parsed = ChatCredentials.tryParse({
      'serverUrl': 'https://chat.example.workers.dev',
      'terminalId': 'term_a',
      'token': 'secret',
    });
    expect(parsed, isNotNull);
    expect(parsed!.avatar, '');
  });

  test('头像哈希跨进程稳定，不依赖 String.hashCode', () {
    // 固定值锁定 FNV-1a：换回 String.hashCode 时这条会失败。
    expect(stableChatHash('rocket'), 3866886229);
    expect(stableChatHash('书房电脑'), stableChatHash('书房电脑'));
    expect(stableChatHash('rocket'), isNot(stableChatHash('bolt')));
  });

  test('ChatMember 解析头像，老消息没有头像字段时退回空串', () {
    final member = ChatMember.tryParse({
      'id': 'term_a',
      'name': '终端 A',
      'avatar': 'rocket',
    });
    expect(member, isNotNull);
    expect(member!.avatar, 'rocket');

    final legacy = ChatMember.tryParse({'id': 'term_a', 'name': '终端 A'});
    expect(legacy, isNotNull);
    expect(legacy!.avatar, '');
  });

  test('ChatMessage parses text, file and system messages', () {
    final text = ChatMessage.tryParse({
      'id': 'm1',
      'room': 'lobby',
      'from': {'id': 'term_a', 'name': '终端 A'},
      'kind': 'text',
      'text': '你好',
      'createdAt': 1700000000000,
    });
    expect(text, isNotNull);
    expect(text!.kind, ChatMessageKind.text);
    expect(text.from.name, '终端 A');
    expect(text.createdAt.millisecondsSinceEpoch, 1700000000000);

    final file = ChatMessage.tryParse({
      'id': 'm2',
      'room': 'lobby',
      'from': {'id': 'term_a'},
      'kind': 'file',
      'file': {
        'id': 'f1',
        'name': '报告.pdf',
        'size': 2048,
        'contentType': 'application/pdf',
        'url': '/files/lobby/f1',
      },
      'createdAt': 1700000000001,
    });
    expect(file, isNotNull);
    expect(file!.kind, ChatMessageKind.file);
    expect(file.file!.name, '报告.pdf');
    expect(file.file!.size, 2048);

    final system = ChatMessage.tryParse({
      'id': 'm3',
      'room': 'lobby',
      'from': {'id': 'system', 'name': '系统'},
      'kind': 'system',
      'text': '终端 A 加入了聊天室',
      'createdAt': 1700000000002,
    });
    expect(system, isNotNull);
    expect(system!.isSystem, isTrue);
  });

  test('ChatMessage rejects malformed payloads', () {
    expect(ChatMessage.tryParse(null), isNull);
    expect(ChatMessage.tryParse({'id': 'm1'}), isNull);
    expect(
      ChatMessage.tryParse({
        'id': 'm1',
        'from': {'name': '缺少 id'},
      }),
      isNull,
    );
  });

  test('ChatMessage 解析撤回墓碑，旧记录默认未撤回', () {
    final recalled = ChatMessage.tryParse({
      'id': 'm1',
      'room': 'lobby',
      'from': {'id': 'term_a', 'name': '终端 A'},
      'kind': 'text',
      'text': '',
      'createdAt': 1700000000000,
      'recalled': true,
    });
    expect(recalled, isNotNull);
    expect(recalled!.recalled, isTrue);

    final legacy = ChatMessage.tryParse({
      'id': 'm2',
      'room': 'lobby',
      'from': {'id': 'term_a', 'name': '终端 A'},
      'kind': 'text',
      'text': '你好',
      'createdAt': 1700000000000,
    });
    expect(legacy!.recalled, isFalse);
  });

  test('ChatMessage 解析机器人消息并保留 isBot', () {
    final bot = ChatMessage.tryParse({
      'id': 'bm_bot_assistant_m1',
      'room': 'lobby',
      'from': {'id': 'bot_assistant', 'name': '助手', 'isBot': true},
      'kind': 'bot',
      'text': '今天共 42 条消息',
      'createdAt': 1700000000003,
    });
    expect(bot, isNotNull);
    expect(bot!.kind, ChatMessageKind.bot);
    expect(bot.from.isBot, isTrue);
    expect(bot.isSystem, isFalse);
  });

  test('ChatMessage 解析写操作确认卡片', () {
    final expiresAt = DateTime.now().add(const Duration(minutes: 1));
    final confirm = ChatMessage.tryParse({
      'id': 'cf_1',
      'room': 'lobby',
      'from': {'id': 'bot_term', 'name': '书房电脑', 'isBot': true},
      'kind': 'confirm',
      'text': '终端 A 请求执行自动化任务：检测库存',
      'createdAt': 1700000000004,
      'confirm': {
        'status': 'pending',
        'actionLabel': '执行自动化任务',
        'target': '检测库存（check_stock）',
        'requesterName': '终端 A',
        'botId': 'bot_term',
        'taskId': 'task_1',
        'expiresAt': expiresAt.millisecondsSinceEpoch,
      },
    });
    expect(confirm, isNotNull);
    expect(confirm!.kind, ChatMessageKind.confirm);
    expect(confirm.from.isBot, isTrue);
    final parsed = confirm.confirm!;
    expect(parsed.status, BotConfirmStatus.pending);
    expect(parsed.actionLabel, '执行自动化任务');
    expect(parsed.target, '检测库存（check_stock）');
    expect(parsed.requesterName, '终端 A');
    expect(parsed.isActionable, isTrue);
    // 目标端写确认不是派发前审批，任意终端可点。
    expect(parsed.isApproval, isFalse);

    final approval = ChatBotConfirm.tryParse({
      'status': 'pending',
      'actionLabel': 'Mac mini · git.status',
      'requesterName': '主终端',
      'approval': true,
    });
    expect(approval!.isApproval, isTrue);

    final approved = ChatBotConfirm.tryParse({
      'status': 'approved',
      'responderName': '笔记本',
    });
    expect(approved!.status, BotConfirmStatus.approved);
    expect(approved.responderName, '笔记本');
    expect(approved.isActionable, isFalse);

    expect(ChatBotConfirm.tryParse('not a map'), isNull);
  });

  test('ChatMessage 解析机器人结果卡，旧消息没有卡时退回纯文本', () {
    final withCard = ChatMessage.tryParse({
      'id': 'bm_bot_m1',
      'room': 'lobby',
      'from': {'id': 'bot_term', 'name': '书房电脑', 'isBot': true},
      'kind': 'bot',
      'text': '应用状态\n应用：workbuddy\n安装：已安装',
      'createdAt': 1700000000005,
      'card': {
        'type': 'app_status',
        'title': '应用状态',
        'subtitle': 'workbuddy',
        'tone': 'success',
        'fields': [
          {'label': '安装', 'value': '已安装'},
          {'label': '位置', 'value': '/Applications/WorkBuddy.app', 'mono': true},
        ],
      },
    });
    expect(withCard, isNotNull);
    expect(withCard!.kind, ChatMessageKind.bot);
    expect(withCard.card, isNotNull);
    expect(withCard.card!.title, '应用状态');
    expect(withCard.card!.subtitle, 'workbuddy');
    expect(withCard.card!.tone, 'success');
    expect(withCard.card!.fields, hasLength(2));
    expect(withCard.card!.fields[1].mono, isTrue);
    // 正文保留，CLI / 旧客户端 / 搜索仍能读到。
    expect(withCard.text, contains('已安装'));

    final legacy = ChatMessage.tryParse({
      'id': 'bm_bot_m2',
      'room': 'lobby',
      'from': {'id': 'bot_term', 'name': '书房电脑', 'isBot': true},
      'kind': 'bot',
      'text': '今天共 42 条消息',
      'createdAt': 1700000000006,
    });
    expect(legacy!.card, isNull);
    expect(legacy.text, '今天共 42 条消息');

    // 缺 title 的坏卡按无卡处理，不阻断消息解析。
    final malformed = ChatMessage.tryParse({
      'id': 'bm_bot_m3',
      'room': 'lobby',
      'from': {'id': 'bot_term', 'name': '书房电脑', 'isBot': true},
      'kind': 'bot',
      'text': '应用状态',
      'createdAt': 1700000000007,
      'card': {'fields': []},
    });
    expect(malformed!.card, isNull);
  });

  test('ChatDeviceStatus 解析应用快照，旧设备没有 apps 字段时为空', () {
    final device = ChatDeviceStatus.tryParse({
      'terminalId': 'term_mac',
      'botId': 'bot_slot_mac',
      'name': 'Mac mini',
      'online': true,
      'apps': [
        {'id': 'workbuddy', 'installed': true, 'unsupported': false},
        {'id': 'opencode', 'installed': false, 'unsupported': false},
        {'id': 'bad id', 'installed': true},
        'not a map',
      ],
    });
    expect(device, isNotNull);
    expect(device!.apps, hasLength(2));
    expect(device.apps.first.appId, 'workbuddy');
    expect(device.apps.first.installed, isTrue);
    expect(device.apps.last.appId, 'opencode');
    expect(device.apps.last.installed, isFalse);

    final legacy = ChatDeviceStatus.tryParse({'terminalId': 'term_old'});
    expect(legacy!.apps, isEmpty);
  });

  test('ChatMember 缺少 isBot 字段时按真人处理', () {
    final member = ChatMember.tryParse({'id': 'term_a', 'name': '终端 A'});
    expect(member!.isBot, isFalse);
  });

  test('ChatBotDef 解析服务端名册，缺字段时降级', () {
    final bot = ChatBotDef.tryParse({
      'id': 'bot_assistant',
      'name': '助手',
      'systemPrompt': '你是助理',
      'tools': ['list_messages', '', 42],
    });
    expect(bot, isNotNull);
    expect(bot!.id, 'bot_assistant');
    expect(bot.name, '助手');
    expect(bot.systemPrompt, '你是助理');
    // 非字符串与空串在解析时就被过滤掉。
    expect(bot.tools, ['list_messages']);

    expect(ChatBotDef.tryParse({'id': 'bot_x'}), isNull);
    expect(ChatBotDef.tryParse({'id': 'bot_x', 'name': 'X'})!.tools, isEmpty);
  });

  test('ChatBotDef 解析远程类型、归属设备与能力白名单', () {
    final bot = ChatBotDef.tryParse({
      'id': 'bot_mac',
      'name': 'Mac助手',
      'type': 'remote',
      'ownerTerminalId': 'term_mac',
      'capabilities': ['project.list', 'git.status', '', 42],
      'allowedRequesters': ['term_win', ''],
      'tools': ['list_messages'],
    });
    expect(bot, isNotNull);
    expect(bot!.type, ChatBotType.remote);
    expect(bot.isRemote, isTrue);
    expect(bot.ownerTerminalId, 'term_mac');
    expect(bot.capabilities, ['project.list', 'git.status']);
    expect(bot.allowedRequesters, ['term_win']);

    // 旧数据没有 type 时按本机执行，避免已有机器人突然不工作。
    final legacy = ChatBotDef.tryParse({'id': 'b', 'name': 'B'});
    expect(legacy!.type, ChatBotType.local);
    expect(legacy.isLocal, isTrue);
    expect(legacy.ownerTerminalId, '');
    expect(legacy.capabilities, isEmpty);
  });

  test('RemoteBotTask 解析任务帧，坏数据返回 null', () {
    final task = RemoteBotTask.tryParse({
      'taskId': 'tsk_1',
      'botId': 'bot_mac',
      'instruction': '备份一下项目',
      'requesterId': 'term_win',
      'triggerMessageId': 'm_1',
      'script': 'return 1 + 1;',
      'context': ['12-05 15:20 张三：下午要发版', '', 42],
    });
    expect(task, isNotNull);
    expect(task!.taskId, 'tsk_1');
    expect(task.botId, 'bot_mac');
    expect(task.instruction, '备份一下项目');
    expect(task.script, 'return 1 + 1;');
    expect(task.context, ['12-05 15:20 张三：下午要发版']);

    expect(RemoteBotTask.tryParse({'botId': 'bot_mac'}), isNull);
    expect(RemoteBotTask.tryParse({'taskId': 'tsk_1'}), isNull);
  });

  test('ChatCredentials 旧数据缺少机器人字段时用默认值', () {
    final parsed = ChatCredentials.tryParse({
      'serverUrl': 'https://chat.example.workers.dev',
      'terminalId': 'term_a',
      'token': 'secret',
    });
    expect(parsed!.botConsentAccepted, isFalse);
    expect(parsed.botContextEnabled, isTrue);
  });

  test('ChatCredentials 机器人设置可往返 json', () {
    const credentials = ChatCredentials(
      serverUrl: 'https://chat.example.workers.dev',
      terminalId: 'term_a',
      token: 'secret',
      botConsentAccepted: true,
      botContextEnabled: false,
    );
    final parsed = ChatCredentials.tryParse(credentials.toJson());
    expect(parsed!.botConsentAccepted, isTrue);
    expect(parsed.botContextEnabled, isFalse);
  });

  test('normalizeChatDisplayName trims and clips to the server limit', () {
    expect(normalizeChatDisplayName('  书房电脑  '), '书房电脑');
    expect(normalizeChatDisplayName('   '), '');
    final long = 'x' * (kChatMaxDisplayNameLength + 10);
    expect(normalizeChatDisplayName(long).length, kChatMaxDisplayNameLength);
  });

  test('startsNewChatGroup merges consecutive messages from one sender', () {
    final base = DateTime(2026, 12, 2, 10);
    final messages = [
      _message(id: 'm1', fromId: 'a', at: base),
      _message(id: 'm2', fromId: 'a', at: base.add(const Duration(seconds: 5))),
      _message(id: 'm3', fromId: 'b', at: base.add(const Duration(seconds: 9))),
      _message(
        id: 'm4',
        fromId: 'b',
        at: base.add(const Duration(minutes: 30)),
      ),
      _message(
        id: 'm5',
        fromId: 'b',
        at: base.add(const Duration(minutes: 31)),
      ),
    ];

    expect(startsNewChatGroup(messages, 0), isTrue);
    // 同一个人连着发：沿用上一块。
    expect(startsNewChatGroup(messages, 1), isFalse);
    // 换人：另起一块。
    expect(startsNewChatGroup(messages, 2), isTrue);
    // 同一个人但隔了半小时：另起一块。
    expect(startsNewChatGroup(messages, 3), isTrue);
    // 隔了 1 分钟：沿用上一块。
    expect(startsNewChatGroup(messages, 4), isFalse);
  });

  test('startsNewChatGroup separates system and file messages', () {
    final base = DateTime(2026, 12, 2, 10);
    final messages = [
      _message(id: 'm1', fromId: 'a', at: base),
      _message(
        id: 'm2',
        fromId: 'a',
        at: base.add(const Duration(seconds: 3)),
        kind: ChatMessageKind.file,
      ),
      _message(
        id: 'm3',
        fromId: 'a',
        at: base.add(const Duration(seconds: 6)),
        kind: ChatMessageKind.system,
      ),
    ];

    expect(startsNewChatGroup(messages, 1), isTrue);
    expect(startsNewChatGroup(messages, 2), isTrue);
  });

  test('startsNewChatGroup 让确认卡片与结果卡单独成块', () {
    final base = DateTime(2026, 12, 2, 10);
    final messages = [
      _message(id: 'm1', fromId: 'a', at: base),
      _message(
        id: 'm2',
        fromId: 'a',
        at: base.add(const Duration(seconds: 1)),
        kind: ChatMessageKind.confirm,
      ),
      _message(
        id: 'm3',
        fromId: 'a',
        at: base.add(const Duration(seconds: 2)),
        kind: ChatMessageKind.bot,
        card: const ChatMessageCard(title: '应用状态'),
      ),
    ];

    expect(startsNewChatGroup(messages, 1), isTrue);
    expect(startsNewChatGroup(messages, 2), isTrue);
  });

  test('chatDayStarts and isSameChatDay split messages by calendar day', () {
    final messages = [
      _message(id: 'm1', fromId: 'a', at: DateTime(2026, 12, 1, 23, 59)),
      _message(id: 'm2', fromId: 'a', at: DateTime(2026, 12, 2, 0, 1)),
    ];

    final days = chatDayStarts(messages);
    expect(days, hasLength(2));
    expect(isSameChatDay(days[0], days[1]), isFalse);
    expect(isSameChatDay(days[0], days[0]), isTrue);
  });

  test('chatDayLabel says today, yesterday or the date', () {
    final now = DateTime(2026, 12, 2, 15);
    expect(chatDayLabel(DateTime(2026, 12, 2, 9), now: now), '今天');
    expect(chatDayLabel(DateTime(2026, 12, 1, 9), now: now), '昨天');
    expect(chatDayLabel(DateTime(2026, 11, 30, 9), now: now), '11月30日');
    expect(chatDayLabel(DateTime(2025, 12, 1, 9), now: now), '2025年12月1日');
  });

  test('RemoteBotParseRequest 解析目标能力与审批模式', () {
    final parsed = RemoteBotParseRequest.tryParse({
      'type': 'bot_parse',
      'parseId': 'prs_1',
      'targetBotId': 'bot_slot_1',
      'targetName': 'Mac mini',
      'instruction': '查一下 git 状态',
      'context': ['终端 A：早上好'],
      'approvalMode': 'auto',
      'allowWriteAuto': true,
      'allowMediumAuto': true,
      'runtimePolicy': {
        'roots': ['/srv/app'],
        'commands': ['git'],
        'allowForcePush': false,
      },
      'capabilities': [
        {
          'id': 'git.status',
          'description': '查看 Git 状态',
          'write': false,
          'parameters': {'type': 'object'},
        },
      ],
    });
    expect(parsed, isNotNull);
    expect(parsed!.targetName, 'Mac mini');
    expect(parsed.approvalMode, 'auto');
    expect(parsed.allowWriteAuto, isTrue);
    expect(parsed.allowMediumAuto, isTrue);
    expect(parsed.runtimePolicy['roots'], ['/srv/app']);
    expect(parsed.capabilities.single.id, 'git.status');
    expect(parsed.specFor('git.status'), isNotNull);
    expect(parsed.specFor('missing'), isNull);
    expect(
      RemoteBotParseRequest.tryParse({'parseId': 'x', 'instruction': ''}),
      isNull,
    );
  });

  test('RemoteBotParseRequest 解析账号工程目录；缺字段或旧服务端为空', () {
    final parsed = RemoteBotParseRequest.tryParse({
      'parseId': 'prs_1',
      'targetBotId': 'bot_1',
      'instruction': '克隆账号里的 LGroup',
      'accountProjects': [
        {
          'id': 'prj_1',
          'name': 'LGroup',
          'alias': '主力工程',
          'group': '默认',
          'cloneable': true,
          'remoteUrl': 'https://github.com/acme/lgroup.git',
        },
        {'id': 'prj_2', 'name': 'notes'},
        {'id': ''},
      ],
    });
    expect(parsed, isNotNull);
    expect(parsed!.accountProjects, hasLength(2));
    expect(parsed.accountProjects.first.id, 'prj_1');
    expect(parsed.accountProjects.first.name, 'LGroup');
    expect(parsed.accountProjects.first.alias, '主力工程');
    expect(parsed.accountProjects.first.group, '默认');
    expect(parsed.accountProjects.first.cloneable, isTrue);
    expect(parsed.accountProjects.last.id, 'prj_2');
    expect(parsed.accountProjects.last.cloneable, isFalse);

    final legacy = RemoteBotParseRequest.tryParse({
      'parseId': 'prs_2',
      'targetBotId': 'bot_1',
      'instruction': '查状态',
    });
    expect(legacy!.accountProjects, isEmpty);
  });

  test('RemoteBotTask 带 approval 时目标端跳过写确认', () {
    final task = RemoteBotTask.tryParse({
      'taskId': 'tsk_1',
      'botId': 'bot_slot_1',
      'instruction': '执行',
      'actionId': 'git.status',
      'approval': 'trusted',
    });
    expect(task, isNotNull);
    expect(task!.approval, 'trusted');
  });

  test('TerminalSlot 解析聊天通道、审批模式与平台状态', () {
    final slot = TerminalSlot.tryParse({
      'id': 'slot_1',
      'label': 'Mac mini',
      'platform': 'macos',
      'platformSupport': 'ready',
      'botId': 'bot_slot_1',
      'chatEnabled': false,
      'approvalMode': 'auto',
      'terminalId': null,
    });
    expect(slot, isNotNull);
    expect(slot!.botId, 'bot_slot_1');
    expect(slot.chatEnabled, isFalse);
    expect(slot.approvalModeLabel, '自动审批');
    expect(slot.platformReady, isTrue);
    expect(slot.canPair, isTrue);
  });

  test('平台目录只有已实现无头 Agent 的平台可选', () {
    expect(agentPlatformById('macos')?.ready, isTrue);
    expect(agentPlatformById('linux')?.ready, isTrue);
    expect(agentPlatformById('windows')?.ready, isTrue);
    expect(agentPlatformById('android')?.ready, isFalse);
    expect(agentPlatformById('unknown'), isNull);
  });
}

ChatMessage _message({
  required String id,
  required String fromId,
  required DateTime at,
  ChatMessageKind kind = ChatMessageKind.text,
  ChatMessageCard? card,
}) {
  final text = '内容 $id';
  final body = switch (kind) {
    ChatMessageKind.system => ChatSystemBody(text: text),
    ChatMessageKind.file => ChatFileBody(
      file: ChatFile(
        id: 'file_$id',
        name: '$id.txt',
        size: 1,
        contentType: 'text/plain',
        url: 'https://example.invalid/$id.txt',
      ),
      text: text,
    ),
    ChatMessageKind.confirm => ChatConfirmBody(
      confirm: const ChatBotConfirm(status: BotConfirmStatus.pending),
      text: text,
    ),
    ChatMessageKind.bot when card != null => ChatBotCardBody(
      card: card,
      text: text,
    ),
    ChatMessageKind.bot => ChatBotTextBody(text: text),
    _ => ChatTextBody(text: text),
  };
  return ChatMessage.fromBody(
    id: id,
    room: 'lobby',
    from: ChatMember(id: fromId, name: '终端 $fromId'),
    createdAt: at,
    body: body,
  );
}

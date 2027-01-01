import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:test/test.dart';

/// 消息正文 sealed 化后的行为守护：解析优先级、派生 getter 与分组规则
/// 都必须跟着 [ChatMessageBody] 走，不能回到「kind + 可选字段」的老判断。
void main() {
  const member = ChatMember(id: 't1', name: '阿豆');

  Map<String, dynamic> frame({
    String kind = 'text',
    String text = '正文',
    Object? confirm,
    Object? card,
    Object? file,
    Object? progress,
    Object? interaction,
  }) {
    return <String, dynamic>{
      'id': 'm1',
      'room': 'lobby',
      'from': <String, dynamic>{
        'id': member.id,
        'name': member.name,
        'avatar': '',
      },
      'kind': kind,
      'text': text,
      'createdAt': 1_700_000_000_000,
      'confirm': confirm,
      'card': card,
      'file': file,
      'progress': progress,
      'interaction': interaction,
    };
  }

  ChatMessage message(Map<String, dynamic> map) {
    final parsed = ChatMessage.tryParse(map);
    expect(parsed, isNotNull, reason: '测试帧必须能解析');
    return parsed!;
  }

  group('解析：正文类型由 sealed body 决定', () {
    test('普通文本 / 系统 / 机器人文本各自归位', () {
      expect(message(frame()).body, isA<ChatTextBody>());
      expect(message(frame(kind: 'system')).body, isA<ChatSystemBody>());
      expect(message(frame(kind: 'bot')).body, isA<ChatBotTextBody>());
    });

    test('未知 kind 降级为普通文本，不丢消息', () {
      final parsed = message(frame(kind: 'future_kind'));
      expect(parsed.body, isA<ChatTextBody>());
      expect(parsed.text, '正文');
    });

    test('确认卡优先于结果卡与文件', () {
      final parsed = message(
        frame(
          kind: 'bot',
          confirm: <String, dynamic>{
            'status': 'pending',
            'actionLabel': '删除文件',
          },
          card: <String, dynamic>{'title': '结果'},
          file: <String, dynamic>{
            'id': 'f1',
            'name': 'a.txt',
            'url': 'https://example.invalid/a.txt',
          },
        ),
      );
      expect(parsed.body, isA<ChatConfirmBody>());
      expect(parsed.confirm?.actionLabel, '删除文件');
      expect(parsed.card, isNull);
      expect(parsed.file, isNull);
      expect(parsed.kind, ChatMessageKind.confirm);
    });

    test('交互卡解析：提问与权限请求', () {
      final parsed = message(
        frame(
          kind: 'interaction',
          text: '允许执行？',
          interaction: <String, dynamic>{
            'interactionId': 'int_1',
            'taskId': 'tsk_1',
            'kind': 'permission',
            'prompt': '允许执行？',
            'options': <Map<String, dynamic>>[
              <String, dynamic>{'id': 'allow', 'label': '允许'},
              <String, dynamic>{'id': 'deny', 'label': '拒绝', 'risk': 'high'},
            ],
            'details': <String, dynamic>{
              'tool': 'Bash',
              'command': 'rm -rf build',
            },
            'status': 'pending',
          },
        ),
      );
      expect(parsed.body, isA<ChatInteractionBody>());
      expect(parsed.kind, ChatMessageKind.interaction);
      expect(parsed.interaction?.taskId, 'tsk_1');
      expect(parsed.interaction?.isPermission, isTrue);
      expect(parsed.interaction?.options.length, 2);
      expect(parsed.interaction?.details?.command, 'rm -rf build');
    });

    test('结果卡优先于文件，且保留 text 兜底摘要', () {
      final parsed = message(
        frame(
          kind: 'text',
          text: '兜底摘要',
          card: <String, dynamic>{'title': '执行结果', 'tone': 'success'},
          file: <String, dynamic>{
            'id': 'f1',
            'name': 'a.txt',
            'url': 'https://example.invalid/a.txt',
          },
        ),
      );
      expect(parsed.body, isA<ChatBotCardBody>());
      expect(parsed.text, '兜底摘要');
      expect(parsed.card?.title, '执行结果');
      expect(parsed.file, isNull);
      expect(parsed.kind, ChatMessageKind.bot);
    });

    test('文件正文保留 ChatFile', () {
      final parsed = message(
        frame(
          kind: 'file',
          file: <String, dynamic>{
            'id': 'f1',
            'name': 'a.txt',
            'url': 'https://example.invalid/a.txt',
          },
        ),
      );
      expect(parsed.body, isA<ChatFileBody>());
      expect(parsed.file?.name, 'a.txt');
      expect(parsed.kind, ChatMessageKind.file);
    });

    test('progress 结构还原进度正文，并标记终态', () {
      final parsed = message(
        frame(
          progress: <String, dynamic>{
            'runId': 'run_1',
            'taskId': 'task_1',
            'actionId': 'device.info',
            'label': '读取设备信息',
            'status': 'success',
            'note': '完成',
          },
        ),
      );
      final body = parsed.body;
      expect(body, isA<ChatProgressBody>());
      final progress = body as ChatProgressBody;
      expect(progress.runId, 'run_1');
      expect(progress.actionId, 'device.info');
      expect(progress.isTerminal, isTrue);
      expect(parsed.text, '正文');
    });

    test('进度卡恢复时保留 phase（§6.3），旧卡为空串', () {
      final parsed = message(
        frame(
          progress: <String, dynamic>{
            'taskId': 'task_phase',
            'label': 'OpenCode · run',
            'status': 'running',
            'phase': 'tool_call',
          },
        ),
      );
      expect((parsed.body as ChatProgressBody).phase, 'tool_call');
      expect(chatRunStateLabel('tool_call'), '调用工具');
      expect(chatRunStateLabel('waiting_input'), '待回答');
      expect(chatRunStateLabel('waiting_approval'), '待确认');
      expect(chatRunStateLabel('step-finish'), 'step-finish');
      expect(chatRunStateLabel(''), '');
    });

    test('服务端终态卡字段可直接还原，且优先于结果卡', () {
      final parsed = message(
        frame(
          text: 'mac mini · device.info：执行完成',
          card: <String, dynamic>{
            'type': 'agent_run',
            'title': '结果卡',
            'tone': 'neutral',
            'fields': <Object>[],
          },
          progress: <String, dynamic>{
            'taskId': 'tsk_1',
            'botId': 'bot1',
            'actionId': 'device.info',
            'label': 'mac mini · device.info',
            'status': 'success',
            'note': '完成',
            'at': 1_700_000_000_000,
            'text': '兜底正文',
          },
        ),
      );
      final progress = parsed.body;
      expect(progress, isA<ChatProgressBody>());
      expect((progress as ChatProgressBody).status, 'success');
      expect(progress.note, '完成');
      expect(parsed.text, '兜底正文');
    });
  });

  group('兼容：旧构造入口仍归一成 sealed 正文', () {
    test('kind + confirm 走上确认卡正文', () {
      final parsed = ChatMessage(
        id: 'm2',
        room: 'lobby',
        from: member,
        kind: ChatMessageKind.confirm,
        text: '兜底',
        createdAt: DateTime.now(),
        confirm: const ChatBotConfirm(status: BotConfirmStatus.pending),
      );
      expect(parsed.body, isA<ChatConfirmBody>());
      expect(parsed.kind, ChatMessageKind.confirm);
      expect(parsed.text, '兜底');
    });

    test('kind + text 走上机器人文本正文', () {
      final parsed = ChatMessage(
        id: 'm3',
        room: 'lobby',
        from: member,
        kind: ChatMessageKind.bot,
        text: '你好',
        createdAt: DateTime.now(),
      );
      expect(parsed.body, isA<ChatBotTextBody>());
      expect(parsed.kind, ChatMessageKind.bot);
      expect(parsed.card, isNull);
    });
  });

  group('分组：按正文形态而不是 kind + 可选字段', () {
    test('确认卡、结果卡、进度卡都单独成块', () {
      final plain = message(frame());
      final confirm = message(
        frame(
          confirm: <String, dynamic>{
            'status': 'pending',
            'actionLabel': '删除文件',
          },
        ),
      );
      final card = message(frame(card: <String, dynamic>{'title': '执行结果'}));
      final progress = message(
        frame(
          progress: <String, dynamic>{'label': '读取设备信息', 'status': 'running'},
        ),
      );

      expect(startsNewChatGroup(<ChatMessage>[plain, confirm], 1), isTrue);
      expect(startsNewChatGroup(<ChatMessage>[plain, card], 1), isTrue);
      expect(startsNewChatGroup(<ChatMessage>[plain, progress], 1), isTrue);
      expect(startsNewChatGroup(<ChatMessage>[confirm, plain], 1), isTrue);
      expect(startsNewChatGroup(<ChatMessage>[card, plain], 1), isTrue);
      expect(startsNewChatGroup(<ChatMessage>[progress, plain], 1), isTrue);
    });

    test('同一人连续普通文本沿用上一块', () {
      final first = message(frame(text: '第一句'));
      final second = message(frame(text: '第二句'));
      expect(startsNewChatGroup(<ChatMessage>[first, second], 1), isFalse);
    });
  });
}

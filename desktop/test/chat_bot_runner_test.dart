import 'package:dobuilder_app_kit/models/chat_models.dart';
import 'package:dobuilder_app_kit/services/chat/chat_bot_runner.dart';
import 'package:dobuilder_app_kit/services/chat/chat_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const bot = ChatBotDef(
    id: 'bot_assistant',
    name: '助手',
    tools: ['list_messages', 'list_members'],
  );

  test('matchBotMention 命中名册里的名字并取出指令', () {
    final mention = matchBotMention('@助手 总结今天聊了什么', const [bot]);
    expect(mention, isNotNull);
    expect(mention!.bot.id, 'bot_assistant');
    expect(mention.instruction, '总结今天聊了什么');
  });

  test('matchBotMention 只认名册，空指令不算命中', () {
    expect(matchBotMention('@路人 你好', const [bot]), isNull);
    expect(matchBotMention('@助手', const [bot]), isNull);
    expect(matchBotMention('@助手   \n ', const [bot]), isNull);
    expect(matchBotMention('没有提到任何人', const [bot]), isNull);
  });

  test('matchBotMention 支持多行指令', () {
    final mention = matchBotMention('@助手\n第一行\n第二行', const [bot]);
    expect(mention?.instruction, '第一行\n第二行');
  });

  test('toolsForBot 只返回名册声明的工具', () {
    const registry = <BotTool>[ListMessagesTool(), ListMembersTool()];
    final filtered = toolsForBot(
      const ChatBotDef(id: 'b', name: 'B', tools: ['list_members', 'unknown']),
      registry,
    );
    expect(filtered.map((tool) => tool.name), ['list_members']);
    expect(
      toolsForBot(const ChatBotDef(id: 'b', name: 'B'), registry),
      isEmpty,
    );
  });

  test('toolsForRemoteBot 合并聊天工具与本机能力，并保持过滤规则', () {
    const bot = ChatBotDef(
      id: 'bot_device',
      name: '设备助手',
      tools: ['list_messages', 'list_members', 'unknown'],
      capabilities: ['device.info'],
    );
    final merged = toolsForRemoteBot(
      bot,
      chatTools: const <BotTool>[ListMessagesTool(), ListMembersTool()],
      capabilityTools: const <BotTool>[_NamedTool('device_info')],
    );
    // 未知聊天工具被过滤；本机能力即使不在 bot.tools 里也要保留。
    expect(merged.map((tool) => tool.name), [
      'list_messages',
      'list_members',
      'device_info',
    ]);
  });

  test('buildBotContext 跳过系统消息与触发消息，并按窗口截断', () {
    final base = DateTime(2026, 12, 4, 9, 30);
    ChatMessage message(
      String text, {
      bool system = false,
      String from = '终端 A',
    }) {
      return ChatMessage(
        id: 'm_$text',
        room: 'lobby',
        from: ChatMember(id: 'u1', name: from),
        kind: system ? ChatMessageKind.system : ChatMessageKind.text,
        text: text,
        createdAt: base,
      );
    }

    final messages = <ChatMessage>[
      message('早'),
      message('终端 A 加入了聊天室', system: true),
      message('中午吃啥'),
      message('@助手 总结一下'),
    ];
    final context = buildBotContext(
      messages,
      limit: 10,
      skipTailText: '@助手 总结一下',
    );
    expect(context, contains('早'));
    expect(context, contains('中午吃啥'));
    expect(context, isNot(contains('@助手 总结一下')));
    expect(context, isNot(contains('加入了聊天室')));

    final windowed = buildBotContext(messages, limit: 1);
    expect(windowed, contains('@助手 总结一下'));
    expect(windowed, isNot(contains('中午吃啥')));
  });
}

/// 测试用的具名工具：只关心 `name`，执行返回空串。
class _NamedTool implements BotTool {
  const _NamedTool(this.name);

  @override
  final String name;

  @override
  String get description => name;

  @override
  Map<String, dynamic> get parameters => const <String, dynamic>{};

  @override
  Future<String> execute(Map<String, dynamic> args, ChatService service) async {
    return '';
  }
}

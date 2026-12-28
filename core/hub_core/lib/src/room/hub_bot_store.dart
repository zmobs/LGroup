import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../daemon/hub_event_bus.dart';
import '../storage/hub_database.dart';

/// Hub 本地助手定义（`hub_bots` 表）：纯本地、由 Hub 的 LLM Orchestrator 直接运行。
class HubBot {
  const HubBot({
    required this.id,
    required this.name,
    this.systemPrompt = '',
    this.tools = defaultToolNames,
    this.ownerTerminalId = '',
  });

  /// 默认工具名册：纯 Hub 侧的记忆/历史/成员工具 + 本机能力桥。
  static const List<String> defaultToolNames = <String>[
    'remember',
    'list_messages',
    'list_members',
    'local_capability',
  ];

  static const HubBot defaultAssistant = HubBot(
    id: 'bot_assistant',
    name: '助手',
    systemPrompt: '你是 LGroup 主终端内置助手，负责回答聊天室里的问题并在需要时调用工具。',
  );

  final String id;
  final String name;
  final String systemPrompt;
  final List<String> tools;
  final String ownerTerminalId;

  /// 对齐客户端 `ChatBotDef.tryParse` 的 JSON 形状。
  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'systemPrompt': systemPrompt,
    'tools': tools,
    'type': 'local',
    'ownerTerminalId': ownerTerminalId,
    'capabilities': const <String>[],
    'writeCapabilities': const <String>[],
    'allowedRequesters': const <String>[],
    'online': true,
    'source': 'hub',
    'kind': 'primary',
    'deviceKind': 'primary',
    'slotId': '',
    'approvalMode': 'confirm',
    'isBot': true,
  };
}

/// `@名字 指令` 命中结果。
class HubBotMention {
  const HubBotMention({required this.bot, required this.instruction});

  final HubBot bot;
  final String instruction;
}

/// 只认名册里的名字：行首或空白后 `@名字`，后面必须跟非空指令。
HubBotMention? matchHubBotMention(String text, List<HubBot> bots) {
  for (final bot in bots) {
    final name = bot.name.trim();
    if (name.isEmpty) {
      continue;
    }
    final pattern = RegExp('(^|\\s)@${RegExp.escape(name)}(?=\\s|\$)');
    final match = pattern.firstMatch(text);
    if (match == null) {
      continue;
    }
    final instruction = text.substring(match.end).trim();
    if (instruction.isEmpty) {
      continue;
    }
    return HubBotMention(bot: bot, instruction: instruction);
  }
  return null;
}

/// Hub 本地助手名册：空库时返回内置默认助手（不落库，直到用户显式覆盖）。
class HubBotStore {
  HubBotStore(this.db, {HubEventBus? events, DateTime Function()? clock})
    : events = events,
      _clock = clock ?? DateTime.now;

  final HubDatabase db;
  final HubEventBus? events;
  final DateTime Function() _clock;

  int _nowMs() => _clock().millisecondsSinceEpoch;

  List<HubBot> listBots() {
    final rows = db.raw.select(
      'SELECT * FROM hub_bots ORDER BY created_at ASC, bot_id ASC',
    );
    final stored = <HubBot>[for (final row in rows) _fromRow(row)];
    final hasDefault = stored.any(
      (bot) => bot.id == HubBot.defaultAssistant.id,
    );
    return <HubBot>[if (!hasDefault) HubBot.defaultAssistant, ...stored];
  }

  HubBot? getBot(String id) {
    for (final bot in listBots()) {
      if (bot.id == id) {
        return bot;
      }
    }
    return null;
  }

  /// 新增或覆盖一个本地助手；id 统一规范成 `bot_` 前缀。
  HubBot upsertBot({
    required String id,
    required String name,
    String systemPrompt = '',
    List<String>? tools,
    String ownerTerminalId = '',
  }) {
    final botId = _normalizeBotId(id);
    final botName = name.trim();
    if (botName.isEmpty) {
      throw ArgumentError.value(name, 'name', '助手名称不能为空');
    }
    final normalizedTools = <String>[
      for (final tool in (tools ?? HubBot.defaultToolNames))
        if (tool.trim().isNotEmpty) tool.trim(),
    ];
    final now = _nowMs();
    final existing = _findRow(botId);
    final createdAt = existing == null
        ? now
        : (existing['created_at'] as int?) ?? now;
    final bot = HubBot(
      id: botId,
      name: botName,
      systemPrompt: systemPrompt.trim(),
      tools: normalizedTools,
      ownerTerminalId: ownerTerminalId.trim(),
    );
    db.transaction(() {
      db.raw.execute(
        'INSERT INTO hub_bots (bot_id, name, system_prompt, tools_json, '
        'owner_terminal_id, created_at, updated_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?) '
        'ON CONFLICT(bot_id) DO UPDATE SET name = excluded.name, '
        'system_prompt = excluded.system_prompt, tools_json = excluded.tools_json, '
        'owner_terminal_id = excluded.owner_terminal_id, '
        'updated_at = excluded.updated_at',
        <Object?>[
          bot.id,
          bot.name,
          bot.systemPrompt,
          jsonEncode(bot.tools),
          bot.ownerTerminalId,
          createdAt,
          now,
        ],
      );
    });
    events?.emit('bots.updated', <String, dynamic>{
      'bots': <Map<String, dynamic>>[
        for (final item in listBots()) item.toJson(),
      ],
    });
    return bot;
  }

  /// 删除自定义助手；若删空则自动回落内置默认助手。
  bool removeBot(String id) {
    final botId = _normalizeBotId(id);
    final removed = db.transaction(() {
      db.raw.execute('DELETE FROM hub_bots WHERE bot_id = ?', <Object?>[botId]);
      return db.raw.updatedRows > 0;
    });
    if (removed) {
      events?.emit('bots.updated', <String, dynamic>{
        'bots': <Map<String, dynamic>>[
          for (final item in listBots()) item.toJson(),
        ],
      });
    }
    return removed;
  }

  static String _normalizeBotId(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(raw, 'id', '助手 id 不能为空');
    }
    return trimmed.startsWith('bot_') ? trimmed : 'bot_$trimmed';
  }

  Row? _findRow(String botId) {
    final rows = db.raw.select(
      'SELECT * FROM hub_bots WHERE bot_id = ?',
      <Object?>[botId],
    );
    return rows.isEmpty ? null : rows.first;
  }

  HubBot _fromRow(Row row) {
    final toolsRaw = row['tools_json'] as String?;
    final tools = <String>[];
    if (toolsRaw != null && toolsRaw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(toolsRaw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is String && item.trim().isNotEmpty) {
              tools.add(item.trim());
            }
          }
        }
      } on FormatException {
        // 损坏的名册列按空工具处理。
      }
    }
    final id = row['bot_id'] as String;
    return HubBot(
      id: id,
      name: row['name'] as String,
      systemPrompt: (row['system_prompt'] as String?) ?? '',
      tools: tools,
      ownerTerminalId: (row['owner_terminal_id'] as String?) ?? '',
    );
  }
}

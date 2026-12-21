/// `ready.bots` / `bots_updated.bots` 里的机器人定义（只取权限相关字段）。
class AgentBotDef {
  const AgentBotDef({
    required this.id,
    required this.ownerTerminalId,
    required this.capabilities,
  });

  final String id;
  final String ownerTerminalId;
  final Set<String> capabilities;

  static AgentBotDef? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final id = value['id'];
    if (id is! String || id.isEmpty) {
      return null;
    }
    final owner = value['ownerTerminalId'];
    final rawCapabilities = value['capabilities'];
    return AgentBotDef(
      id: id,
      ownerTerminalId: owner is String ? owner : '',
      capabilities: rawCapabilities is List
          ? rawCapabilities.whereType<String>().toSet()
          : <String>{},
    );
  }
}

/// 房间机器人名册：`ready` 整份替换，`bots_updated` 增量合并。
class AgentBotRegistry {
  final Map<String, AgentBotDef> _bots = <String, AgentBotDef>{};

  void replace(Object? rawBots) {
    _bots.clear();
    merge(rawBots);
  }

  void merge(Object? rawBots) {
    if (rawBots is! List) {
      return;
    }
    for (final item in rawBots) {
      final bot = AgentBotDef.tryParse(item);
      if (bot != null) {
        _bots[bot.id] = bot;
      }
    }
  }

  Set<String> capabilitiesFor(String botId) =>
      _bots[botId]?.capabilities ?? const <String>{};

  String ownerOf(String botId) => _bots[botId]?.ownerTerminalId ?? '';

  void clear() => _bots.clear();
}

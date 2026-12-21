int _readCount(Object? value) {
  if (value is! num || value.isNaN || value.isInfinite || value <= 0) {
    return 0;
  }
  return value.round();
}

class ChatUsageTotals {
  const ChatUsageTotals({
    required this.messages,
    required this.files,
    required this.bytes,
    required this.rooms,
    required this.terminals,
    required this.activeDays,
  });

  final int messages;
  final int files;
  final int bytes;
  final int rooms;
  final int terminals;
  final int activeDays;

  factory ChatUsageTotals.fromJson(Object? value) {
    if (value is! Map) {
      throw const FormatException('用量汇总格式无法识别');
    }
    final map = Map<String, dynamic>.from(value);
    return ChatUsageTotals(
      messages: _readCount(map['messages']),
      files: _readCount(map['files']),
      bytes: _readCount(map['bytes']),
      rooms: _readCount(map['rooms']),
      terminals: _readCount(map['terminals']),
      activeDays: _readCount(map['days']),
    );
  }
}

class ChatUsageBucket {
  const ChatUsageBucket({
    required this.label,
    required this.messages,
    required this.files,
    required this.bytes,
  });

  final String label;
  final int messages;
  final int files;
  final int bytes;

  factory ChatUsageBucket.fromJson(Object? value) {
    if (value is! Map) {
      throw const FormatException('用量分组格式无法识别');
    }
    final map = Map<String, dynamic>.from(value);
    final rawLabel = map['label'] ?? map['day'] ?? map['room'];
    return ChatUsageBucket(
      label: rawLabel is String ? rawLabel.trim() : '',
      messages: _readCount(map['messages']),
      files: _readCount(map['files']),
      bytes: _readCount(map['bytes']),
    );
  }
}

class ChatUsage {
  const ChatUsage({
    required this.scope,
    required this.totals,
    required this.rooms,
    required this.days,
    required this.generatedAt,
    this.terminalId,
  });

  final String scope;
  final ChatUsageTotals totals;
  final List<ChatUsageBucket> rooms;
  final List<ChatUsageBucket> days;
  final DateTime generatedAt;
  final String? terminalId;

  bool get isAdmin => scope == 'admin';

  static List<ChatUsageBucket> _buckets(Object? value) {
    if (value is! List) {
      return const <ChatUsageBucket>[];
    }
    return value
        .map(ChatUsageBucket.fromJson)
        .where((bucket) => bucket.label.isNotEmpty)
        .toList(growable: false);
  }

  factory ChatUsage.fromJson(Object? value) {
    if (value is! Map) {
      throw const FormatException('用量数据格式无法识别');
    }
    final map = Map<String, dynamic>.from(value);
    final rawGeneratedAt = map['generatedAt'];
    final scope = map['scope'];
    final terminalId = map['terminalId'];
    return ChatUsage(
      scope: scope is String && scope.isNotEmpty ? scope : 'terminal',
      terminalId: terminalId is String && terminalId.isNotEmpty
          ? terminalId
          : null,
      totals: ChatUsageTotals.fromJson(map['totals']),
      rooms: _buckets(map['rooms']),
      days: _buckets(map['days']),
      generatedAt: rawGeneratedAt is num
          ? DateTime.fromMillisecondsSinceEpoch(rawGeneratedAt.toInt())
          : DateTime.now(),
    );
  }
}

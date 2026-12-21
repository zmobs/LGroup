/// 解析失败：模型没给可用结果、动作不存在等。
class BotParseException implements Exception {
  const BotParseException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一次解析的结果：动作、直接回答，或失败原因。
class BotParseDecision {
  const BotParseDecision.action({
    required this.actionId,
    this.args = const <String, dynamic>{},
    this.reason = '',
  }) : reply = null,
       error = null;

  const BotParseDecision.reply(this.reply)
    : actionId = null,
      args = const <String, dynamic>{},
      reason = '',
      error = null;

  const BotParseDecision.failure(this.error)
    : actionId = null,
      args = const <String, dynamic>{},
      reason = '',
      reply = null;

  /// 选中的动作 id；直接回答或失败时为 null。
  final String? actionId;

  /// 动作参数；只包含 Schema 里声明的字段由调用方决定。
  final Map<String, dynamic> args;

  /// 模型给出的理由，回填到审批卡。
  final String reason;

  /// 只是问询/聊天时的自然语言回答。
  final String? reply;

  /// 失败原因（模型明确拒绝或结果不可用时）。
  final String? error;

  bool get isAction => actionId != null;

  bool get isReply => reply != null;

  bool get isFailure => error != null;
}

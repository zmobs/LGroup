import 'dart:convert';

import 'package:dobuilder_chat_core/protocol.dart';

import 'decision.dart';

/// 解析模型返回：只接受 JSON 对象，动作必须在 `request.capabilities` 里。
abstract final class BotParseParser {
  /// 把模型输出翻成 [BotParseDecision]。
  ///
  /// 失败抛 [BotParseException]；调用方决定是回错误还是降级到人工确认。
  static BotParseDecision parse(
    String content, {
    required RemoteBotParseRequest request,
  }) {
    final decoded = extractJsonObject(content);
    if (decoded == null) {
      throw const BotParseException('模型没有返回可解析的 JSON');
    }
    final error = decoded['error'];
    if (error is String && error.trim().isNotEmpty) {
      throw BotParseException(error.trim());
    }
    final reply = decoded['reply'];
    if (reply is String && reply.trim().isNotEmpty) {
      return BotParseDecision.reply(reply.trim());
    }
    final actionId = decoded['actionId'];
    if (actionId is! String || actionId.trim().isEmpty) {
      throw const BotParseException('模型既没有给出动作，也没有给出回答');
    }
    final spec = request.specFor(actionId.trim());
    if (spec == null) {
      throw BotParseException('模型给出了不可用的动作：$actionId');
    }
    if (!spec.supportsPlatform(request.targetPlatform)) {
      throw BotParseException(
        '动作 ${spec.id} 不支持目标平台 ${request.targetPlatform}',
      );
    }
    final rawArgs = decoded['args'];
    final args = rawArgs is Map
        ? rawArgs.map((key, value) => MapEntry('$key', value))
        : <String, dynamic>{};
    final reason = decoded['reason'] is String
        ? (decoded['reason'] as String).trim()
        : '';
    return BotParseDecision.action(
      actionId: spec.id,
      args: args,
      reason: reason,
    );
  }

  /// 解析审批结果；无法解析时一律转人工确认，绝不自行放行。
  static ({String verdict, String risk, String reason}) parseReview(
    String content,
  ) {
    final decoded = extractJsonObject(content);
    if (decoded == null) {
      return (verdict: 'confirm', risk: '', reason: '审批结果无法解析，转人工确认');
    }
    final rawVerdict = decoded['verdict'];
    final verdict = rawVerdict == 'approve' || rawVerdict == 'reject'
        ? rawVerdict as String
        : 'confirm';
    final rawRisk = decoded['risk'];
    final risk = rawRisk == 'low' || rawRisk == 'medium' || rawRisk == 'high'
        ? rawRisk as String
        : '';
    final reason = decoded['reason'] is String
        ? (decoded['reason'] as String).trim()
        : '';
    return (verdict: verdict, risk: risk, reason: reason);
  }

  /// 从可能带 Markdown 围栏或解释文字的输出里截出第一个 JSON 对象。
  static Map<String, dynamic>? extractJsonObject(String text) {
    final start = text.indexOf('{');
    final end = text.lastIndexOf('}');
    if (start < 0 || end <= start) {
      return null;
    }
    try {
      final decoded = jsonDecode(text.substring(start, end + 1));
      return decoded is Map
          ? decoded.map((key, value) => MapEntry('$key', value))
          : null;
    } on FormatException {
      return null;
    }
  }
}

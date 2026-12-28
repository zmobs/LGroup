import 'dart:convert';

/// 从 `app.invoke` 能力返回的 JSON 包装里取出的会话信息。
///
/// 包装形状由 Flutter `BotCapabilities._invokeApp` 与 daemon
/// `AppInvokeService.invoke` 统一产出：顶层 `sessionId` / `reply` / `handoff`。
class AppInvokeReply {
  const AppInvokeReply({
    this.sessionId = '',
    this.reply = '',
    this.handoff,
    this.ok = true,
    this.reason = '',
    this.message = '',
  });

  /// 应用产生/续接的会话 id；空串表示没有。
  final String sessionId;

  /// 面向会话的可读回复；空串表示没有提取到。
  final String reply;

  /// 结构化任务交接块（`{summary, to, artifacts?}`）；没有则为 null。
  final Map<String, dynamic>? handoff;

  /// `app.invoke` 包装里的成功标志；非 JSON 文本按成功处理，不猜内容。
  final bool ok;

  /// 失败时的稳定原因（如 `notInstalled` / `invalidArguments` / `failed`）。
  final String reason;

  /// 失败时的可读说明；优先用于任务失败回执。
  final String message;

  bool get hasReply => reply.isNotEmpty;

  bool get isFailure => !ok;

  String get failureText =>
      message.isNotEmpty ? message : (reason.isNotEmpty ? reason : '应用调用失败');
}

/// 宽松解析 [app.invoke] 的 JSON 包装；非 JSON 或字段缺失返回空结果。
///
/// 解析失败不抛异常：普通动作/错误文本按原样回传，不猜内容。
AppInvokeReply parseAppInvokeReply(String text) {
  try {
    final decoded = jsonDecode(text);
    if (decoded is! Map) {
      return const AppInvokeReply();
    }
    final session = decoded['sessionId'];
    final reply = decoded['reply'];
    final rawHandoff = decoded['handoff'];
    final ok = decoded['ok'];
    final reason = decoded['reason'];
    final message = decoded['message'];
    return AppInvokeReply(
      sessionId: session is String ? session.trim() : '',
      reply: reply is String ? reply.trim() : '',
      handoff: rawHandoff is Map
          ? <String, dynamic>{
              for (final entry in rawHandoff.entries)
                '${entry.key}': entry.value,
            }
          : null,
      ok: ok is bool ? ok : true,
      reason: reason is String ? reason.trim() : '',
      message: message is String ? message.trim() : '',
    );
  } catch (_) {
    return const AppInvokeReply();
  }
}

final RegExp _handoffFence = RegExp(
  r'```handoff[ \t]*\r?\n([\s\S]*?)```',
  caseSensitive: false,
);

/// 从智能应用的回复正文里提取 ```handoff JSON``` 代码块。
///
/// 只接受对象形态；解析失败返回 null，不猜测内容。
Map<String, dynamic>? extractInlineHandoff(String reply) {
  final match = _handoffFence.firstMatch(reply);
  if (match == null) {
    return null;
  }
  final body = (match.group(1) ?? '').trim();
  if (body.isEmpty) {
    return null;
  }
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map) {
      return null;
    }
    return <String, dynamic>{
      for (final entry in decoded.entries) '${entry.key}': entry.value,
    };
  } catch (_) {
    return null;
  }
}

/// 去掉回复正文里的交接代码块，避免聊天室展示原始 JSON。
String stripInlineHandoff(String reply) {
  if (!_handoffFence.hasMatch(reply)) {
    return reply;
  }
  return reply.replaceAll(_handoffFence, '').trim();
}

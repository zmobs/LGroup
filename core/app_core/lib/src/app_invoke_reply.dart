import 'dart:convert';

/// 从 `app.invoke` 能力返回的 JSON 包装里取出的会话信息。
///
/// 包装形状由 Flutter `BotCapabilities._invokeApp` 与 daemon
/// `AppInvokeService.invoke` 统一产出：顶层 `sessionId` / `reply`。
class AppInvokeReply {
  const AppInvokeReply({this.sessionId = '', this.reply = ''});

  /// 应用产生/续接的会话 id；空串表示没有。
  final String sessionId;

  /// 面向会话的可读回复；空串表示没有提取到。
  final String reply;

  bool get hasReply => reply.isNotEmpty;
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
    return AppInvokeReply(
      sessionId: session is String ? session.trim() : '',
      reply: reply is String ? reply.trim() : '',
    );
  } catch (_) {
    return const AppInvokeReply();
  }
}

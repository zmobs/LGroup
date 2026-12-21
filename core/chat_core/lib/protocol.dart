/// Web 宿主的协议入口：只导出纯 Dart 的模型与帧构造。
///
/// `chat_core` 的默认入口还会导出 `ChatSession`（`dart:io` WebSocket / File），
/// 那套在 Flutter Web 上不能编译。替身网页只需要模型与出站帧，所以单独给一个
/// 不含 `dart:io` 的入口，避免 Web 端另抄一份协议。
///
/// 边界见 `doc/chat-core-ipc-plan.md` §3.1。
library;

export 'src/chat_data_query.dart';
export 'src/chat_models.dart';
export 'src/chat_protocol.dart';

/// 终端聊天室模型已下沉到纯 Dart 包 `dobuilder_chat_core`。
///
/// 这里只做转发：调用点（`packages/app_kit/lib/models/chat_models.dart` 与
/// `package:dobuilder_app_kit/models/chat_models.dart`）保持不变，模型定义在
/// `packages/chat_core/lib/src/chat_models.dart`，Flutter 宿主与无头 daemon
/// 共用同一份类型。只转发模型入口（不含连接会话），避免把 `ChatSession`
/// 的状态枚举带进只想用模型的调用点。边界见 doc/chat-core-ipc-plan.md §3.1。
library;

export 'package:dobuilder_chat_core/chat_models.dart';

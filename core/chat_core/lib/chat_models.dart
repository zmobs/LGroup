/// 聊天室模型入口（只含数据模型，不含连接会话）。
///
/// 主工程 `lib/models/chat_models.dart` 转发到这里；需要的宿主只拿模型，
/// 不会连带拿到 [ChatSession] 与它的状态枚举，避免与宿主自己的同名类型冲突。
library;

export 'src/chat_models.dart';

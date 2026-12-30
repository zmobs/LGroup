import 'package:lgroup_chat_core/lgroup_chat_core.dart';

import '../../core/chat_logger_adapter.dart';

/// 云端聊天室 `ChatSession` 的统一工厂。
///
/// 所有宿主侧新建的云端/共享聊天室会话都经这里创建，保证日志适配器一致，
/// 后续新增角色（例如多房间订阅）只需扩展本工厂，而不是在页面里散落 new。
class CloudChatSessionFactory {
  const CloudChatSessionFactory._();

  static ChatSession sharedRoom({required ChatCredentials credentials}) =>
      build(credentials: credentials, role: 'user');

  /// 共享房间使用可刷新凭据源：每次重连都重新走 [ChatAuthProvider.load]，
  /// 避免 access token 过期后还拿旧凭据重连。
  static ChatSession sharedRoomWithAuth({required ChatAuthProvider auth}) =>
      ChatSession(auth: auth, role: 'user', logger: appChatLogger);

  static ChatSession build({
    required ChatCredentials credentials,
    required String role,
    List<String>? roles,
  }) => ChatSession(
    credentials: credentials,
    role: role,
    roles: roles,
    logger: appChatLogger,
  );
}

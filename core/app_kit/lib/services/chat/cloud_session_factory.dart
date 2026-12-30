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

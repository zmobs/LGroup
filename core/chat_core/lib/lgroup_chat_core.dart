/// LGroup 终端聊天室内核（纯 Dart）。
///
/// 只依赖 `dart:*` 与纯 Dart 包：没有 Flutter、没有主力端数据层。
/// Flutter 宿主（主力端 / 分身 UI）与无头 daemon 都从这里拿聊天模型、
/// 协议帧与连接状态，避免两端各自维护一份。
///
/// 边界与实施计划见 `doc/chat-core-ipc-plan.md` §3.1。
library;

export 'src/chat_client_info.dart';
export 'src/chat_connection.dart';
export 'src/chat_data_query.dart';
export 'src/chat_data_write.dart';
export 'src/chat_host.dart';
export 'src/chat_logger.dart';
export 'src/chat_models.dart';
export 'src/chat_protocol.dart';
export 'src/chat_session.dart';
export 'src/chat_socket.dart';
export 'src/hub_protocol.dart';
export 'src/lan_direct.dart';
export 'src/local_addresses.dart';

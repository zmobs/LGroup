import 'dart:io';

import '../../models/chat_models.dart';
import '../chat/chat_credentials_store.dart';

/// 分身端凭据的只读入口。
///
/// 分身不再自己向 Worker 申领终端：终端身份只能由主终端生成配对码、分身
/// [AgentRuntime.pair] 兑换后写入。这里只保留读取与清除，避免出现「分身绕过
/// 主终端配额自建终端」的第二条接入路径。
class AgentProvisioner {
  AgentProvisioner({required Directory dataDirectory})
    : _store = ChatCredentialsStore(dataDirectory);

  final ChatCredentialsStore _store;

  Future<ChatCredentials?> read() => _store.read();

  Future<void> forget() => _store.clear();
}

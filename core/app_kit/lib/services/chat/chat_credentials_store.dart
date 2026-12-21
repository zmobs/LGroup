import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import '../../core/secret_protector.dart';
import '../../models/chat_models.dart';

/// 一次读盘的结果。
///
/// [credentials] 为 null 有两种完全不同的原因：这台机器从没配对过（文件不在），
/// 或者配对过但读不出来（钥匙串不可用、密文损坏、JSON 截断）。前者该引导去配对，
/// 后者该修钥匙串——把两种混成一句「请输入配对码」正是之前的坑。
class ChatCredentialsRead {
  const ChatCredentialsRead({required this.fileExists, this.credentials});

  /// 凭据文件是否存在。
  final bool fileExists;

  /// 解析成功的凭据；文件在但解析失败时为 null。
  final ChatCredentials? credentials;

  bool get readable => credentials != null;
}

/// 终端聊天室的终端凭据本地存储。
///
/// 文件放在当前数据目录的 `chat/credentials.json`，Token 写入前会经 DPAPI
/// 保护，避免明文落在磁盘上。
class ChatCredentialsStore {
  ChatCredentialsStore(this.dataDirectory);

  final Directory dataDirectory;

  File get file => File(p.join(dataDirectory.path, 'chat', 'credentials.json'));

  /// 读凭据，并同时告诉调用方「文件在不在」。
  ///
  /// 一次读盘拿到两个结论，避免先 [read] 再探一次文件是否存在——两次 IO 之间
  /// 状态可能变化，调用方也会因此把「读不出」误判成「没配对」。
  Future<ChatCredentialsRead> readWithSource() async {
    var fileExists = false;
    try {
      if (!await file.exists()) {
        return const ChatCredentialsRead(fileExists: false);
      }
      fileExists = true;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        return const ChatCredentialsRead(fileExists: true);
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return const ChatCredentialsRead(fileExists: true);
      }
      final map = Map<String, dynamic>.from(decoded);
      final token = map['token'];
      if (token is String && SecretProtector.isProtected(token)) {
        map['token'] = SecretProtector.unprotect(token);
      }
      return ChatCredentialsRead(
        fileExists: true,
        credentials: ChatCredentials.tryParse(map),
      );
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Chat',
        '读取聊天室凭据失败',
        error: error,
        stackTrace: stackTrace,
      );
      // 文件在却解不开：界面显示「已配对但无法解密」，并提供清除后重新配对入口；
      // 不直接退回输配对码，否则损坏文件仍在，重新读取还是同一个错。
      return ChatCredentialsRead(fileExists: fileExists);
    }
  }

  Future<ChatCredentials?> read() async => (await readWithSource()).credentials;

  Future<void> write(ChatCredentials credentials) async {
    final map = credentials.toJson();
    map['token'] = SecretProtector.protect(credentials.token);
    await writeStringAtomically(file, jsonEncode(map));
  }

  Future<void> clear() async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Chat',
        '清除聊天室凭据失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}

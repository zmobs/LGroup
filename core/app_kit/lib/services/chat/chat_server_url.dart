import 'dart:io';

import '../../data/app_config.dart';
import '../../models/chat_models.dart';
import 'chat_credentials_store.dart';

/// 解析云端 Worker 地址：客户端固定连接内置默认域名 [kDefaultChatServerUrl]，
/// 设置页已不再提供修改入口；历史配置与本机凭据里的地址仅作兼容兜底。
///
/// 账号页与用户聊天室都要用同一个地址：登录请求必须打到「本机凭据所属的那套
/// 部署」，否则会登录到另一台 Worker 上。三处各写一遍正是地址漂移的来源，
/// 所以收敛成这一个函数。
Future<String> resolveChatServerUrl({
  required Directory dataDirectory,
  AppConfig? config,
}) async {
  try {
    final values = await (config ?? AppConfig.instance).readPluginConfig(
      kChatCloudflareConfigId,
    );
    final configured = values['serverUrl'];
    if (configured is String) {
      final normalized = normalizeChatServerUrl(configured);
      if (normalized.isNotEmpty) {
        return normalized;
      }
    }
    final credentials = await ChatCredentialsStore(dataDirectory).read();
    if (credentials != null) {
      final normalized = normalizeChatServerUrl(credentials.serverUrl);
      if (normalized.isNotEmpty) {
        return normalized;
      }
    }
  } catch (_) {
    // 读配置失败不阻塞登录：回落到默认域名。
  }
  return normalizeChatServerUrl(kDefaultChatServerUrl);
}

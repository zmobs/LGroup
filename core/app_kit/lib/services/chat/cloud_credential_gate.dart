import '../../models/chat_models.dart';

/// 云端页启动时的四种起点状态。
///
/// 目的是把「为什么没连上」拆成互斥的结论：凭据读不出来、地址不一致、
/// 真的没配对，三者的修复动作完全不同。以前它们都被渲染成「请输入配对码」，
/// 于是出现了「服务端说在线、界面却让输码」的自相矛盾。
enum CloudCredentialPhase {
  /// 凭据可用且地址一致，可以直接连。
  ready,

  /// 凭据在，但它记的 Worker 地址和配置里的不一致。
  mismatch,

  /// 凭据文件存在却读不出来：钥匙串主密钥不可用、密文损坏或 JSON 被截断。
  unreadable,

  /// 没有凭据：分身该去配对，主力端该自动申领。
  needCredentials,
}

/// 判定云端页该进哪个状态（纯函数，便于单测）。
///
/// - [credentials]：本机凭据，读不出来传 null；
/// - [credentialFileExists]：凭据文件是否存在，用来区分「读不出」和「没配对」；
/// - [configuredServerUrl]：配置里归一化后的 Worker 地址，空串表示没配。
CloudCredentialPhase decideCloudCredentialPhase({
  required ChatCredentials? credentials,
  required bool credentialFileExists,
  required String configuredServerUrl,
}) {
  if (credentials != null) {
    final savedServer = normalizeChatServerUrl(credentials.serverUrl);
    if (savedServer.isEmpty) {
      return CloudCredentialPhase.mismatch;
    }
    final effective = configuredServerUrl.isNotEmpty
        ? configuredServerUrl
        : savedServer;
    return effective == savedServer
        ? CloudCredentialPhase.ready
        : CloudCredentialPhase.mismatch;
  }
  if (credentialFileExists) {
    return CloudCredentialPhase.unreadable;
  }
  return CloudCredentialPhase.needCredentials;
}

/// 聊天内核与宿主之间的接缝。
///
/// core 不持有凭据、不写本地偏好、不建任务台账、不执行数据查询——这些都由
/// 宿主（Flutter 进程或无头 daemon）注入。接口只描述「做什么」，不描述实现，
/// 因此两端可以各自决定存储位置与日志出口。
library;

import 'chat_models.dart';

/// 凭据来源：Flutter 宿主读钥匙串或凭据文件，daemon 读自己的配置目录。
///
/// 返回 null 表示本机还没配对：`connect()` 会保持断线状态，不排重连。
abstract interface class ChatAuthProvider {
  Future<ChatCredentials?> load();
}

/// 本机聊天偏好写回（已读回执、上下文授权、机器人同意标记）。
///
/// [syncCredentials] 在拿到凭据时调用，宿主据此刷新内存里的开关；
/// 另外三个方法只记录用户改动，落盘时机由宿主决定。
abstract interface class ChatSettingsSink {
  void syncCredentials(ChatCredentials credentials);

  void setReadReceiptsEnabled(bool enabled);

  void setBotConsentAccepted(bool accepted);

  void setBotContextEnabled(bool enabled);
}

/// 发起侧任务台账。
///
/// core 只保存宿主给的不透明句柄，不解释它的类型，也不 import 任何任务模型；
/// Flutter 宿主把它映射到任务中心，daemon 宿主可以映射到自己的任务快照。
abstract interface class ChatTaskSink {
  /// 记一条「已发起」的任务，返回宿主自己的句柄；返回 null 表示不记。
  Object? beginDispatch({
    required String clientTaskId,
    required String label,
    required String detail,
    String? initiatorId,
    String? initiatorName,
    String? targetTerminalId,
    String? targetName,
    String? appId,
  });

  void attachServerTaskId(Object handle, String serverTaskId);

  void attachTopic(Object handle, String topicId, String topicName);

  void setResultPreview(Object handle, String preview);

  void completeSuccess(Object handle, String detail);

  void completeCancelled(Object handle, String detail);

  void completeFailed(Object handle, String detail);
}

/// 主终端侧只读查询执行器。
///
/// 入参是原始查询帧与领域，返回 `*.query.result` 的 payload（含 `ok` / `code`）。
/// 注册表、保险箱解锁与字段白名单都留在宿主，core 只负责收发帧。
typedef ChatDataQueryHandler = Future<Map<String, Object?>> Function(
  Map<String, dynamic> frame,
  String domain,
);

/// 主终端侧数据写入/上传请求处理器。
///
/// 入参是原始 `data.write` / `data.upload.*` 帧，返回回帧 payload（含 `ok` / `code`）。
/// 解密、确认与落库都在宿主完成，core 只负责分发与按协议回帧。
typedef ChatDataWriteHandler = Future<Map<String, Object?>> Function(
  Map<String, dynamic> frame,
);

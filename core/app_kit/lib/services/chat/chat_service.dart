import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:flutter/foundation.dart';

import '../../core/chat_logger_adapter.dart';
import '../../models/task_record.dart';
import '../../modules/task/records/task_center_service.dart';
import '../data_query/data_query_executor.dart';
import '../satellite/satellite_data_write_relay.dart';
import 'chat_controller.dart';
import 'chat_credentials_store.dart';
import 'chat_settings_service.dart';
import 'chat_usage_service.dart';
import 'lan_direct_status.dart';

/// 聊天连接的状态机与异常已随会话进 core；这里 re-export 让既有 import 不变。
export 'package:lgroup_chat_core/lgroup_chat_core.dart'
    show ChatConnectionState, ChatException, kChatMaxUploadBytes;

/// 终端聊天室的 Flutter 宿主装配。
///
/// 连接、状态机与协议都在纯 Dart 的 `ChatSession`（`packages/chat_core`）里；
/// 这里只做三件事：
/// 1. 把宿主能力适配成 core 的接缝（凭据存储、偏好写回、任务台账、只读查询、日志）；
/// 2. `implements Listenable`，让 `ListenableBuilder` / `AnimatedBuilder` 继续可用；
/// 3. 保留旧静态工厂（`botMessageId` / `newConfirmId`），调用点不用改。
///
/// 见 doc/chat-core-ipc-plan.md §3.1 / §4 S1。
class ChatService extends ChatSession implements Listenable, ChatController {
  ChatService({
    ChatCredentialsStore? store,
    ChatSettingsService? settings,
    ChatUsageService? usageService,
    super.role,
    super.roles,
    TaskCenterService? taskCenter,
    DataQueryRegistry? dataQueryRegistry,
    SatelliteDataWriteRelay? dataWriteRelay,
    super.deviceProfile,
    super.credentials,
  }) : super(
         auth: store == null ? null : _StoreAuth(store),
         settingsSink: settings == null ? null : _SettingsSink(settings),
         taskSink: taskCenter == null ? null : _TaskSink(taskCenter),
         dataQueryHandler: _dataQueryHandler(dataQueryRegistry),
         dataWriteHandler: dataWriteRelay?.handleFrame,
         onConnected: usageService?.refresh,
         logger: appChatLogger,
       );

  /// 本机没有任何 daemon 托管，连接由本进程自己维护。
  @override
  bool get isDaemonBacked => false;

  LanDirectSnapshot _lanDirect = LanDirectSnapshot.none;

  /// 主动刷新局域网直连探测的回调；由 [RemoteBotAgent] 在挂载协调器时注入。
  Future<void> Function()? lanDirectRefresher;

  /// 重新绑定多播监听并清空旧发现状态（供界面「重新探测」与网络恢复事件使用）。
  Future<void> refreshLanDirect() async {
    final refresher = lanDirectRefresher;
    if (refresher == null) {
      return;
    }
    await refresher();
  }

  /// 局域网直连的最近一次快照；由 [LanDirectCoordinator] 更新。
  @override
  LanDirectSnapshot get lanDirect => _lanDirect;

  /// 更新直连快照并通知监听者；内容不变时不触发重建。
  void updateLanDirect(LanDirectSnapshot snapshot) {
    if (_lanDirect.sameAs(snapshot)) {
      return;
    }
    _lanDirect = snapshot;
    notifyListeners();
  }

  /// 机器人回复消息的确定性 id；静态成员不会随继承带过来，这里转发一次。
  static String botMessageId(String botId, String replyToId) =>
      ChatSession.botMessageId(botId, replyToId);

  /// 写操作确认卡片的唯一 id。
  static String newConfirmId() => ChatSession.newConfirmId();
}

/// 凭据落盘位置的适配：钥匙串 / 凭据文件都收在 [ChatCredentialsStore] 里。
class _StoreAuth implements ChatAuthProvider {
  _StoreAuth(this.store);

  final ChatCredentialsStore store;

  @override
  Future<ChatCredentials?> load() => store.read();
}

/// 偏好写回的适配：已读回执、上下文授权、机器人同意标记都写回同一份设置。
class _SettingsSink implements ChatSettingsSink {
  _SettingsSink(this.settings);

  final ChatSettingsService settings;

  @override
  void syncCredentials(ChatCredentials credentials) =>
      settings.syncFrom(credentials);

  @override
  void setReadReceiptsEnabled(bool enabled) =>
      settings.setReadReceiptsEnabled(enabled);

  @override
  void setBotConsentAccepted(bool accepted) =>
      settings.setBotConsentAccepted(accepted);

  @override
  void setBotContextEnabled(bool enabled) =>
      settings.setBotContextEnabled(enabled);
}

/// 任务台账的适配：把 core 的不透明句柄解释成 [TaskRecord]。
class _TaskSink implements ChatTaskSink {
  _TaskSink(this.center);

  final TaskCenterService center;

  @override
  Object? beginDispatch({
    required String clientTaskId,
    required String label,
    required String detail,
    String? initiatorId,
    String? initiatorName,
    String? targetTerminalId,
    String? targetName,
    String? appId,
  }) {
    return center.begin(
      source: TaskRecordSource.chatDispatch,
      label: label,
      detail: detail,
      initiatorId: initiatorId,
      initiatorName: initiatorName,
      targetTerminalId: targetTerminalId,
      targetName: targetName,
      appId: appId,
      remoteTaskId: clientTaskId,
    );
  }

  @override
  void attachServerTaskId(Object handle, String serverTaskId) =>
      center.attachRemoteTaskId(handle as TaskRecord, serverTaskId);

  @override
  void attachTopic(Object handle, String topicId, String topicName) =>
      center.attachTopic(handle as TaskRecord, topicId, topicName);

  @override
  void setResultPreview(Object handle, String preview) =>
      center.setResultPreview(handle as TaskRecord, preview);

  @override
  void completeSuccess(Object handle, String detail) =>
      center.completeSuccess(handle as TaskRecord, detail: detail);

  @override
  void completeCancelled(Object handle, String detail) =>
      center.completeCancelled(handle as TaskRecord, detail: detail);

  @override
  void completeFailed(Object handle, String detail) =>
      center.completeFailed(handle as TaskRecord, detail: detail);
}

/// 只读查询的适配：注册表里有该领域就用注册表（未声明的 op 由注册表收敛成
/// `invalid_op`），否则回 `unavailable`。
ChatDataQueryHandler? _dataQueryHandler(DataQueryRegistry? registry) {
  if (registry == null) {
    return null;
  }
  return (Map<String, dynamic> frame, String domain) async {
    final executor = registry.byDomain(domain);
    if (executor == null) {
      return <String, Object?>{
        'ok': false,
        'code': DataQueryErrorCodes.unavailable,
      };
    }
    return registry.execute(
      domain: domain,
      op: frame['op'] is String ? frame['op'] as String : '',
      requesterTerminalId: frame['requesterTerminalId'] is String
          ? frame['requesterTerminalId'] as String
          : '',
      args: dataQueryArgsFromFrame(frame),
    );
  };
}

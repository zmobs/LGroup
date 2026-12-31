import 'package:lgroup_chat_core/lgroup_chat_core.dart';

import 'lan_direct_status.dart';
import 'pending_confirm_source.dart';

/// UI 面对的聊天能力面。
///
/// 两个实现：
/// - `ChatService`：进程内直连（主力端 Windows、没有 daemon 的分身）；
/// - `DaemonChatController`（S3 第二步）：经本机控制面读写 daemon 的会话。
///
/// `ChatPage` 只依赖这个接口，所以同一个页面在两种宿主下都能工作。
/// 只声明 UI 真正用到的成员：新增 UI 依赖时先加到这里，再补实现——漏实现编译不过。
/// 继承 [Listenable]，`ListenableBuilder` / `AnimatedBuilder` 可以直接监听。
/// 见 doc/chat-core-ipc-plan.md §3.3。
abstract interface class ChatController implements PendingConfirmSource {
  // ---- 连接状态 ----
  ChatConnectionState get state;

  @override
  bool get isConnected;

  /// 局域网直连通道快照（仅本进程直连实现提供；daemon 托管/未接入为空快照）。
  LanDirectSnapshot get lanDirect;

  bool get hasCredentials;

  /// 当前凭据；未就绪时抛 `StateError`（调用方先看 [hasCredentials]）。
  ChatCredentials get credentials;

  String get displayName;

  String get avatar;

  ChatMember? get self;

  ChatSlotInfo? get selfSlot;

  @override
  bool get isServerOwner;

  /// 当前房间的控制权归属（哪台主终端持权）。
  ChatControlLease get control;

  /// 本机是否持有控制权。
  bool get holdsControl;

  /// 激活主终端主动把控制权移交给指定的在线继任主终端。
  void handoffControl(String targetTerminalId);

  /// 申请接管控制权（仅当前无人持权或激活主终端已离线时可用）。
  void takeoverControl();

  /// 主动让出控制权（按固定顺序交给在线继任，否则进入无人持权）。
  void releaseControl();

  /// 取消一条在途机器人任务（§6.2：主终端可取消本会话在途轮次）。
  void cancelBotTask(String taskId);

  String? get lastError;

  // ---- 当前群的数据 ----
  List<ChatMessage> get groupMessages;

  List<ChatMember> get members;

  List<ChatBotDef> get bots;

  /// 只包含本机拥有的机器人（决定输入框是否显示「本机助手」入口）。
  List<ChatBotDef> get localBots;

  List<ChatDeviceStatus> get devices;

  List<RemoteProject> get projects;

  ChatTopic? get activeGroup;

  /// 未归档的群列表（输入框的 `/topic` 补全用）。
  List<ChatTopic> get topics;

  /// 全部群（含已归档，群管理页用）。
  List<ChatTopic> get allTopics;

  /// 当前打开的任务群时间线。
  List<ChatMessage> get topicMessages;

  bool get hasMoreTopicMessages;

  /// 服务端认领的主终端 id；空串表示还没认领。
  String get serverOwnerId;

  /// 本机能否给这个机器人派发任务（分身只接受主终端，主终端不受限）。
  bool canDispatchTo(ChatBotDef bot);

  String? get activeGroupId;

  bool get hasMoreGroupOlder;

  bool get loadingGroupOlder;

  /// 前插历史时的版本号；页面据此决定是否保持滚动位置。
  int get historyPrependRevision;

  int get latestSeq;

  bool isRecalling(String id);

  int readCountFor(int seq);

  // ---- 生命周期 ----
  /// 连接是否由常驻 daemon 托管。
  ///
  /// true 时页面不自己 `connect`/`attachCredentials`：凭据与连接都归 daemon，
  /// 页面只订阅并渲染（否则每次进页面都会把 daemon 会话断一次重连）。
  bool get isDaemonBacked;

  /// 页面申领/重连后把新凭据交给共享实例。
  void attachCredentials(ChatCredentials value);

  Future<void> connect();

  Future<void> disconnect();

  void dispose();

  // ---- 动作 ----
  String? sendText(
    String text, {
    String? topicId,
    List<ChatFile> attachments = const <ChatFile>[],
  });

  /// 重发一条发送失败的消息（复用同一条消息 id，服务端按 id 幂等去重）。
  ///
  /// 未连接、找不到消息、不是自己发的、或消息已确认 / 正在发送中时返回 false。
  bool retryMessage(String id);

  void markRead(int lastSeq);

  void loadOlderGroup();

  void selectGroup(String? topicId);

  void recallMessage(String id);

  void rename(String name);

  void setAvatar(String avatar);

  void setReadReceipts(bool enabled);

  void setBotConsent(bool enabled);

  void setBotContext(bool enabled);

  Future<ChatReadStatus?> requestReadStatus(int seq);

  @override
  void respondBotConfirm({required String confirmId, required bool approved});

  /// 回答应用交互卡（提问 / 权限请求）。
  void respondInteraction({
    required String taskId,
    required String interactionId,
    required String answer,
  });

  /// [deferMessage] 为 true 时只上传并返回文件元数据，不落独立文件消息/不广播
  /// （远程应用会话把附件随任务消息一起派发）。
  Future<ChatFile?> uploadFile(
    String path, {
    void Function(int sent, int total)? onProgress,
    String? topicId,
    String? transferId,
    bool deferMessage = false,
  });

  Future<void> downloadFile(
    ChatFile file,
    String targetPath, {
    String? transferId,
  });

  /// 取消一次进行中的上传/下载；没有该 id 时返回 false。
  ///
  /// [transferId] 由调用方生成并传给 [uploadFile] / [downloadFile]，
  /// 两者必须是同一个值。
  bool cancelTransfer(String transferId);

  /// 派发一条结构化任务给某台设备；返回实际发出的幂等 id。
  String? dispatchBotTask({
    required String botId,
    required String actionId,
    Map<String, dynamic>? args,
    String? instruction,
    String? script,
    String? taskId,
    String? topicId,
    String? appId,
    bool userConfirmed = false,
  });

  /// 某台设备某个动作最近一条进度卡（含终态）；没有返回 null。
  ChatProgressBody? latestTaskProgress({
    required String botId,
    required String actionId,
    DateTime? since,
  });

  /// 某台设备某个应用最近一次应用管理任务进度（在途优先，其次近期终态）。
  ChatProgressBody? appTaskProgress({
    required String botId,
    required String appId,
  });

  /// 从服务端拉取某台设备最近的应用管理任务，回填 [appTaskProgress] 缓存。
  Future<void> refreshAppManageTasks({required String botId});

  // ---- 会话（任务群 / 远程应用会话） ----
  void createTopic({
    required String name,
    String kind = ChatTopicKind.group,
    String appId = '',
    String actionId = '',
    String projectId = '',
    String scopeType = '',
    String scopeId = '',
    List<String> participants = const <String>[],
    Map<String, dynamic> invokeArgs = const <String, dynamic>{},
  });

  void updateTopic(
    String topicId, {
    String? appId,
    String? actionId,
    String? projectId,
    String? scopeType,
    String? scopeId,
    List<String>? participants,
    Map<String, dynamic>? invokeArgs,
  });

  void archiveTopic(String topicId);

  void renameTopic(String topicId, String name, {bool byUser = false});

  void requestTopics({bool includeArchived = true});

  void loadTopicMessages(String topicId, {bool older = false});

  /// 把群内上一条任务结果交给另一个参与分身继续执行。
  void createTopicHandoff({
    required String topicId,
    required String toTerminalId,
    String? summary,
    String? fromTaskId,
  });

  // ---- 一次性回调 ----
  void Function(String message)? get onRecallError;
  set onRecallError(void Function(String message)? value);

  void Function()? get onRecallSuccess;
  set onRecallSuccess(void Function()? value);

  void Function(String message)? get onBotError;
  set onBotError(void Function(String message)? value);

  /// 会话（任务群 / 远程应用会话）操作被服务端拒绝时的一次性回调。
  ///
  /// 创建、编辑、改名、归档失败都走这里；不挂就等于把失败吞掉——对话框已经
  /// 关掉，用户只会看到「没反应」。
  void Function(String message)? get onTopicError;
  set onTopicError(void Function(String message)? value);

  void Function(String taskId, String status, String preview, String error)?
  get onBotTaskResult;
  set onBotTaskResult(
    void Function(String taskId, String status, String preview, String error)?
    value,
  );

  /// 注册任务终态多播监听；返回取消订阅闭包。
  ///
  /// 与一次性的 [onBotTaskResult] 并存、不互相覆盖。回调首参是派发时传入
  /// [dispatchBotTask] 的 clientTaskId，第三参是目标 botId，便于调用方精确
  /// 认领自己的派发结果；daemon 托管下若拿不到映射则 clientTaskId 为空串。
  void Function() addBotTaskResultListener(
    void Function(
      String clientTaskId,
      String serverTaskId,
      String botId,
      String status,
      String preview,
      String error,
    )
    listener,
  );
}

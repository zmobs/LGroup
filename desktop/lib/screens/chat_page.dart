import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:path/path.dart' as p;

import 'package:lgroup_app_core/app_core.dart';
import 'package:lgroup_app_kit/composition/app_scope.dart';
import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/app_text_styles.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_app_kit/data/agent_memory_store.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/data/project_memory_store.dart';
import 'package:lgroup_app_kit/data/project_repository.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_app_kit/models/llm_agent.dart';
import 'package:lgroup_app_kit/services/git_status_service.dart';
import 'package:lgroup_app_kit/services/chat/bot_capability_catalog.dart';
import 'package:lgroup_app_kit/services/chat/bot_capability_settings.dart';
import 'package:lgroup_app_kit/services/apps/app_skill_service.dart';
import 'package:lgroup_app_kit/services/chat/agent_memory.dart';
import 'package:lgroup_app_kit/services/chat/agent_memory_distiller.dart';
import 'package:lgroup_app_kit/services/chat/chat_bot_runner.dart';
import 'package:lgroup_app_kit/services/chat/chat_config_notifier.dart';
import 'package:lgroup_app_kit/services/chat/chat_credentials_store.dart';
import 'package:lgroup_app_kit/services/chat/cloud_credential_gate.dart';
import 'package:lgroup_app_kit/services/chat/chat_controller.dart';
import 'package:lgroup_app_kit/services/chat/chat_message_attention.dart';
import 'package:lgroup_app_kit/services/chat/chat_service.dart';
import 'package:lgroup_app_kit/services/chat/chat_settings_service.dart';
import 'package:lgroup_app_kit/services/chat/daemon_chat_controller.dart';
import 'package:lgroup_app_kit/services/chat/command_reviewer.dart';
import 'package:lgroup_app_kit/services/chat/complex_task_readiness.dart';
import 'package:lgroup_app_kit/services/chat/inventory_service.dart';
import 'package:lgroup_app_kit/services/chat/local_terminal.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/chat/terminal_provision_service.dart';
import 'package:lgroup_app_kit/services/hub/hub_chat_controller.dart';
import 'package:lgroup_app_kit/services/memory/project_memory_compiler.dart';
import 'package:lgroup_app_kit/services/projects/project_memory_sync.dart';
import 'package:lgroup_app_kit/services/shell_service.dart';
import 'package:lgroup_app_kit/modules/task/records/task_center_service.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';
import 'package:lgroup_app_kit/widgets/apps/app_param_form.dart';
import 'package:lgroup_app_kit/widgets/bot_capability_dialog.dart';
import 'package:lgroup_app_kit/widgets/bot_write_policy_dialog.dart';
import 'package:lgroup_app_kit/widgets/launch_target_dialog.dart';
import 'package:lgroup_app_kit/widgets/chat_avatar_picker.dart';
import 'package:lgroup_app_kit/widgets/chat_emoji_panel.dart';
import 'package:lgroup_app_kit/widgets/chat_member_sheet.dart';
import 'package:lgroup_app_kit/widgets/chat_name_avatar.dart';
import 'package:lgroup_app_kit/widgets/image_viewer_dialog.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';
import 'package:lgroup_app_kit/widgets/pane_chrome.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';

import 'topics_page.dart';

/// 云端：终端聊天室（同一人名下多台终端之间的通讯通道），只提供 IM 使用能力。
///
/// 默认的终端聊天室是开放的：知道 Worker 地址即可领取一组终端凭据，成功后加密缓存
/// 在本机，不再碰保险箱。Worker 地址写死为 [kDefaultChatServerUrl]，客户端不提供修改
/// 入口；历史安装的旧配置仅作兼容读取。
class ChatPage extends StatefulWidget {
  const ChatPage({
    super.key,
    required this.dataDirectory,
    this.projectRepository,
    this.isActive = true,
    this.config,
    this.sharedChatService,
    this.autoProvision = true,
    this.noCredentialsView,
    this.onOpenTerminalPlatforms,
    this.onOpenApps,
    this.accountController,
    this.onOpenAccount,
    this.satelliteDialog = false,
  });

  final Directory dataDirectory;

  /// 本机工程清单来源；默认取 [dataDirectory] 下的 `recent_projects.json`。
  ///
  /// 分身端的工程数据在 `agent/projects/`，与 [dataDirectory] 不是同一层，
  /// 必须由 [AgentRuntime] 把同一份仓储注入进来，否则聊天页与工程页各看各的。
  final ProjectRepository? projectRepository;

  /// 只有当前分区被选中时才自动连接，避免应用启动就建立长连接。
  final bool isActive;

  /// Worker 地址的配置来源。
  ///
  /// 默认用全局实例；测试里换成指向临时目录的实例，
  /// 免得读到开发者本机的 `config.json`。
  final AppConfig? config;

  /// 首页持有的共享 [ChatService]：顶部「云端」灯与本页复用同一条 WS。
  ///
  /// 传入时本页不再自建连接，申领到凭据后交给这个共享实例；退出本页也不销毁它，
  /// 由首页统一释放——这样离开终端聊天室后连接与灯状态都还在。
  final ChatController? sharedChatService;

  /// 没有凭据时是否允许本页自己去 Worker 申领终端。
  ///
  /// 主力端为 true（终端聊天室开放申领）；分身端的凭据由主终端配对下发，
  /// 必须关掉，否则会在这台机器上凭空多造一个终端身份。
  final bool autoProvision;

  /// 没有可用凭据时的自定义占位内容（分身端用来显示「等待主终端配对」）。
  ///
  /// 为空时沿用内置的「尚未接入云端」提示。
  final Widget? noCredentialsView;

  /// 跳到「终端」：名额、配对码、凭据都在那一页，聊天室只留会话。
  ///
  /// 为空时（分身端 / 测试）相关指路只给文案，不做跳转。
  final VoidCallback? onOpenTerminalPlatforms;

  /// 跳到「应用」：分身对话里灰掉的会话入口给出原因后，一键前往启用应用。
  final VoidCallback? onOpenApps;

  /// 全局账号状态。非空时本页的终端凭据由「登录即终端」产出（账号控制器
  /// 已经写进 `ChatCredentialsStore`），本页不再自己去 `/api/terminals` 申领。
  final AccountController? accountController;

  /// 未登录时打开账号对话框（由主壳注入，不 push 新页面）。
  final VoidCallback? onOpenAccount;

  /// true = 「分身对话」模块：左侧按分身 → 智能应用 → 会话三级展示；
  /// false = 「智能对话」：只保留大厅与任务群（satellite-dialog-design §2 v2）。
  final bool satelliteDialog;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

enum _CloudPhase {
  loading,
  noCredentials,
  provisioning,
  failed,
  ready,

  /// 云端模块需要账号登录；未登录时显示「登录账号」。
  needLogin,

  /// 凭据文件在、但读不出来（钥匙串主密钥不可用 / 密文损坏）。
  credentialsUnreadable,

  /// 凭据能读，但它记的 Worker 地址和配置里的不一致。
  credentialsMismatch,
}

class _ChatPageState extends State<ChatPage> {
  late final ChatCredentialsStore _store = ChatCredentialsStore(
    widget.dataDirectory,
  );

  /// 主题创建时列出的本机项目：只读名称与远程地址，不生成路径参数。
  late final ProjectRepository _projectRepository =
      widget.projectRepository ?? ProjectRepository(widget.dataDirectory);

  /// 账号级工程目录：包含「本机没下载」的工程与各设备的 presence。
  late final InventoryService _inventory = InventoryService(
    dataDirectory: widget.dataDirectory,
  );
  final GitStatusService _gitStatus = GitStatusService();

  final TextEditingController _messageController = TextEditingController();
  final FocusNode _messageFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();

  ChatController? _service;
  ChatCredentials? _saved;
  String _serverUrl = '';
  _CloudPhase _phase = _CloudPhase.loading;
  bool _provisioning = false;
  bool _uploading = false;

  /// 分身任务输入区暂存的附件：上传后不单独落消息，发送时随任务一起派发。
  final List<ChatFile> _pendingAttachments = <ChatFile>[];

  /// 本机是否正在处理一条 @机器人 的触发（同一客户端同时只跑一个）。
  bool _botRunning = false;

  /// @ 补全：当前 @ 的下标与候选机器人；候选为空时不展示面板。
  int? _mentionStart;
  List<ChatBotDef> _mentionMatches = const <ChatBotDef>[];

  /// `#` 补全：切换群，不会新建或改名。
  String? _topicQuery;

  /// 应用技能仓库的本地消费者；工具在每轮模型调用时按设备状态现算。
  late final AppSkillService _skills;

  /// 主终端大脑侧的长期记忆：写队列需在多次 @机器人 之间共享，故提升为字段。
  /// 存在配置根目录（非加密数据目录），锁定状态下也可读写。
  late final AgentMemoryStore _agentMemoryStore;
  late final AgentMemoryCompiler _agentMemoryCompiler;
  late final AgentMemoryDistiller _agentMemoryDistiller;
  late final ProjectMemoryStore _projectMemoryStore;
  late final ProjectMemoryCompiler _projectMemoryCompiler;
  late final ProjectMemorySync _projectMemorySync;

  /// 本轮派发之前的本地 bot 触发，任务完成后用它做一次自动汇报。
  BotMention? _lastLocalMention;
  String? _lastLocalReplyTo;
  bool _followUpRunning = false;

  /// 上传进度（0~1）；null 表示当前没有上传。
  double? _uploadProgress;

  /// 当前上传的传输 id；进度条上的「取消」用它叫停。
  String? _activeTransferId;

  String? _provisionError;
  int _lastMessageCount = 0;

  /// 距离底部小于这个像素数，就认为用户已经看到最新一条。
  static const double _kBottomSnapThreshold = 8;

  /// 距离顶部小于这个像素数就自动加载更早的一页。
  static const double _kLoadOlderThreshold = 120;

  /// 光标前的 @ 片段：行首或空白之后紧跟 `@`，再跟不含空白的内容。
  static final RegExp _mentionPattern = RegExp(r'(^|\s)@([^\s@]*)$');

  /// 输入区里小按钮的统一样式：38×38、紧凑、圆角。
  static final ButtonStyle _composerIconStyle = IconButton.styleFrom(
    minimumSize: const Size(38, 38),
    padding: EdgeInsets.zero,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadii.sm),
    ),
  );

  /// 输入区里的发送按钮样式：只留图标，尺寸与小按钮一致。
  static final ButtonStyle _composerSendStyle = FilledButton.styleFrom(
    padding: EdgeInsets.zero,
    minimumSize: const Size(38, 38),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadii.sm),
    ),
  );

  /// 用户往上翻阅时新到的消息条数，用于「N 条新消息」提示。
  int _unreadCount = 0;

  /// 是否正在执行「贴底」动画：合并同一时刻的多次滚底请求，避免动画互相打断。
  bool _autoScrolling = false;

  /// 上一次收到通知时的连接状态，用来识别「重连后重放历史消息」这种整批替换。
  ChatConnectionState _lastConnectionState = ChatConnectionState.disconnected;

  /// 上一次渲染的当前会话 id。
  ///
  /// 新建会话成功时控制器会自己切到新会话（不经 [_switchGroup]）；这里检测
  /// 变化并补上计数清零与滚底，避免停在旧会话的滚动位置和未读数上。
  String? _lastActiveGroupId;

  /// 回车发送后，平台可能还会把回车当成换行塞回输入框；下一次输入是空白就吃掉。
  bool _ignoreNextBlankInput = false;

  /// 触发顶部翻页时记录的位置，用于历史前插后补偿滚动，避免跳回顶部。
  double? _restorePixels;
  double? _restoreMaxExtent;

  /// 上一次看到的历史前插计数，用来区分「顶部翻页」与「底部新消息」。
  int _lastPrependRevision = 0;

  /// 消息提醒里的可见性登记：两个聊天页（智能 / 分身）各占一个 key。
  static int _attentionKeySeq = 0;
  late final String _attentionKey = 'chat_page_${_attentionKeySeq++}';

  /// 把「本页在前台看哪个会话」告诉消息提醒服务：同一会话的新消息不再提醒。
  void _syncAttentionVisibility() {
    final service = _service;
    ChatMessageAttention.instance.registerVisible(
      key: _attentionKey,
      active: widget.isActive && service != null,
      topicId: service?.activeGroupId ?? '',
    );
  }

  @override
  void initState() {
    super.initState();
    chatConfigRevision.addListener(_handleConfigChanged);
    _scrollController.addListener(_handleScroll);
    widget.accountController?.addListener(_handleAccountChanged);
    _syncAttentionVisibility();
    _skills = AppSkillService(dataDirectory: widget.dataDirectory);
    unawaited(_skills.load());
    _agentMemoryStore = AgentMemoryStore.shared(
      config: widget.config ?? AppConfig.instance,
    );
    _agentMemoryCompiler = AgentMemoryCompiler(_agentMemoryStore);
    _agentMemoryDistiller = AgentMemoryDistiller(
      store: _agentMemoryStore,
      configLoader: () => (widget.config ?? AppConfig.instance)
          .readLlmAgentConfig(LlmAgentId.chat),
    );
    _projectMemoryStore = ProjectMemoryStore(
      rootDirectory: widget.dataDirectory,
    );
    _projectMemoryCompiler = ProjectMemoryCompiler(_projectMemoryStore);
    _projectMemorySync = ProjectMemorySync(
      _projectMemoryStore,
      widget.dataDirectory,
    );
    unawaited(_bootstrap());
  }

  /// 账号状态变化（登录 / 终端就绪 / 换账号 / 退出）时重新判定本页凭据。
  ///
  /// 本页不再自己申领终端：凭据由 [AccountController] 写进同一个
  /// `ChatCredentialsStore`，这里只跟随状态切视图并重连。
  void _handleAccountChanged() {
    final account = widget.accountController;
    if (!mounted || account == null) {
      return;
    }
    final shared = widget.sharedChatService;
    if (shared != null && shared.isDaemonBacked) {
      // Hub 模式不依赖云端账号登录态：账号加载/登录/退出都不能把聊天页踢回登录页。
      if (!identical(_service, shared) && shared.hasCredentials) {
        _attachDaemonController(shared);
      }
      return;
    }
    if (!account.signedIn) {
      // 退出登录：断开并释放本页连接，否则 build() 仍会优先渲染旧聊天。
      _releaseCurrentService();
      if (_phase != _CloudPhase.needLogin || _service != null) {
        setState(() {
          _service = null;
          _saved = null;
          _phase = _CloudPhase.needLogin;
        });
      }
      return;
    }
    final terminal = account.terminal;
    if (terminal == null) {
      // 领取失败，或「终端已被吊销」这类停在 idle 的终态（带错误文案）都算失败；
      // 刚登录、还没开始领取的 idle（无错误文案）仍显示「正在领取」。
      final failed = _accountTerminalFailed(account);
      setState(() {
        _phase = failed ? _CloudPhase.failed : _CloudPhase.provisioning;
        _provisionError = failed
            ? (account.terminalError.isEmpty
                  ? '本机终端领取失败'
                  : account.terminalError)
            : null;
      });
      return;
    }
    if (_service != null &&
        _saved?.terminalId == terminal.terminalId &&
        _saved?.token == terminal.token) {
      return;
    }
    unawaited(_bootstrap());
  }

  /// 账号终端是否处于「失败 / 已被吊销」：账号对话框与聊天页用同一判定。
  bool _accountTerminalFailed(AccountController account) {
    return account.terminalPhase == AccountTerminalPhase.failed ||
        (account.terminalPhase == AccountTerminalPhase.idle &&
            account.terminalError.isNotEmpty);
  }

  @override
  void didUpdateWidget(covariant ChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      _maybeAutoConnect();
    }
    if (widget.isActive != oldWidget.isActive) {
      _syncAttentionVisibility();
    }
  }

  /// 历史配置变更后重新读取地址（设置页已不再提供修改入口，仅兼容旧配置）。
  ///
  /// 本页挂在 IndexedStack 里会被缓存，设置页又是 Navigator.push 的覆盖层，
  /// 单靠 initState 读一次地址，用户后来保存的地址看不到。
  void _handleConfigChanged() {
    if (!mounted) {
      return;
    }
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    chatConfigRevision.removeListener(_handleConfigChanged);
    ChatMessageAttention.instance.unregisterVisible(_attentionKey);
    _scrollController.removeListener(_handleScroll);
    widget.accountController?.removeListener(_handleAccountChanged);
    // 共享实例只摘监听、保留连接（灯与后续进入本页都靠它）；自建实例才销毁。
    _releaseCurrentService();
    _inventory.close();
    _agentMemoryDistiller.close();
    _projectMemorySync.close();
    _messageController.dispose();
    _messageFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// 读取 Worker 地址与本机凭据；地址默认固定为内置域名，历史配置与本机凭据作兜底。
  ///
  /// 「连不上」的三种原因由 [decideCloudCredentialPhase] 判定后分开报，
  /// 否则用户只会看到一句「请输入配对码」：
  /// - 没有凭据文件：真的没配对过，去配对；
  /// - 文件在但读不出：钥匙串或密文问题，需先清除本机凭据再重新配对；
  /// - 凭据在但地址不一致：不自动连接，避免连到另一套部署。
  Future<void> _bootstrap() async {
    // daemon 托管：连接与凭据都在常驻进程里。页面不读也不写本机凭据，
    // 直接挂到控制器上订阅渲染；没有凭据时仍回落配对视图（下一步走 pairViaDaemon）。
    final shared = widget.sharedChatService;
    if (shared != null && shared.isDaemonBacked && shared.hasCredentials) {
      _attachDaemonController(shared);
      return;
    }
    // 有全局账号状态时，终端凭据只认「登录即终端」：未登录、或登录了但终端
    // 还没领取成功，都先切到对应视图，不再走旧的开放申领。
    final account = widget.accountController;
    if (account != null) {
      if (!account.signedIn) {
        _releaseCurrentService();
        setState(() {
          _service = null;
          _saved = null;
          _phase = _CloudPhase.needLogin;
        });
        return;
      }
      if (account.terminal == null) {
        final failed = _accountTerminalFailed(account);
        setState(() {
          _phase = failed ? _CloudPhase.failed : _CloudPhase.provisioning;
          _provisionError = failed
              ? (account.terminalError.isEmpty
                    ? '本机终端领取失败'
                    : account.terminalError)
              : null;
        });
        return;
      }
    }
    final config = widget.config ?? AppConfig.instance;
    final values = await config.readPluginConfig(kChatCloudflareConfigId);
    final configured = values['serverUrl'];
    final configuredServer = configured is String
        ? normalizeChatServerUrl(configured)
        : '';
    final stored = await _store.readWithSource();
    final saved = stored.credentials;
    if (!mounted) {
      return;
    }
    final savedServer = saved == null
        ? ''
        : normalizeChatServerUrl(saved.serverUrl);
    // 客户端固定连接内置 Worker，但旧部署的历史配置 / 凭据仍可能指向自定义地址；
    // 这里只在历史配置存在时沿用，新安装一律走默认域名。
    final effectiveServer = configuredServer.isNotEmpty
        ? configuredServer
        : savedServer.isNotEmpty
        ? savedServer
        : normalizeChatServerUrl(kDefaultChatServerUrl);
    _serverUrl = effectiveServer;
    final gate = decideCloudCredentialPhase(
      credentials: saved,
      credentialFileExists: stored.fileExists,
      configuredServerUrl: configuredServer,
    );
    switch (gate) {
      case CloudCredentialPhase.ready:
        setState(() {
          _saved = saved;
          _phase = _CloudPhase.ready;
        });
        _maybeAutoConnect();
        return;
      case CloudCredentialPhase.mismatch:
        setState(() {
          _saved = saved;
          _phase = _CloudPhase.credentialsMismatch;
        });
        return;
      case CloudCredentialPhase.unreadable:
        setState(() => _phase = _CloudPhase.credentialsUnreadable);
        return;
      case CloudCredentialPhase.needCredentials:
        // 分身端拿不到自有申领权，也不能凭空造终端：停在「没有凭据」态等配对下发。
        if (!widget.autoProvision || effectiveServer.isEmpty) {
          setState(() => _phase = _CloudPhase.noCredentials);
          return;
        }
        await _autoProvision(
          keepDisplayName: saved?.displayName,
          keepAvatar: saved?.avatar,
        );
        return;
    }
  }

  /// 失败重试：有全局账号时让账号控制器重新领取终端，否则退回旧申领。
  Future<void> _retryProvision() async {
    final account = widget.accountController;
    if (account != null) {
      await account.ensureTerminal();
      if (mounted) {
        await _bootstrap();
      }
      return;
    }
    await _autoProvision(
      keepDisplayName: _saved?.displayName,
      keepAvatar: _saved?.avatar,
    );
  }

  /// 把页面挂到 daemon 托管的控制器上：只订阅，不连接、不落凭据。
  ///
  /// [ChatPage._saved] 保持 null —— daemon 才是凭据权威；页面里少数需要
  /// 「当前凭据」的地方都用 `_saved ?? service.credentials` 兜底。
  void _attachDaemonController(ChatController controller) {
    if (identical(_service, controller)) {
      return;
    }
    _releaseCurrentService();
    controller.addListener(_handleServiceChanged);
    controller.onRecallError = _handleRecallError;
    controller.onRecallSuccess = _handleRecallSuccess;
    controller.onBotError = _handleBotError;
    controller.onTopicError = _handleTopicError;
    controller.onBotTaskResult = _handleBotTaskResult;
    setState(() {
      _service = controller;
      _saved = null;
      _phase = _CloudPhase.ready;
      _lastConnectionState = controller.state;
      _lastActiveGroupId = controller.activeGroupId;
      _lastMessageCount = controller.groupMessages.length;
      _unreadCount = 0;
    });
  }

  /// 清除已损坏的本机凭据，回到配对入口。
  ///
  /// 服务端名额不会被本机解绑，所以提示用户先在主力端解绑并生成新配对码；
  /// 清掉文件后再走 [_bootstrap]，分身会落到「等待主终端配对」视图，
  /// 主终端则按原有逻辑自动申领。
  Future<void> _startRePair() async {
    final confirmed = await showAppConfirm(
      context,
      title: '清除损坏的凭据并重新配对？',
      message:
          '这会删除本机已损坏的凭据文件，并显示配对码输入框。'
          '请先在主力端解绑这台设备并生成新的配对码；旧 Token 不会因本机清文件而失效。',
      actionLabel: '清除并重配',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    await _store.clear();
    if (!mounted) {
      return;
    }
    AppLogger.instance.info('Chat', '已清除损坏凭据，转入重新配对');
    await _bootstrap();
  }

  /// 用凭据里的地址覆盖配置。
  ///
  /// 凭据是配对时服务端签发的真源，配置里的地址可能只是手滑改错；改成一致后
  /// 直接重连，不让用户去重新生成一个一次性配对码。
  Future<void> _useCredentialServerUrl() async {
    final saved = _saved;
    if (saved == null) {
      return;
    }
    final normalized = normalizeChatServerUrl(saved.serverUrl);
    if (normalized.isEmpty) {
      return;
    }
    final config = widget.config ?? AppConfig.instance;
    try {
      await config.writePluginConfig(kChatCloudflareConfigId, {
        'serverUrl': normalized,
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '保存 Worker 地址失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存 Worker 地址失败：$error');
      }
      return;
    }
    notifyChatConfigChanged();
    if (mounted) {
      context.showAppMessage('已改用凭据里的 Worker 地址');
    }
    await _bootstrap();
  }

  /// 向 Worker 申领一组终端凭据（默认终端聊天室开放，无需保险箱）。
  ///
  /// 成功后凭据立即加密落盘并建立连接；Token 只做一程内存传递，
  /// 不显示、不进剪贴板、不写日志。
  ///
  /// [keepDisplayName] 是用户自定义的聊天显示名，重新申领时沿用，
  /// 避免把用户起的名字冲回设备名。
  /// [keepAvatar] 同理，避免把用户选的头像冲掉。
  Future<void> _autoProvision({
    String? keepDisplayName,
    String? keepAvatar,
  }) async {
    if (_provisioning) {
      return;
    }
    final server = _serverUrl;
    if (server.isEmpty) {
      setState(() => _phase = _CloudPhase.noCredentials);
      return;
    }

    setState(() {
      _provisioning = true;
      _phase = _CloudPhase.provisioning;
      _provisionError = null;
    });
    final service = TerminalProvisionService();
    try {
      final name = _deviceName();
      // 设备名作为终端标签（服务端在自定义名为空时用它兜底）；
      // 自定义名与头像沿用旧值，换服务器申领时不会把用户起的名字、头像冲掉。
      final customName = keepDisplayName ?? '';
      final customAvatar = keepAvatar ?? '';
      final terminal = await service.create(
        serverUrl: server,
        label: name,
        displayName: customName,
        avatar: customAvatar,
      );
      final credentials = ChatCredentials(
        serverUrl: server,
        terminalId: terminal.id,
        token: terminal.token,
        room: kChatDefaultRoom,
        displayName: customName,
        avatar: customAvatar,
      );
      if (!mounted) {
        return;
      }
      await _connect(credentials);
      if (mounted) {
        context.showAppMessage('终端已申领并连接');
      }
    } on TerminalProvisionException catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '申领终端凭据失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() {
          _phase = _CloudPhase.failed;
          _provisionError = error.message;
        });
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '申领终端失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() {
          _phase = _CloudPhase.failed;
          _provisionError = '申领终端失败：$error';
        });
      }
    } finally {
      service.close();
      if (mounted) {
        setState(() => _provisioning = false);
      }
    }
  }

  String _deviceName() {
    final host = Platform.localHostname.trim();
    return host.isEmpty ? 'LGroup 终端' : host;
  }

  void _maybeAutoConnect() {
    if (!widget.isActive || _service != null) {
      return;
    }
    final saved = _saved;
    if (saved == null || _phase != _CloudPhase.ready) {
      return;
    }
    unawaited(_connect(saved));
  }

  /// 摘掉本页对当前连接的监听；连接不归本页所有时（共享实例）不销毁它。
  void _releaseCurrentService() {
    final service = _service;
    if (service == null) {
      return;
    }
    service.removeListener(_handleServiceChanged);
    if (!identical(service, widget.sharedChatService)) {
      service.dispose();
    }
  }

  Future<void> _connect(ChatCredentials credentials) async {
    final normalized = credentials.normalizedServerUrl;
    if (normalized.isEmpty) {
      setState(() {
        _phase = _CloudPhase.noCredentials;
      });
      return;
    }
    final prepared = credentials.copyWith(
      serverUrl: normalized,
      // 房间：账号化之后由服务端按账号派生（owner 是 lobby、member 是
      // `u_<uid>/lobby`），有全局账号时必须尊重凭据里的房间串，否则成员会
      // 被名额房间校验拒掉。没有账号能力的旧路径仍固定回默认房间。
      room: widget.accountController == null
          ? kChatDefaultRoom
          : credentials.room.trim().isEmpty
          ? kChatDefaultRoom
          : credentials.room.trim(),
    );

    // 释放上一个连接：共享实例只摘监听、不销毁（归首页所有）。
    _releaseCurrentService();
    final shared = widget.sharedChatService;
    final ChatController service;
    if (shared != null) {
      // daemon 托管的会话：凭据与连接都归 daemon，页面只订阅渲染，不重连。
      if (!shared.isDaemonBacked) {
        // 复用首页持有的那一条 WS：换上新凭据即可，页面不接管它的生命周期。
        // 凭据指向的服务器/终端变了时，共享实例可能还连着旧目标；
        // connect() 对已连接状态会直接返回，必须先断开重连。
        final previous = shared.hasCredentials ? shared.credentials : null;
        final requiresReconnect =
            previous != null &&
            (previous.wsUrl != prepared.wsUrl ||
                previous.terminalId != prepared.terminalId ||
                previous.token != prepared.token ||
                previous.room != prepared.room);
        if (requiresReconnect) {
          await shared.disconnect();
        }
        shared.attachCredentials(prepared);
      }
      service = shared;
    } else {
      service = ChatService(
        store: _store,
        credentials: prepared,
        settings: ChatSettingsService.instance,
        taskCenter: TaskCenterService.instance,
      );
    }
    service.addListener(_handleServiceChanged);
    // 撤回失败（如超过 2 分钟）走 toast 反馈，不影响连接状态。
    service.onRecallError = _handleRecallError;
    service.onRecallSuccess = _handleRecallSuccess;
    service.onBotError = _handleBotError;
    service.onTopicError = _handleTopicError;
    service.onBotTaskResult = _handleBotTaskResult;

    setState(() {
      _service = service;
      _saved = prepared;
      _phase = _CloudPhase.ready;
      _provisionError = null;
      _lastMessageCount = 0;
      _lastActiveGroupId = service.activeGroupId;
      _unreadCount = 0;
      _lastConnectionState = ChatConnectionState.disconnected;
    });

    try {
      await _store.write(prepared);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '保存云端凭据失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存云端凭据失败：$error');
      }
    }
    // daemon 托管的会话由常驻进程连，页面不重复 connect（否则会断别人已有连接）。
    if (!service.isDaemonBacked) {
      unawaited(service.connect());
    }
  }

  /// 收到服务通知后刷新界面。
  ///
  /// 新消息一律滚到最底部，保证始终停在最新一条；只有顶部翻页（前插历史）
  /// 例外，此时保持当前阅读位置不跳。
  void _handleServiceChanged() {
    if (!mounted) {
      return;
    }
    _syncAttentionVisibility();
    final service = _service;
    if (service == null) {
      return;
    }
    final activeGroupId = service.activeGroupId;
    if (activeGroupId != _lastActiveGroupId) {
      _lastActiveGroupId = activeGroupId;
      _lastMessageCount = 0;
      _unreadCount = 0;
      _restorePixels = null;
      _restoreMaxExtent = null;
      _lastPrependRevision = service.historyPrependRevision;
      setState(() {});
      _scrollToBottom();
      _maybeMarkRead(service);
      return;
    }
    final count = service.groupMessages.length;
    final state = service.state;
    // 重连成功后服务端会整份重放最新一页，这种批量替换不算「新消息」。
    final historyReloaded =
        state == ChatConnectionState.connected &&
        _lastConnectionState != ChatConnectionState.connected;
    _lastConnectionState = state;
    // 顶部翻页是往前插历史，不能当成底部来了新消息处理。
    final prepended = service.historyPrependRevision != _lastPrependRevision;
    _lastPrependRevision = service.historyPrependRevision;
    final delta = count - _lastMessageCount;
    _lastMessageCount = count;

    var shouldScroll = false;
    if (historyReloaded) {
      _unreadCount = 0;
      shouldScroll = true;
      // 重连会整页替换，之前为翻页记下的补偿位置已经失效。
      _restorePixels = null;
      _restoreMaxExtent = null;
      _maybeMarkRead(service);
    } else if (!prepended && delta > 0) {
      // 新消息统一贴到最底部，不再区分用户是否正在往上翻阅。
      _unreadCount = 0;
      shouldScroll = true;
      _maybeMarkRead(service);
    }
    setState(() {});
    if (shouldScroll) {
      _scrollToBottom();
    }
    if (prepended) {
      _scheduleScrollRestore();
    }
  }

  /// 撤回失败时弹一条错误提示（服务端回 `error.code == 'recall'`）。
  void _handleRecallError(String message) {
    if (!mounted) {
      return;
    }
    context.showAppError(message);
  }

  /// 撤回成功时弹一条确认提示。
  void _handleRecallSuccess() {
    if (!mounted) {
      return;
    }
    context.showAppMessage('消息已撤回');
  }

  /// 机器人回复被服务端拒绝时弹一条错误提示（`error.code == 'bot'`）。
  void _handleBotError(String message) {
    if (!mounted) {
      return;
    }
    context.showAppError(message);
  }

  /// 会话（任务群 / 远程应用会话）操作被服务端拒绝时弹错误（`error.code == 'topic'`）。
  ///
  /// 创建对话框在提交成功（本地校验通过）后就会关掉，服务端拒绝只能在这里
  /// 补一条提示；否则用户看到的就是「点了创建，什么都没发生」。
  void _handleTopicError(String message) {
    AppLogger.instance.error('Chat', '会话操作失败：$message');
    if (!mounted) {
      return;
    }
    context.showAppError(message);
  }

  /// 任务结果回填后再跑一轮本地模型汇报。
  ///
  /// 只跟一次：汇报轮里再派发的新任务不会触发下一轮自动汇报，避免自激循环。
  void _handleBotTaskResult(
    String taskId,
    String status,
    String preview,
    String error,
  ) {
    final service = _service;
    final mention = _lastLocalMention;
    final replyToId = _lastLocalReplyTo;
    if (service == null ||
        mention == null ||
        replyToId == null ||
        status != 'success' ||
        !mounted ||
        _botRunning ||
        _followUpRunning) {
      return;
    }
    _followUpRunning = true;
    final summary = preview.isEmpty ? '任务已完成' : preview;
    unawaited(
      _runBot(
        service,
        mention,
        replyToId,
        followUpInstruction: '刚派发的任务 $taskId 已完成，结果：$summary。请直接汇报结果，不要重新派发。',
      ).whenComplete(() => _followUpRunning = false),
    );
  }

  /// 把本机读游标推进到当前已加载的最新 seq（贴底/回底时调用）。
  void _maybeMarkRead(ChatController service) {
    final seq = service.latestSeq;
    if (seq > 0) {
      service.markRead(seq);
    }
  }

  /// 用户手动滚回底部时清掉未读计数。
  void _handleScroll() {
    _maybeLoadOlder();
    if (_unreadCount == 0 || !_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    if (position.pixels < position.maxScrollExtent - _kBottomSnapThreshold) {
      return;
    }
    // 内容尺寸变化时位置修正可能发生在布局阶段，延到本帧结束后再改状态。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _unreadCount == 0) {
        return;
      }
      setState(() => _unreadCount = 0);
      _maybeMarkRead(_service!);
    });
  }

  /// 滚动到接近顶部时请求当前群更早的一页，并记住当前位置用于前插后补偿。
  ///
  /// 默认群走房间历史分页，任务群走主题时间线分页（`ChatService.loadOlderGroup`）。
  void _maybeLoadOlder() {
    final service = _service;
    if (service == null ||
        !service.hasMoreGroupOlder ||
        service.loadingGroupOlder ||
        !_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    if (position.pixels > _kLoadOlderThreshold) {
      return;
    }
    _restorePixels ??= position.pixels;
    _restoreMaxExtent ??= position.maxScrollExtent;
    service.loadOlderGroup();
  }

  /// 历史前插后把可视位置往下挪同样高度，避免用户被拽到顶部。
  void _scheduleScrollRestore() {
    final pixels = _restorePixels;
    final oldMaxExtent = _restoreMaxExtent;
    _restorePixels = null;
    _restoreMaxExtent = null;
    if (pixels == null || oldMaxExtent == null) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) {
        return;
      }
      final position = _scrollController.position;
      final delta = position.maxScrollExtent - oldMaxExtent;
      if (delta <= 0) {
        return;
      }
      _scrollController.jumpTo(
        (pixels + delta).clamp(0.0, position.maxScrollExtent).toDouble(),
      );
    });
  }

  /// 点「N 条新消息」回到最新一条。
  void _jumpToLatest() {
    setState(() => _unreadCount = 0);
    _scrollToBottom();
    final service = _service;
    if (service != null) {
      _maybeMarkRead(service);
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients || _autoScrolling) {
        return;
      }
      final position = _scrollController.position;
      final target = position.maxScrollExtent;
      if ((position.pixels - target).abs() < 0.5) {
        return;
      }
      _autoScrolling = true;
      _scrollController
          .animateTo(
            target,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
          )
          .whenComplete(() {
            _autoScrolling = false;
            if (!mounted || !_scrollController.hasClients) {
              return;
            }
            // ListView 是懒布局的：新气泡的高度可能要到下一轮布局才算进
            // maxScrollExtent，动画结束后再校对一次，确保真的贴到最底部。
            final current = _scrollController.position;
            if (current.pixels < current.maxScrollExtent - 0.5) {
              _scrollController.jumpTo(current.maxScrollExtent);
            }
          });
    });
  }

  /// 发送当前输入框里的内容。
  void _send() {
    final text = _messageController.text;
    final service = _service;
    if (service == null) {
      return;
    }
    if (_isActiveTopicReadOnly(service)) {
      // 离线分身的历史会话只读：切到会话仍可查看，但不能往里发消息。
      return;
    }
    if (text.trim().isEmpty && _pendingAttachments.isEmpty) {
      // 只剩空白行时清掉，避免输入框卡在空行上发不出去。
      if (text.isNotEmpty) {
        _messageController.clear();
      }
      // 平台可能仍会把这次回车当换行塞回来，一并吃掉。
      _ignoreNextBlankInput = true;
      return;
    }
    // 离线设备收不到任务：@ 到离线的分身直接拦下，别让消息「发出去了却永远不执行」。
    final offlineBot = _offlineMentionedBot(service, text);
    if (offlineBot != null) {
      _showBotOfflineHint(offlineBot);
      return;
    }
    // 发送目标就是当前所在的群；默认群不带主题。
    final attachments = List<ChatFile>.of(_pendingAttachments);
    final sentId = service.sendText(text, attachments: attachments);
    if (sentId == null) {
      // 没连上 / 被本地拦截：保留输入框内容并明确提示，不能静默清空让人以为发出去了。
      context.showAppError('消息没有发出：当前未连接到主终端服务，请稍后重试');
      return;
    }
    _messageController.clear();
    if (attachments.isNotEmpty) {
      setState(() => _pendingAttachments.clear());
    }
    if (_topicQuery != null) {
      setState(() => _topicQuery = null);
    }
    if (_mentionStart != null || _mentionMatches.isNotEmpty) {
      setState(() {
        _mentionStart = null;
        _mentionMatches = const <ChatBotDef>[];
      });
    }
    // 多行输入框里回车还可能被平台当成换行塞回来，下一次变化时把这条空行吃掉。
    _ignoreNextBlankInput = true;
    // 自己发消息时无论当时在看哪段历史，都回到最新一条：
    // 否则刚发出去的内容可能停在可视区外，看起来像“没发出去”。
    _jumpToLatest();
    _maybeTriggerBots(service, text, sentId);
  }

  /// 自己发出的消息命中 `@机器人名` 时，在本机异步跑一次机器人流程。
  ///
  /// 只处理自己发出的消息：别人的 @ 由对方客户端负责，避免多端各跑一遍。
  void _maybeTriggerBots(
    ChatController service,
    String text,
    String replyToId,
  ) {
    // Hub 模式由主终端 daemon 统一编排本地助手，客户端只收发消息，不再本地重跑。
    if (service is HubChatController) {
      return;
    }
    // 远程 bot 由服务端路由到 owner 设备；本机再跑一遍会重复执行。
    final localBots = service.localBots;
    if (localBots.isEmpty) {
      return;
    }
    final mention = matchBotMention(text, localBots);
    if (mention == null) {
      return;
    }
    if (_botRunning) {
      context.showAppMessage('上一条还在处理，请稍等');
      return;
    }
    _lastLocalMention = mention;
    _lastLocalReplyTo = replyToId;
    unawaited(_runBot(service, mention, replyToId));
  }

  Future<void> _runBot(
    ChatController service,
    BotMention mention,
    String replyToId, {
    String? followUpInstruction,
  }) async {
    // 本机助手（LLM）只在主力端的进程内会话里跑：分身接的是 daemon 会话，
    // 没有本地大模型，也没有发送机器人回复的通道。
    final ChatService? local = service is ChatService ? service : null;
    if (local == null) {
      context.showAppError('本机助手只在主力端运行');
      return;
    }
    setState(() => _botRunning = true);
    // 复核器与助手共用同一次触发的生命周期：只在该次 @ 内做独立复核，
    // 结束后释放它自己的 HTTP 客户端。
    final reviewer = CommandReviewer(
      configLoader: () => (widget.config ?? AppConfig.instance)
          .readLlmAgentConfig(LlmAgentId.review),
    );
    try {
      if (!await _ensureBotConsent(service) || !mounted) {
        return;
      }
      // 当前话题绑定的云端工程：先把云端记忆拉到本地，注入时才拿得到。
      // 最多等 2 秒，网络慢就按本地已有内容继续，不阻塞回复。
      final projectId = service.activeGroup?.projectId ?? '';
      if (projectId.isNotEmpty) {
        try {
          await _projectMemorySync
              .sync(projectId)
              .timeout(const Duration(seconds: 2));
        } catch (error) {
          AppLogger.instance.debug(
            'ProjectMemory',
            '聊天前同步工程记忆失败：$projectId（$error）',
          );
        }
      }
      await ChatBotRunner(
        service: local,
        // 与设置页同源：测试里注入的 config 也能读到 LLM 配置。
        configLoader: () => (widget.config ?? AppConfig.instance)
            .readLlmAgentConfig(LlmAgentId.chat),
        tools: <BotTool>[
          ...defaultChatTools,
          // 只有房间里有可派发的设备时才给模型这个工具，避免无意义调用。
          if (service.devices.any((device) => device.capabilities.isNotEmpty))
            DispatchTaskTool(local, reviewer: reviewer.review),
          ...skillTools(_skills, local),
          // 长期记忆写入口：只在主终端本地助手挂载，分身/远程路径默认没有。
          RememberTool(_agentMemoryStore),
        ],
        memoryCompiler: _agentMemoryCompiler,
        memoryDistiller: _agentMemoryDistiller,
        projectMemoryCompiler: _projectMemoryCompiler,
        projectMemoryId: projectId,
      ).run(
        bot: mention.bot,
        instruction: followUpInstruction ?? mention.instruction,
        replyToId: replyToId,
        onError: (message) {
          if (mounted) {
            context.showAppError(message);
          }
        },
      );
    } finally {
      reviewer.close();
      if (mounted) {
        setState(() => _botRunning = false);
      }
    }
  }

  /// 首次触发前确认数据约定（聊天上下文会发给本机配置的大模型）。
  Future<bool> _ensureBotConsent(ChatController service) async {
    if (_saved?.botConsentAccepted == true) {
      return true;
    }
    final agreed = await showAppConfirm(
      context,
      title: '使用聊天助手',
      message:
          '助手会用本机配置的大模型处理这条指令。'
          '开启上下文共享时，最近若干条聊天记录会一起发送给该模型服务；'
          '助手的回答会广播给房间里所有人。',
      actionLabel: '同意并继续',
    );
    if (!agreed || !mounted) {
      return false;
    }
    await _saveCredentials(
      (_saved ?? service.credentials).copyWith(botConsentAccepted: true),
    );
    service.setBotConsent(true);
    return true;
  }

  /// 本机设备对应的设备助手（由常驻代理自注册），没有则返回 null。
  ChatBotDef? _deviceBot(ChatController service) {
    final selfId = service.credentials.terminalId;
    for (final bot in service.bots) {
      if (bot.isRemote && bot.ownerTerminalId == selfId) {
        return bot;
      }
    }
    return null;
  }

  /// 本机助手设置：能力开关与写操作权限。
  ///
  /// 派发权限是固定规则（分身只接受主终端调用），不再提供成员白名单；
  /// 助手由设备注册自动生成，名称与归属不可修改。
  Future<void> _editDevicePermissions(ChatBotDef bot) async {
    final service = _service;
    if (service == null) {
      return;
    }
    final selfId = service.credentials.terminalId;
    final otherMembers = [
      for (final member in service.members)
        if (member.id != selfId) member,
    ];
    final rule = service.isServerOwner
        ? '主终端不接收其他终端的任务；只有你能把任务派给分身。'
        : '只接受主终端派发的任务；其他分身不能调用本机。';
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, _) {
            final scheme = Theme.of(context).colorScheme;
            return AlertDialog(
              title: const Text('本机助手'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      bot.name,
                      style: TextStyle(
                        fontSize: AppTextSizes.body,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: AppSpacing.xs),
                      child: Text(
                        '名称跟随你的显示名自动生成，不可修改',
                        style: AppTextStyles.small(scheme),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      rule,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        height: 1.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      bot.online ? '状态：在线' : '状态：离线',
                      style: AppTextStyles.small(scheme),
                    ),
                    ListenableBuilder(
                      listenable: BotCapabilitySettings.instance,
                      builder: (listenContext, _) {
                        final settings = BotCapabilitySettings.instance;
                        final enabled = <String>[
                          for (final info in kBotCapabilityCatalog)
                            if (settings.isEnabled(info.id)) info.label,
                        ];
                        return Padding(
                          padding: const EdgeInsets.only(top: AppSpacing.xs),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                enabled.isEmpty
                                    ? '当前没有开启任何能力，助手无法读取本机数据'
                                    : '已开启 ${enabled.length} 项能力：${enabled.join('、')}',
                                style: TextStyle(
                                  fontSize: AppTextSizes.small,
                                  height: 1.5,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              Wrap(
                                spacing: AppSpacing.sm,
                                children: [
                                  TextButton.icon(
                                    onPressed: () => unawaited(
                                      showBotCapabilityDialog(listenContext),
                                    ),
                                    icon: const Icon(
                                      Icons.tune_rounded,
                                      size: 16,
                                    ),
                                    label: const Text('能力设置'),
                                  ),
                                  TextButton.icon(
                                    onPressed: () => unawaited(
                                      showLaunchTargetDialog(listenContext),
                                    ),
                                    icon: const Icon(
                                      Icons.apps_rounded,
                                      size: 16,
                                    ),
                                    label: const Text('可启动程序'),
                                  ),
                                  TextButton.icon(
                                    onPressed: () => unawaited(
                                      showBotWritePolicyDialog(
                                        listenContext,
                                        members: otherMembers,
                                        selfId: selfId,
                                      ),
                                    ),
                                    icon: const Icon(
                                      Icons.gpp_good_outlined,
                                      size: 16,
                                    ),
                                    label: const Text('写操作权限'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('关闭'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  /// 开/关「允许机器人读取群聊上下文」，并落盘到凭据。
  void _toggleBotContext(ChatController service) {
    final next = !service.credentials.botContextEnabled;
    service.setBotContext(next);
    unawaited(
      _saveCredentials(
        (_saved ?? service.credentials).copyWith(botContextEnabled: next),
      ),
    );
    if (mounted) {
      context.showAppMessage(next ? '已允许助手读取上下文' : '已禁止助手读取上下文');
    }
  }

  Future<void> _saveCredentials(ChatCredentials updated) async {
    setState(() => _saved = updated);
    ChatSettingsService.instance.syncFrom(updated);
    try {
      await _store.write(updated);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '保存聊天设置失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 输入框内容变化：吃掉发送后平台补回来的那条空行。
  void _handleComposerChanged(String value) {
    if (!_ignoreNextBlankInput) {
      return;
    }
    _ignoreNextBlankInput = false;
    if (value.trim().isEmpty) {
      _messageController.clear();
    }
  }

  /// 光标前落在 `@` 后面时，按名册刷新候选机器人。
  ///
  /// 只认光标前的 `@名字` 片段，避免整段历史都被当成查询串。
  void _refreshMentionSuggestions(ChatController service) {
    final text = _messageController.text;
    final selection = _messageController.selection;
    final cursor = selection.isValid ? selection.start : text.length;
    final match = cursor >= 0 && cursor <= text.length
        ? _mentionPattern.firstMatch(text.substring(0, cursor))
        : null;
    if (match == null) {
      if (_mentionStart == null && _mentionMatches.isEmpty) {
        return;
      }
      setState(() {
        _mentionStart = null;
        _mentionMatches = const <ChatBotDef>[];
      });
      return;
    }
    final query = (match.group(2) ?? '').toLowerCase();
    // 任务群里只补全群内终端对应的助手：群外助手服务端会拒绝 @，提前挡掉。
    final group = service.activeGroup;
    final participants = group?.participants ?? const <String>[];
    final matches =
        <ChatBotDef>[
          for (final bot in service.bots)
            if (bot.name.isNotEmpty &&
                bot.name.toLowerCase().contains(query) &&
                (participants.isEmpty ||
                    bot.ownerTerminalId.isEmpty ||
                    participants.contains(bot.ownerTerminalId)))
              bot,
        ]..sort((a, b) {
          if (a.isDevice != b.isDevice) {
            return a.isDevice ? -1 : 1;
          }
          return a.name.compareTo(b.name);
        });
    final limited = matches.take(6).toList(growable: false);
    setState(() {
      _mentionStart = cursor - query.length - 1;
      _mentionMatches = limited;
    });
  }

  /// `#` 候选只来自服务端的未归档主题；查询串是光标前最后一段 `#xxx`。
  void _refreshTopicSuggestions(ChatController service) {
    final text = _messageController.text;
    final selection = _messageController.selection;
    final cursor = selection.isValid ? selection.start : text.length;
    final prefix = cursor >= 0 && cursor <= text.length
        ? text.substring(0, cursor)
        : '';
    final hash = prefix.lastIndexOf('#');
    if (hash < 0 || (hash > 0 && RegExp(r'\S').hasMatch(prefix[hash - 1]))) {
      if (_topicQuery == null) {
        return;
      }
      setState(() => _topicQuery = null);
      return;
    }
    final query = prefix.substring(hash + 1);
    if (query.contains(RegExp(r'\s'))) {
      if (_topicQuery == null) {
        return;
      }
      setState(() => _topicQuery = null);
      return;
    }
    if (_topicQuery == query) {
      return;
    }
    setState(() => _topicQuery = query);
  }

  List<ChatTopic> get _topicMatches {
    final query = _topicQuery;
    // 分身对话按分身/应用筛选会话，`#` 切任务是智能对话的快捷方式，不在这里出现。
    if (query == null || widget.satelliteDialog) {
      return const <ChatTopic>[];
    }
    final lower = query.toLowerCase();
    return _service?.topics
            .where(
              (topic) =>
                  !topic.isAuto && topic.name.toLowerCase().contains(lower),
            )
            .take(8)
            .toList(growable: false) ??
        const <ChatTopic>[];
  }

  /// 选中群：把 `#查询` 从输入里删掉，并切换到该群。
  void _selectTopicFromComposer(ChatTopic topic) {
    final controller = _messageController;
    final text = controller.text;
    final selection = controller.selection;
    final cursor = selection.isValid ? selection.start : text.length;
    final hash = text.lastIndexOf('#', cursor);
    if (hash >= 0) {
      controller.value = TextEditingValue(
        text: text.replaceRange(hash, cursor, ''),
        selection: TextSelection.collapsed(offset: hash),
        composing: TextRange.empty,
      );
    }
    setState(() => _topicQuery = null);
    _switchGroup(topic.id);
  }

  /// 切换当前群：默认群（null）回到大厅，任务群拉该群时间线。
  ///
  /// 切换后把滚动位置重置到最新一条：两段会话的消息条数无关，沿用旧偏移
  /// 会停在莫名其妙的位置。
  void _switchGroup(String? topicId) {
    final service = _service;
    if (service == null || service.activeGroupId == topicId) {
      return;
    }
    setState(() {
      _lastMessageCount = 0;
      _unreadCount = 0;
      _restorePixels = null;
      _restoreMaxExtent = null;
    });
    service.selectGroup(topicId);
    _scrollToBottom();
  }

  /// 分身对话里输入区被禁用的原因；null 表示可以正常发送。
  ///
  /// 只对分身对话生效；智能对话的大厅不受影响。没有选中会话、任务群未完成
  /// 绑定、或所属执行目标全部离线时禁用——宁可只读，也不要让消息发进没人
  /// 执行的会话。
  String? _composerBlockReason(ChatController service) {
    if (!widget.satelliteDialog) {
      return null;
    }
    final topic = service.activeGroup;
    if (topic == null) {
      return '从上方执行目标选择一个任务';
    }
    if (!topic.isComplex) {
      if (topic.appId.isEmpty ||
          topic.actionId.isEmpty ||
          (topic.scopeType != 'project' && topic.scopeType != 'group')) {
        return '任务群未完成绑定：请先在群菜单里编辑应用、动作与工程/分组';
      }
      final participants = topic.participants.toSet();
      final selfId = service.self?.id ?? '';
      final online =
          (selfId.isNotEmpty && participants.contains(selfId)) ||
          service.devices.any(
            (device) =>
                device.online && participants.contains(device.terminalId),
          );
      return online ? null : '群内分身均离线，仅可查看历史';
    }
    // waiting_input / waiting_approval：交互卡未回答前不接收新任务。
    for (final message in <ChatMessage>[
      ...service.topicMessages,
      ...service.groupMessages,
    ]) {
      if (message.topicId != null && message.topicId != topic.id) {
        continue;
      }
      final body = message.body;
      if (body is ChatInteractionBody &&
          body.interaction.isPending &&
          !body.interaction.isExpiredByClock) {
        return '请先回答上方交互卡，再继续发送';
      }
    }
    if (topic.instanceId.isEmpty) {
      return null;
    }
    for (final device in service.devices) {
      if (device.slotId == topic.instanceId) {
        if (device.online) {
          return null;
        }
        final local = service.isLocalPrimaryDevice(device);
        return local ? '本机离线，仅可查看历史' : '分身离线，仅可查看历史';
      }
    }
    return '分身离线，仅可查看历史';
  }

  bool _isActiveTopicReadOnly(ChatController service) =>
      _composerBlockReason(service) != null;

  /// 把选中的机器人补进输入框，替换掉当前 `@查询` 片段。
  void _insertBotMention(ChatBotDef bot) {
    if (!_canMentionBot(bot)) {
      _showBotOfflineHint(bot);
      return;
    }
    final start = _mentionStart;
    final controller = _messageController;
    final text = controller.text;
    final selection = controller.selection;
    final cursor = selection.isValid ? selection.start : text.length;
    setState(() {
      _mentionStart = null;
      _mentionMatches = const <ChatBotDef>[];
    });
    if (start == null || start < 0 || start > cursor || cursor > text.length) {
      return;
    }
    final insert = '@${bot.name} ';
    controller.value = TextEditingValue(
      text: text.replaceRange(start, cursor, insert),
      selection: TextSelection.collapsed(offset: start + insert.length),
      // 组词状态下替换会打断候选，这里直接结束组词。
      composing: TextRange.empty,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _messageFocusNode.requestFocus();
      }
    });
  }

  /// 打开表情面板。
  ///
  /// 表情就是普通文字：选中后插进输入框，发送时照旧走文本消息。
  Future<void> _showEmojiPanel() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return ChatEmojiPanel(
          onSelected: (value) => Navigator.of(sheetContext).pop(value),
        );
      },
    );
    if (picked == null || !mounted) {
      return;
    }
    _insertEmoji(picked);
  }

  /// 把表情插到输入框当前光标处。
  void _insertEmoji(String emoji) {
    final controller = _messageController;
    final value = controller.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : value.text.length;
    final text = value.text.replaceRange(start, end, emoji);
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: start + emoji.length),
      // 中文输入法正在组词时插入会打断候选，这里直接结束组词。
      composing: TextRange.empty,
    );
    // 面板关掉后把焦点还给输入框，接着打字不用再点一次。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _messageFocusNode.requestFocus();
      }
    });
  }

  Future<void> _pickAndUpload() async {
    final service = _service;
    if (service == null || !service.isConnected) {
      return;
    }
    // 分身任务：附件先暂存在输入区，随任务消息一起派发（未发送不产生任务）。
    final defer = widget.satelliteDialog;
    final result = await FilePicker.platform.pickFiles(allowMultiple: defer);
    if (result == null || result.files.isEmpty) {
      return;
    }
    final paths = <String>[
      for (final file in result.files)
        if (file.path != null && file.path!.trim().isNotEmpty) file.path!,
    ];
    if (paths.isEmpty) {
      return;
    }
    // 传输 id 由页面生成：进度条上的「取消」要拿它去叫停同一次上传。
    final transferId = 'ui_up_${DateTime.now().microsecondsSinceEpoch}';
    setState(() {
      _uploading = true;
      _uploadProgress = 0;
      _activeTransferId = paths.length == 1 ? transferId : null;
    });
    try {
      var uploaded = 0;
      for (final path in paths) {
        final file = await service.uploadFile(
          path,
          transferId: paths.length == 1 ? transferId : null,
          deferMessage: defer,
          onProgress: (sent, total) {
            if (!mounted) {
              return;
            }
            final value = total <= 0 ? 1.0 : sent / total;
            // 进度变化不到 1% 就不重绘，避免大文件把界面刷爆。
            if ((value - (_uploadProgress ?? 0)).abs() < 0.01) {
              return;
            }
            setState(() => _uploadProgress = value);
          },
        );
        if (defer && file != null) {
          if (!mounted) {
            return;
          }
          setState(() => _pendingAttachments.add(file));
        }
        uploaded += 1;
      }
      if (!mounted) {
        return;
      }
      if (defer) {
        context.showAppMessage(uploaded == 1 ? '已添加附件' : '已添加 $uploaded 个附件');
      } else {
        context.showAppMessage('文件已发送');
      }
    } catch (error, stackTrace) {
      final cancelled = '$error'.contains('已取消');
      if (!cancelled) {
        AppLogger.instance.error(
          'Chat',
          '上传文件失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
      if (!mounted) {
        return;
      }
      if (cancelled) {
        context.showAppMessage('已取消上传');
      } else {
        context.showAppError('上传失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() {
          _uploading = false;
          _uploadProgress = null;
          _activeTransferId = null;
        });
      }
    }
  }

  /// 下载聊天图片到临时目录后用内置查看器打开，支持缩放、拖动与查看大图。
  Future<void> _openChatImage(ChatController service, ChatFile file) async {
    Directory? tempDir;
    try {
      tempDir = await Directory.systemTemp.createTemp('lgroup_chat_image_');
      final target = p.join(tempDir.path, _chatImageFileName(file));
      await service.downloadFile(file, target);
      if (!mounted) {
        return;
      }
      await ImageViewerDialog.show(
        context,
        path: target,
        title: file.name.isEmpty ? '图片' : file.name,
      );
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '打开聊天图片失败：${file.name}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('打开图片失败：$error');
      }
    } finally {
      if (tempDir != null) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {
          // 临时文件删不掉不影响主流程，系统会自行回收。
        }
      }
    }
  }

  /// 音频在气泡里直接播放：只下载到临时文件，关闭消息后由播放器组件清理。
  Future<String> _prepareChatAudio(ChatController service, ChatFile file) {
    return _downloadChatMediaToTemp(
      service,
      file,
      'audio',
      _chatAudioFileName(file),
    );
  }

  /// 视频交给系统默认播放器：临时文件保留一段时间，避免播放器还没打开就被删。
  Future<void> _openChatVideo(ChatController service, ChatFile file) async {
    String? path;
    try {
      path = await _downloadChatMediaToTemp(
        service,
        file,
        'video',
        _chatVideoFileName(file),
      );
      await const ShellService().openPath(path);
      final target = path;
      path = null;
      Timer(const Duration(minutes: 30), () {
        try {
          final media = File(target);
          if (media.existsSync()) {
            media.deleteSync();
          }
        } catch (_) {
          // 播放器可能仍占用文件，删不掉就留给系统回收。
        }
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '打开聊天视频失败：${file.name}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('打开视频失败：$error');
      }
    } finally {
      if (path != null) {
        try {
          final media = File(path);
          if (await media.exists()) {
            await media.delete();
          }
        } catch (_) {
          // 临时文件删不掉不影响主流程。
        }
      }
    }
  }

  Future<String> _downloadChatMediaToTemp(
    ChatController service,
    ChatFile file,
    String kind,
    String fileName,
  ) async {
    final target = p.join(
      Directory.systemTemp.path,
      'lgroup_chat_${kind}_${file.id}_$fileName',
    );
    await service.downloadFile(file, target);
    return target;
  }

  Future<void> _download(ChatFile file) async {
    final service = _service;
    if (service == null) {
      return;
    }
    final target = await FilePicker.platform.saveFile(
      dialogTitle: '保存文件',
      fileName: file.name,
    );
    if (target == null || target.isEmpty) {
      return;
    }
    try {
      await service.downloadFile(file, target);
      if (!mounted) {
        return;
      }
      context.showAppMessage('已保存到 $target');
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '下载文件失败：${file.name}',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      context.showAppError('下载失败：$error');
    }
  }

  /// 打开成员抽屉：看谁在这个房间里，以及换自己的头像。
  ///
  /// 两端都走这里。设备名额、配对码与派发都在「终端」，本抽屉不再带任何
  /// 准入操作，避免同一件事出现两个入口。
  Future<void> _openMemberSheet() async {
    final service = _service;
    if (service == null) {
      return;
    }
    final slotBound = service.selfSlot != null;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return ChatMemberSheet(
          selfId: service.self?.id ?? service.credentials.terminalId,
          selfName: service.displayName,
          selfAvatar: service.avatar,
          members: service.members,
          nameManagedBySlot: slotBound,
          // 名额化的名字由主终端在「终端」定；这里点「修改」只是跳到那一页。
          canRename: !slotBound || service.isServerOwner,
          onRename: () {
            Navigator.of(sheetContext).pop();
            unawaited(_editDisplayName());
          },
          onPickAvatar: () {
            Navigator.of(sheetContext).pop();
            unawaited(_pickAvatar());
          },
        );
      },
    );
  }

  /// @ 补全里设备助手的状态文案。
  ///
  /// 状态栏只表达「此刻在不在线」：分身在线就是「在线」，离线就是「离线」。
  /// 「对话派发 / 需派发任务」是用法说明，不是在线状态——放在状态栏会让人
  /// 误以为这台设备能直接对话，发消息没回应时更难判断是掉线还是没支持。
  /// 分身的「派发」用法在 [_botMentionLabel] 的类型标签里单独标注。
  String _mentionStateLabel(ChatBotDef bot) {
    return bot.online ? '在线' : '离线';
  }

  /// 这台分身现在能不能接任务：离线时无头 Agent 没连着，派过去也不会执行。
  bool _canMentionBot(ChatBotDef bot) => !bot.isSatellite || bot.online;

  /// 文本里 @ 了「离线的分身」时返回那个机器人；没有或在线则返回 null。
  ChatBotDef? _offlineMentionedBot(ChatController service, String text) {
    final satellites = service.bots
        .where((bot) => bot.isSatellite)
        .toList(growable: false);
    if (satellites.isEmpty) {
      return null;
    }
    final mention = matchBotMention(text, satellites);
    if (mention == null || mention.bot.online) {
      return null;
    }
    return mention.bot;
  }

  /// 离线分身的统一提示：讲清楚为什么不发，以及要等什么。
  void _showBotOfflineHint(ChatBotDef bot) {
    context.showAppMessage('${bot.name} 当前离线：等它的无头 Agent 连上后再发任务');
  }

  /// 打开「查看谁已读」浮层：拉服务端为准的已读/未读名单（含已离开的人）。
  void _openReadSheet(int seq) {
    final service = _service;
    if (service == null) {
      return;
    }
    // 只发一次请求，future 建在 builder 外——否则抽屉每次重建都会重新拉取。
    final future = service.requestReadStatus(seq);
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (sheetContext) {
          return _ReadStatusSheet(future: future);
        },
      ),
    );
  }

  /// runtime.run 的结果 JSON 里带 `runId`；主终端据此给一个回滚入口。
  static final RegExp _runIdPattern = RegExp(
    r'"runId"\s*:\s*"([A-Za-z0-9_\-]{1,80})"',
  );

  String? _runIdOf(String text) {
    final match = _runIdPattern.firstMatch(text);
    return match?.group(1);
  }

  /// 回滚前的改动清单（只读预检 `runtime.inspect`）；拿不到就返回空串。
  Future<String> _inspectedChanges(
    ChatController service,
    String botId,
    String runId,
  ) async {
    if (service is! ChatService) {
      return '';
    }
    try {
      final result = await service.requestPreflight(
        botId: botId,
        actionId: 'runtime.inspect',
        args: <String, dynamic>{'runId': runId},
        timeout: const Duration(seconds: 4),
      );
      if (result == null || result['ok'] != true) {
        return '';
      }
      final facts = result['facts'];
      if (facts is! Map) {
        return '';
      }
      final changes = facts['changes'];
      if (changes is! List || changes.isEmpty) {
        return '';
      }
      final lines = <String>[];
      for (final item in changes.take(10)) {
        if (item is! Map) {
          continue;
        }
        final path = '${item['path'] ?? ''}';
        final kind = '${item['kind'] ?? ''}';
        final label = switch (kind) {
          'new_file' => '新建（回滚会删除）',
          'delete_restore' => '删除（回滚会恢复）',
          _ => '覆盖（回滚会还原）',
        };
        lines.add('· $label：$path');
      }
      if (changes.length > 10) {
        lines.add('…其余 ${changes.length - 10} 个文件');
      }
      return lines.join('\n');
    } catch (_) {
      return '';
    }
  }

  /// 回滚一次 runtime.run：重新派发 `runtime.rollback`，仍走服务端审批/策略。
  Future<void> _rollbackRun(
    ChatController service,
    ChatMessage message,
    String runId,
  ) async {
    ChatBotDef? bot;
    for (final item in service.bots) {
      if (item.id == message.from.id) {
        bot = item;
        break;
      }
    }
    if (bot == null) {
      context.showAppError('找不到这条结果对应的设备助手');
      return;
    }
    final changeList = await _inspectedChanges(service, bot.id, runId);
    if (!mounted) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '回滚这次运行？',
      message: <String>[
        '将按 runId $runId 还原文件改动${changeList.isEmpty ? '' : '：'}',
        if (changeList.isNotEmpty) changeList,
        '',
        'exec 命令、git push 等操作不可回滚。',
      ].join('\n'),
      actionLabel: '回滚',
    );
    if (!confirmed || !mounted) {
      return;
    }
    final taskId = service.dispatchBotTask(
      botId: bot.id,
      actionId: 'runtime.rollback',
      args: <String, dynamic>{'runId': runId},
      instruction: '回滚运行 $runId',
      topicId: message.topicId,
    );
    if (taskId == null) {
      context.showAppError(
        service is HubChatController ? '主终端服务未运行' : '云端连接已断开',
      );
      return;
    }
    context.showAppMessage('已提交回滚，结果稍后回到聊天室。');
  }

  /// 开/关本机已读回执上报，并落盘到凭据。
  void _toggleReadReceipts(ChatController service) {
    final next = !service.credentials.readReceiptsEnabled;
    service.setReadReceipts(next);
    final updated = (_saved ?? service.credentials).copyWith(
      readReceiptsEnabled: next,
    );
    setState(() => _saved = updated);
    unawaited(
      _store.write(updated).catchError((Object error, StackTrace stackTrace) {
        AppLogger.instance.error(
          'Chat',
          '保存已读回执设置失败',
          error: error,
          stackTrace: stackTrace,
        );
      }),
    );
    if (mounted) {
      context.showAppMessage(next ? '已开启已读回执' : '已关闭已读回执');
    }
  }

  /// 换一个预设头像。
  ///
  /// 头像 id 随 profile 之外的头像帧发给服务端写回终端记录，
  /// 同时记在本地凭据里，重连时随 auth 帧一起上报。
  Future<void> _pickAvatar() async {
    final service = _service;
    if (service == null) {
      return;
    }
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return ChatAvatarPicker(
          name: service.displayName,
          current: service.avatar,
          onSelected: (value) => Navigator.of(sheetContext).pop(value),
        );
      },
    );
    if (picked == null || !mounted) {
      return;
    }
    service.setAvatar(picked);
    final updated = (_saved ?? service.credentials).copyWith(avatar: picked);
    setState(() => _saved = updated);
    try {
      await _store.write(updated);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '保存头像失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存头像失败：$error');
      }
      return;
    }
    if (mounted) {
      context.showAppMessage(picked.isEmpty ? '已恢复默认头像' : '头像已更新');
    }
  }

  /// 修改本机终端在聊天中展示的名字。
  ///
  /// 名字会通过服务端的 rename 帧同步给房间里的其他终端，并写回本机凭据，
  /// 下次重连时继续沿用；本机的设备机器人名字会跟着变成「新名字的机器人」。
  Future<void> _editDisplayName() async {
    final service = _service;
    if (service == null) {
      return;
    }
    // 名额化终端：名称由名额决定，改名要在「终端」里做，这里只负责指路。
    final slot = service.selfSlot;
    if (slot != null) {
      if (service.isServerOwner) {
        final open = widget.onOpenTerminalPlatforms;
        if (open == null) {
          if (mounted) {
            context.showAppMessage('名称由实例决定：在「终端」里改');
          }
          return;
        }
        open();
        if (mounted) {
          context.showAppMessage('终端名称在「终端」的「本机」那一行修改');
        }
      } else if (mounted) {
        context.showAppMessage('名称由主终端的设备实例决定');
      }
      return;
    }
    var edited = service.displayName;
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('修改终端名称'),
          content: TextFormField(
            // 用 initialValue 而不是 controller：弹窗退场动画期间控件还会
            // 再构建一次，提前 dispose 掉 controller 会抛「used after disposed」。
            initialValue: service.displayName,
            autofocus: true,
            maxLength: kChatMaxDisplayNameLength,
            decoration: const InputDecoration(
              labelText: '终端名称',
              helperText: '这个名字会显示给房间里的其他终端',
            ),
            onChanged: (value) => edited = value,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(_deviceName()),
              child: const Text('恢复为设备名'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(edited),
              child: const Text('保存'),
            ),
          ],
        );
      },
    );
    if (name == null || !mounted) {
      return;
    }
    final normalized = normalizeChatDisplayName(name);
    if (normalized.isEmpty) {
      context.showAppError('终端名称不能为空');
      return;
    }
    service.rename(normalized);
    final updated = (_saved ?? service.credentials).copyWith(
      displayName: normalized,
    );
    setState(() => _saved = updated);
    try {
      await _store.write(updated);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '保存终端名称失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存终端名称失败：$error');
      }
      return;
    }
    if (mounted) {
      context.showAppMessage('终端名称已更新');
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = _service;
    if (service != null) {
      return _buildChat(context, service);
    }
    return _buildPending(context);
  }

  Widget _buildPending(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: AppSpacing.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: widget.satelliteDialog ? '分身任务' : '智能对话',
            subtitle: widget.satelliteDialog
                ? '把任务交给本机或分身上的智能应用，按「目标 → 执行 → 结果」推进。'
                : '多台终端互发消息和文件，凭据由本机自动申领并保存。',
          ),
          const SizedBox(height: AppSpacing.lg),
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Container(
                  padding: const EdgeInsets.all(AppSpacing.xl),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(AppRadii.lg),
                    border: Border.all(
                      color: scheme.outlineVariant.withValues(alpha: 0.45),
                    ),
                  ),
                  child: switch (_phase) {
                    _CloudPhase.loading => const Center(
                      child: AppLoadingIndicator(size: AppLoadingSize.md),
                    ),
                    _CloudPhase.provisioning => _PendingState(
                      icon: Icons.key_rounded,
                      title: '正在申领终端凭据',
                      message: '正在向 Worker 申领本机终端身份并连接。',
                      child: const Padding(
                        padding: EdgeInsets.only(top: AppSpacing.lg),
                        child: AppLinearProgress(),
                      ),
                    ),
                    _CloudPhase.noCredentials =>
                      widget.noCredentialsView ??
                          _PendingState(
                            icon: Icons.cloud_off_outlined,
                            title: '尚未接入云端',
                            message:
                                '当前客户端固定连接 $kDefaultChatServerUrl，请检查网络后重试。',
                            actionLabel: '重试',
                            onAction: () => unawaited(_bootstrap()),
                          ),
                    _CloudPhase.needLogin => _PendingState(
                      icon: Icons.person_outline_rounded,
                      title: '请先登录账号',
                      message:
                          '网络模块需要账号登录：登录后本机会自动获得一个归属该账号的终端，'
                          '不需要再走配对或申领。',
                      actionLabel: '登录账号',
                      onAction: widget.onOpenAccount,
                    ),
                    _CloudPhase.failed => _PendingState(
                      icon: Icons.error_outline_rounded,
                      title: '无法连接云端',
                      message: _provisionError ?? '申领终端凭据失败。',
                      actionLabel: '重试',
                      onAction: () => unawaited(_retryProvision()),
                      isError: true,
                    ),
                    _CloudPhase.ready => _PendingState(
                      icon: Icons.forum_outlined,
                      title: '云端已断开',
                      message: '本机凭据仍在，点击重新连接即可继续聊天。',
                      actionLabel: '重新连接',
                      onAction: _maybeAutoConnect,
                    ),
                    _CloudPhase.credentialsUnreadable => _PendingState(
                      icon: Icons.key_off_rounded,
                      title: '已配对，但本机凭据无法解密',
                      message:
                          '云端那边的终端实例是有效的，问题在本机：钥匙串主密钥不可用，'
                          '或凭据文件已损坏。可先点「重新读取」；如果仍失败，'
                          '请到主力端解绑这台设备并生成新的配对码，再点「重新配对」清除损坏凭据。',
                      actionLabel: '重新配对',
                      onAction: () => unawaited(_startRePair()),
                      actionIcon: Icons.key_rounded,
                      secondaryActionLabel: '重新读取',
                      onSecondaryAction: () => unawaited(_bootstrap()),
                      isError: true,
                    ),
                    _CloudPhase.credentialsMismatch => _PendingState(
                      icon: Icons.link_off_rounded,
                      title: '凭据与当前 Worker 地址不一致',
                      message:
                          '本机凭据属于 ${_saved?.serverUrl ?? '(未知)'}，'
                          '当前客户端默认连接 ${_serverUrl.isEmpty ? kDefaultChatServerUrl : _serverUrl}。'
                          '两者不一致时不会自动连接，避免连到另一套部署。',
                      actionLabel: '沿用凭据里的地址',
                      onAction: () => unawaited(_useCredentialServerUrl()),
                      isError: true,
                    ),
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildChat(BuildContext context, ChatController service) {
    final scheme = Theme.of(context).colorScheme;
    final metrics = PaneViewport.metricsOf(context);
    final compact = metrics.isCompact;
    final horizontal = metrics.pageHorizontalInset;
    final satellite = widget.satelliteDialog;
    final satelliteWide = satellite && !compact;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        horizontal,
        compact ? AppSpacing.sm : AppSpacing.lg,
        horizontal,
        compact ? AppSpacing.sm : AppSpacing.md,
      ),
      child: Column(
        // 横向撑满：头部卡片与输入区都贴着内容区左右边缘。
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (satellite) ...[
            if (satelliteWide) ...[
              _buildSatelliteTitle(context, service),
              const SizedBox(height: AppSpacing.sm),
            ] else
              _buildChatHeader(context, service),
            _buildSatelliteTargetPanel(context, service),
            const SizedBox(height: AppSpacing.sm),
            if (satelliteWide)
              _buildSatelliteCommandBand(context, service)
            else
              _buildSatelliteCompactStatus(context, service),
          ] else
            _buildChatHeader(context, service),
          if (service is HubChatController && service.isReadOnlyCache) ...[
            const SizedBox(height: AppSpacing.sm),
            _buildReadOnlyCacheBanner(context, service),
          ],
          if (service.lastError != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                service.lastError!,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.error,
                ),
              ),
            ),
            if (service is DaemonChatController &&
                service.lastErrorKind == 'dns') ...[
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'daemon 会自动探测 DNS 并在恢复后立即重连；若持续失败，'
                  '请检查网络或把 Wi-Fi DNS 设为 223.5.5.5 / 119.29.29.29。',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ],
          const SizedBox(height: AppSpacing.sm),
          Expanded(
            child: compact
                ? _buildMessageStack(context, service)
                : satelliteWide
                ? _buildSatelliteBoard(context, service)
                : LayoutBuilder(
                    builder: (context, constraints) {
                      // 群列表固定在左侧，宽度夹在 180–240：常规/宽屏才并排显示；
                      // 窄栏（副屏）改由头部「会话列表」按钮打开弹层。
                      final railWidth = (constraints.maxWidth * 0.24).clamp(
                        180.0,
                        240.0,
                      );
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: railWidth,
                            child: _buildGroupRail(context, service, scheme),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(child: _buildMessageStack(context, service)),
                        ],
                      );
                    },
                  ),
          ),
          const SizedBox(height: AppSpacing.sm),
          _buildComposer(context, service),
        ],
      ),
    );
  }

  /// 分身任务页头：标题 + 连接状态 + 刷新任务列表。
  Widget _buildSatelliteTitle(BuildContext context, ChatController service) {
    final scheme = Theme.of(context).colorScheme;
    final statusColor = switch (service.state) {
      ChatConnectionState.connected => scheme.primary,
      ChatConnectionState.error => scheme.error,
      _ => scheme.onSurfaceVariant,
    };
    return PageHeader(
      title: '分身任务',
      subtitle: '把任务交给本机或分身上的智能应用，按「目标 → 执行 → 结果」推进。',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: statusColor,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          Text(
            _statusLabel(service),
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              fontWeight: FontWeight.w600,
              color: statusColor,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          OutlinedButton.icon(
            onPressed: service.requestTopics,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('刷新状态'),
          ),
        ],
      ),
    );
  }

  /// 分身任务顶部执行目标条：设备 → 智能应用 → 任务。
  Widget _buildSatelliteTargetPanel(
    BuildContext context,
    ChatController service,
  ) {
    return TopicsPage(
      service: service,
      navigation: true,
      satelliteDialog: true,
      satelliteTargetBar: true,
      isActive: widget.isActive,
      selectedTopicId: service.activeGroupId,
      onSelect: _switchGroup,
      onOpenApps: widget.onOpenApps,
      loadProjectOptions: () => _loadTopicProjectOptions(service),
      loadGroupOptions: () => _loadTopicGroupOptions(service),
    );
  }

  /// 分身任务指挥台：深色横幅，展示当前任务、阶段状态与绑定目标。
  Widget _buildSatelliteCommandBand(
    BuildContext context,
    ChatController service,
  ) {
    final topic = service.activeGroup;
    final runState = topic?.run?.state ?? '';
    final runLabel = chatRunStateLabel(runState);
    final runActive = topic?.run?.isActive ?? false;
    final taskId = topic?.run?.taskId ?? '';
    final deviceLabel = topic == null ? '' : _topicDeviceLabel(service, topic);
    final appLabel = topic == null ? '' : _topicAppLabel(context, topic.appId);
    final chips = <String>[
      if (topic == null) '从上方执行目标选择智能应用与任务，或新建任务',
      if (deviceLabel.isNotEmpty) '目标：$deviceLabel',
      if (appLabel.isNotEmpty) '应用：$appLabel',
      if (topic != null && topic.projectId.isNotEmpty) '工程：${topic.projectId}',
    ];
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            Color(0xFF243E54),
            Color(0xFF355572),
            Color(0xFF42698A),
          ],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const Text(
                      '当前任务 · TASK BOARD',
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.2,
                        color: Color(0xFFA9C8E2),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      topic == null ? '未选择任务' : topic.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: AppTextSizes.titleLarge,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
              if (topic != null) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(AppRadii.pill),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.28),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: runActive
                              ? const Color(0xFF6EE7D8)
                              : Colors.white70,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        runLabel.isEmpty ? '待命' : runLabel,
                        style: const TextStyle(
                          fontSize: AppTextSizes.caption,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
                if (runActive && taskId.isNotEmpty) ...[
                  const SizedBox(width: AppSpacing.xs),
                  TextButton(
                    onPressed: () => service.cancelBotTask(taskId),
                    style: TextButton.styleFrom(
                      foregroundColor: const Color(0xFFFFD7BD),
                      visualDensity: VisualDensity.compact,
                    ),
                    child: const Text('取消任务'),
                  ),
                ],
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: <Widget>[
              for (final chip in chips)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.16),
                    ),
                  ),
                  child: Text(
                    chip,
                    style: const TextStyle(
                      fontSize: AppTextSizes.caption,
                      color: Color(0xFFE5EFF8),
                    ),
                  ),
                ),
            ],
          ),
          if (topic != null) _buildCommandBandParams(context, service, topic),
        ],
      ),
    );
  }

  /// 指挥台里的任务运行参数：只展示非默认参数 chips，点「参数」就地编辑。
  Widget _buildCommandBandParams(
    BuildContext context,
    ChatController service,
    ChatTopic topic,
  ) {
    final schema = _paramSchemaForTopic(service, topic);
    if (schema.isEmpty) {
      return const SizedBox.shrink();
    }
    final items = schema.nonDefaultValues(topic.invokeArgs);
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xs),
      child: Wrap(
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xxs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          if (items.isEmpty)
            const Text(
              '运行参数：默认',
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: Color(0xFFC7D8E8),
              ),
            )
          else
            for (final item in items)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: item.field.meta.risk == AppParamRisk.high
                      ? const Color(0x33FF8A80)
                      : Colors.white.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: item.field.meta.risk == AppParamRisk.high
                        ? const Color(0x99FF8A80)
                        : Colors.white.withValues(alpha: 0.2),
                  ),
                ),
                child: Text(
                  '${item.field.title}：${item.text}',
                  style: const TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: Color(0xFFE5EFF8),
                  ),
                ),
              ),
          TextButton.icon(
            key: const ValueKey<String>('command-band-params'),
            onPressed: () => _editTopicParams(service, topic, schema),
            style: TextButton.styleFrom(
              foregroundColor: const Color(0xFFE5EFF8),
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 6),
            ),
            icon: const Icon(Icons.tune_rounded, size: 14),
            label: Text(items.isEmpty ? '设置参数' : '修改参数'),
          ),
        ],
      ),
    );
  }

  /// 当前任务绑定动作的参数 Schema；能力清单未到位时返回空（不展示参数入口）。
  AppParamSchema _paramSchemaForTopic(ChatController service, ChatTopic topic) {
    if (!topic.isComplex || topic.actionId.isEmpty) {
      return AppParamSchema.empty;
    }
    final terminalId = topic.participants.isNotEmpty
        ? topic.participants.first
        : '';
    for (final device in service.devices) {
      if (device.terminalId != terminalId &&
          (topic.instanceId.isEmpty || device.slotId != topic.instanceId)) {
        continue;
      }
      for (final spec in dialogueCarrierSpecsOf(device)) {
        if (spec.hasAppProjection) {
          for (final app in spec.apps) {
            for (final action in app.actions) {
              if (action.id == topic.actionId) {
                return AppParamSchema.fromParameters(action.parameters);
              }
            }
          }
          continue;
        }
        for (final action in spec.actions) {
          if (action.id == topic.actionId) {
            return AppParamSchema.fromParameters(action.parameters);
          }
        }
      }
    }
    return AppParamSchema.empty;
  }

  Future<void> _editTopicParams(
    ChatController service,
    ChatTopic topic,
    AppParamSchema schema,
  ) async {
    final next = await showAppParamEditorDialog(
      context,
      title: '运行参数 · ${topic.name}',
      schema: schema,
      initialValue: topic.invokeArgs,
    );
    if (next == null || !mounted) {
      return;
    }
    service.updateTopic(topic.id, invokeArgs: next);
  }

  /// 分身任务窄栏（副屏）指挥台：只保留任务名、运行状态与取消入口。
  Widget _buildSatelliteCompactStatus(
    BuildContext context,
    ChatController service,
  ) {
    final topic = service.activeGroup;
    final runState = topic?.run?.state ?? '';
    final runLabel = chatRunStateLabel(runState);
    final runActive = topic?.run?.isActive ?? false;
    final taskId = topic?.run?.taskId ?? '';
    return Container(
      key: const ValueKey('satellite-compact-status'),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            Color(0xFF243E54),
            Color(0xFF355572),
            Color(0xFF42698A),
          ],
        ),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            Icons.task_alt_outlined,
            size: 15,
            color: const Color(0xFFA9C8E2),
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              topic == null ? '未选择任务 · 点上方执行目标选择' : topic.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: AppTextSizes.body,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
          if (topic != null) ...[
            const SizedBox(width: AppSpacing.xs),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppRadii.pill),
                border: Border.all(color: Colors.white.withValues(alpha: 0.28)),
              ),
              child: Text(
                runLabel.isEmpty ? '待命' : runLabel,
                style: const TextStyle(
                  fontSize: AppTextSizes.caption,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ),
          ],
          if (runActive && taskId.isNotEmpty)
            IconButton(
              tooltip: '取消任务',
              iconSize: 16,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              onPressed: () => service.cancelBotTask(taskId),
              icon: const Icon(Icons.cancel_outlined, color: Color(0xFFFFD7BD)),
            ),
        ],
      ),
    );
  }

  /// 分身任务的消息区：任务看板外框 + 状态工具栏 + 消息时间线。
  Widget _buildSatelliteBoard(BuildContext context, ChatController service) {
    final scheme = Theme.of(context).colorScheme;
    final topic = service.activeGroup;
    final id = topic?.id ?? '';
    final shortId = id.length > 10 ? id.substring(0, 10) : id;
    final createdAt = topic == null
        ? ''
        : formatDateTime(DateTime.fromMillisecondsSinceEpoch(topic.createdAt));
    return Container(
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm,
            ),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              border: Border(
                bottom: BorderSide(
                  color: scheme.outlineVariant.withValues(alpha: 0.35),
                ),
              ),
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.task_alt_outlined,
                  size: 14,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: AppSpacing.xs),
                Text(
                  topic == null ? '任务看板' : '任务 #$shortId',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (createdAt.isNotEmpty) ...[
                  const SizedBox(width: AppSpacing.xs),
                  Text(
                    '· 创建于 $createdAt',
                    style: AppTextStyles.captionFaint(scheme),
                  ),
                ],
                const Spacer(),
                Text('状态与结果以任务卡展示', style: AppTextStyles.captionFaint(scheme)),
              ],
            ),
          ),
          Expanded(child: _buildMessageStack(context, service)),
        ],
      ),
    );
  }

  /// 消息区 + 未读跳转按钮：并排布局与窄栏单列布局共用同一份子树。
  Widget _buildMessageStack(BuildContext context, ChatController service) {
    return Stack(
      children: [
        Positioned.fill(child: _buildMessageList(context, service)),
        if (_unreadCount > 0)
          Positioned(
            right: AppSpacing.md,
            bottom: AppSpacing.md,
            child: _JumpToLatestButton(
              count: _unreadCount,
              onTap: _jumpToLatest,
            ),
          ),
      ],
    );
  }

  /// 窄栏（副屏）下点「会话列表」打开弹层，选中后关闭并切换群。
  Future<void> _openCompactTopics(ChatController service) async {
    final scheme = Theme.of(context).colorScheme;
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final height = MediaQuery.sizeOf(sheetContext).height * 0.72;
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            0,
            AppSpacing.md,
            AppSpacing.md,
          ),
          child: SizedBox(
            height: height,
            child: _buildGroupRail(
              sheetContext,
              service,
              scheme,
              onSelect: (topicId) {
                Navigator.of(sheetContext).pop();
                _switchGroup(topicId);
              },
            ),
          ),
        );
      },
    );
  }

  /// 聊天室左侧的群列表：默认群「大厅」+ 手工任务群。
  ///
  /// 群就是协作主题；切换只是换本端看到的会话，不新建连接、不切换房间。
  Widget _buildGroupRail(
    BuildContext context,
    ChatController service,
    ColorScheme scheme, {
    ValueChanged<String?>? onSelect,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: TopicsPage(
        service: service,
        navigation: true,
        satelliteDialog: widget.satelliteDialog,
        isActive: widget.isActive,
        selectedTopicId: service.activeGroupId,
        onSelect: onSelect ?? _switchGroup,
        onOpenApps: widget.onOpenApps,
        loadProjectOptions: () => _loadTopicProjectOptions(service),
        loadGroupOptions: () => _loadTopicGroupOptions(service),
      ),
    );
  }

  /// 读账号应用清单：已登录走账号级缓存（先缓存后刷新），否则退回终端凭据直读。
  Future<CloudInventory?> _loadPageInventory() {
    final account = widget.accountController;
    if (account != null && account.signedIn) {
      return account.data.loadInventory(refresh: true);
    }
    return _store.read().then(
      (credentials) => _inventory.load(
        refresh: true,
        credentials: credentials,
        maxAge: const Duration(seconds: 30),
      ),
    );
  }

  Future<List<TopicGroupOption>> _loadTopicGroupOptions(
    ChatController service,
  ) async {
    final inventory = await _loadPageInventory();
    return <TopicGroupOption>[
      for (final group
          in inventory?.projectGroups ?? const <CloudProjectGroup>[])
        if (group.id.isNotEmpty)
          TopicGroupOption(
            id: group.id,
            name: group.name,
            projectIds: group.projectIds,
          ),
    ];
  }

  /// 主题创建/编辑时的项目选项：账号目录（含未下载的）+ 本机项目 + presence。
  ///
  /// 顺序很重要：
  /// 1. 先按本机 `recent_projects.json` 列（带本机 Git 远程地址）；
  /// 2. 再补账号目录里「本机没下载」的工程——它们同样可选，只要目标分身有；
  /// 3. 旧服务端没有清单接口时，退回按终端注册表匹配 id（行为与以前一致）。
  ///
  /// 没有远程仓库的本机工程仍然置灰（铁规则：无法在其他设备上获取）。
  ///
  /// 耗时点有两个：云端清单（网络）与每个本机工程的远程地址（一次 Git 进程）。
  /// 这里让两者并行、各自内部也并行，别再一条条 `await` 串起来等好几秒。
  Future<List<TopicProjectOption>> _loadTopicProjectOptions(
    ChatController service,
  ) async {
    final records = await _projectRepository.load();
    // 先把网络请求发出去，再做本机的 Git 查询：两段耗时重叠。
    // 30 秒内重复打开对话框不重复拉清单（presence 不会变得那么快）。
    final inventoryFuture = _loadPageInventory();
    final remotes = await Future.wait(
      records.map((record) => _gitStatus.readRemoteUrl(record.path)),
    );
    final inventory = await inventoryFuture;
    final cloudProjects = inventory?.projects ?? const <CloudProject>[];
    final cloudByRemote = <String, CloudProject>{
      for (final project in cloudProjects)
        if (project.remoteUrl.isNotEmpty) project.remoteUrl: project,
    };
    final registered = <String, String>{
      for (final project in service.projects) project.remoteUrl: project.id,
    };
    final options = <TopicProjectOption>[];
    final seenProjectIds = <String>{};
    for (var index = 0; index < records.length; index++) {
      final record = records[index];
      final name = record.alias.trim().isNotEmpty
          ? record.alias.trim()
          : record.name;
      final remote = remotes[index];
      final normalized = normalizeGitRemoteUrl(remote ?? '');
      if (normalized.isEmpty) {
        options.add(TopicProjectOption(name: name, disabledReason: '未配置远程仓库'));
        continue;
      }
      final cloud = cloudByRemote[normalized];
      final projectId = cloud?.id ?? registered[normalized] ?? '';
      if (projectId.isNotEmpty) {
        seenProjectIds.add(projectId);
      }
      options.add(
        TopicProjectOption(
          name: name,
          remoteUrl: normalized,
          projectId: projectId,
          groupId: cloud?.groupId ?? '',
          presentTerminals: cloud?.presentTerminals ?? const <String>{},
          fromCloud: cloud != null,
          disabledReason: projectId.isEmpty ? '尚未同步到云端' : '',
        ),
      );
    }
    // 账号里有、本机没下载：照样列出来，由远程应用会话表单按执行分身的 presence 判断。
    for (final project in cloudProjects) {
      if (project.id.isEmpty || seenProjectIds.contains(project.id)) {
        continue;
      }
      seenProjectIds.add(project.id);
      options.add(
        TopicProjectOption(
          name: project.displayName,
          remoteUrl: project.remoteUrl,
          projectId: project.id,
          groupId: project.groupId,
          presentTerminals: project.presentTerminals,
          fromCloud: true,
          disabledReason: project.cloneable ? '' : '没有远程仓库，无法在其他设备获取',
        ),
      );
    }
    return options;
  }

  Widget _buildChatHeader(BuildContext context, ChatController service) {
    final scheme = Theme.of(context).colorScheme;
    final compact = PaneViewport.metricsOf(context).isCompact;
    final statusColor = switch (service.state) {
      ChatConnectionState.connected => scheme.primary,
      ChatConnectionState.error => scheme.error,
      _ => scheme.onSurfaceVariant,
    };
    final canReconnect =
        service.state == ChatConnectionState.disconnected ||
        service.state == ChatConnectionState.error;
    final subtitle = _chatHeaderSubtitle(context, service);

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        children: [
          if (compact)
            IconButton(
              key: const ValueKey('chat-topics-button'),
              tooltip: '会话列表',
              iconSize: 20,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              onPressed: () => unawaited(_openCompactTopics(service)),
              icon: Icon(
                widget.satelliteDialog
                    ? Icons.devices_other_rounded
                    : Icons.forum_outlined,
              ),
            )
          else ...[
            Icon(
              widget.satelliteDialog
                  ? Icons.devices_other_rounded
                  : Icons.forum_rounded,
              size: 20,
              color: scheme.primary,
            ),
            const SizedBox(width: AppSpacing.sm),
          ],
          // 标题区占满剩余空间，右侧的按钮一定被推到最右边。
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.satelliteDialog ? '分身任务' : '智能对话',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.title,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: statusColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Text(
                      _statusLabel(service),
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        fontWeight: FontWeight.w600,
                        color: statusColor,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Flexible(
                      child: Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.caption(scheme),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (canReconnect)
            if (compact)
              IconButton(
                tooltip: '重连',
                iconSize: 18,
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                onPressed: () => unawaited(service.connect()),
                icon: const Icon(Icons.refresh_rounded),
              )
            else
              Padding(
                padding: const EdgeInsets.only(right: AppSpacing.xs),
                child: TextButton.icon(
                  onPressed: () => unawaited(service.connect()),
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: const Text('重连'),
                ),
              ),
          IconButton(
            tooltip: '在线终端',
            onPressed: () => unawaited(_openMemberSheet()),
            icon: const Icon(Icons.people_alt_outlined),
          ),
          const PaneHostActionButtons(),
          _buildHeaderMenu(service),
        ],
      ),
    );
  }

  /// 顶部身份行：分身对话里直接点名「分身 · 智能应用 · 会话名」，
  /// 不再只显示会话名，避免把「这台分身上的这个应用」读丢。
  String _chatHeaderSubtitle(BuildContext context, ChatController service) {
    final topic = service.activeGroup;
    if (widget.satelliteDialog && topic != null && topic.isComplex) {
      final parts = <String>[
        _topicDeviceLabel(service, topic),
        _topicAppLabel(context, topic.appId),
        topic.name,
      ].where((part) => part.isNotEmpty).toList(growable: false);
      if (parts.isNotEmpty) {
        return parts.join(' · ');
      }
    }
    return '${topic?.name ?? (widget.satelliteDialog ? '未选择会话' : '大厅')} · '
        '${service.members.length} 个终端';
  }

  /// 会话绑定的分身显示名：本机 / 设备名；找不到设备时为空。
  String _topicDeviceLabel(ChatController service, ChatTopic topic) {
    final slotId = topic.instanceId;
    if (slotId.isEmpty) {
      return '';
    }
    for (final device in service.devices) {
      if (device.slotId != slotId) {
        continue;
      }
      if (service.isLocalPrimaryDevice(device)) {
        return '本机';
      }
      return device.name.trim().isEmpty ? device.slotId : device.name.trim();
    }
    return '';
  }

  /// 会话绑定的应用显示名：优先取应用目录里的名字，缺目录时回落到 id。
  String _topicAppLabel(BuildContext context, String appId) {
    if (appId.isEmpty) {
      return '未绑定应用';
    }
    if (appId == 'dialog') {
      return '默认对话';
    }
    final store = AppScope.maybeOf(context)?.appCatalog;
    final name = store?.definitionOf(appId)?.name.trim() ?? '';
    return name.isEmpty ? appId : name;
  }

  /// 消息提醒设置：提示音 + 托盘闪烁。
  ///
  /// 只提醒别人发来的消息；设置与「提醒」页的投递偏好分开存，互不影响。
  Future<void> _showChatNotifyDialog() async {
    final attention = ChatMessageAttention.instance;
    var draft = attention.preferences;
    final saved = await showDialog<ChatNotifyPreferences>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setLocalState) {
            Future<void> pickSound() async {
              final result = await FilePicker.platform.pickFiles(
                type: FileType.audio,
                allowMultiple: false,
                dialogTitle: '选择聊天提示音',
              );
              final path = result?.files.single.path;
              if (path == null || path.trim().isEmpty) {
                return;
              }
              setLocalState(() => draft = draft.copyWith(soundPath: path));
            }

            final soundLabel = draft.soundPath == null
                ? '内置提示音'
                : p.basename(draft.soundPath!);
            final enabled = draft.enabled;
            return AlertDialog(
              title: const Text('消息提醒'),
              content: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('新消息提醒'),
                        subtitle: const Text('别人发来的消息到达时提醒；自己发送的不提醒。'),
                        value: enabled,
                        onChanged: (value) => setLocalState(
                          () => draft = draft.copyWith(enabled: value),
                        ),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('提示音'),
                        value: draft.soundEnabled,
                        onChanged: enabled
                            ? (value) => setLocalState(
                                () =>
                                    draft = draft.copyWith(soundEnabled: value),
                              )
                            : null,
                      ),
                      if (attention.traySupported)
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('托盘闪烁'),
                          subtitle: const Text('窗口不在前台时托盘图标交替闪烁，拉回窗口后停止。'),
                          value: draft.trayFlash,
                          onChanged: enabled
                              ? (value) => setLocalState(
                                  () =>
                                      draft = draft.copyWith(trayFlash: value),
                                )
                              : null,
                        ),
                      const SizedBox(height: AppSpacing.sm),
                      Text(
                        '提示音：$soundLabel',
                        style: AppTextStyles.small(
                          Theme.of(context).colorScheme,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Wrap(
                        spacing: AppSpacing.xs,
                        children: [
                          TextButton(
                            onPressed: enabled ? pickSound : null,
                            child: const Text('选择文件'),
                          ),
                          TextButton(
                            onPressed: enabled
                                ? () => unawaited(
                                    attention.previewSound(
                                      path: draft.soundPath,
                                      volume: draft.soundVolume,
                                    ),
                                  )
                                : null,
                            child: const Text('试听'),
                          ),
                          if (draft.soundPath != null)
                            TextButton(
                              onPressed: () => setLocalState(
                                () => draft = draft.copyWith(soundPath: null),
                              ),
                              child: const Text('恢复内置'),
                            ),
                        ],
                      ),
                      Row(
                        children: [
                          Text(
                            '音量',
                            style: AppTextStyles.small(
                              Theme.of(context).colorScheme,
                            ),
                          ),
                          Expanded(
                            child: Slider(
                              value: draft.soundVolume,
                              onChanged: enabled
                                  ? (value) => setLocalState(
                                      () => draft = draft.copyWith(
                                        soundVolume: value,
                                      ),
                                    )
                                  : null,
                            ),
                          ),
                          Text(
                            '${(draft.soundVolume * 100).round()}%',
                            style: AppTextStyles.small(
                              Theme.of(context).colorScheme,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(draft),
                  child: const Text('保存'),
                ),
              ],
            );
          },
        );
      },
    );
    if (saved == null) {
      return;
    }
    await attention.savePreferences(saved);
    if (!mounted) {
      return;
    }
    context.showAppMessage('消息提醒设置已保存');
  }

  /// 头部右上角的「更多」菜单。
  ///
  /// 重连、断开连接等低频操作收在这里；右上角只留「在线终端」这一个成员入口，
  /// 终端名额与配对码在「终端」，这里只给一句指路 + 跳转。
  Widget _buildHeaderMenu(ChatController service) {
    final readOn = service.credentials.readReceiptsEnabled;
    final deviceBot = _deviceBot(service);
    return PopupMenuButton<String>(
      tooltip: '更多操作',
      icon: const Icon(Icons.more_vert_rounded),
      onSelected: (value) {
        if (value == 'toggle-read') {
          _toggleReadReceipts(service);
        } else if (value == 'toggle-bot-context') {
          _toggleBotContext(service);
        } else if (value == 'chat-notify') {
          unawaited(_showChatNotifyDialog());
        } else if (value == 'device-bot' && deviceBot != null) {
          unawaited(_editDevicePermissions(deviceBot));
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem(
          value: 'toggle-read',
          child: _MenuAction(
            icon: readOn
                ? Icons.check_circle_rounded
                : Icons.radio_button_unchecked,
            label: '发送已读回执',
          ),
        ),
        if (deviceBot != null)
          PopupMenuItem(
            value: 'device-bot',
            child: _MenuAction(
              icon: deviceBot.online
                  ? Icons.smart_toy_rounded
                  : Icons.smart_toy_outlined,
              label: '本机助手',
            ),
          ),
        // 上下文开关只作用于本机执行的 local 助手；默认房间没有 local bot 时不显示。
        if (service.localBots.isNotEmpty)
          PopupMenuItem(
            value: 'toggle-bot-context',
            child: _MenuAction(
              icon: service.credentials.botContextEnabled
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked,
              label: '助手读取上下文',
            ),
          ),
        const PopupMenuItem(
          value: 'chat-notify',
          child: _MenuAction(
            icon: Icons.notifications_active_outlined,
            label: '消息提醒',
          ),
        ),
      ],
    );
  }

  /// 把机器人结果交给群内另一个参与分身继续执行。
  Future<void> _showHandoffDialog(
    ChatController service,
    ChatMessage message,
  ) async {
    final group = service.activeGroup;
    if (group == null || group.isComplex) {
      return;
    }
    final participants = group.participants
        .where((terminalId) => terminalId.trim().isNotEmpty)
        .toList();
    if (participants.isEmpty) {
      return;
    }
    final summary = _handoffSummaryOf(message);
    String botName(String terminalId) {
      for (final bot in service.bots) {
        if (bot.ownerTerminalId == terminalId && bot.name.trim().isNotEmpty) {
          return bot.name;
        }
      }
      return terminalId.length > 8 ? terminalId.substring(0, 8) : terminalId;
    }

    final target = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('交给群内分身继续'),
        children: [
          for (final terminalId in participants)
            SimpleDialogOption(
              onPressed: () => Navigator.of(dialogContext).pop(terminalId),
              child: Text(botName(terminalId)),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (target == null || target.isEmpty) {
      return;
    }
    service.createTopicHandoff(
      topicId: group.id,
      toTerminalId: target,
      summary: summary,
    );
  }

  String _handoffSummaryOf(ChatMessage message) {
    final text = message.text.trim();
    if (text.isNotEmpty) {
      return text;
    }
    final card = message.card;
    if (card == null) {
      return '';
    }
    final lines = <String>[];
    for (final field in card.fields) {
      final value = field.value.trim();
      if (value.isNotEmpty) {
        lines.add('${field.label}：$value');
      }
    }
    return lines.join('\n');
  }

  Widget _buildMessageList(BuildContext context, ChatController service) {
    final scheme = Theme.of(context).colorScheme;
    // 分身任务不读大厅消息：没选任务时给占位，避免把大厅内容显示成任务。
    if (widget.satelliteDialog && service.activeGroup == null) {
      return Center(
        child: Text(
          '从上方执行目标选择一个任务，或新建任务开始。',
          style: AppTextStyles.bodyMuted(scheme),
        ),
      );
    }
    final messages = service.groupMessages;
    if (messages.isEmpty && service.state == ChatConnectionState.connecting) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AppLoadingIndicator(size: AppLoadingSize.md, strokeWidth: 2),
            const SizedBox(height: AppSpacing.md),
            Text('正在加载消息…', style: AppTextStyles.bodyMuted(scheme)),
          ],
        ),
      );
    }
    if (messages.isEmpty) {
      final group = service.activeGroup;
      final hint = group == null
          ? '还没有消息，发一条试试。'
          : group.isComplex
          ? '这个分身任务还没有消息；说一句，它会直接发给绑定的应用。'
          : '这个任务群还没有消息；发一句，会同时发给群内分身，@某分身可只发给它。';
      return Center(child: Text(hint, style: AppTextStyles.bodyMuted(scheme)));
    }
    final activeGroup = service.activeGroup;
    final canHandoff =
        service.isConnected &&
        activeGroup != null &&
        !activeGroup.isComplex &&
        service.isServerOwner &&
        activeGroup.participants.isNotEmpty;
    final credentials = service.credentials;
    final selfId = service.self?.id ?? credentials.terminalId;
    final imageHeaders = <String, String>{
      'x-terminal-id': credentials.terminalId,
      'x-terminal-token': credentials.token,
    };
    final imageBaseUrl = credentials.httpBase;
    final items = <_ChatListItem>[
      if (service.hasMoreGroupOlder || service.loadingGroupOlder)
        _ChatLoadOlderItem(
          loading: service.loadingGroupOlder,
          onTap: service.hasMoreGroupOlder ? _maybeLoadOlder : null,
        ),
      ..._buildListItems(messages),
    ];
    final metrics = PaneViewport.metricsOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        // 气泡宽度按消息列的实际宽度算，不用屏幕宽度：宽窗口下才不会把气泡拉得过宽；
        // 窄栏（副屏）放宽占比、收紧上限，宽屏则放宽上限。
        final ratio = metrics.isCompact ? 0.88 : 0.72;
        final cap = metrics.isCompact
            ? 420.0
            : (metrics.isExpanded ? 680.0 : 560.0);
        final scaled = constraints.maxWidth * ratio;
        final maxBubbleWidth = scaled > cap ? cap : scaled;
        return ListView.builder(
          key: const ValueKey<String>('chatMessageList'),
          controller: _scrollController,
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
          itemCount: items.length,
          itemBuilder: (context, index) {
            switch (items[index]) {
              case _ChatLoadOlderItem(:final loading, :final onTap):
                return _LoadOlderRow(loading: loading, onTap: onTap);
              case _ChatDayItem(:final label):
                return _DaySeparator(label: label);
              case _ChatMessageItem(:final message, :final showHeader):
                if (message.isSystem) {
                  return _SystemLine(message: message);
                }
                final isSelf = message.from.id == selfId;
                if (message.recalled) {
                  return _RecalledLine(message: message, isSelf: isSelf);
                }
                // 展示分支只对 sealed body 做穷尽 switch：新增一种消息形态
                // 时这里不加分支就编译不过，不会再漏改判断。
                final runId =
                    service.isConnected &&
                        message.from.isBot &&
                        service.isServerOwner
                    ? _runIdOf(message.text)
                    : null;
                return switch (message.body) {
                  ChatSystemBody() => _SystemLine(message: message),
                  ChatConfirmBody(:final confirm) => _BotConfirmCard(
                    message: message,
                    showHeader: showHeader,
                    maxBubbleWidth: maxBubbleWidth,
                    // 目标端写确认任意终端可点；派发前审批卡只有主终端能点。
                    canRespond:
                        service.isConnected &&
                        (!confirm.isApproval || service.isServerOwner),
                    readOnlyReason: service.isConnected
                        ? null
                        : '主终端服务未运行，无法确认',
                    onRespond: (approved) => service.respondBotConfirm(
                      confirmId: message.id,
                      approved: approved,
                    ),
                  ),
                  ChatInteractionBody(:final interaction) => _InteractionCard(
                    message: message,
                    interaction: interaction,
                    showHeader: showHeader,
                    maxBubbleWidth: maxBubbleWidth,
                    canRespond: service.isConnected,
                    onAnswer: (answer) => service.respondInteraction(
                      taskId: interaction.taskId,
                      interactionId: interaction.interactionId,
                      answer: answer,
                    ),
                  ),
                  ChatBotCardBody() => _BotResultCard(
                    message: message,
                    showHeader: showHeader,
                    maxBubbleWidth: maxBubbleWidth,
                    onHandoff:
                        canHandoff &&
                            message.from.isBot &&
                            message.card?.type != 'handoff'
                        ? () => _showHandoffDialog(service, message)
                        : null,
                  ),
                  ChatProgressBody() => _ProgressCard(
                    message: message,
                    progress: message.body as ChatProgressBody,
                    showHeader: showHeader,
                    maxBubbleWidth: maxBubbleWidth,
                    onCancel: service.isConnected
                        ? (taskId) => service.cancelBotTask(taskId)
                        : null,
                    onDownload: (file) => unawaited(_download(file)),
                  ),
                  ChatTextBody() ||
                  ChatBotTextBody() ||
                  ChatFileBody() => _MessageBubble(
                    message: message,
                    isSelf: isSelf,
                    showHeader: showHeader,
                    maxBubbleWidth: maxBubbleWidth,
                    imageBaseUrl: imageBaseUrl,
                    imageHeaders: imageHeaders,
                    onOpenImage: (file) =>
                        unawaited(_openChatImage(service, file)),
                    onPrepareImage: (file) => _downloadChatMediaToTemp(
                      service,
                      file,
                      'image',
                      _chatImageFileName(file),
                    ),
                    onPrepareAudio: (file) => _prepareChatAudio(service, file),
                    onOpenVideo: (file) =>
                        unawaited(_openChatVideo(service, file)),
                    readCount: isSelf && message.seq != null
                        ? service.readCountFor(message.seq!)
                        : 0,
                    onTapRead: isSelf && message.seq != null
                        ? () => _openReadSheet(message.seq!)
                        : null,
                    onDownload: (file) => unawaited(_download(file)),
                    onRecall: service.isConnected
                        ? service.recallMessage
                        : null,
                    onRetry: service.isConnected && isSelf && message.failed
                        ? () => service.retryMessage(message.id)
                        : null,
                    isRecalling: service.isRecalling(message.id),
                    onRollback: runId == null
                        ? null
                        : () =>
                              unawaited(_rollbackRun(service, message, runId)),
                  ),
                };
            }
          },
        );
      },
    );
  }

  /// `@` 候选面板：列出名册里的机器人，点一下补全成完整名字。
  Widget _buildMentionSuggestions(
    BuildContext context,
    ChatController service,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final selfId = service.self?.id ?? service.credentials.terminalId;
    return Container(
      constraints: const BoxConstraints(maxHeight: 200),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final bot in _mentionMatches)
              InkWell(
                onTap: _canMentionBot(bot)
                    ? () => _insertBotMention(bot)
                    : () => _showBotOfflineHint(bot),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.sm,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.smart_toy_outlined,
                        size: 16,
                        color: _canMentionBot(bot)
                            ? scheme.onSurfaceVariant
                            : scheme.outline,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text(
                          '@${bot.name}',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTextSizes.body,
                            color: _canMentionBot(bot)
                                ? scheme.onSurface
                                : scheme.outline,
                          ),
                        ),
                      ),
                      Text(
                        _botMentionLabel(bot, selfId),
                        style: AppTextStyles.small(scheme),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Text(
                        _mentionStateLabel(bot),
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          color: bot.isSatellite || !bot.online
                              ? scheme.outline
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopicSuggestions(BuildContext context, ChatController service) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.xs,
              AppSpacing.md,
              0,
            ),
            child: Text('切换群（不会新建或改名）', style: AppTextStyles.small(scheme)),
          ),
          for (final topic in _topicMatches)
            ListTile(
              dense: true,
              leading: Icon(
                topic.isAuto
                    ? Icons.auto_awesome_outlined
                    : Icons.topic_outlined,
                size: 18,
              ),
              title: Text(topic.name),
              subtitle: Text(
                '${topic.status} · ${formatDateTime(topic.lastActive)}',
                style: AppTextStyles.small(scheme),
              ),
              onTap: () => _selectTopicFromComposer(topic),
            ),
        ],
      ),
    );
  }

  Widget _buildComposer(BuildContext context, ChatController service) {
    final scheme = Theme.of(context).colorScheme;
    final compact = PaneViewport.metricsOf(context).isCompact;
    final connected = service.isConnected;
    final blockReason = _composerBlockReason(service);
    final readOnly = blockReason != null;
    final canWrite = connected && !readOnly;
    final activeTopic = service.activeGroup;
    final composerHint = !connected
        ? (service is HubChatController
              ? (service.isReadOnlyCache ? '只读缓存：主终端服务未运行，恢复后自动刷新' : '主终端服务未运行')
              : '云端未连接')
        : readOnly
        ? blockReason
        : (activeTopic?.isComplex == true
              ? (widget.satelliteDialog
                    ? '向 ${_topicAppLabel(context, activeTopic?.appId ?? '')} 下达任务…'
                    : '输入指令，直接发给应用…')
              : '输入消息…');
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (blockReason != null) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.xs),
            child: Text(
              blockReason,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
        if (_topicMatches.isNotEmpty) ...[
          _buildTopicSuggestions(context, service),
          const SizedBox(height: AppSpacing.xs),
        ],
        // 上传进度单独占一行，不再挤在输入框中间把输入区撑歪。
        if (_uploading) ...[
          _UploadProgressRow(
            progress: _uploadProgress ?? 0,
            onCancel: _activeTransferId == null
                ? null
                : () => _service?.cancelTransfer(_activeTransferId!),
          ),
          const SizedBox(height: AppSpacing.xs),
        ],
        if (_pendingAttachments.isNotEmpty) ...[
          _buildPendingAttachments(context, scheme),
          const SizedBox(height: AppSpacing.xs),
        ],
        if (_mentionMatches.isNotEmpty) ...[
          _buildMentionSuggestions(context, service),
          const SizedBox(height: AppSpacing.xs),
        ],
        Container(
          padding: const EdgeInsets.all(AppSpacing.xs),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(AppRadii.lg),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          // 按钮与输入框同行且垂直居中：输入框只有一行时按钮与文字齐平，
          // 输入框变高时按钮也不会掉到最下面去。
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Shortcuts(
                  shortcuts: <ShortcutActivator, Intent>{
                    // 只绑定不带 Shift 的回车：Shift+回车匹配不上，交给平台插入换行。
                    const SingleActivator(LogicalKeyboardKey.enter):
                        const _SendMessageIntent(),
                  },
                  child: Actions(
                    actions: <Type, Action<Intent>>{
                      _SendMessageIntent: CallbackAction<_SendMessageIntent>(
                        onInvoke: (_) {
                          _send();
                          return null;
                        },
                      ),
                    },
                    child: TextField(
                      controller: _messageController,
                      focusNode: _messageFocusNode,
                      enabled: canWrite,
                      minLines: 1,
                      maxLines: 4,
                      onChanged: (value) {
                        _handleComposerChanged(value);
                        _refreshMentionSuggestions(service);
                        _refreshTopicSuggestions(service);
                      },
                      style: TextStyle(fontSize: AppTextSizes.bodyLarge),
                      decoration: InputDecoration(
                        hintText: composerHint,
                        isDense: true,
                        filled: true,
                        fillColor: scheme.surfaceContainerHighest.withValues(
                          alpha: 0.55,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md,
                          vertical: AppSpacing.sm,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(AppRadii.md),
                          borderSide: BorderSide.none,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(AppRadii.md),
                          borderSide: BorderSide.none,
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(AppRadii.md),
                          borderSide: BorderSide(
                            color: scheme.primary,
                            width: 1.2,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              if (compact)
                PopupMenuButton<String>(
                  tooltip: '更多',
                  enabled: canWrite,
                  iconSize: 20,
                  onSelected: (value) {
                    if (value == 'emoji') {
                      unawaited(_showEmojiPanel());
                    } else if (value == 'file') {
                      unawaited(_pickAndUpload());
                    }
                  },
                  itemBuilder: (context) => <PopupMenuEntry<String>>[
                    // 分身任务是智能应用的代理界面，不发聊天表情；文件仍需保留。
                    if (!widget.satelliteDialog)
                      const PopupMenuItem<String>(
                        value: 'emoji',
                        child: Text('表情'),
                      ),
                    const PopupMenuItem<String>(
                      value: 'file',
                      child: Text('上传文件'),
                    ),
                  ],
                )
              else ...[
                if (!widget.satelliteDialog)
                  IconButton(
                    tooltip: '表情',
                    iconSize: 20,
                    style: _composerIconStyle,
                    onPressed: canWrite
                        ? () => unawaited(_showEmojiPanel())
                        : null,
                    icon: const Icon(Icons.emoji_emotions_outlined),
                  ),
                IconButton(
                  tooltip: '上传文件',
                  iconSize: 20,
                  style: _composerIconStyle,
                  onPressed: canWrite
                      ? () => unawaited(_pickAndUpload())
                      : null,
                  icon: const Icon(Icons.attach_file_rounded),
                ),
              ],
              const SizedBox(width: AppSpacing.xs),
              if (widget.satelliteDialog)
                FilledButton(
                  onPressed: canWrite ? _send : null,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  child: const Text('派发任务'),
                )
              else
                FilledButton(
                  onPressed: canWrite ? _send : null,
                  style: _composerSendStyle,
                  child: const Icon(Icons.send_rounded, size: 18),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// 待发送附件 chips：发送前可移除；发送成功后随任务一起清空。
  Widget _buildPendingAttachments(BuildContext context, ColorScheme scheme) {
    return Wrap(
      key: const ValueKey<String>('composer-pending-attachments'),
      spacing: AppSpacing.xs,
      runSpacing: AppSpacing.xxs,
      children: <Widget>[
        for (var index = 0; index < _pendingAttachments.length; index += 1)
          InputChip(
            avatar: const Icon(Icons.insert_drive_file_outlined, size: 14),
            label: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 180),
              child: Text(
                _pendingAttachments[index].name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: AppTextSizes.caption),
              ),
            ),
            visualDensity: VisualDensity.compact,
            onDeleted: () =>
                setState(() => _pendingAttachments.removeAt(index)),
          ),
      ],
    );
  }

  Widget _buildReadOnlyCacheBanner(
    BuildContext context,
    HubChatController service,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final updatedAt = service.cacheUpdatedAt;
    final cacheTime = updatedAt == null
        ? ''
        : '（缓存于 ${formatDateTime(updatedAt)}）';
    return Container(
      key: const ValueKey<String>('hub-readonly-cache-banner'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.tertiary.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(
            Icons.history_rounded,
            size: 18,
            color: scheme.onTertiaryContainer,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '只读缓存 / 主终端服务未运行',
                  style: AppTextStyles.bodyStrong(scheme)
                      .copyWith(color: scheme.onTertiaryContainer),
                ),
                const AppGap.xxs(),
                Text(
                  '正在显示本地缓存的历史与主题$cacheTime。发送、派发、确认、撤回等写操作已禁用；'
                  '请启动主终端服务，恢复连接后会自动以权威数据刷新并清理过期缓存。',
                  style: AppTextStyles.small(scheme)
                      .copyWith(color: scheme.onTertiaryContainer),
                ),
                if (service.allTopics.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Wrap(
                    key: const ValueKey<String>('hub-readonly-cache-topics'),
                    spacing: AppSpacing.xs,
                    runSpacing: AppSpacing.xxs,
                    children: <Widget>[
                      for (final topic in service.allTopics.take(8))
                        ActionChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(topic.name),
                          onPressed: topic.isArchived
                              ? null
                              : () => service.selectGroup(topic.id),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          FilledButton(
            onPressed: () => unawaited(service.connect()),
            child: const Text('重试连接'),
          ),
        ],
      ),
    );
  }

  String _statusLabel(ChatController service) {
    if (service is HubChatController) {
      if (!service.isConnected && service.isReadOnlyCache) {
        return '只读缓存 · 主终端服务未运行';
      }
      return switch (service.state) {
        ChatConnectionState.connected => '主终端服务运行中',
        ChatConnectionState.connecting => '正在连接主终端服务',
        ChatConnectionState.error ||
        ChatConnectionState.disconnected => '主终端服务未运行',
      };
    }
    return switch (service.state) {
      ChatConnectionState.connected => '已连接',
      ChatConnectionState.connecting => '连接中',
      ChatConnectionState.error => '连接错误',
      ChatConnectionState.disconnected => '未连接',
    };
  }
}

/// @ 候选里的机器人类型：用法说明放在这里，状态栏只表达在线/离线。
String _botMentionLabel(ChatBotDef bot, String selfId) {
  // 分身不接受自然语言，只能由主终端解析后派发；标出来避免当成能直接对话。
  if (bot.isSatellite) {
    return '分身 · 派发';
  }
  if (bot.isDevice) {
    return bot.ownerTerminalId == selfId ? '本机助手' : '设备助手';
  }
  if (bot.isRemote) {
    return '远程';
  }
  if (bot.isCloud) {
    return '云端';
  }
  return '公共助手';
}

/// 菜单里的一行：图标 + 文案。
class _MenuAction extends StatelessWidget {
  const _MenuAction({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18, color: scheme.onSurfaceVariant),
        const SizedBox(width: AppSpacing.sm),
        Text(label),
      ],
    );
  }
}

/// 上传进度：细进度条 + 百分比，单独占一行，不挤在输入框中间。
class _UploadProgressRow extends StatelessWidget {
  const _UploadProgressRow({required this.progress, this.onCancel});

  final double progress;

  /// 取消上传；null 表示当前会话不支持取消（仍显示进度）。
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Expanded(child: AppLinearProgress(value: progress, minHeight: 4)),
        const SizedBox(width: AppSpacing.sm),
        Text(
          '上传中 ${(progress * 100).round()}%',
          style: AppTextStyles.caption(scheme),
        ),
        if (onCancel != null) ...[
          const SizedBox(width: AppSpacing.xs),
          TextButton(
            onPressed: onCancel,
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 28),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('取消'),
          ),
        ],
      ],
    );
  }
}

class _PendingState extends StatelessWidget {
  const _PendingState({
    required this.icon,
    required this.title,
    required this.message,
    this.child,
    this.actionLabel,
    this.onAction,
    this.actionIcon = Icons.refresh_rounded,
    this.secondaryActionLabel,
    this.onSecondaryAction,
    this.isError = false,
  });

  final IconData icon;
  final String title;
  final String message;
  final Widget? child;
  final String? actionLabel;
  final VoidCallback? onAction;
  final IconData actionIcon;
  final String? secondaryActionLabel;
  final VoidCallback? onSecondaryAction;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = isError ? scheme.error : scheme.onSurfaceVariant;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 32, color: color),
        const SizedBox(height: AppSpacing.md),
        Text(
          title,
          style: TextStyle(
            fontSize: AppTextSizes.titleLarge,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          message,
          textAlign: TextAlign.center,
          style: AppTextStyles.bodyMuted(scheme),
        ),
        ?child,
        if (actionLabel != null && onAction != null) ...[
          const SizedBox(height: AppSpacing.lg),
          FilledButton.icon(
            onPressed: onAction,
            icon: Icon(actionIcon, size: 16),
            label: Text(actionLabel!),
          ),
        ],
        if (secondaryActionLabel != null && onSecondaryAction != null) ...[
          const SizedBox(height: AppSpacing.sm),
          TextButton.icon(
            onPressed: onSecondaryAction,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: Text(secondaryActionLabel!),
          ),
        ],
      ],
    );
  }
}

class _SystemLine extends StatelessWidget {
  const _SystemLine({required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Center(
        child: Text(
          '${message.text} · ${_formatTime(message.createdAt)}',
          style: AppTextStyles.caption(scheme),
        ),
      ),
    );
  }
}

/// 机器人头像：不吃预设头像白名单，按消息的 `isBot` 固定渲染。
class _BotAvatar extends StatelessWidget {
  const _BotAvatar({this.radius = 9});

  final double radius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: radius * 2,
      height: radius * 2,
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer,
        shape: BoxShape.circle,
      ),
      child: Icon(
        Icons.smart_toy_rounded,
        size: radius * 1.3,
        color: scheme.onTertiaryContainer,
      ),
    );
  }
}

/// 机器人名字旁的角标，和真人消息区分开。
class _BotBadge extends StatelessWidget {
  const _BotBadge();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: Text(
        'BOT',
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
          color: scheme.onTertiaryContainer,
        ),
      ),
    );
  }
}

/// 机器人写操作确认卡片：在聊天里点一下即可授权，替代阻塞式弹窗。
///
/// 单人多终端场景下不区分谁点：任意终端确认后，服务端会把结果转发给发起方。
class _BotConfirmCard extends StatefulWidget {
  const _BotConfirmCard({
    this.readOnlyReason,
    required this.message,
    required this.showHeader,
    required this.maxBubbleWidth,
    required this.onRespond,
    this.canRespond = true,
  });

  final ChatMessage message;
  final bool showHeader;
  final double maxBubbleWidth;
  final ValueChanged<bool> onRespond;

  /// 派发前审批卡只有主终端能点；普通写确认卡保持任意终端可点。
  final bool canRespond;

  /// 不可响应的原因（如主终端服务未运行/只读缓存）；非空时替代默认文案。
  final String? readOnlyReason;

  @override
  State<_BotConfirmCard> createState() => _BotConfirmCardState();
}

class _BotConfirmCardState extends State<_BotConfirmCard> {
  Timer? _resetTimer;
  Timer? _expiryTimer;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _scheduleExpiry();
  }

  @override
  void didUpdateWidget(covariant _BotConfirmCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.message.confirm?.status != BotConfirmStatus.pending) {
      _resetTimer?.cancel();
      _submitting = false;
    }
    _scheduleExpiry();
  }

  /// 有效期一到就重绘一次，让按钮及时变成「已过期」（不必等新消息触发刷新）。
  void _scheduleExpiry() {
    _expiryTimer?.cancel();
    final confirm = widget.message.confirm;
    final at = confirm?.expiresAt;
    if (confirm == null ||
        confirm.status != BotConfirmStatus.pending ||
        at == null) {
      return;
    }
    final delay = at.difference(DateTime.now());
    if (delay <= Duration.zero) {
      return;
    }
    _expiryTimer = Timer(delay, () {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _resetTimer?.cancel();
    _expiryTimer?.cancel();
    super.dispose();
  }

  void _respond(bool approved) {
    if (_submitting) {
      return;
    }
    setState(() => _submitting = true);
    widget.onRespond(approved);
    // 服务端没回（断线等）时也别把卡片永久卡在半提交态。
    _resetTimer?.cancel();
    _resetTimer = Timer(const Duration(seconds: 8), () {
      if (mounted) {
        setState(() => _submitting = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final message = widget.message;
    final confirm = message.confirm!;
    final expired =
        confirm.status == BotConfirmStatus.expired || confirm.isExpiredByClock;
    final actionable =
        confirm.isActionable && !_submitting && widget.canRespond;

    final (IconData icon, String statusText, Color statusColor) = expired
        ? (Icons.timer_off_rounded, '已过期，未执行', scheme.onSurfaceVariant)
        : switch (confirm.status) {
            BotConfirmStatus.approved => (
              Icons.check_circle_rounded,
              '已确认${confirm.responderName.isEmpty ? '' : ' · ${confirm.responderName}'}',
              scheme.primary,
            ),
            BotConfirmStatus.rejected => (
              Icons.cancel_rounded,
              '已拒绝${confirm.responderName.isEmpty ? '' : ' · ${confirm.responderName}'}',
              scheme.error,
            ),
            _ => (
              Icons.shield_outlined,
              !widget.canRespond && widget.readOnlyReason != null
                  ? widget.readOnlyReason!
                  : widget.canRespond
                  ? '等待确认'
                  : '仅主终端可确认',
              scheme.tertiary,
            ),
          };

    return Padding(
      padding: EdgeInsets.symmetric(vertical: widget.showHeader ? 4 : 1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.showHeader) ...[
            _MessageHeader(message: message),
            const SizedBox(height: 2),
          ],
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: widget.maxBubbleWidth),
            child: Container(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: scheme.tertiary.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(AppRadii.lg),
                border: Border.all(
                  color: scheme.tertiary.withValues(alpha: 0.35),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Icon(icon, size: 18, color: statusColor),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Text(
                          '请求确认：${confirm.actionLabel}',
                          style: AppTextStyles.bodyStrong(scheme),
                        ),
                      ),
                    ],
                  ),
                  if (confirm.requesterName.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      '来自 ${confirm.requesterName} 的请求',
                      style: AppTextStyles.caption(scheme),
                    ),
                  ],
                  if (confirm.target.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.sm),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(AppSpacing.sm),
                      decoration: BoxDecoration(
                        color: scheme.surface.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(AppRadii.md),
                      ),
                      child: SelectableText(
                        confirm.target,
                        style: TextStyle(
                          fontSize: AppTextSizes.body,
                          height: 1.4,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.sm),
                  Row(
                    children: [
                      Text(
                        statusText,
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          color: statusColor,
                        ),
                      ),
                      const Spacer(),
                      if (actionable) ...[
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => _respond(false),
                          child: const Text('拒绝'),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => _respond(true),
                          child: const Text('确认执行'),
                        ),
                      ] else if (_submitting)
                        const AppLoadingIndicator(strokeWidth: 2),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 一条消息的发送者头：头像、机器人徽标、名称与时间。
///
/// 气泡、确认卡与结果卡共用，避免三处各写一份后徽标/头像规则漂移。
class _MessageHeader extends StatelessWidget {
  const _MessageHeader({required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isBot = message.from.isBot;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 机器人头像不走预设白名单，按 isBot 固定渲染。
          if (isBot)
            const _BotAvatar(radius: 9)
          else
            NameAvatar(
              name: message.from.name,
              avatar: message.from.avatar,
              radius: 9,
            ),
          const SizedBox(width: AppSpacing.xs),
          if (isBot) ...[
            const _BotBadge(),
            const SizedBox(width: AppSpacing.xs),
          ],
          Flexible(
            child: Text(
              '${message.from.name} · ${_formatTime(message.createdAt)}',
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.caption(scheme),
            ),
          ),
        ],
      ),
    );
  }
}

/// 机器人结果卡：服务端已把结构化结果整理成字段，这里只负责排版。
///
/// 没有 card 的旧消息仍走 `_MessageBubble` 的纯文本；卡片不改变消息语义，
/// 正文依旧可搜索、可被旧客户端渲染。
///
/// `card.type == 'agent_run'`（多步执行的进度卡）默认折叠：聊天室里只留一张卡，
/// 点一下才展开每一步，避免中间过程把时间线刷满。
class _BotResultCard extends StatefulWidget {
  const _BotResultCard({
    required this.message,
    required this.showHeader,
    required this.maxBubbleWidth,
    this.onHandoff,
  });

  final ChatMessage message;
  final bool showHeader;
  final double maxBubbleWidth;
  final VoidCallback? onHandoff;

  @override
  State<_BotResultCard> createState() => _BotResultCardState();
}

class _BotResultCardState extends State<_BotResultCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final message = widget.message;
    final card = message.card!;
    final collapsible = card.type == 'agent_run';
    final expanded = !collapsible || _expanded;
    final (IconData icon, Color toneColor) = switch (card.tone) {
      'success' => (Icons.check_circle_rounded, scheme.primary),
      'warning' => (Icons.warning_amber_rounded, scheme.tertiary),
      'error' => (Icons.error_outline_rounded, scheme.error),
      _ => (Icons.info_outline_rounded, scheme.onSurfaceVariant),
    };
    return Padding(
      padding: EdgeInsets.symmetric(vertical: widget.showHeader ? 4 : 1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.showHeader) ...[
            _MessageHeader(message: message),
            const SizedBox(height: 2),
          ],
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: widget.maxBubbleWidth),
            child: Container(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: toneColor.withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(AppRadii.lg),
                border: Border.all(color: toneColor.withValues(alpha: 0.30)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  InkWell(
                    onTap: collapsible
                        ? () => setState(() => _expanded = !_expanded)
                        : null,
                    borderRadius: BorderRadius.circular(AppRadii.sm),
                    child: Row(
                      children: [
                        Icon(icon, size: 18, color: toneColor),
                        const SizedBox(width: AppSpacing.xs),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                card.title,
                                style: AppTextStyles.bodyStrong(scheme),
                              ),
                              if (card.subtitle.isNotEmpty)
                                Text(
                                  card.subtitle,
                                  style: AppTextStyles.caption(scheme),
                                ),
                            ],
                          ),
                        ),
                        if (collapsible)
                          Icon(
                            _expanded
                                ? Icons.expand_less_rounded
                                : Icons.expand_more_rounded,
                            size: 20,
                            color: scheme.onSurfaceVariant,
                          ),
                      ],
                    ),
                  ),
                  if (expanded && card.fields.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.sm),
                    for (final field in card.fields)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.xxs),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 72,
                              child: Text(
                                field.label,
                                style: AppTextStyles.caption(scheme),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Expanded(
                              child: SelectableText(
                                field.value,
                                style: TextStyle(
                                  fontSize: AppTextSizes.body,
                                  height: 1.35,
                                  color: scheme.onSurface,
                                  fontFamily: field.mono ? 'monospace' : null,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                  if (widget.onHandoff != null) ...[
                    const SizedBox(height: AppSpacing.sm),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: widget.onHandoff,
                        icon: const Icon(
                          Icons.forward_to_inbox_rounded,
                          size: 16,
                        ),
                        label: const Text('交给群内分身'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 执行中进度卡：与结果卡同款边框，未结束时显示转圈，结束后换成状态图标。
/// §6.3：在途阶段带 phase 短文案标签与取消按钮。
bool _looksLikeQuestion(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) {
    return false;
  }
  return trimmed.endsWith('?') || trimmed.endsWith('？');
}

IconData _runEventIcon(String kind) {
  return switch (kind) {
    'tool_call' => Icons.build_circle_outlined,
    'tool_result' => Icons.check_circle_outline_rounded,
    'assistant_text' => Icons.chat_bubble_outline_rounded,
    'error' => Icons.error_outline_rounded,
    'result' => Icons.flag_outlined,
    _ => Icons.circle_outlined,
  };
}

String _runEventText(ChatRunEvent event) {
  final summary = event.summary.trim();
  final text = event.text.trim();
  return switch (event.kind) {
    'tool_call' => event.tool.isEmpty ? '调用工具' : '调用工具 · ${event.tool}',
    'tool_result' => summary.isEmpty ? '工具结果' : '工具结果 · $summary',
    'assistant_text' => text.isEmpty ? summary : text,
    'phase' => chatRunStateLabel(event.phase),
    'error' => summary.isEmpty ? (text.isEmpty ? '执行出错' : text) : summary,
    'result' => summary.isEmpty ? '完成' : summary,
    _ => summary.isEmpty ? event.kind : summary,
  };
}

class _InteractionCard extends StatefulWidget {
  const _InteractionCard({
    required this.message,
    required this.interaction,
    required this.showHeader,
    required this.maxBubbleWidth,
    required this.onAnswer,
    this.canRespond = true,
  });

  final ChatMessage message;
  final ChatInteraction interaction;
  final bool showHeader;
  final double maxBubbleWidth;
  final void Function(String answer) onAnswer;
  final bool canRespond;

  @override
  State<_InteractionCard> createState() => _InteractionCardState();
}

class _InteractionCardState extends State<_InteractionCard> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String _statusText(ChatInteraction interaction) {
    if (interaction.isPending && interaction.isExpiredByClock) {
      return '已过期';
    }
    return switch (interaction.status) {
      'pending' => interaction.isPermission ? '待授权' : '待回答',
      'answered' => '已回答',
      'rejected' => '已拒绝',
      'expired' => '已过期',
      'canceled' => '已取消',
      final value => value,
    };
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final interaction = widget.interaction;
    final actionable =
        widget.canRespond &&
        interaction.isActionable &&
        interaction.taskId.isNotEmpty;
    final status = _statusText(interaction);
    final tone =
        interaction.status == 'rejected' ||
            interaction.status == 'expired' ||
            interaction.isExpiredByClock
        ? scheme.error
        : interaction.status == 'answered'
        ? scheme.primary
        : scheme.tertiary;
    final details = interaction.details;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: widget.showHeader ? 4 : 1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (widget.showHeader) ...[
            _MessageHeader(message: widget.message),
            const SizedBox(height: 2),
          ],
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: widget.maxBubbleWidth),
            child: Container(
              key: ValueKey<String>('interaction-${interaction.interactionId}'),
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: tone.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(AppRadii.lg),
                border: Border.all(color: tone.withValues(alpha: 0.3)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(
                        interaction.isPermission
                            ? Icons.verified_user_outlined
                            : Icons.help_outline_rounded,
                        size: 18,
                        color: tone,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Text(
                          interaction.isPermission ? '权限请求' : '应用提问',
                          style: TextStyle(
                            fontWeight: FontWeight.w500,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      Text(
                        status,
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          color: tone,
                        ),
                      ),
                    ],
                  ),
                  if (interaction.prompt.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Text(interaction.prompt),
                  ],
                  if (details != null && !details.isEmpty) ...[
                    const SizedBox(height: AppSpacing.xs),
                    if (details.tool.isNotEmpty)
                      Text(
                        '工具：${details.tool}',
                        style: AppTextStyles.caption(scheme),
                      ),
                    if (details.command.isNotEmpty)
                      Text(
                        '命令：${details.command}',
                        style: AppTextStyles.caption(scheme),
                      ),
                    if (details.paths.isNotEmpty)
                      Text(
                        '路径：${details.paths.join('、')}',
                        style: AppTextStyles.caption(scheme),
                      ),
                    if (details.diffSummary.isNotEmpty)
                      Text(
                        details.diffSummary,
                        style: AppTextStyles.caption(scheme),
                      ),
                  ],
                  if (interaction.options.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Wrap(
                      spacing: AppSpacing.xs,
                      runSpacing: AppSpacing.xs,
                      children: <Widget>[
                        for (final option in interaction.options)
                          OutlinedButton(
                            key: ValueKey<String>(
                              'interaction-option-${option.id}',
                            ),
                            onPressed: actionable
                                ? () => widget.onAnswer(option.id)
                                : null,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: option.risk == 'high'
                                  ? scheme.error
                                  : null,
                              visualDensity: VisualDensity.compact,
                            ),
                            child: Text(option.label),
                          ),
                      ],
                    ),
                  ],
                  if (interaction.allowFreeText && actionable) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: TextField(
                            controller: _controller,
                            minLines: 1,
                            maxLines: 3,
                            decoration: const InputDecoration(
                              hintText: '输入回答…',
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        FilledButton(
                          onPressed: () {
                            final answer = _controller.text.trim();
                            if (answer.isEmpty) {
                              return;
                            }
                            widget.onAnswer(answer);
                          },
                          child: const Text('回答'),
                        ),
                      ],
                    ),
                  ],
                  if (interaction.answer.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      '回答：${interaction.answer}',
                      style: AppTextStyles.caption(scheme),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProgressCard extends StatelessWidget {
  const _ProgressCard({
    required this.message,
    required this.progress,
    required this.showHeader,
    required this.maxBubbleWidth,
    this.onCancel,
    this.onDownload,
  });

  final ChatMessage message;
  final ChatProgressBody progress;
  final bool showHeader;
  final double maxBubbleWidth;
  final void Function(String taskId)? onCancel;
  final void Function(ChatFile file)? onDownload;

  Future<void> _openAuthUrl(BuildContext context, String url) async {
    try {
      await const ShellService().openUrl(url);
    } catch (error) {
      if (context.mounted) {
        context.showAppError('打开授权页面失败：$error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (IconData icon, Color tone) = switch (progress.status) {
      'success' => (Icons.check_circle_rounded, scheme.primary),
      'failed' || 'timeout' => (Icons.error_outline_rounded, scheme.error),
      'canceled' => (Icons.cancel_outlined, scheme.onSurfaceVariant),
      _ => (Icons.sync_rounded, scheme.tertiary),
    };
    final running = !progress.isTerminal;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: showHeader ? 4 : 1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showHeader) ...[
            _MessageHeader(message: message),
            const SizedBox(height: 2),
          ],
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxBubbleWidth),
            child: Container(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: tone.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(AppRadii.lg),
                border: Border.all(color: tone.withValues(alpha: 0.3)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      if (running)
                        AppLoadingIndicator(strokeWidth: 2, color: tone)
                      else
                        Icon(icon, size: 18, color: tone),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Text(
                          progress.label,
                          style: TextStyle(
                            fontWeight: FontWeight.w500,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Text(
                        progress.authUrl.isNotEmpty && running
                            ? '等待授权'
                            : progress.status,
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          color: tone,
                        ),
                      ),
                      if (running &&
                          progress.isCancelable &&
                          onCancel != null) ...[
                        const SizedBox(width: AppSpacing.xs),
                        SizedBox(
                          width: 26,
                          height: 26,
                          child: IconButton(
                            padding: EdgeInsets.zero,
                            iconSize: 15,
                            tooltip: '取消本轮任务',
                            onPressed: () => onCancel!(progress.taskId),
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (progress.phase.isNotEmpty ||
                      progress.note.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Row(
                      children: [
                        if (progress.phase.isNotEmpty) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.xs,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: tone.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(AppRadii.sm),
                            ),
                            child: Text(
                              chatRunStateLabel(progress.phase),
                              style: TextStyle(
                                fontSize: AppTextSizes.caption,
                                color: tone,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                        if (progress.note.isNotEmpty) ...[
                          if (progress.phase.isNotEmpty)
                            const SizedBox(width: AppSpacing.xs),
                          Expanded(
                            child: Text(
                              progress.note,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.caption(scheme),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                  if (progress.events.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Container(
                      key: const ValueKey<String>('progress-timeline'),
                      padding: const EdgeInsets.all(AppSpacing.xs),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest.withValues(
                          alpha: 0.35,
                        ),
                        borderRadius: BorderRadius.circular(AppRadii.sm),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          for (final event
                              in progress.events.length > 12
                                  ? progress.events.sublist(
                                      progress.events.length - 12,
                                    )
                                  : progress.events)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 1),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Icon(
                                    _runEventIcon(event.kind),
                                    size: 13,
                                    color: tone,
                                  ),
                                  const SizedBox(width: AppSpacing.xs),
                                  Expanded(
                                    child: Text(
                                      _runEventText(event),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTextStyles.caption(scheme),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                  if (progress.artifacts.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Wrap(
                      key: const ValueKey<String>('progress-artifacts'),
                      spacing: AppSpacing.xs,
                      runSpacing: AppSpacing.xxs,
                      children: <Widget>[
                        for (final file in progress.artifacts)
                          ActionChip(
                            avatar: const Icon(
                              Icons.insert_drive_file_outlined,
                              size: 14,
                            ),
                            label: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 200),
                              child: Text(
                                file.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: AppTextSizes.caption,
                                ),
                              ),
                            ),
                            visualDensity: VisualDensity.compact,
                            onPressed: onDownload == null
                                ? null
                                : () => onDownload!(file),
                          ),
                      ],
                    ),
                  ],
                  if (running && progress.authUrl.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.xs),
                    FilledButton.tonalIcon(
                      key: const ValueKey<String>('progress-auth-open'),
                      onPressed: () => _openAuthUrl(context, progress.authUrl),
                      icon: const Icon(Icons.open_in_new_rounded, size: 16),
                      label: Text(
                        '打开 ${progress.authAppName.isEmpty ? '应用' : progress.authAppName} 授权页面',
                      ),
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MessageBubble extends StatefulWidget {
  const _MessageBubble({
    required this.message,
    required this.isSelf,
    required this.showHeader,
    required this.maxBubbleWidth,
    required this.imageBaseUrl,
    required this.imageHeaders,
    required this.onOpenImage,
    required this.onPrepareAudio,
    required this.onOpenVideo,
    required this.onDownload,
    required this.onRecall,
    this.onPrepareImage,
    this.onRetry,
    this.isRecalling = false,
    this.readCount = 0,
    this.onTapRead,
    this.onRollback,
  });

  final ChatMessage message;
  final bool isSelf;

  /// 是否显示发送者名与时间；同一个人连发的后续消息不再重复显示。
  final bool showHeader;

  /// 气泡最大宽度，由消息列的实际宽度换算而来。
  final double maxBubbleWidth;

  /// 聊天服务的 HTTP 根地址，用于把 `file.url` 补成可请求的绝对地址。
  final String imageBaseUrl;

  /// 下载聊天文件所需的终端凭据请求头。
  final Map<String, String> imageHeaders;

  /// 点开图片时用内置查看器看大图。
  final ValueChanged<ChatFile> onOpenImage;

  /// 非 HTTP 附件（如 `hub://attachment/<id>`）先经控制器下载到本地临时文件再展示。
  final Future<String> Function(ChatFile file)? onPrepareImage;

  /// 音频播放前把文件下载到本地临时目录，返回可播放路径。
  final Future<String> Function(ChatFile file) onPrepareAudio;

  /// 视频消息交给系统默认播放器打开。
  final ValueChanged<ChatFile> onOpenVideo;

  final ValueChanged<ChatFile> onDownload;

  /// 撤回入口回调，收到目标消息 id；为空表示当前不可撤回（如只读缓存）。
  final ValueChanged<String>? onRecall;

  /// 发送失败消息的「重试」入口；为 null 时不显示重试按钮。
  final VoidCallback? onRetry;

  /// 该消息正在等待服务端确认撤回。
  final bool isRecalling;

  /// 该条自己消息已被几个成员读到；仅自己、已确认、非撤回的消息会传入 >0。
  final int readCount;

  /// 点「已读」角标时打开已读/未读名单浮层；为 null 时不可点。
  final VoidCallback? onTapRead;

  /// 这条消息带 runtime runId 时，给主终端一个「回滚这次运行」入口。
  final VoidCallback? onRollback;

  @override
  State<_MessageBubble> createState() => _MessageBubbleState();
}

class _MessageBubbleState extends State<_MessageBubble> {
  /// 撤回窗口，与服务端 `server/src/room.ts` 的 RECALL_WINDOW_MS 对齐；
  /// 只决定界面是否显示撤回入口，真正的可撤回性由服务端把关。
  static const Duration _recallWindow = Duration(minutes: 2);

  bool _hovering = false;

  /// 只有自己的、未撤回、已确认送达、且仍在窗口内的消息才显示撤回入口。
  bool get _canRecall {
    if (widget.onRecall == null ||
        !widget.isSelf ||
        widget.message.recalled ||
        widget.message.isUnconfirmed) {
      return false;
    }
    final age = DateTime.now().difference(widget.message.createdAt);
    return age >= Duration.zero && age < _recallWindow;
  }

  /// 文件消息按媒体类型分流：图片看大图、音频内嵌播放、视频交给系统播放器。
  Widget _buildFileContent(ChatFile file) {
    if (_isChatImageFile(file)) {
      final imageUrl = _chatFileUrl(widget.imageBaseUrl, file);
      return _ChatImageContent(
        file: file,
        imageUrl: imageUrl,
        headers: widget.imageHeaders,
        loadLocalImage: imageUrl.isEmpty ? widget.onPrepareImage : null,
        onOpen: widget.onOpenImage,
        onDownload: widget.onDownload,
      );
    }
    if (_isChatVideoFile(file)) {
      return _ChatVideoContent(
        file: file,
        onOpen: widget.onOpenVideo,
        onDownload: widget.onDownload,
      );
    }
    if (_isChatAudioFile(file)) {
      return _ChatAudioContent(
        file: file,
        onPrepare: widget.onPrepareAudio,
        onDownload: widget.onDownload,
      );
    }
    return _FileContent(file: file, onDownload: widget.onDownload);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final message = widget.message;
    final isSelf = widget.isSelf;
    final isBot = message.from.isBot;
    final showHeader = widget.showHeader;
    final bubbleColor = isSelf
        ? scheme.primary.withValues(alpha: 0.12)
        : isBot
        ? scheme.tertiary.withValues(alpha: 0.14)
        : scheme.surfaceContainerHigh.withValues(alpha: 0.6);
    final file = message.file;
    final showRecall = _canRecall && _hovering && !widget.isRecalling;
    final bubbleOpacity = message.pending
        ? 0.6
        : message.failed
        ? 0.78
        : 1.0;

    return Padding(
      padding: EdgeInsets.symmetric(vertical: showHeader ? 4 : 1),
      child: Column(
        crossAxisAlignment: isSelf
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          if (showHeader) ...[
            _MessageHeader(message: message),
            const SizedBox(height: 2),
          ],
          MouseRegion(
            onEnter: (_) => setState(() => _hovering = true),
            onExit: (_) => setState(() => _hovering = false),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 撤回入口只在悬停且可撤回时淡入，平时占位透明、不拦截点击。
                if (widget.isRecalling)
                  const Padding(
                    padding: EdgeInsets.only(right: AppSpacing.xs),
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: Padding(
                        padding: EdgeInsets.all(4),
                        child: AppLoadingIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                else if (showRecall)
                  Padding(
                    padding: const EdgeInsets.only(right: AppSpacing.xs),
                    child: Tooltip(
                      message: '撤回',
                      child: Material(
                        color: scheme.surfaceContainerHighest,
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => widget.onRecall?.call(message.id),
                          child: const Padding(
                            padding: EdgeInsets.all(4),
                            child: Icon(Icons.undo_rounded, size: 16),
                          ),
                        ),
                      ),
                    ),
                  ),
                Opacity(
                  opacity: bubbleOpacity,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: widget.maxBubbleWidth,
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                        vertical: AppSpacing.sm,
                      ),
                      decoration: BoxDecoration(
                        color: bubbleColor,
                        borderRadius: BorderRadius.circular(AppRadii.lg),
                      ),
                      child:
                          message.kind == ChatMessageKind.file && file != null
                          ? _buildFileContent(file)
                          : SelectableText(
                              message.text,
                              style: TextStyle(
                                fontSize: AppTextSizes.bodyLarge,
                                height: 1.5,
                                color: scheme.onSurface,
                              ),
                            ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (message.from.isBot && _looksLikeQuestion(message.text))
            Padding(
              padding: const EdgeInsets.only(left: AppSpacing.xs, top: 2),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: scheme.tertiary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadii.sm),
                ),
                child: Text(
                  '待回复',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.tertiary,
                  ),
                ),
              ),
            ),
          if (isSelf && message.pending)
            Padding(
              padding: const EdgeInsets.only(right: AppSpacing.xs, top: 2),
              child: Text('发送中…', style: AppTextStyles.caption(scheme)),
            ),
          if (isSelf && message.failed)
            Padding(
              padding: const EdgeInsets.only(right: AppSpacing.xs, top: 2),
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: AppSpacing.xs,
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: widget.maxBubbleWidth,
                    ),
                    child: Text(
                      '发送失败：${message.sendError ?? '未知原因'}',
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.error,
                      ),
                    ),
                  ),
                  if (widget.onRetry != null)
                    TextButton(
                      onPressed: widget.onRetry,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        minimumSize: const Size(0, 24),
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.xs,
                        ),
                        textStyle: const TextStyle(
                          fontSize: AppTextSizes.caption,
                        ),
                      ),
                      child: const Text('重试'),
                    ),
                ],
              ),
            ),
          if (widget.onRollback != null)
            Padding(
              padding: const EdgeInsets.only(left: AppSpacing.xs, top: 2),
              child: TextButton.icon(
                onPressed: widget.onRollback,
                icon: const Icon(
                  Icons.settings_backup_restore_rounded,
                  size: 14,
                ),
                label: const Text('回滚这次运行'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(0, 24),
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.xs,
                  ),
                  textStyle: TextStyle(fontSize: AppTextSizes.caption),
                ),
              ),
            ),
          if (widget.isSelf && widget.readCount > 0)
            Padding(
              padding: const EdgeInsets.only(right: AppSpacing.xs, top: 1),
              child: InkWell(
                onTap: widget.onTapRead,
                child: Text(
                  '已读 ${widget.readCount}',
                  style: AppTextStyles.caption(scheme),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 已撤回消息的墓碑：居中灰字，不渲染被撤回的正文与文件。
class _RecalledLine extends StatelessWidget {
  const _RecalledLine({required this.message, required this.isSelf});

  final ChatMessage message;
  final bool isSelf;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final who = isSelf ? '你' : message.from.name;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Center(
        child: Text('$who 撤回了一条消息', style: AppTextStyles.caption(scheme)),
      ),
    );
  }
}

/// 「查看谁已读」浮层：以服务端为准分「已读 / 未读」两组列出成员（含已离开的人）。
class _ReadStatusSheet extends StatelessWidget {
  const _ReadStatusSheet({required this.future});

  final Future<ChatReadStatus?> future;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          0,
          AppSpacing.lg,
          AppSpacing.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('已读 / 未读', style: AppTextStyles.small(scheme)),
            const SizedBox(height: AppSpacing.md),
            Flexible(
              child: FutureBuilder<ChatReadStatus?>(
                future: future,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
                      child: Center(child: AppLoadingIndicator(strokeWidth: 2)),
                    );
                  }
                  final status = snapshot.data;
                  if (status == null) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: AppSpacing.md,
                      ),
                      child: Text(
                        '暂时无法获取已读情况',
                        style: AppTextStyles.bodyMuted(scheme),
                      ),
                    );
                  }
                  return SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _ReadGroup(
                          title: '已读 ${status.readers.length}',
                          members: status.readers,
                          emptyHint: '还没有人读过',
                        ),
                        const SizedBox(height: AppSpacing.md),
                        _ReadGroup(
                          title: '未读 ${status.unread.length}',
                          members: status.unread,
                          emptyHint: '都读过了',
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 已读/未读浮层里的一组：标题 + 成员行。
class _ReadGroup extends StatelessWidget {
  const _ReadGroup({
    required this.title,
    required this.members,
    required this.emptyHint,
  });

  final String title;
  final List<ChatMember> members;
  final String emptyHint;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: AppTextStyles.small(scheme)),
        const SizedBox(height: AppSpacing.sm),
        if (members.isEmpty)
          Text(emptyHint, style: AppTextStyles.bodyMuted(scheme))
        else
          for (final member in members)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
              child: Row(
                children: [
                  NameAvatar(
                    name: member.name,
                    avatar: member.avatar,
                    radius: 14,
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Text(
                      member.name,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.bodyLarge,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}

/// 把聊天文件服务端返回的相对 `url` 补成可请求的绝对地址。
String _chatFileUrl(String baseUrl, ChatFile file) {
  final raw = file.url.trim();
  if (raw.isEmpty) {
    return '';
  }
  if (raw.startsWith('http://') || raw.startsWith('https://')) {
    return raw;
  }
  // `hub://attachment/<id>` 等自定义协议不能拼成 HTTP 地址，交给控制器下载后本地展示。
  if (raw.contains('://')) {
    return '';
  }
  final base = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
  if (base.isEmpty) {
    return raw;
  }
  return raw.startsWith('/') ? '$base$raw' : '$base/$raw';
}

/// 临时媒体文件名清洗：去掉路径片段与 Windows 非法字符。
String _sanitizeChatFileName(String raw, String fallback) {
  var name = p.basename(raw.trim());
  name = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
  if (name.isEmpty || name == '.' || name == '..') {
    return fallback;
  }
  return name;
}

/// 聊天图片判定：优先信任 `contentType`，缺失或为通用类型时回退到扩展名。
bool _isChatImageFile(ChatFile file) {
  final contentType = file.contentType.toLowerCase().trim();
  if (contentType.startsWith('image/')) {
    return true;
  }
  if (contentType.isNotEmpty && contentType != 'application/octet-stream') {
    return false;
  }
  final extension = p.extension(file.name).toLowerCase();
  return const <String>{
    '.png',
    '.jpg',
    '.jpeg',
    '.gif',
    '.webp',
    '.bmp',
    '.heif',
    '.heic',
  }.contains(extension);
}

/// 聊天视频判定：与移动端的 `dbIsVideoFile` 保持同一套 MIME / 扩展名口径。
bool _isChatVideoFile(ChatFile file) {
  final contentType = file.contentType.toLowerCase().trim();
  if (contentType.startsWith('video/')) {
    return true;
  }
  if (contentType.isNotEmpty && contentType != 'application/octet-stream') {
    return false;
  }
  final extension = p.extension(file.name).toLowerCase();
  return const <String>{
    '.mp4',
    '.mov',
    '.m4v',
    '.webm',
    '.mkv',
    '.avi',
    '.3gp',
  }.contains(extension);
}

/// 聊天音频判定：优先信任 MIME，缺失时按常见音频扩展名兜底。
bool _isChatAudioFile(ChatFile file) {
  final contentType = file.contentType.toLowerCase().trim();
  if (contentType.startsWith('audio/')) {
    return true;
  }
  if (contentType.isNotEmpty && contentType != 'application/octet-stream') {
    return false;
  }
  final extension = p.extension(file.name).toLowerCase();
  return const <String>{
    '.mp3',
    '.wav',
    '.m4a',
    '.aac',
    '.flac',
    '.ogg',
    '.opus',
    '.wma',
  }.contains(extension);
}

/// 给临时下载的图片补一个像样的文件名，让查看器能按扩展名解码。
String _chatImageFileName(ChatFile file) {
  final name = _sanitizeChatFileName(file.name, '');
  if (name.isNotEmpty && p.extension(name).isNotEmpty) {
    return name;
  }
  final extension = switch (file.contentType.toLowerCase().trim()) {
    'image/png' => '.png',
    'image/gif' => '.gif',
    'image/webp' => '.webp',
    'image/bmp' => '.bmp',
    'image/heif' || 'image/heic' => '.heic',
    _ => '.jpg',
  };
  return name.isEmpty ? 'image$extension' : '$name$extension';
}

/// 音频临时文件名：没有扩展名时按 MIME 补一个，避免播放器识别失败。
String _chatAudioFileName(ChatFile file) {
  final name = _sanitizeChatFileName(file.name, '');
  if (name.isNotEmpty && p.extension(name).isNotEmpty) {
    return name;
  }
  final extension = switch (file.contentType.toLowerCase().trim()) {
    'audio/mpeg' || 'audio/mp3' => '.mp3',
    'audio/wav' || 'audio/x-wav' => '.wav',
    'audio/mp4' || 'audio/x-m4a' => '.m4a',
    'audio/aac' => '.aac',
    'audio/flac' || 'audio/x-flac' => '.flac',
    'audio/ogg' => '.ogg',
    'audio/opus' => '.opus',
    _ => '.mp3',
  };
  return name.isEmpty ? 'audio$extension' : '$name$extension';
}

/// 视频临时文件名：没有扩展名时按 MIME 补一个，交给系统播放器识别。
String _chatVideoFileName(ChatFile file) {
  final name = _sanitizeChatFileName(file.name, '');
  if (name.isNotEmpty && p.extension(name).isNotEmpty) {
    return name;
  }
  final extension = switch (file.contentType.toLowerCase().trim()) {
    'video/mp4' || 'video/x-m4v' => '.mp4',
    'video/quicktime' => '.mov',
    'video/webm' => '.webm',
    'video/x-matroska' => '.mkv',
    'video/x-msvideo' => '.avi',
    'video/3gpp' => '.3gp',
    _ => '.mp4',
  };
  return name.isEmpty ? 'video$extension' : '$name$extension';
}

/// 图片消息：先展示带终端凭据的缩略图，点一下打开内置大图查看器。
/// 对 `hub://attachment/<id>` 这类非 HTTP 附件，经控制器下载到本地临时文件后
/// 用 `Image.file` 展示。
class _ChatImageContent extends StatefulWidget {
  const _ChatImageContent({
    required this.file,
    required this.imageUrl,
    required this.headers,
    required this.onOpen,
    required this.onDownload,
    this.loadLocalImage,
  });

  final ChatFile file;
  final String imageUrl;
  final Map<String, String> headers;
  final Future<String> Function(ChatFile file)? loadLocalImage;
  final ValueChanged<ChatFile> onOpen;
  final ValueChanged<ChatFile> onDownload;

  @override
  State<_ChatImageContent> createState() => _ChatImageContentState();
}

class _ChatImageContentState extends State<_ChatImageContent> {
  String? _localPath;
  bool _loadingLocal = false;
  bool _localFailed = false;

  @override
  void initState() {
    super.initState();
    _startLoadLocal();
  }

  @override
  void didUpdateWidget(covariant _ChatImageContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl ||
        oldWidget.loadLocalImage != widget.loadLocalImage) {
      _localPath = null;
      _loadingLocal = false;
      _localFailed = false;
      _startLoadLocal();
    }
  }

  void _startLoadLocal() {
    final loader = widget.loadLocalImage;
    if (widget.imageUrl.isNotEmpty || loader == null) {
      return;
    }
    _loadingLocal = true;
    unawaited(_loadLocal(loader));
  }

  Future<void> _loadLocal(Future<String> Function(ChatFile file) loader) async {
    try {
      final path = await loader(widget.file);
      if (!mounted) {
        return;
      }
      setState(() {
        _localPath = path;
        _loadingLocal = false;
        _localFailed = false;
      });
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Chat',
        '加载聊天图片失败：${widget.file.name}',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _loadingLocal = false;
        _localFailed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final file = widget.file;
    final canOpen =
        widget.imageUrl.isNotEmpty ||
        _localPath != null ||
        widget.loadLocalImage != null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Tooltip(
          message: '点击查看大图',
          child: InkWell(
            onTap: canOpen ? () => widget.onOpen(file) : null,
            borderRadius: BorderRadius.circular(AppRadii.md),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadii.md),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minWidth: 120,
                  minHeight: 90,
                  maxWidth: 280,
                  maxHeight: 280,
                ),
                child: _buildPreview(context),
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                file.name.isEmpty ? '图片' : file.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.caption(scheme),
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            Text(formatBytes(file.size), style: AppTextStyles.caption(scheme)),
            IconButton(
              tooltip: '下载',
              visualDensity: VisualDensity.compact,
              onPressed: () => widget.onDownload(file),
              icon: const Icon(Icons.download_rounded, size: 18),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildPreview(BuildContext context) {
    if (widget.imageUrl.isNotEmpty) {
      return Image.network(
        widget.imageUrl,
        headers: widget.headers,
        fit: BoxFit.cover,
        cacheWidth: 560,
        loadingBuilder: (context, child, progress) {
          if (progress == null) {
            return child;
          }
          return _loadingBox();
        },
        errorBuilder: (context, error, stackTrace) =>
            _placeholder(context, failed: true),
      );
    }
    final localPath = _localPath;
    if (localPath != null && localPath.isNotEmpty) {
      return Image.file(
        File(localPath),
        fit: BoxFit.cover,
        cacheWidth: 560,
        errorBuilder: (context, error, stackTrace) =>
            _placeholder(context, failed: true),
      );
    }
    if (_loadingLocal) {
      return _loadingBox();
    }
    return _placeholder(context, failed: _localFailed);
  }

  Widget _loadingBox() {
    return Container(
      width: 160,
      height: 120,
      alignment: Alignment.center,
      child: const AppLoadingIndicator(size: AppLoadingSize.md, strokeWidth: 2),
    );
  }

  Widget _placeholder(BuildContext context, {bool failed = false}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 200,
      height: 140,
      alignment: Alignment.center,
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
      child: Icon(
        failed ? Icons.broken_image_outlined : Icons.image_outlined,
        size: 32,
        color: scheme.outline,
      ),
    );
  }
}

/// 音频后端在 Windows/Linux 由 media_kit 提供，创建播放器前注册一次即可。
bool _chatAudioBackendReady = false;

/// 音频 / 视频消息气泡的固定内容宽度，避免不同文件名把气泡撑得忽大忽小。
const double _chatMediaBubbleWidth = 260;

void _ensureChatAudioBackend() {
  if (_chatAudioBackendReady) {
    return;
  }
  try {
    JustAudioMediaKit.ensureInitialized();
    _chatAudioBackendReady = true;
  } catch (error, stackTrace) {
    AppLogger.instance.error(
      'Chat',
      '初始化聊天音频后端失败',
      error: error,
      stackTrace: stackTrace,
    );
  }
}

String _chatAudioTime(Duration value) {
  final totalSeconds = value.inSeconds;
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

Future<void> _deleteChatTempFile(String? path) async {
  if (path == null || path.isEmpty) {
    return;
  }
  try {
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
  } catch (_) {
    // 临时文件删不掉不影响主流程。
  }
}

/// 音频消息：下载到临时文件后在内嵌播放器里播放，支持播放 / 暂停与进度。
class _ChatAudioContent extends StatefulWidget {
  const _ChatAudioContent({
    required this.file,
    required this.onPrepare,
    required this.onDownload,
  });

  final ChatFile file;
  final Future<String> Function(ChatFile file) onPrepare;
  final ValueChanged<ChatFile> onDownload;

  @override
  State<_ChatAudioContent> createState() => _ChatAudioContentState();
}

class _ChatAudioContentState extends State<_ChatAudioContent> {
  /// 同一时间只让一条聊天音频出声；播放新的会暂停上一条。
  static AudioPlayer? _activePlayer;

  AudioPlayer? _player;
  String? _path;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration?>? _durationSub;
  StreamSubscription<PlayerState>? _stateSub;
  bool _preparing = false;
  bool _playing = false;
  bool _failed = false;
  bool _completed = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  @override
  void initState() {
    super.initState();
    _ensureChatAudioBackend();
  }

  @override
  void dispose() {
    unawaited(_release());
    super.dispose();
  }

  Future<void> _release() async {
    await _positionSub?.cancel();
    await _durationSub?.cancel();
    await _stateSub?.cancel();
    _positionSub = null;
    _durationSub = null;
    _stateSub = null;
    final player = _player;
    _player = null;
    if (identical(_activePlayer, player)) {
      _activePlayer = null;
    }
    if (player != null) {
      await player.dispose();
    }
    final path = _path;
    _path = null;
    await _deleteChatTempFile(path);
  }

  Future<void> _toggle() async {
    if (_preparing) {
      return;
    }
    final player = _player;
    if (player == null) {
      await _loadAndPlay();
      return;
    }
    if (player.playing) {
      await player.pause();
      return;
    }
    if (_completed) {
      await player.seek(Duration.zero);
      _completed = false;
    }
    final active = _activePlayer;
    if (active != null && !identical(active, player)) {
      await active.pause();
    }
    _activePlayer = player;
    await player.play();
  }

  Future<void> _loadAndPlay() async {
    setState(() {
      _preparing = true;
      _failed = false;
    });
    String? path;
    AudioPlayer? created;
    try {
      path = await widget.onPrepare(widget.file);
      if (!mounted) {
        await _deleteChatTempFile(path);
        return;
      }
      _ensureChatAudioBackend();
      created = AudioPlayer();
      await created.setFilePath(path);
      if (!mounted) {
        await created.dispose();
        await _deleteChatTempFile(path);
        return;
      }
      final player = created;
      created = null;
      _path = path;
      _player = player;
      _positionSub = player.positionStream.listen((position) {
        if (mounted) {
          setState(() => _position = position);
        }
      });
      _durationSub = player.durationStream.listen((duration) {
        if (mounted && duration != null) {
          setState(() => _duration = duration);
        }
      });
      _stateSub = player.playerStateStream.listen((state) {
        if (!mounted) {
          return;
        }
        final completed = state.processingState == ProcessingState.completed;
        setState(() {
          _playing = state.playing;
          _completed = completed;
          if (completed && _duration > Duration.zero) {
            _position = _duration;
          }
        });
      });
      final active = _activePlayer;
      if (active != null && !identical(active, player)) {
        await active.pause();
      }
      _activePlayer = player;
      await player.play();
    } catch (error, stackTrace) {
      if (created != null) {
        await created.dispose();
      }
      await _deleteChatTempFile(path);
      AppLogger.instance.error(
        'Chat',
        '播放聊天音频失败：${widget.file.name}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() => _failed = true);
      }
    } finally {
      if (mounted) {
        setState(() => _preparing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final progress = _duration.inMilliseconds <= 0
        ? null
        : (_position.inMilliseconds / _duration.inMilliseconds).clamp(0.0, 1.0);
    return SizedBox(
      width: _chatMediaBubbleWidth,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _buildPlayButton(scheme),
              const AppGap.md(),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.file.name.isEmpty ? '音频' : widget.file.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodyStrong(scheme),
                    ),
                    const AppGap.xxs(),
                    Row(
                      children: [
                        Text(
                          '${_chatAudioTime(_position)} / '
                          '${_chatAudioTime(_duration)}',
                          style: AppTextStyles.caption(scheme),
                        ),
                        const Spacer(),
                        Text(
                          formatBytes(widget.file.size),
                          style: AppTextStyles.caption(scheme),
                        ),
                        IconButton(
                          tooltip: '下载',
                          visualDensity: VisualDensity.compact,
                          onPressed: () => widget.onDownload(widget.file),
                          icon: const Icon(Icons.download_rounded, size: 18),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const AppGap.sm(),
          AppLinearProgress(
            value: _failed ? 0 : progress,
            minHeight: 3,
            backgroundColor: scheme.surfaceContainerHighest,
            color: scheme.primary,
          ),
          if (_failed)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(
                '音频播放失败，点播放重试',
                style: AppTextStyles.caption(scheme)
                    .copyWith(color: scheme.error),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPlayButton(ColorScheme scheme) {
    return Material(
      color: scheme.primary.withValues(alpha: 0.12),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: _preparing ? null : _toggle,
        child: SizedBox.square(
          dimension: 40,
          child: Center(
            child: _preparing
                ? const AppLoadingIndicator(
                    size: AppLoadingSize.md,
                    strokeWidth: 2,
                  )
                : Icon(
                    _failed
                        ? Icons.refresh_rounded
                        : _playing
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    color: scheme.primary,
                    size: 24,
                  ),
          ),
        ),
      ),
    );
  }
}

/// 视频消息：桌面端不内嵌解码，点击下载后交给系统默认播放器。
class _ChatVideoContent extends StatelessWidget {
  const _ChatVideoContent({
    required this.file,
    required this.onOpen,
    required this.onDownload,
  });

  final ChatFile file;
  final ValueChanged<ChatFile> onOpen;
  final ValueChanged<ChatFile> onDownload;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: _chatMediaBubbleWidth,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Tooltip(
            message: '用系统播放器打开',
            child: InkWell(
              onTap: () => onOpen(file),
              borderRadius: BorderRadius.circular(AppRadii.md),
              child: Container(
                height: 140,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(AppRadii.md),
                ),
                child: Icon(
                  Icons.play_circle_fill_rounded,
                  size: 56,
                  color: scheme.primary,
                ),
              ),
            ),
          ),
          const AppGap.xs(),
          Row(
            children: [
              Icon(Icons.movie_outlined, size: 18, color: scheme.primary),
              const AppGap.xs(),
              Expanded(
                child: Text(
                  file.name.isEmpty ? '视频' : file.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.caption(scheme),
                ),
              ),
              Text(
                formatBytes(file.size),
                style: AppTextStyles.caption(scheme),
              ),
              IconButton(
                tooltip: '下载',
                visualDensity: VisualDensity.compact,
                onPressed: () => onDownload(file),
                icon: const Icon(Icons.download_rounded, size: 18),
              ),
            ],
          ),
          Text('点击用系统播放器打开视频', style: AppTextStyles.caption(scheme)),
        ],
      ),
    );
  }
}

class _FileContent extends StatelessWidget {
  const _FileContent({required this.file, required this.onDownload});

  final ChatFile file;
  final ValueChanged<ChatFile> onDownload;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.insert_drive_file_outlined, size: 26, color: scheme.primary),
        const SizedBox(width: AppSpacing.sm),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                file.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                formatBytes(file.size),
                style: AppTextStyles.caption(scheme),
              ),
            ],
          ),
        ),
        const SizedBox(width: AppSpacing.xs),
        IconButton(
          tooltip: '下载',
          onPressed: () => onDownload(file),
          icon: const Icon(Icons.download_rounded, size: 20),
        ),
      ],
    );
  }
}

/// 列表右下角的「N 条新消息」提示。
class _JumpToLatestButton extends StatelessWidget {
  const _JumpToLatestButton({required this.count, required this.onTap});

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(999),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.xs,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.arrow_downward_rounded,
                size: 16,
                color: scheme.primary,
              ),
              const SizedBox(width: 4),
              Text(
                '$count 条新消息',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 回车发送消息的动作。
class _SendMessageIntent extends Intent {
  const _SendMessageIntent();
}

/// 消息列表里的一行：日期分隔条或一条消息。
sealed class _ChatListItem {
  const _ChatListItem();
}

/// 列表顶部的「加载更早消息」条目。
final class _ChatLoadOlderItem extends _ChatListItem {
  const _ChatLoadOlderItem({required this.loading, required this.onTap});

  final bool loading;
  final VoidCallback? onTap;
}

/// 日期分隔条。
final class _ChatDayItem extends _ChatListItem {
  const _ChatDayItem(this.label);

  final String label;
}

/// 一条消息及其分组信息。
final class _ChatMessageItem extends _ChatListItem {
  const _ChatMessageItem(this.message, {required this.showHeader});

  final ChatMessage message;

  /// 是否显示发送者名与时间。
  final bool showHeader;
}

/// 把消息列表拆成「日期分隔条 + 消息」的行序列。
///
/// 跨天时插入一条日期分隔条；同一个人连发的消息合并成一块，
/// 后续条不再重复显示发送者名与时间。
List<_ChatListItem> _buildListItems(List<ChatMessage> messages) {
  final items = <_ChatListItem>[];
  final days = chatDayStarts(messages);
  for (var index = 0; index < messages.length; index++) {
    if (index == 0 || !isSameChatDay(days[index - 1], days[index])) {
      items.add(_ChatDayItem(chatDayLabel(messages[index].createdAt)));
    }
    items.add(
      _ChatMessageItem(
        messages[index],
        showHeader: startsNewChatGroup(messages, index),
      ),
    );
  }
  return items;
}

/// 列表顶部的加载更早消息行：加载中转圈，否则可点击触发翻页。
class _LoadOlderRow extends StatelessWidget {
  const _LoadOlderRow({required this.loading, required this.onTap});

  final bool loading;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Center(
        child: loading
            ? const AppLoadingIndicator(size: AppLoadingSize.md, strokeWidth: 2)
            : TextButton(
                onPressed: onTap,
                child: Text('加载更早的消息', style: AppTextStyles.caption(scheme)),
              ),
      ),
    );
  }
}

/// 日期分隔条。
class _DaySeparator extends StatelessWidget {
  const _DaySeparator({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Center(child: Text(label, style: AppTextStyles.caption(scheme))),
    );
  }
}

String _formatTime(DateTime time) =>
    '${twoDigits(time.hour)}:${twoDigits(time.minute)}';

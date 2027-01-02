import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';
import 'package:flutter/material.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';
import 'package:lgroup_app_kit/widgets/network_channels_panel.dart';
import 'package:flutter/services.dart';

import 'package:lgroup_app_kit/composition/app_scope.dart';
import 'package:lgroup_app_kit/core/app_colors.dart';
import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/app_text_styles.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_app_kit/core/satellite_implementations.dart';
import 'package:lgroup_platform_core/platform_core.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_app_kit/models/terminal_slot.dart';
import 'package:lgroup_app_kit/services/apps/app_catalog_store.dart';
import 'package:lgroup_app_kit/services/apps/app_invocation_service.dart';
import 'package:lgroup_app_kit/services/apps/app_manager_service.dart';
import 'package:lgroup_app_kit/services/capability/device_capability_catalog.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/chat/chat_credentials_store.dart';
import 'package:lgroup_app_kit/services/chat/chat_controller.dart';
import 'package:lgroup_app_kit/services/chat/chat_service.dart';
import 'package:lgroup_app_kit/services/chat/complex_task_readiness.dart';
import 'package:lgroup_app_kit/services/chat/enroll_service.dart';
import 'package:lgroup_app_kit/services/chat/lan_direct_status.dart';
import 'package:lgroup_app_kit/services/chat/pairing_service.dart';
import 'package:lgroup_app_kit/services/chat/ssh_maintenance_key.dart';
import 'package:lgroup_app_kit/services/deskflow/deskflow_lan_service.dart';
import 'package:lgroup_app_kit/services/hub/hub_chat_controller.dart';
import 'package:lgroup_app_kit/services/hub/hub_pairing_controller.dart';
import 'package:lgroup_app_kit/services/hub/hub_relay_defaults.dart';
import 'package:lgroup_app_kit/services/network/network_channel_supervisor.dart';
import 'package:lgroup_app_kit/widgets/enroll_install_panel.dart';
import 'package:lgroup_app_kit/widgets/install_command_panel.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';
import 'package:lgroup_app_kit/widgets/pairing_code_panel.dart';
import 'package:lgroup_app_kit/widgets/satellite_version_bar.dart';
import 'package:lgroup_app_kit/widgets/terminal_extra_dialog.dart';
import 'package:lgroup_app_kit/widgets/terminal_slot_editor_dialog.dart';

import 'terminal_satellite_apps_tab.dart';
import 'hub_install_code_client.dart';
import 'hub_install_pair_command.dart';

import 'capability_docs_page.dart';

/// 名额排序权重：越该被处理的越靠前。
///
/// 在线（能派活）→ 待配对（码还有效）→ 未接入（该生成码了）→ 已绑定但从未
/// 上线（幽灵绑定，该重新配对）→ 离线（等它自己连回来）→ 已停用（只等清理）。
int slotOrderRank(TerminalSlot slot) {
  if (slot.isRevoked) {
    return 5;
  }
  if (slot.isOnline) {
    return 0;
  }
  if (slot.isPairing) {
    return 1;
  }
  if (slot.isUnclaimed) {
    return 2;
  }
  if (slot.isBoundButNeverSeen) {
    return 3;
  }
  return 4;
}

/// 当前账号是否启用了对话引擎；用于终端页与主题页展示同一份就绪口径。
bool _dialogEngineEnabled(BuildContext context) => hasDialogEngineOf(
  AppScope.maybeOf(context)?.appCatalog?.subscribedApps ?? const <ManagedApp>[],
);

enum _ChannelTone { ok, warning, muted }

class _ChannelStatus {
  const _ChannelStatus({
    required this.label,
    required this.tone,
    this.tooltip = '',
  });

  final String label;
  final _ChannelTone tone;
  final String tooltip;
}

/// 一次 Deskflow 被控启停派发的上下文；结果失败时据此回滚对应名额的勾选。
class _DeskflowDispatch {
  const _DeskflowDispatch({
    required this.slotId,
    required this.label,
    required this.botId,
    required this.enabled,
    required this.completer,
  });

  final String slotId;
  final String label;
  final String botId;
  final bool enabled;
  final Completer<String?> completer;
}

/// 云端 WebSocket 主通道状态：直接取服务端下发的名额状态，不从其它来源推导。
_ChannelStatus _cloudChannelStatus(TerminalSlot slot) => switch (slot.status) {
  TerminalSlotStatus.online => const _ChannelStatus(
    label: '云端 在线',
    tone: _ChannelTone.ok,
    tooltip: '云端 WebSocket 主通道在线：派发、审批与任务簿记都走它。',
  ),
  TerminalSlotStatus.offline => const _ChannelStatus(
    label: '云端 离线',
    tone: _ChannelTone.warning,
    tooltip: '云端心跳已断开：设备当前无法接任务，等它自己连回来。',
  ),
  TerminalSlotStatus.pairing => const _ChannelStatus(
    label: '云端 待配对',
    tone: _ChannelTone.muted,
    tooltip: '名额已生成配对码，等待设备接入。',
  ),
  TerminalSlotStatus.unclaimed => const _ChannelStatus(
    label: '云端 未接入',
    tone: _ChannelTone.muted,
    tooltip: '还没有设备认领这个名额。',
  ),
  TerminalSlotStatus.revoked => const _ChannelStatus(
    label: '云端 已停用',
    tone: _ChannelTone.muted,
    tooltip: '名额已停用。',
  ),
};

/// 局域网直连增强通道状态：取协调器的发现 / 建连快照，不参与在线判定。
_ChannelStatus _lanChannelStatus(TerminalSlot slot, LanDirectSnapshot lan) {
  final terminalId = slot.terminalId;
  if (terminalId == null || terminalId.isEmpty) {
    return const _ChannelStatus(
      label: '直连 未接入',
      tone: _ChannelTone.muted,
      tooltip: '设备尚未接入，无法发现局域网直连对端。',
    );
  }
  if (lan.isConnectedTo(terminalId)) {
    return const _ChannelStatus(
      label: '直连 已直连',
      tone: _ChannelTone.ok,
      tooltip: '局域网直连已建立：只加速任务结果回程，派发与审批仍走云端。',
    );
  }
  if (lan.isDiscovered(terminalId)) {
    return const _ChannelStatus(
      label: '直连 已发现',
      tone: _ChannelTone.ok,
      tooltip: '已发现同网段分身，可尝试建立局域网直连（仅加速结果回程）。',
    );
  }
  if (!slot.isOnline) {
    return const _ChannelStatus(
      label: '直连 不可用',
      tone: _ChannelTone.muted,
      tooltip: '云端不在线，无法为直连申请票据。',
    );
  }
  return const _ChannelStatus(
    label: '直连 未发现',
    tone: _ChannelTone.muted,
    tooltip: '未收到同网段分身广播：可能不在同一局域网，或被防火墙 / AP 隔离拦截。',
  );
}

/// SSH 维护通道状态：来自接入登记的回报快照，不代表实时连通性。
_ChannelStatus _sshChannelStatus(TerminalSlot slot) {
  if (slot.sshReady) {
    return const _ChannelStatus(
      label: 'SSH 已开启',
      tone: _ChannelTone.ok,
      tooltip: '安装时已开启 SSH 维护通道（仅内网、仅密钥登录）；状态来自登记回报，不代表实时探活。',
    );
  }
  if (slot.sshUnavailable) {
    return const _ChannelStatus(
      label: 'SSH 未就绪',
      tone: _ChannelTone.warning,
      tooltip: '安装脚本尝试开启 SSH 维护通道未成功；不影响分身执行。',
    );
  }
  if (slot.sshDisabled) {
    return const _ChannelStatus(
      label: 'SSH 未启用',
      tone: _ChannelTone.muted,
      tooltip: '本次接入未启用 SSH 维护通道。',
    );
  }
  return const _ChannelStatus(
    label: 'SSH 未知',
    tone: _ChannelTone.muted,
    tooltip: '没有接入登记的 SSH 维护回报（旧设备或旧服务端）。',
  );
}

class _ChannelStatusPill extends StatelessWidget {
  const _ChannelStatusPill({required this.scheme, required this.status});

  final ColorScheme scheme;
  final _ChannelStatus status;

  Color get _color => switch (status.tone) {
    _ChannelTone.ok => AppColors.success(scheme),
    _ChannelTone.warning => AppColors.warning(scheme),
    _ChannelTone.muted => scheme.onSurfaceVariant,
  };

  @override
  Widget build(BuildContext context) {
    final color = _color;
    return Tooltip(
      message: status.tooltip.isEmpty ? status.label : status.tooltip,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(AppRadii.pill),
          border: Border.all(color: color.withValues(alpha: 0.22)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 5,
              height: 5,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 3),
            Text(
              status.label,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChannelStatusRow extends StatelessWidget {
  const _ChannelStatusRow({required this.scheme, required this.channels});

  final ColorScheme scheme;
  final List<_ChannelStatus> channels;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: <Widget>[
        for (final channel in channels)
          _ChannelStatusPill(scheme: scheme, status: channel),
      ],
    );
  }
}

/// 应用目录 id → 展示名；未订阅时回落到目录定义，仍然找不到就原样显示 id。
String _deviceAppName(BuildContext context, String appId) {
  final store = AppScope.maybeOf(context)?.appCatalog;
  for (final app in store?.subscribedApps ?? const <ManagedApp>[]) {
    if (app.id == appId) {
      return app.name;
    }
  }
  final definition = store?.definitionOf(appId);
  if (definition != null) {
    return definition.name;
  }
  return appId;
}

/// 按平台 id 归组「终端名额」。
///
/// 一个名额就是一台设备实例，**不论它有没有接入**：未接入、待配对、离线、
/// 已停用的都要列出来。以前只收「已认领且未停用」的，导致刚装好还没配对的那台
/// 机器在这一页凭空消失，只剩聊天室弹窗一个入口。
/// 平台 id 不在目录里的老名额归到空串键，由页面单独列成「未指定平台」。
///
/// 归组一律走 [TerminalSlot.groupingPlatform]：空平台的主终端名额归到主终端
/// 平台（见 `groupingPlatformFor`），不会让这台唯一在线的设备掉进「未指定平台」。
/// 其余名额（含目录外的旧分身平台）原样归组，页面再合成临时卡片展示。
Map<String, List<TerminalSlot>> groupInstancesByPlatform(
  Iterable<TerminalSlot> slots,
) {
  final grouped = <String, List<TerminalSlot>>{};
  for (final slot in slots) {
    grouped
        .putIfAbsent(slot.groupingPlatform, () => <TerminalSlot>[])
        .add(slot);
  }
  for (final instances in grouped.values) {
    instances.sort((a, b) {
      final rank = slotOrderRank(a).compareTo(slotOrderRank(b));
      if (rank != 0) {
        return rank;
      }
      return a.deviceName.toLowerCase().compareTo(b.deviceName.toLowerCase());
    });
  }
  return grouped;
}

/// 实例行上的短状态词。
///
/// 平时直接读服务端下发的状态，只有「已绑定但从未上线」是界面补的一层：
/// 它同样是 offline，但下一步动作完全不同（重新配对，而不是等它连回来）。
String slotStateLabel(TerminalSlot slot) {
  if (slot.isBoundButNeverSeen) {
    return '已绑定 · 从未上线';
  }
  return slot.statusLabel;
}

/// 这一行现在唯一该做的事；没有额外说明时返回空串。
///
/// 「已绑定但从未上线」必须和「关机掉线」分开说：前者几乎都是配对时凭据没存
/// 下来，重新配对就好；后者只能等设备自己连回来。
String slotNextStepHint(TerminalSlot slot) {
  if (slot.isRevoked) {
    return '实例已停用，设备连不上；恢复后要重新生成配对码。';
  }
  if (slot.isOnline) {
    return '';
  }
  if (slot.isPairing) {
    return '配对码已生成，在目标机器执行安装命令即可接入。';
  }
  if (slot.isUnclaimed) {
    return '还没有设备接入：点开生成一键安装命令或配对码，在目标机器接入。';
  }
  if (slot.isBoundButNeverSeen) {
    return '服务端已绑定一台终端，但它从没连上过——多半是配对时凭据没存下来。'
        '点「重新配对」解绑并生成新码即可。';
  }
  return '设备当前不在线（关机、休眠或断网都会这样），等它自己连回来即可。';
}

/// 终端（终端平台）：账号名下的主终端平台 / 实例与分身平台 / 实例。
///
/// 这里是终端的唯一入口——准入（名额 / 配对码 / 凭据 / 能力与审批）只在
/// 这一页做，聊天室只负责会话。平台是静态产物目录；实例是账号下的终端席位，
/// 一个实例 = 一个名额。主终端按「槽位」展示：桌面主终端与移动主终端各 1 个
/// 槽位固定占一行（桌面 2/3、移动 1/3），未登录只显示空槽位；分身席位每账号
/// 最多 4 个，去掉平台分组后直接网格展示、一行 4 个。未接入、待配对、离线、
/// 已停用的实例都列在对应槽位里。只有主终端能管理名额，本页因此只出现在主力端侧栏。
class TerminalPlatformsPage extends StatefulWidget {
  const TerminalPlatformsPage({
    super.key,
    required this.dataDirectory,
    this.service,
    this.enrollService,
    this.credentialsLoader,
    this.chatService,
    this.networkSupervisor,
    this.account,
    this.onOpenAccount,
    this.appInvocation,
    this.onOpenComplexTask,
    this.artifactsService,
    this.installCodeClient,
    this.isActive = true,
  });

  /// 数据目录：凭据在它下面的 `chat/credentials.json`。
  final Directory dataDirectory;

  /// 名额接口；测试注入 MockClient 的实例，正式环境按需创建。
  final PairingService? service;

  /// 短链登记接口；测试注入 MockClient 的实例，正式环境按需创建。
  final EnrollService? enrollService;

  /// 凭据读取入口；测试注入固定凭据，正式环境从 [dataDirectory] 读。
  final Future<ChatCredentialsRead> Function()? credentialsLoader;

  /// 首页共享的云端连接：只用来显示本机是否真的连着云端，以及派发任务。
  ///
  /// 为空时（测试 / 未装配）不显示本机连接状态，也不提供派发。
  final ChatController? chatService;

  /// 内置网络通道统一监督器；为空时不显示统一通道卡片（测试 / 未装配）。
  final NetworkChannelSupervisor? networkSupervisor;

  /// 当前账号：用于展示「账号拥有终端实例」与账号入口；测试可为空。
  final AccountController? account;

  /// 打开账号信息弹窗的入口。
  final VoidCallback? onOpenAccount;

  /// 应用受控调用服务；由主壳从依赖容器注入，页面不直接读 AppScope。
  final AppInvocationService? appInvocation;

  /// 点开某个远程应用会话：由主壳切到聊天室并选中该群，复用同一段会话。
  final ValueChanged<String>? onOpenComplexTask;

  /// 产物索引接口；测试注入 MockClient 的实例，正式环境按需创建。
  final ArtifactIndexService? artifactsService;

  /// Hub 模式申请云端安装码的客户端；测试注入 MockClient 的实例。
  final HubInstallCodeClient? installCodeClient;

  /// 是否是当前可见分区；不可见时停止 20 秒在线轮询。
  final bool isActive;

  @override
  State<TerminalPlatformsPage> createState() => _TerminalPlatformsPageState();
}

class _TerminalPlatformsPageState extends State<TerminalPlatformsPage>
    with WidgetsBindingObserver {
  /// 预置实例的展示名：平台 id → 常用叫法。
  static const Map<String, String> _presetLabels = <String, String>{
    'macos': 'Mac mini',
    'linux': '云服务器',
    'windows': 'Windows 分身',
  };

  /// 预置常用实例的平台：产物索引里已发布 agent 产物的平台（上传即注册）；
  /// 索引不可用（空）时回退 Mac mini / 云服务器两个常用预置。
  /// 顺序按桌面口径（macOS → Linux → Windows）。
  List<(String label, String platform)> get _presets {
    final matrix = satelliteMatrixFromArtifacts(_artifacts);
    if (matrix.isEmpty) {
      return _kFallbackPresets;
    }
    return <(String, String)>[
      for (final platform in kSatelliteTerminalPlatforms)
        if (matrix.containsKey(platform.id))
          (_presetLabels[platform.id] ?? platform.label, platform.id),
    ];
  }

  /// 生效实现列表：官方实现按产物索引派生声明（上传即注册），传给席位
  /// 编辑对话框；索引不可用（空）时保持全局常量，回退静态三平台目录。
  List<SatelliteImplementation> get _effectiveImplementations {
    final matrix = satelliteMatrixFromArtifacts(_artifacts);
    if (matrix.isEmpty) {
      return kSatelliteImplementations;
    }
    return <SatelliteImplementation>[
      for (final impl in kSatelliteImplementations)
        if (impl.isBuiltin) impl.withIndexMatrix(matrix) else impl,
    ];
  }

  /// 索引不可用时的预置兑底（与旧行为一致：Mac mini / 云服务器）。
  static const List<(String label, String platform)> _kFallbackPresets =
      <(String, String)>[('Mac mini', 'macos'), ('云服务器', 'linux')];

  PairingService? _service;
  Timer? _refreshTimer;

  /// 主端键鼠共享（Deskflow server）的本地进程；首次勾选分身被控时创建。
  DeskflowLanService? _deskflow;

  /// 分身网格里勾选「被控」的名额 id；与真实共享状态保持一致。
  final Set<String> _deskflowControlled = <String>{};

  /// 正在同步键鼠被控的名额：卡片显示「被控启动中…」并禁用重复点击。
  final Set<String> _deskflowBusySlots = <String>{};

  /// 键鼠被控最近一次失败原因；名额 id → 可读说明，下一次操作时清掉。
  final Map<String, String> _deskflowErrors = <String, String>{};

  /// 在途 Deskflow 派发：clientTaskId → 派发上下文；结果回来后按它认领并回滚。
  final Map<String, _DeskflowDispatch> _deskflowPending =
      <String, _DeskflowDispatch>{};
  void Function()? _removeDeskflowResultListener;

  /// 串行化键鼠共享的启停，避免连续勾选时 server 重建与任务派发交叉。
  Future<void> _deskflowQueue = Future<void>.value();

  /// 上一次派发给分身的主控地址；变化时重下发 client 配置。
  String _deskflowRemoteHost = '';

  bool _deskflowSelectionLoaded = false;

  /// 设备上下线后补拉名额的定时器；见 [_schedulePushRefresh]。
  Timer? _pushRefreshTimer;

  /// 上一帧的分身网格 UI 签名；签名不变时不 setState，避免聊天心跳/轮询
  /// 触发整页反复重建造成网格跳动。
  String _chatUiSignature = '';
  String _accountUiSignature = '';
  String _loadedDataSignature = '';

  /// 上一次看到的「设备在线快照」，用来识别房间推送里的上下线变化。
  ///
  /// 只用于决定「要不要立刻补拉一次名额」，**不参与在线判定**：名额状态仍只认
  /// 服务端下发的 `status`（见 `doc/cloud-presence.md` 的禁止项）。
  String _deviceSignature = '';

  /// 上一次看到的云端连接状态；刚连上时补拉一次，替身横幅才能及时出现。
  bool _chatWasConnected = false;

  List<TerminalSlot> _slots = const <TerminalSlot>[];
  TerminalSlotLimits? _limits;
  ChatCredentials? _credentials;

  /// 各平台当前最新的 agent 产物；只用于展示版本对齐，不影响名额与派发。
  ///
  /// 20 秒轮询频繁，产物索引最多每 5 分钟拉一次；换账号/换终端时缓存键变化会重拉。
  List<SatelliteArtifact> _artifacts = const <SatelliteArtifact>[];
  String _artifactsCacheKey = '';
  DateTime? _artifactsFetchedAt;

  /// 产物索引是否读到过。失败时只提示「无法判断是否落后」，不把设备标成旧版。
  bool _artifactsAvailable = true;
  late final ArtifactIndexService _artifactsService =
      widget.artifactsService ?? ArtifactIndexService();

  /// 当前账号的分身席位配额。旧服务端没有 `limits` 时按 4 台兜底展示，
  /// 但真正的拦截仍以服务端 409 为准。
  TerminalSlotLimits get _quota {
    final used = _slots
        .where((slot) => !slot.isPrimary && !slot.isRevoked)
        .length;
    return _limits ?? TerminalSlotLimits.fallback(used);
  }

  /// 本次会话里生成的配对码，按名额 id 保存。
  ///
  /// 服务端会回读仍在有效期内的码，这里留一份是为了刚生成、列表还没刷回来
  /// 的那几秒也能看到码，而不是闪一下空白。
  final Map<String, PairingCode> _codes = <String, PairingCode>{};

  /// 本次会话生成的短链安装邀请；服务端回读优先（见 [_inviteFor]）。
  final Map<String, EnrollInvite> _invites = <String, EnrollInvite>{};

  /// 主终端实例行的展开状态，按实例 id 保存；分身卡片改用弹窗。
  final Map<String, bool> _expandedPrimary = <String, bool>{};

  /// Hub 配置（`config.json` 的 `hub` 区块）：用于可选 relay/backup 参数透传。
  Map<String, dynamic> _hubConfig = const <String, dynamic>{};

  /// Hub 模式分身安装命令暂存：分身 id → join code / 命令 / 过期时间。
  final Map<String, _HubSatelliteInstallEntry> _hubSatelliteCommands =
      <String, _HubSatelliteInstallEntry>{};

  late final HubInstallCodeClient _installCodeClient =
      widget.installCodeClient ?? HubInstallCodeClient();

  bool _loading = true;
  bool _refreshing = false;
  bool _busy = false;
  bool _wasSignedIn = false;
  bool _credentialUnreadable = false;
  bool _hasCredentials = false;
  String _error = '';

  PairingService get _pairing =>
      widget.service ?? (_service ??= PairingService());

  Future<TerminalSlot?> _createSlotAction({
    required String label,
    required String platform,
    bool chatEnabled = true,
    String approvalMode = 'confirm',
    bool allowWriteAuto = false,
    bool allowMediumAuto = false,
    Map<String, String>? extra,
  }) {
    final account = widget.account;
    if (account != null) {
      return account.createSlot(
        label: label,
        platform: platform,
        chatEnabled: chatEnabled,
        approvalMode: approvalMode,
        allowWriteAuto: allowWriteAuto,
        allowMediumAuto: allowMediumAuto,
        extra: extra,
      );
    }
    return _pairing.createSlot(
      credentials: _credentials!,
      label: label,
      platform: platform,
      chatEnabled: chatEnabled,
      approvalMode: approvalMode,
      allowWriteAuto: allowWriteAuto,
      allowMediumAuto: allowMediumAuto,
      extra: extra,
    );
  }

  Future<void> _updateSlotAction({
    required String slotId,
    required String label,
    required String platform,
    bool? chatEnabled,
    String? approvalMode,
    bool? allowWriteAuto,
    bool? allowMediumAuto,
    Map<String, String>? extra,
    String? room,
  }) {
    final account = widget.account;
    if (account != null) {
      return account.updateSlot(
        slotId: slotId,
        label: label,
        platform: platform,
        chatEnabled: chatEnabled,
        approvalMode: approvalMode,
        allowWriteAuto: allowWriteAuto,
        allowMediumAuto: allowMediumAuto,
        extra: extra,
        room: room,
      );
    }
    return _pairing.updateSlot(
      credentials: _credentials!,
      slotId: slotId,
      label: label,
      platform: platform,
      chatEnabled: chatEnabled,
      approvalMode: approvalMode,
      allowWriteAuto: allowWriteAuto,
      allowMediumAuto: allowMediumAuto,
      extra: extra,
      room: room,
    );
  }

  Future<void> _unbindSlotAction(String slotId, {String? room}) {
    final account = widget.account;
    if (account != null) {
      return account.unbindSlot(slotId, room: room);
    }
    return _pairing.unbindSlot(
      credentials: _credentials!,
      slotId: slotId,
      room: room,
    );
  }

  Future<void> _restoreSlotAction(String slotId, {String? room}) {
    final account = widget.account;
    if (account != null) {
      return account.restoreSlot(slotId, room: room);
    }
    return _pairing.restoreSlot(
      credentials: _credentials!,
      slotId: slotId,
      room: room,
    );
  }

  Future<void> _deleteSlotAction(String slotId, {String? room}) {
    final account = widget.account;
    if (account != null) {
      return account.deleteSlot(slotId, room: room);
    }
    return _pairing.deleteSlot(
      credentials: _credentials!,
      slotId: slotId,
      room: room,
    );
  }

  Future<String> _rotateSlotAction(String slotId, {String? room}) {
    final account = widget.account;
    if (account != null) {
      return account.rotateSlot(slotId, room: room);
    }
    return _pairing.rotateSlot(
      credentials: _credentials!,
      slotId: slotId,
      room: room,
    );
  }

  Future<PairingCode> _createPairingCodeAction(String slotId, {String? room}) {
    final account = widget.account;
    if (account != null) {
      return account.createPairingCode(slotId, room: room);
    }
    return _pairing.createCode(
      credentials: _credentials!,
      slotId: slotId,
      room: room,
    );
  }

  ChatController? get _chat => widget.chatService;

  HubPairingController? get _hubController =>
      widget.chatService is HubPairingController
      ? widget.chatService as HubPairingController
      : null;

  bool get _hubMode => _hubController != null;

  bool get _cloudConnected => _chat?.isConnected ?? false;

  Future<void> _refreshHubState() async {
    final hub = _hubController;
    if (hub == null) {
      return;
    }
    final config = await readHubConfigForDataDirectory(widget.dataDirectory);
    if (mounted && !_sameMap(config, _hubConfig)) {
      setState(() => _hubConfig = config);
    }
    if (!hub.isConnected) {
      await hub.connect();
    }
    await hub.refreshHubPeers();
    if (hub is HubSatelliteController) {
      await hub.refreshHubSatellites(includeRevoked: true);
    }
  }

  static bool _sameMap(Map<String, dynamic> a, Map<String, dynamic> b) {
    if (a.length != b.length) {
      return false;
    }
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key) || b[entry.key] != entry.value) {
        return false;
      }
    }
    return true;
  }

  LanDirectSnapshot get _lanDirect =>
      _chat?.lanDirect ?? LanDirectSnapshot.none;

  @override
  void initState() {
    super.initState();
    widget.chatService?.addListener(_handleChatChanged);
    _attachDeskflowResultListener();
    widget.account?.addListener(_handleAccountChanged);
    _wasSignedIn = widget.account?.signedIn ?? false;
    _chatWasConnected = widget.chatService?.isConnected ?? false;
    _deviceSignature = _currentDeviceSignature();
    _chatUiSignature = _buildChatUiSignature();
    _accountUiSignature = _buildAccountUiSignature();
    WidgetsBinding.instance.addObserver(this);
    if (widget.isActive) {
      if (_hubMode) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) {
            return;
          }
          final hub = _hubController;
          final satelliteController = hub is HubSatelliteController
              ? hub
              : null;
          if (hub != null &&
              (!hub.hubPeersLoaded ||
                  _hubConfig.isEmpty ||
                  (satelliteController != null &&
                      !satelliteController.hubSatellitesLoaded))) {
            unawaited(_refreshHubState());
          }
        });
      } else {
        unawaited(_load());
        _startTimer();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 睡眠唤醒 / 切回前台：主动重探直连并补拉在线状态，不等下一次 20s 轮询。
    if (state == AppLifecycleState.resumed && widget.isActive) {
      if (_hubMode) {
        // Hub 模式在线由主终端 Hub 与 peer Link 决定，不触发云端名额 / LAN 直连探测。
        unawaited(_refreshHubState());
        return;
      }
      unawaited(_refreshNetwork(announce: false));
    }
  }

  @override
  void didUpdateWidget(covariant TerminalPlatformsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.chatService != oldWidget.chatService) {
      oldWidget.chatService?.removeListener(_handleChatChanged);
      widget.chatService?.addListener(_handleChatChanged);
      _attachDeskflowResultListener();
      _deviceSignature = _currentDeviceSignature();
      _chatUiSignature = _buildChatUiSignature();
    }
    if (widget.account != oldWidget.account) {
      oldWidget.account?.removeListener(_handleAccountChanged);
      widget.account?.addListener(_handleAccountChanged);
      _accountUiSignature = _buildAccountUiSignature();
    }
    if (widget.isActive == oldWidget.isActive) {
      return;
    }
    if (widget.isActive) {
      if (_hubMode) {
        unawaited(_refreshHubState());
      } else {
        unawaited(_load(quiet: true));
        _startTimer();
      }
    } else {
      _refreshTimer?.cancel();
      _refreshTimer = null;
      _pushRefreshTimer?.cancel();
      _pushRefreshTimer = null;
    }
  }

  void _handleAccountChanged() {
    if (!mounted) {
      return;
    }
    final signedIn = widget.account?.signedIn ?? false;
    final changed = signedIn != _wasSignedIn;
    _wasSignedIn = signedIn;
    if (_hubMode) {
      if (changed && widget.isActive) {
        unawaited(_refreshHubState());
      }
      return;
    }
    final uiSignature = _buildAccountUiSignature();
    if (uiSignature != _accountUiSignature) {
      _accountUiSignature = uiSignature;
      setState(() {});
    }
    if (changed && widget.isActive) {
      unawaited(_load(quiet: true));
    }
  }

  void _handleChatChanged() {
    if (!mounted || _hubMode) {
      return;
    }
    final signature = _currentDeviceSignature();
    final changed = signature != _deviceSignature;
    _deviceSignature = signature;
    // 连接状态变化也要补拉：替身横幅与「替身」入口都依赖 isServerOwner，
    // 刚连上云端时 owner 才可知，不能干等下一次 20 秒轮询。
    final connected = _chat?.isConnected ?? false;
    final connectionChanged = connected != _chatWasConnected;
    _chatWasConnected = connected;
    // ChatController 每条消息/状态帧都会通知监听者；只有卡片真正依赖的字段
    // 变了才重建，否则分身网格会跟着消息心跳反复刷新、视觉跳动。
    final uiSignature = _buildChatUiSignature();
    if (uiSignature != _chatUiSignature) {
      _chatUiSignature = uiSignature;
      setState(() {});
    }
    if (changed || connectionChanged) {
      _schedulePushRefresh();
    }
    if (connectionChanged && connected) {
      _enqueueDeskflowSync();
      // 云端重连成功通常意味着网络已恢复：同步重建直连多播监听。
      unawaited(_refreshLanDirectOnly());
    }
  }

  /// 主动刷新网络与直连状态：重建局域网多播监听并补拉名额在线状态。
  Future<void> _refreshNetwork({bool announce = true}) async {
    if (_hubMode) {
      await _refreshHubState();
      return;
    }
    await _refreshLanDirectOnly();
    if (!mounted) {
      return;
    }
    await _load(quiet: true);
    if (announce && mounted) {
      context.showAppMessage('已重新探测网络与直连状态。');
    }
  }

  Future<void> _refreshLanDirectOnly() async {
    final supervisor = widget.networkSupervisor;
    if (supervisor != null) {
      // 统一恢复入口：云端先唤醒/按需重连（已连接时不断开），LAN 重建监听。
      await supervisor.handleNetworkChanged();
      return;
    }
    final chat = widget.chatService;
    if (chat is ChatService) {
      await chat.refreshLanDirect();
    }
  }

  /// 房间里各台设备的在线快照：名额 / 终端 + 在线位，排序后拼成可比较的串。
  ///
  /// 只用来判断「是不是发生了上下线」，不当作在线状态展示。
  String _currentDeviceSignature() {
    final devices = widget.account?.data.chatDevices ?? _chat?.devices;
    if (devices == null) {
      return '';
    }
    final parts = <String>[
      for (final device in devices)
        '${device.slotId}|${device.terminalId}|${device.online ? 1 : 0}',
    ]..sort();
    return parts.join(';');
  }

  /// 卡片真正依赖的设备字段签名：在线/应用快照/能力变化才需要重绘。
  String _detailedDeviceSignature() {
    final devices = widget.account?.data.chatDevices ?? _chat?.devices;
    if (devices == null) {
      return '';
    }
    final parts = <String>[
      for (final device in devices)
        '${device.terminalId}|${device.botId}|${device.slotId}|'
            '${device.online ? 1 : 0}|${device.name}|${device.kind.name}|'
            '${device.ready ? 1 : 0}|${device.capabilities.join(',')}|'
            '${device.capabilitySpecs.map((spec) => spec.id).join(',')}|'
            '${device.apps.map((app) => '${app.appId}:${app.installed}').join(',')}|'
            '${device.dialogDefaultEngineEnabled ? 1 : 0}',
    ]..sort();
    return parts.join(';');
  }

  String _buildChatUiSignature() {
    final chat = _chat;
    if (chat == null) {
      return '';
    }
    final discovered = (_lanDirect.discoveredTerminalIds.toList()..sort()).join(
      ',',
    );
    return <String>[
      'c:${chat.isConnected}',
      'ld:${_lanDirect.connectedTerminalId}:$discovered',
      'ctl:${chat.control.holderTerminalId}:${chat.control.holderOnline}:'
          '${chat.control.deviceLabel}',
      'self:${chat.self?.id ?? ''}',
      'owner:${chat.serverOwnerId}',
      'bots:${chat.bots.map((bot) => '${bot.id}:${bot.ownerTerminalId}').join(',')}',
      'dev:${_detailedDeviceSignature()}',
    ].join('|');
  }

  String _buildAccountUiSignature() =>
      '${widget.account?.signedIn ?? false}|${_detailedDeviceSignature()}';

  static String _slotUiSignature(TerminalSlot slot) => <String>[
    slot.id,
    slot.label,
    slot.platform,
    '${slot.isPrimary}',
    slot.terminalId ?? '',
    slot.primaryKind,
    '${slot.online}',
    slot.status.name,
    slot.room,
    slot.displayName,
    '${slot.chatEnabled}',
    slot.approvalMode,
    '${slot.allowWriteAuto}',
    '${slot.allowMediumAuto}',
    slot.botId,
    slot.platformSupport,
    slot.platformReason,
    slot.platformInstallHint,
    slot.hostname,
    slot.ip,
    slot.remoteIp,
    slot.version,
    slot.pairingCode,
    '${slot.sshStatus}|${slot.sshUser}|${slot.sshPort}|${slot.sshFingerprint}|'
        '${slot.sshNote}',
    slot.inviteCode,
    slot.extra.toString(),
    '${slot.revokedAt?.millisecondsSinceEpoch ?? ''}',
  ].join('|');

  static String _buildLoadedDataSignature({
    required List<TerminalSlot> slots,
    required TerminalSlotLimits? limits,
    required ChatCredentials? credentials,
    required List<SatelliteArtifact> artifacts,
    required bool artifactsAvailable,
    required bool hasCredentials,
    required bool credentialUnreadable,
    required String error,
  }) {
    // 故意排除 lastSeenAt 这类每轮心跳都会变的字段：它们只影响详情弹窗，
    // 放进签名会让 20 秒轮询每次都触发整页重建。
    final slotParts = <String>[
      for (final slot in slots) _slotUiSignature(slot),
    ];
    final artifactParts = <String>[
      for (final artifact in artifacts)
        '${artifact.platform}|${artifact.arch}|${artifact.kind}|'
            '${artifact.sha}|${artifact.sha256}|${artifact.builtAt}',
    ];
    return <String>[
      slotParts.join(';'),
      limits == null ? '' : jsonEncode(limits.toJson()),
      credentials == null
          ? ''
          : '${credentials.normalizedServerUrl}|${credentials.terminalId}|'
                '${credentials.room}|${credentials.userId}',
      artifactParts.join(';'),
      '$artifactsAvailable|$hasCredentials|$credentialUnreadable|$error',
    ].join('|');
  }

  /// 设备上下线后立刻补拉一次名额，不必干等下一次 20 秒轮询。
  ///
  /// 为什么不在收到推送时马上拉：服务端把设备助手 `online = 1` 写进房间库之后
  /// 才广播 `device_status`，而 `terminals.online` / `last_seen_at`（名额状态的唯一
  /// 依据）是紧跟着写的 D1。广播比这两次写更早到达客户端，立刻拉会读到旧状态，
  /// 所以留 1 秒余量。上一次拉取还没回来时再等一轮，避免被 `_refreshing` 直接吞掉。
  void _schedulePushRefresh() {
    _pushRefreshTimer?.cancel();
    if (!widget.isActive) {
      return;
    }
    _pushRefreshTimer = Timer(const Duration(seconds: 1), () {
      if (!mounted || !widget.isActive) {
        return;
      }
      if (_refreshing) {
        _schedulePushRefresh();
        return;
      }
      unawaited(_load(quiet: true));
    });
  }

  void _startTimer() {
    _refreshTimer?.cancel();
    // 服务端按 90 秒窗口判在线，20 秒轮询一次即可让「刚连上 / 刚掉线」
    // 在卡片上及时反映出来；切到其它分区时停止轮询。
    // 这是兜底：房间推送（device_status）会先触发一次即时补拉，见 _schedulePushRefresh。
    _refreshTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted && widget.isActive) {
        unawaited(_load(quiet: true));
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _refreshTimer?.cancel();
    _pushRefreshTimer?.cancel();
    _removeDeskflowResultListener?.call();
    _removeDeskflowResultListener = null;
    for (final pending in _deskflowPending.values) {
      if (!pending.completer.isCompleted) {
        pending.completer.complete('页面已关闭');
      }
    }
    _deskflowPending.clear();
    widget.chatService?.removeListener(_handleChatChanged);
    widget.account?.removeListener(_handleAccountChanged);
    _service?.close();
    _artifactsService.close();
    final deskflow = _deskflow;
    if (deskflow != null && deskflow.isServerRunning) {
      unawaited(_stopDeskflow(deskflow));
    }
    super.dispose();
  }

  /// 读取本机凭据与云端名额。
  ///
  /// [quiet] 用于轮询：不显示加载态、失败不覆盖已经显示的实例，避免每 20 秒
  /// 闪一下。凭据读不出来时只提示原因，不引导重新配对（那会把已配对设备弄丢）。
  Future<void> _load({bool quiet = false}) async {
    if (_refreshing) {
      return;
    }
    if (!_deskflowSelectionLoaded) {
      _loadDeskflowSelection();
    }
    _refreshing = true;
    if (!quiet) {
      setState(() {
        _loading = true;
        _error = '';
      });
    }
    final account = widget.account;
    if (account != null) {
      try {
        if (!account.signedIn) {
          if (!mounted) {
            return;
          }
          setState(() {
            _loading = false;
            _slots = const <TerminalSlot>[];
            _limits = null;
            _credentials = null;
            _artifacts = const <SatelliteArtifact>[];
            _artifactsAvailable = true;
            _codes.clear();
            _invites.clear();
            _hasCredentials = false;
            _credentialUnreadable = false;
            _error = '';
          });
          return;
        }
        final store = account.data;
        await store.loadSlots(refresh: true, force: true);
        await store.loadArtifacts(refresh: true, force: true);
        if (!mounted) {
          return;
        }
        final slots = store.slots;
        final credentials = account.terminal;
        final nextSignature = _buildLoadedDataSignature(
          slots: slots,
          limits: store.slotsLimits,
          credentials: credentials,
          artifacts: store.artifacts,
          artifactsAvailable: store.artifactsAvailable,
          hasCredentials: credentials != null,
          credentialUnreadable: false,
          error: slots.isEmpty ? store.slotsError : '',
        );
        if (quiet && !_loading && nextSignature == _loadedDataSignature) {
          _enqueueDeskflowSync();
          return;
        }
        _loadedDataSignature = nextSignature;
        setState(() {
          _slots = slots;
          _limits = store.slotsLimits;
          _credentials = credentials;
          _artifacts = store.artifacts;
          _artifactsAvailable = store.artifactsAvailable;
          _loading = false;
          _hasCredentials = credentials != null;
          _credentialUnreadable = false;
          _error = slots.isEmpty ? store.slotsError : '';
          _pruneCodes(slots);
          _pruneInvites(slots);
          final ids = <String>{for (final slot in slots) slot.id};
          _expandedPrimary.removeWhere((slotId, _) => !ids.contains(slotId));
        });
        _enqueueDeskflowSync();
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'TerminalPlatform',
          '读取终端实例失败',
          error: error,
          stackTrace: stackTrace,
        );
        if (mounted) {
          setState(() {
            _loading = false;
            if (!quiet) {
              _error = '$error';
            }
          });
        }
      } finally {
        _refreshing = false;
      }
      return;
    }
    try {
      final read = await (widget.credentialsLoader ?? _readCredentials)();
      final credentials = read.credentials;
      if (credentials == null) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loading = false;
          _slots = const <TerminalSlot>[];
          _limits = null;
          _credentials = null;
          _artifacts = const <SatelliteArtifact>[];
          _artifactsCacheKey = '';
          _artifactsFetchedAt = null;
          _artifactsAvailable = true;
          _codes.clear();
          _invites.clear();
          _hasCredentials = false;
          _credentialUnreadable = read.fileExists;
          if (!quiet) {
            _error = '';
          }
        });
        return;
      }
      final page = await _pairing.readSlotsPage(
        credentials: credentials,
        room: credentials.room,
      );
      final slots = page.slots;
      final artifacts = await _loadArtifacts(credentials);
      if (!mounted) {
        return;
      }
      final nextSignature = _buildLoadedDataSignature(
        slots: slots,
        limits: page.limits,
        credentials: credentials,
        artifacts: artifacts,
        artifactsAvailable: _artifactsAvailable,
        hasCredentials: true,
        credentialUnreadable: false,
        error: '',
      );
      if (quiet && !_loading && nextSignature == _loadedDataSignature) {
        _enqueueDeskflowSync();
        return;
      }
      _loadedDataSignature = nextSignature;
      setState(() {
        _slots = slots;
        _limits = page.limits;
        _credentials = credentials;
        _artifacts = artifacts;
        _loading = false;
        _hasCredentials = true;
        _credentialUnreadable = false;
        _error = '';
        _pruneCodes(slots);
        _pruneInvites(slots);
        final ids = <String>{for (final slot in slots) slot.id};
        _expandedPrimary.removeWhere((slotId, _) => !ids.contains(slotId));
      });
      // 名额/在线/应用快照变化后，把勾选状态与本机 server、分身 client 对齐。
      _enqueueDeskflowSync();
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'TerminalPlatform',
        '读取终端实例失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        if (!quiet) {
          _error = '$error';
        }
      });
    } finally {
      _refreshing = false;
    }
  }

  Future<ChatCredentialsRead> _readCredentials() {
    return ChatCredentialsStore(widget.dataDirectory).readWithSource();
  }

  /// 拉取产物索引：5 分钟缓存、按凭据隔离；失败时保留上一次结果，不打断名额列表。
  Future<List<SatelliteArtifact>> _loadArtifacts(
    ChatCredentials credentials,
  ) async {
    final key = '${credentials.normalizedServerUrl}|${credentials.terminalId}';
    final fetchedAt = _artifactsFetchedAt;
    final fresh =
        key == _artifactsCacheKey &&
        fetchedAt != null &&
        DateTime.now().difference(fetchedAt) < const Duration(minutes: 5);
    if (fresh) {
      return _artifacts;
    }
    try {
      final latest = await _artifactsService.fetchLatest(
        credentials: credentials,
      );
      _artifactsCacheKey = key;
      _artifactsFetchedAt = DateTime.now();
      _artifactsAvailable = true;
      return latest;
    } on Object catch (error) {
      // 产物索引是可选数据：读不到就不显示版本对齐，不打断名额列表，也不刷告警。
      AppLogger.instance.debug('TerminalPlatform', '读取产物索引失败：$error');
      _artifactsAvailable = false;
      return _artifacts;
    }
  }

  /// 现在是不是本机持权。
  bool get _selfHoldsControl => _chat?.holdsControl ?? false;

  /// 本机是不是已登记的主终端（只有主终端有资格接管控制权）。
  bool get _selfIsPrimary {
    final chat = _chat;
    final selfId = chat?.self?.id ?? _credentials?.terminalId ?? '';
    if (chat == null || selfId.isEmpty) {
      return false;
    }
    for (final device in chat.devices) {
      if (device.terminalId == selfId) {
        return device.kind == ChatDeviceKind.primary;
      }
    }
    return false;
  }

  /// 持权主终端的展示名；找不到设备档案时退回服务端给的标签。
  String get _controlHolderLabel {
    final control = _chat?.control;
    if (control == null || !control.hasHolder) {
      return '';
    }
    for (final device in _chat!.devices) {
      if (device.terminalId == control.holderTerminalId) {
        return device.name;
      }
    }
    return control.deviceLabel.isEmpty ? '另一台主终端' : control.deviceLabel;
  }

  /// 丢掉已经不该显示的码：名额被认领、停用、删除，或换成了一条新码。
  void _pruneCodes(List<TerminalSlot> slots) {
    final byId = <String, TerminalSlot>{
      for (final slot in slots) slot.id: slot,
    };
    _codes.removeWhere((slotId, code) {
      final slot = byId[slotId];
      if (slot == null || slot.claimed || slot.isRevoked) {
        return true;
      }
      if (slot.pairingCode.isNotEmpty && slot.pairingCode != code.code) {
        return true;
      }
      return slot.isPairing && slot.codeRemaining == Duration.zero;
    });
  }

  /// 丢掉已经不该显示的短链邀请：名额被认领、停用、删除，或换成了一条新短链。
  void _pruneInvites(List<TerminalSlot> slots) {
    final byId = <String, TerminalSlot>{
      for (final slot in slots) slot.id: slot,
    };
    _invites.removeWhere((slotId, invite) {
      final slot = byId[slotId];
      if (slot == null || slot.claimed || slot.isRevoked) {
        return true;
      }
      if (slot.hasLiveInvite && slot.inviteCode != invite.code) {
        return true;
      }
      return invite.remaining == Duration.zero;
    });
  }

  /// 这一行现在应该显示的短链安装邀请：服务端回读优先，其次本次会话生成的。
  EnrollInvite? _inviteFor(TerminalSlot slot) {
    if (slot.hasLiveInvite) {
      final serverUrl = normalizeChatServerUrl(_credentials?.serverUrl ?? '');
      return EnrollInvite(
        code: slot.inviteCode,
        url: '$serverUrl/j/${slot.inviteCode}',
        expiresAt: slot.inviteExpiresAt!,
        autoApprove: true,
        sshEnabled: true,
        slotId: slot.id,
      );
    }
    final local = _invites[slot.id];
    if (local != null && local.remaining > Duration.zero) {
      return local;
    }
    return null;
  }

  /// 这些平台用短链安装替换长安装命令；Windows 仍走原 PowerShell 安装命令。
  bool _usesShortLinkInstall(TerminalSlot slot) =>
      slot.platform == 'macos' || slot.platform == 'linux';

  /// 这一行现在应该显示的码：服务端回读优先，其次本次会话生成的。
  PairingCode? _codeFor(TerminalSlot slot) {
    if (slot.hasLiveCode) {
      return PairingCode(
        code: slot.pairingCode,
        room: slot.room,
        slotId: slot.id,
        expiresAt: slot.codeExpiresAt!,
      );
    }
    final local = _codes[slot.id];
    if (local != null && local.remaining > Duration.zero) {
      return local;
    }
    return null;
  }

  bool _isPrimaryExpanded(TerminalSlot slot) =>
      _expandedPrimary[slot.id] ?? _codeFor(slot) != null;

  void _togglePrimaryExpanded(TerminalSlot slot) {
    setState(() => _expandedPrimary[slot.id] = !_isPrimaryExpanded(slot));
  }

  TerminalSlot? _slotById(String id) {
    for (final slot in _slots) {
      if (slot.id == id) {
        return slot;
      }
    }
    return null;
  }

  /// 这台实例是否落后于本平台最新产物（版本对齐只看设备上报的提交号）。
  ///
  /// 席位不存 SHA，也不存版本：SHA 属于实现产物，随构建变；这里只把设备
  /// 上报的版本和服务器最新产物做一次比对。
  bool _versionOutdated(TerminalSlot slot) {
    if (slot.isPrimary || slot.isRevoked) {
      return false;
    }
    if ((slot.terminalId ?? '').isEmpty) {
      return false;
    }
    return resolvePlatformDrift(
          label: slot.deviceName,
          platform: slot.platform,
          versionLabel: slot.version,
          artifacts: _artifacts,
        ).state ==
        SatelliteVersionState.mismatch;
  }

  ChatDeviceStatus? _deviceFor(TerminalSlot slot) {
    // 优先读统一数据源里的聊天快照；没有账号控制器（测试/独立宿主）时退回连接。
    final devices = widget.account?.data.chatDevices ?? _chat?.devices;
    if (devices == null) {
      return null;
    }
    for (final device in devices) {
      if (slot.id.isNotEmpty && device.slotId == slot.id) {
        return device;
      }
    }
    final terminalId = slot.terminalId;
    if (terminalId == null || terminalId.isEmpty) {
      return null;
    }
    for (final device in devices) {
      if (device.terminalId == terminalId) {
        return device;
      }
    }
    return null;
  }

  /// 这台实例作为执行终端的远程应用会话，最近活动的在前。
  ///
  /// 远程应用会话本来就绑定唯一执行分身（`topic.participants` 只有一台），
  /// 所以直接按执行终端 id 归到实例下面，点开就是复用原会话。
  List<_ComplexTaskEntry> _complexTasksFor(TerminalSlot slot) {
    final chat = _chat;
    final terminalId = slot.terminalId;
    if (chat == null || terminalId == null || terminalId.isEmpty) {
      return const <_ComplexTaskEntry>[];
    }
    final topics =
        chat.topics
            .where(
              (topic) =>
                  topic.isComplex && topic.executorTerminalId == terminalId,
            )
            .toList()
          ..sort((a, b) => b.lastActiveAt.compareTo(a.lastActiveAt));
    return <_ComplexTaskEntry>[
      for (final topic in topics)
        _ComplexTaskEntry(
          id: topic.id,
          name: topic.name,
          subtitle: <String>[
            if (topic.appId.isNotEmpty) _deviceAppName(context, topic.appId),
            if (topic.projectId.isNotEmpty) _projectName(chat, topic.projectId),
            formatDateTime(topic.lastActive),
          ].where((part) => part.isNotEmpty).join(' · '),
        ),
    ];
  }

  String _projectName(ChatController chat, String projectId) {
    for (final project in chat.projects) {
      if (project.id == projectId) {
        return project.name;
      }
    }
    return '';
  }

  // ---------------------------------------------------------------- 名额维护

  Future<void> _createSlot({String platform = ''}) async {
    final credentials = _credentials;
    if (credentials == null || _busy) {
      return;
    }
    if (_quota.isFull) {
      context.showAppMessage(
        '分身实例已满：每个账号最多 ${_quota.satellites} 个分身实例。'
        '先在实例菜单里删除一个旧实例，再新增。',
      );
      return;
    }
    final values = await showDialog<TerminalSlotFormResult>(
      context: context,
      builder: (dialogContext) => TerminalSlotEditorDialog(
        initialPlatform: platform,
        implementations: _effectiveImplementations,
      ),
    );
    if (values == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    TerminalSlot? created;
    try {
      created = await _createSlotAction(
        label: values.label,
        platform: values.platform,
        chatEnabled: values.chatEnabled,
        approvalMode: values.approvalMode,
        allowWriteAuto: values.allowWriteAuto,
        allowMediumAuto: values.allowMediumAuto,
        extra: satelliteSlotExtra(
          const <String, String>{},
          implId: values.implId,
          arch: values.arch,
        ),
      );
      if (!mounted) {
        return;
      }
      context.showAppMessage('已新增分身实例「${values.label}」。');
      await _load(quiet: true);
    } catch (error) {
      if (mounted) {
        context.showAppError('新增实例失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
    if (!mounted || created == null) {
      return;
    }
    final fresh = _slotById(created.id) ?? created;
    await _generateInstall(fresh);
    if (!mounted) {
      return;
    }
    await _showSlotActions(_slotById(fresh.id) ?? fresh);
  }

  HubPairResolution _resolveHubPairing(
    HubPairingController hub, {
    String relayUrlDefault = '',
    String relayTokenDefault = '',
  }) {
    final hubChat = hub is HubChatController ? hub : null;
    final credentials = _credentials;
    final fallbackRelayUrl = relayUrlDefault.trim().isNotEmpty
        ? relayUrlDefault.trim()
        : (credentials == null
              ? ''
              : hubRelayUrlForServerUrl(credentials.serverUrl) ?? '');
    final fallbackRelayToken = relayTokenDefault.trim().isNotEmpty
        ? relayTokenDefault.trim()
        : (credentials?.token.trim() ?? '');
    return resolveHubPairOptions(
      connected: hub.isConnected,
      hubId: hub.hubId,
      hubKey: hub.hubPublicKey,
      hubKeyId: hub.hubKeyId,
      hubStatus: hubChat?.hubStatus,
      hubConfig: _hubConfig,
      defaultRelayUrl: fallbackRelayUrl,
      defaultRelayToken: fallbackRelayToken,
    );
  }

  /// Hub 模式下「添加分身」：先本地建分身拿到一次性 join code，再申请云端
  /// 安装码并生成一键安装命令（未登录/无终端凭据时仅创建分身并提示登录）。
  Future<void> _addHubSatellite() async {
    final hub = _hubController;
    final satellites = hub is HubSatelliteController ? hub : null;
    if (satellites == null || _busy) {
      return;
    }
    final values = await showDialog<_HubSatelliteFormResult>(
      context: context,
      builder: (dialogContext) => const _HubSatelliteDialog(),
    );
    if (values == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    Map<String, dynamic>? created;
    try {
      final result = await satellites.createHubSatellite(
        label: values.label,
        platform: values.platform,
        arch: values.arch,
        approvalMode: values.approvalMode,
      );
      if (!mounted) {
        return;
      }
      if (result == null) {
        context.showAppError(
          satellites.hubSatelliteActionError ?? '新增分身失败，请稍后重试。',
        );
        return;
      }
      final rawSatellite = result['satellite'];
      if (rawSatellite is! Map) {
        context.showAppError('主终端没有返回分身记录。');
        return;
      }
      created = Map<String, dynamic>.from(rawSatellite);
      context.showAppMessage('已添加分身「${values.label}」。');
    } catch (error) {
      if (mounted) {
        context.showAppError('新增分身失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
    if (!mounted || created == null) {
      return;
    }
    final rawJoinCode = created['joinCode'];
    final joinCode = rawJoinCode is String ? rawJoinCode.trim() : '';
    final joinExpiresAt = _asMillis(created['joinExpiresAt']);
    await _generateHubSatelliteCommand(
      created,
      joinCode: joinCode.isEmpty ? null : joinCode,
      joinExpiresAt: joinExpiresAt,
    );
  }

  /// 为分身生成 / 换一条安装命令：Hub 未就绪时沿用 guidance，不生成无效命令；
  /// 缺少账号/终端凭据时只提示先登录（分身与 join code 仍已本地创建）。
  Future<void> _generateHubSatelliteCommand(
    Map<String, dynamic> satellite, {
    String? joinCode,
    int? joinExpiresAt,
    bool forceRotate = false,
  }) async {
    final hub = _hubController;
    final satellites = hub is HubSatelliteController ? hub : null;
    if (hub == null || satellites == null || _busy) {
      return;
    }
    final id = '${satellite['id'] ?? ''}'.trim();
    if (id.isEmpty) {
      return;
    }
    final resolution = _resolveHubPairing(hub);
    if (!resolution.isReady) {
      context.showAppMessage(resolution.guidance);
      return;
    }
    final account = widget.account;
    final terminal = account?.terminal;
    if (account == null || !account.signedIn) {
      context.showAppMessage('已创建分身，但生成安装命令需要先用左下角账号按钮登录账号并等待本机终端凭据就绪。');
      return;
    }
    if (terminal == null ||
        terminal.terminalId.trim().isEmpty ||
        terminal.token.trim().isEmpty) {
      context.showAppMessage('本机终端凭据未就绪：请稍候重试或重新登录账号后再生成安装命令。');
      return;
    }
    final serverUrl = normalizeChatServerUrl(
      account.serverUrl.isNotEmpty ? account.serverUrl : terminal.serverUrl,
    );
    if (serverUrl.isEmpty) {
      context.showAppError('缺少服务器地址，请重新登录后再生成。');
      return;
    }
    setState(() => _busy = true);
    try {
      var resolvedJoinCode = (joinCode ?? '').trim();
      var resolvedJoinExpiresAt = joinExpiresAt;
      if (forceRotate || resolvedJoinCode.isEmpty) {
        final rotated = await satellites.rotateHubSatelliteJoinCode(id);
        if (!mounted) {
          return;
        }
        if (rotated == null) {
          context.showAppError(
            satellites.hubSatelliteActionError ?? '轮换配对码失败，请稍后重试。',
          );
          return;
        }
        final rawJoin = rotated['joinCode'];
        resolvedJoinCode = rawJoin is String ? rawJoin.trim() : '';
        resolvedJoinExpiresAt =
            _asMillis(rotated['joinExpiresAt']) ?? resolvedJoinExpiresAt;
        if (resolvedJoinCode.isEmpty) {
          context.showAppError('主终端没有返回新的配对码。');
          return;
        }
      }
      // 已登录时用主终端终端凭据补齐 relay 地址/令牌，Hub 分身才能跨网 join。
      final effectiveResolution = _resolveHubPairing(
        hub,
        relayUrlDefault: hubRelayUrlForServerUrl(serverUrl) ?? '',
        relayTokenDefault: terminal.token,
      );
      if (!effectiveResolution.isReady) {
        context.showAppMessage(effectiveResolution.guidance);
        return;
      }
      final options = effectiveResolution.options!;
      final platform = '${satellite['platform'] ?? ''}'.trim();
      final arch = '${satellite['arch'] ?? ''}'.trim();
      final String command;
      var installPageUrl = '';
      late final DateTime expiresAt;
      if (platform == 'macos' || platform == 'linux') {
        // macOS / Linux：服务端保存安装码与 Hub 参数，只下发 6 位短链。
        final link = await _installCodeClient.createHubInstallLink(
          serverUrl: serverUrl,
          terminalId: terminal.terminalId,
          token: terminal.token,
          platform: platform,
          arch: arch,
          hubId: options.hubId,
          hubKey: options.hubKey,
          hubKeyId: options.hubKeyId,
          hubJoinCode: resolvedJoinCode,
          relayUrl: options.relayUrl,
          relayToken: options.relayToken,
          backupEnabled: options.backupEnabled,
          backupUrl: options.backupUrl,
          backupToken: options.backupToken,
          backupInterval: options.backupInterval,
          blobStageUrl: options.blobStageUrl,
          blobStageToken: options.blobStageToken,
          blobStageThreshold: options.blobStageThreshold,
        );
        if (!mounted) {
          return;
        }
        command = buildJoinCommand(serverUrl: serverUrl, code: link.code);
        installPageUrl = link.installPageUrl.isNotEmpty
            ? link.installPageUrl
            : '$serverUrl/i/${link.code}';
        final joinExpiry = resolvedJoinExpiresAt == null
            ? link.expiresAt
            : DateTime.fromMillisecondsSinceEpoch(resolvedJoinExpiresAt);
        expiresAt = joinExpiry.isBefore(link.expiresAt)
            ? joinExpiry
            : link.expiresAt;
      } else {
        final installCode = await _installCodeClient.createInstallCode(
          serverUrl: serverUrl,
          terminalId: terminal.terminalId,
          token: terminal.token,
        );
        if (!mounted) {
          return;
        }
        command = buildHubSatelliteInstallCommand(
          serverUrl: serverUrl,
          installCode: installCode.code,
          platform: platform,
          arch: arch,
          hubId: options.hubId,
          hubKey: options.hubKey,
          hubKeyId: options.hubKeyId,
          hubJoinCode: resolvedJoinCode,
          relayUrl: options.relayUrl,
          relayToken: options.relayToken,
          backupEnabled: options.backupEnabled,
          backupUrl: options.backupUrl,
          backupToken: options.backupToken,
          backupInterval: options.backupInterval,
          blobStageUrl: options.blobStageUrl,
          blobStageToken: options.blobStageToken,
          blobStageThreshold: options.blobStageThreshold,
        );
        final joinExpiry = resolvedJoinExpiresAt == null
            ? installCode.expiresAt
            : DateTime.fromMillisecondsSinceEpoch(resolvedJoinExpiresAt);
        expiresAt = joinExpiry.isBefore(installCode.expiresAt)
            ? joinExpiry
            : installCode.expiresAt;
      }
      if (command.isEmpty) {
        context.showAppError('该平台暂不支持一键安装命令，请手动配对。');
        return;
      }
      setState(() {
        _hubSatelliteCommands[id] = _HubSatelliteInstallEntry(
          joinCode: resolvedJoinCode,
          command: command,
          expiresAt: expiresAt,
          installPageUrl: installPageUrl,
        );
      });
      await Clipboard.setData(ClipboardData(text: command));
      if (!mounted) {
        return;
      }
      context.showAppMessage('安装命令已生成并复制，在目标设备终端执行即可。');
      await satellites.refreshHubSatellites(includeRevoked: true);
    } on HubInstallCodeException catch (error) {
      AppLogger.instance.warn(
        'TerminalPlatform',
        '生成 Hub 分身安装命令失败：${error.message}',
      );
      if (mounted) {
        context.showAppError('生成安装命令失败：${error.message}');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'TerminalPlatform',
        '生成 Hub 分身安装命令异常',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('生成安装命令失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  static int? _asMillis(Object? raw) {
    if (raw is num) {
      return raw.toInt();
    }
    if (raw is String) {
      final parsed = int.tryParse(raw.trim());
      if (parsed != null) {
        return parsed;
      }
      final date = DateTime.tryParse(raw.trim());
      if (date != null) {
        return date.millisecondsSinceEpoch;
      }
    }
    return null;
  }

  Future<void> _revokeHubSatellite(String id) async {
    final hub = _hubController;
    final satellites = hub is HubSatelliteController ? hub : null;
    if (satellites == null || _busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final ok = await satellites.revokeHubSatellite(id);
      if (!mounted) {
        return;
      }
      if (!ok) {
        context.showAppError(satellites.hubSatelliteActionError ?? '撤销分身信任失败。');
        return;
      }
      context.showAppMessage('已撤销该分身的信任。');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _restoreHubSatellite(String id) async {
    final hub = _hubController;
    final satellites = hub is HubSatelliteController ? hub : null;
    if (satellites == null || _busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final ok = await satellites.restoreHubSatellite(id);
      if (!mounted) {
        return;
      }
      if (!ok) {
        context.showAppError(satellites.hubSatelliteActionError ?? '恢复分身信任失败。');
        return;
      }
      context.showAppMessage('已恢复该分身的信任。');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _removeHubSatellite(String id, String label) async {
    final hub = _hubController;
    final satellites = hub is HubSatelliteController ? hub : null;
    if (satellites == null || _busy) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '移除分身',
      message: '移除「$label」会同时删除设备名册与信任记录，设备将无法再连接主终端。',
      actionLabel: '移除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final ok = await satellites.removeHubSatellite(id);
      if (!mounted) {
        return;
      }
      if (!ok) {
        context.showAppError(satellites.hubSatelliteActionError ?? '移除分身失败。');
        return;
      }
      setState(() => _hubSatelliteCommands.remove(id));
      context.showAppMessage('已移除分身「$label」。');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// 一键补齐产物索引里已发布 agent 产物的平台各一个常用实例（只补缺的）。
  Future<void> _preset() async {
    final credentials = _credentials;
    if (credentials == null || _busy) {
      return;
    }
    final existing = _slots.map((slot) => slot.label).toSet();
    final missing = _presets
        .where((preset) => !existing.contains(preset.$1))
        .toList();
    if (missing.isEmpty) {
      context.showAppMessage('常用分身实例已齐全。');
      return;
    }
    final remaining = _quota.remaining;
    if (remaining <= 0) {
      context.showAppMessage(
        '分身实例已满：每个账号最多 ${_quota.satellites} 个分身实例。'
        '先在实例菜单里删除一个旧实例，再预置。',
      );
      return;
    }
    final targets = missing.take(remaining).toList(growable: false);
    setState(() => _busy = true);
    try {
      for (final preset in targets) {
        await _createSlotAction(label: preset.$1, platform: preset.$2);
      }
      if (!mounted) {
        return;
      }
      final skipped = missing.length - targets.length;
      context.showAppMessage(
        skipped > 0
            ? '已预置 ${targets.length} 个常用分身实例；还剩 $skipped 个未建，席位已满。'
            : '已预置 ${targets.length} 个常用分身实例。',
      );
      await _load(quiet: true);
    } catch (error) {
      if (mounted) {
        context.showAppError('预置实例失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _editSlot(TerminalSlot slot) async {
    final credentials = _credentials;
    if (credentials == null || _busy) {
      return;
    }
    final values = await showDialog<TerminalSlotFormResult>(
      context: context,
      builder: (dialogContext) => TerminalSlotEditorDialog(
        initial: slot,
        nameOnly: slot.isPrimary,
        implementations: _effectiveImplementations,
      ),
    );
    if (values == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await _updateSlotAction(
        slotId: slot.id,
        label: values.label,
        platform: values.platform,
        chatEnabled: values.chatEnabled,
        approvalMode: values.approvalMode,
        allowWriteAuto: values.allowWriteAuto,
        allowMediumAuto: values.allowMediumAuto,
        extra: slot.isPrimary
            ? null
            : satelliteSlotExtra(
                slot.extra,
                implId: values.implId,
                arch: values.arch,
              ),
      );
      if (!mounted) {
        return;
      }
      context.showAppMessage('已更新实例「${values.label}」。');
      await _load(quiet: true);
    } catch (error) {
      if (mounted) {
        context.showAppError('更新实例失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// 把一键安装命令（平台不支持时退回配对串）放进剪贴板。
  Future<String> _copyBootstrap(
    ChatCredentials credentials,
    TerminalSlot slot,
    PairingCode code,
  ) async {
    final serverUrl = normalizeChatServerUrl(credentials.serverUrl);
    final command = buildInstallCommand(
      serverUrl: serverUrl,
      platform: slot.platform,
      code: code.code,
      arch: slot.arch,
    );
    if (command.isNotEmpty) {
      await Clipboard.setData(ClipboardData(text: command));
      return '一键安装命令已复制，在目标机器终端执行即可。';
    }
    final link = PairingLink(serverUrl: serverUrl, code: code.code).encode();
    await Clipboard.setData(ClipboardData(text: link));
    return '完整配对串已复制，可在分身端直接粘贴。';
  }

  /// 生成安装入口：macOS / Linux 用绑定席位的短链，Windows 沿用配对码长命令。
  Future<void> _generateInstall(TerminalSlot slot) async {
    if (_usesShortLinkInstall(slot)) {
      await _generateInvite(slot);
      return;
    }
    await _generateCode(slot);
  }

  Future<EnrollInvite> _requestSlotInvite(
    ChatCredentials credentials,
    TerminalSlot slot,
  ) async {
    final key = await SshMaintenanceKeyStore.loadOrCreate(widget.dataDirectory);
    final account = widget.account;
    if (account != null) {
      return account.createEnrollInvite(
        autoApprove: true,
        sshEnabled: true,
        sshPublicKey: key.publicKeyOpenSsh,
        slotId: slot.id,
      );
    }
    final injected = widget.enrollService;
    final service = injected ?? EnrollService();
    try {
      return await service.createInvite(
        credentials: credentials,
        autoApprove: true,
        sshEnabled: true,
        sshPublicKey: key.publicKeyOpenSsh,
        slotId: slot.id,
      );
    } finally {
      if (injected == null) {
        service.close();
      }
    }
  }

  String _joinCommandOf(ChatCredentials credentials, EnrollInvite invite) {
    final serverUrl = normalizeChatServerUrl(credentials.serverUrl);
    return buildJoinCommand(serverUrl: serverUrl, code: invite.code);
  }

  /// 生成（或换一条）绑定该席位的短链安装命令，并顺手放进剪贴板。
  Future<EnrollInvite?> _generateInvite(TerminalSlot slot) async {
    final credentials = _credentials;
    if (credentials == null || _busy) {
      return null;
    }
    setState(() => _busy = true);
    try {
      final invite = await _requestSlotInvite(credentials, slot);
      if (!mounted) {
        return null;
      }
      setState(() => _invites[slot.id] = invite);
      await Clipboard.setData(
        ClipboardData(text: _joinCommandOf(credentials, invite)),
      );
      if (!mounted) {
        return null;
      }
      context.showAppMessage('安装短链已生成并复制，在目标机器终端执行即可。');
      await _load(quiet: true);
      return invite;
    } catch (error) {
      if (mounted) {
        context.showAppError('生成安装短链失败：$error');
      }
      return null;
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// 生成（或换一条）配对码，并把安装命令顺手放进剪贴板（Windows 沿用）。
  Future<PairingCode?> _generateCode(TerminalSlot slot) async {
    final credentials = _credentials;
    if (credentials == null || _busy) {
      return null;
    }
    setState(() => _busy = true);
    try {
      final code = await _createPairingCodeAction(slot.id, room: slot.room);
      if (!mounted) {
        return null;
      }
      setState(() => _codes[slot.id] = code);
      final copied = await _copyBootstrap(credentials, slot, code);
      if (!mounted) {
        return null;
      }
      context.showAppMessage('配对码已生成，$copied');
      await _load(quiet: true);
      return code;
    } catch (error) {
      if (mounted) {
        context.showAppError('生成配对码失败：$error');
      }
      return null;
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// 重新配对：先解绑换成「未接入」，再签发一条新码。
  ///
  /// 「分身端说没配对、主终端说离线」基本都是同一个原因——服务端已经绑了终端，
  /// 设备却没把凭据存下来。解绑 + 生成一条龙是这类幽灵绑定唯一正确的下一步。
  Future<void> _pairAgain(TerminalSlot slot) async {
    final credentials = _credentials;
    if (credentials == null || _busy) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '重新配对「${slot.label}」？',
      message:
          '先解绑这台设备，再生成一条新的安装命令。旧凭据立即失效，'
          '没被使用的旧命令同时作废。',
      actionLabel: '重新配对',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await _unbindSlotAction(slot.id, room: slot.room);
      if (_usesShortLinkInstall(slot)) {
        final invite = await _requestSlotInvite(credentials, slot);
        if (!mounted) {
          return;
        }
        setState(() => _invites[slot.id] = invite);
        await Clipboard.setData(
          ClipboardData(text: _joinCommandOf(credentials, invite)),
        );
        if (!mounted) {
          return;
        }
        context.showAppMessage('已解绑，新安装短链已复制，在目标机器终端执行即可。');
        await _load(quiet: true);
        return;
      }
      final code = await _createPairingCodeAction(slot.id, room: slot.room);
      if (!mounted) {
        return;
      }
      setState(() => _codes[slot.id] = code);
      final copied = await _copyBootstrap(credentials, slot, code);
      if (!mounted) {
        return;
      }
      context.showAppMessage('已解绑并生成新配对码，$copied');
      await _load(quiet: true);
    } catch (error) {
      if (mounted) {
        context.showAppError('重新配对失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _unbind(TerminalSlot slot) async {
    final credentials = _credentials;
    if (credentials == null || _busy) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '解绑「${slot.label}」？',
      message: '这台设备会立刻失去接入资格，实例保留；重新配对后才能再次连接。',
      actionLabel: '解绑',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await _unbindSlotAction(slot.id, room: slot.room);
      if (!mounted) {
        return;
      }
      context.showAppMessage('已解绑「${slot.label}」。');
      await _load(quiet: true);
    } catch (error) {
      if (mounted) {
        context.showAppError('解绑失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// 恢复已停用的实例：重新占用一个分身配额，实例回到「未接入」。
  Future<void> _revive(TerminalSlot slot) async {
    final credentials = _credentials;
    if (credentials == null || _busy) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '恢复「${slot.label}」？',
      message: '实例会回到「未接入」，之后要重新生成配对码才能让设备接入。',
      actionLabel: '恢复',
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await _restoreSlotAction(slot.id, room: slot.room);
      if (!mounted) {
        return;
      }
      context.showAppMessage('已恢复「${slot.label}」，可以重新生成配对码了。');
      await _load(quiet: true);
    } catch (error) {
      if (mounted) {
        context.showAppError('恢复失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<bool> _delete(TerminalSlot slot) async {
    final credentials = _credentials;
    if (credentials == null || _busy) {
      return false;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '删除实例「${slot.label}」？',
      message: '这台设备将无法接入，尚未使用的配对码同时作废。实例删除后无法恢复。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return false;
    }
    setState(() => _busy = true);
    try {
      await _deleteSlotAction(slot.id, room: slot.room);
      if (!mounted) {
        return false;
      }
      context.showAppMessage('已删除实例「${slot.label}」。');
      await _load(quiet: true);
      return true;
    } catch (error) {
      if (mounted) {
        context.showAppError('删除实例失败：$error');
      }
      return false;
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _reissue(TerminalSlot slot) async {
    final credentials = _credentials;
    if (credentials == null || _busy) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '重新签发「${slot.label}」的凭据？',
      message:
          '旧 Token 立即失效。分身不会自动更新：请在这台设备上重新配对，'
          '或把下面的新 Token 写入它的凭据文件。',
      actionLabel: '重新签发',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final token = await _rotateSlotAction(slot.id, room: slot.room);
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('新终端凭据'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text('请把它写入该分身的凭据文件，或在分身上重新配对。'),
              const SizedBox(height: AppSpacing.sm),
              SelectableText(
                token,
                style: const TextStyle(fontFamily: 'monospace'),
              ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: token));
                Navigator.of(dialogContext).pop();
                context.showAppMessage('新凭据已复制。');
              },
              child: const Text('复制'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) {
        context.showAppError('重新签发凭据失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  // ------------------------------------------------------- 自定义注册 / 远程连接

  /// 主终端为这个实例登记自定义信息（当前是 RustDesk 设备号）。
  ///
  /// 设备自报的 ID 只作预填：服务端名册里的 `rustdeskId` 取自 `ChatBotDef`。
  Future<void> _registerExtra(TerminalSlot slot) async {
    final credentials = _credentials;
    if (credentials == null) {
      context.showAppError('注册信息失败：本机凭据不可用。');
      return;
    }
    String suggested = '';
    final chat = _chat;
    if (chat != null) {
      for (final bot in chat.bots) {
        if (bot.isDevice &&
            bot.slotId == slot.id &&
            bot.rustdeskId.isNotEmpty) {
          suggested = bot.rustdeskId;
          break;
        }
      }
    }
    final extra = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) =>
          TerminalExtraDialog(slot: slot, suggestedRustdeskId: suggested),
    );
    if (extra == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await _updateSlotAction(
        slotId: slot.id,
        label: slot.label,
        platform: slot.platform,
        room: slot.room,
        extra: extra,
      );
      if (!mounted) {
        return;
      }
      context.showAppMessage('注册信息已保存。');
      await _load();
    } catch (error) {
      if (mounted) {
        context.showAppError('保存注册信息失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// 用登记的设备号在本机启动 RustDesk 连接。
  ///
  /// 走应用受控调用：确认卡、未安装提示等规则由 [AppInvocationService] 统一处理。
  Future<void> _connectRustdesk(TerminalSlot slot) async {
    final peerId = slot.extraValue(TerminalExtraDialog.rustdeskKey).trim();
    if (peerId.isEmpty) {
      context.showAppError('这个实例还没有登记 RustDesk 设备号。');
      return;
    }
    final invocation = widget.appInvocation;
    if (invocation == null) {
      context.showAppError('应用调用服务未就绪，无法发起连接。');
      return;
    }
    final app = AppScope.maybeOf(context)?.appCatalog?.appById('rustdesk');
    if (app == null) {
      context.showAppError('还没有订阅 RustDesk，请先到应用页订阅。');
      return;
    }
    final spec = app.invokeSpec('rustdesk.connect');
    if (spec == null) {
      context.showAppError('RustDesk 连接动作未注册。');
      return;
    }
    final result = await invocation.invoke(app, spec, <String, dynamic>{
      'peerId': peerId,
    });
    if (!mounted) {
      return;
    }
    if (result.ok) {
      context.showAppMessage('已启动 RustDesk，正在连接 $peerId。');
    } else {
      context.showAppError('RustDesk 连接失败：${result.message}');
    }
  }

  // ------------------------------------------------------------ 键鼠共享
  /// 当前「键鼠被控」的名额 id 落盘位置；重启主端后仍能恢复共享状态。
  File get _deskflowSelectionFile => File(
    '${widget.dataDirectory.path}${Platform.pathSeparator}deskflow'
    '${Platform.pathSeparator}controlled.json',
  );

  void _loadDeskflowSelection() {
    _deskflowSelectionLoaded = true;
    try {
      // 小体积本地选择文件：同步读一次，避免首帧名额加载被它拖住。
      final raw = jsonDecode(_deskflowSelectionFile.readAsStringSync());
      if (raw is List) {
        _deskflowControlled
          ..clear()
          ..addAll(<String>[
            // 单选：旧版本可能留下多个 id，只保留第一个。
            for (final item in raw.take(1))
              if (item is String && item.isNotEmpty) item,
          ]);
      }
    } on Object {
      // 文件不存在或损坏时按「无勾选」处理。
    }
  }

  Future<void> _saveDeskflowSelection() async {
    try {
      final file = _deskflowSelectionFile;
      await file.parent.create(recursive: true);
      await file.writeAsString(
        '${jsonEncode(_deskflowControlled.toList())}\n',
        flush: true,
      );
    } on Object catch (error) {
      AppLogger.instance.warn('TerminalPlatform', '保存键鼠共享勾选失败', error: error);
    }
  }

  /// 分身应用快照是否明确上报已安装 Deskflow。
  static bool _hasDeskflowInstalled(ChatDeviceStatus device) =>
      device.apps.any((app) => app.appId == 'deskflow' && app.installed);

  /// 勾选「被控」时检查前置条件；返回非空字符串表示不允许开启的原因。
  Future<String?> _deskflowEnableBlockReason(
    TerminalSlot slot,
    ChatDeviceStatus? device,
  ) async {
    final invocation = widget.appInvocation;
    if (invocation == null) {
      return '应用调用服务未就绪，无法开启键鼠共享';
    }
    final app = invocation.findApp('deskflow');
    if (app == null) {
      return '还没有订阅 Deskflow，请先到「应用」页订阅';
    }
    final executable = await invocation.resolveExecutable(app);
    if (executable == null || executable.isEmpty) {
      return '本机未安装 Deskflow，请先安装后再开启键鼠共享';
    }
    if (slot.isRevoked ||
        !slot.claimed ||
        slot.boundToTerminal(_credentials?.terminalId)) {
      return '${slot.deviceName} 不能作为被控分身';
    }
    if (device == null || !device.online) {
      return '${slot.deviceName} 当前离线，等它连上后再开启被控';
    }
    if (!_hasDeskflowInstalled(device)) {
      return '${slot.deviceName} 未安装 Deskflow，不允许开启被控';
    }
    if (device.botId.isEmpty) {
      return '${slot.deviceName} 找不到分身助手';
    }
    if (slot.ip.trim().isEmpty) {
      return '${slot.deviceName} 没有上报局域网 IP，无法键鼠共享';
    }
    return null;
  }

  /// 分身网格里「键鼠被控」的唯一入口；单选，勾选即生效。
  ///
  /// 主端键鼠同一时刻只接管一台分身：勾选另一台会替换掉当前被控的分身，
  /// 旧分身的 client 在同一轮同步里停掉。
  Future<void> _toggleDeskflow(TerminalSlot slot, bool value) async {
    if (_deskflowBusySlots.contains(slot.id)) {
      return;
    }
    _deskflowErrors.remove(slot.id);
    if (!value) {
      _deskflowControlled.remove(slot.id);
      _deskflowBusySlots.add(slot.id);
      await _saveDeskflowSelection();
      if (mounted) {
        setState(() {});
      }
      _enqueueDeskflowSync(clearBusySlot: slot.id, reportErrors: true);
      return;
    }
    final reason = await _deskflowEnableBlockReason(slot, _deviceFor(slot));
    if (reason != null) {
      if (mounted) {
        _deskflowErrors[slot.id] = reason;
        setState(() {});
        context.showAppError(reason);
      }
      return;
    }
    _deskflowControlled
      ..clear()
      ..add(slot.id);
    _deskflowBusySlots.add(slot.id);
    await _saveDeskflowSelection();
    if (mounted) {
      setState(() {});
    }
    _enqueueDeskflowSync(clearBusySlot: slot.id, reportErrors: true);
  }

  /// 串行化 server 重建与 client 派发，连续勾选不会互相覆盖。
  ///
  /// [clearBusySlot] 是本次操作对应的名额：同步结束后清掉「启动中」状态；
  /// [reportErrors] 为 true 时，同步前置条件不满足也要回滚并提示，而不是静默跳过。
  void _enqueueDeskflowSync({
    String clearBusySlot = '',
    bool reportErrors = false,
  }) {
    final next = _deskflowQueue.then((_) async {
      try {
        await _applyDeskflowSelection(reportErrors: reportErrors);
      } finally {
        if (clearBusySlot.isNotEmpty) {
          final removed = _deskflowBusySlots.remove(clearBusySlot);
          if (removed && mounted) {
            setState(() {});
          }
        }
      }
    });
    _deskflowQueue = next.catchError((Object error, StackTrace stack) {
      AppLogger.instance.warn(
        'TerminalPlatform',
        '同步键鼠共享失败',
        error: error,
        stackTrace: stack,
      );
    });
  }

  /// 让本机 server 与当前被控分身一致，并把启停派发给对应分身。
  ///
  /// 单选：切换目标时重建 server 配置，并停掉旧分身的 client。
  Future<void> _applyDeskflowSelection({bool reportErrors = false}) async {
    if (!mounted) {
      return;
    }
    final invocation = widget.appInvocation;
    final chat = _chat;
    final app = invocation?.findApp('deskflow');
    if (invocation == null || app == null) {
      if (reportErrors) {
        await _rollbackDeskflow('应用调用服务未就绪，无法开启键鼠共享');
      }
      return;
    }
    if (chat == null || !chat.isConnected) {
      if (reportErrors) {
        await _rollbackDeskflow('云端连接已断开，请先连接云端后重试');
      }
      return;
    }
    final executable = await invocation.resolveExecutable(app);
    if (executable == null || executable.isEmpty) {
      await _rollbackDeskflow('本机未安装 Deskflow，请先安装后再开启键鼠共享');
      return;
    }
    final service = _deskflow ??= DeskflowLanService(
      dataDirectory: widget.dataDirectory,
      resolveExecutable: () => invocation.resolveExecutable(app),
    );

    final slotById = <String, TerminalSlot>{
      for (final slot in _slots) slot.id: slot,
    };
    final peers = <DeskflowPeer>[];
    for (final slotId in _deskflowControlled.toList()) {
      final slot = slotById[slotId];
      final device = slot == null ? null : _deviceFor(slot);
      final ip = slot?.ip.trim() ?? '';
      if (slot == null ||
          slot.isRevoked ||
          !slot.claimed ||
          slot.boundToTerminal(_credentials?.terminalId) ||
          device == null ||
          !device.online ||
          device.botId.isEmpty ||
          !_hasDeskflowInstalled(device) ||
          ip.isEmpty) {
        _deskflowControlled.remove(slotId);
        if (reportErrors) {
          _deskflowErrors[slotId] =
              '${slot?.deviceName ?? '分身'} 当前离线、未安装 Deskflow 或缺少局域网 IP，已取消被控';
        }
        continue;
      }
      peers.add(
        DeskflowPeer(
          slotId: slot.id,
          label: slot.deviceName,
          ip: ip,
          botId: device.botId,
        ),
      );
    }
    if (peers.length != _deskflowControlled.length) {
      await _saveDeskflowSelection();
      if (mounted) {
        setState(() {});
      }
    }

    final previous = service.activePeers;
    if (peers.isEmpty) {
      await _stopDeskflow(service);
      return;
    }

    final remoteHost = await service.resolveLocalHostFor(peers);
    if (remoteHost == null) {
      await _rollbackDeskflow('找不到与分身同网段的本机地址；请确认在同一局域网');
      return;
    }
    final offSubnet = <String>[
      for (final peer in peers)
        if (!DeskflowLanService.sameSubnet24(peer.ip, remoteHost)) peer.label,
    ];
    if (offSubnet.isNotEmpty) {
      await _rollbackDeskflow('这些分身不在主端同一网段：${offSubnet.join('、')}');
      return;
    }

    final nextIds = <String>{for (final peer in peers) peer.slotId};
    final previousIds = <String>{for (final peer in previous) peer.slotId};
    final needRestart =
        !service.isServerRunning ||
        !_samePeerOrder(previous, peers) ||
        previousIds.length != nextIds.length ||
        !previousIds.containsAll(nextIds);
    final previousHost = _deskflowRemoteHost;
    try {
      if (needRestart) {
        await service.startServer(peers);
      }
      final failures = <String>[];
      for (final peer in previous) {
        if (nextIds.contains(peer.slotId)) {
          continue;
        }
        final failure = await _dispatchDeskflowClient(peer, '', false);
        if (failure != null) {
          failures.add('${peer.label}：停止失败（$failure）');
        }
      }
      for (final peer in peers) {
        if (previousIds.contains(peer.slotId) && previousHost == remoteHost) {
          continue;
        }
        final failure = await _dispatchDeskflowClient(peer, remoteHost, true);
        if (failure != null) {
          failures.add('${peer.label}：$failure');
          // 回执失败时 _handleDeskflowTaskResult 已经回滚并提示；超时/前置失败
          // 不会走监听器，这里补上回滚，避免勾选停在「假成功」。
          final stillControlled = _deskflowControlled.contains(peer.slotId);
          if (stillControlled) {
            _deskflowControlled.remove(peer.slotId);
            _deskflowErrors[peer.slotId] = failure;
            await _saveDeskflowSelection();
            if (mounted) {
              setState(() {});
              context.showAppError('${peer.label}：$failure');
            }
          }
          continue;
        }
        if (_deskflowErrors.remove(peer.slotId) != null && mounted) {
          setState(() {});
        }
      }
      _deskflowRemoteHost = remoteHost;
      if (failures.isNotEmpty) {
        AppLogger.instance.warn(
          'TerminalPlatform',
          '键鼠共享部分分身下发失败：${failures.join('；')}',
        );
      }
    } on DeskflowLanException catch (err) {
      await _rollbackDeskflow(err.message);
    }
  }

  /// 同步失败时回到「无勾选」并给出原因，保证复选框与真实共享状态一致。
  Future<void> _rollbackDeskflow(String message) async {
    AppLogger.instance.warn('TerminalPlatform', '键鼠共享回滚：$message');
    for (final slotId in _deskflowControlled) {
      _deskflowErrors[slotId] = message;
    }
    await _stopDeskflow(_deskflow);
    _deskflowControlled.clear();
    await _saveDeskflowSelection();
    if (mounted) {
      setState(() {});
      context.showAppError(message);
    }
  }

  Future<void> _stopDeskflow(DeskflowLanService? active) async {
    final service = active ?? _deskflow;
    final previous = service?.activePeers ?? const <DeskflowPeer>[];
    await service?.stopServer();
    _deskflowRemoteHost = '';
    for (final peer in previous) {
      await _dispatchDeskflowClient(peer, '', false);
    }
  }

  static bool _samePeerOrder(List<DeskflowPeer> a, List<DeskflowPeer> b) {
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      if (a[i].slotId != b[i].slotId) {
        return false;
      }
    }
    return true;
  }

  // ---------------------------------------------------------------- 界面

  Future<void> _showSlotActions(TerminalSlot initial) {
    final slotId = initial.id;
    // 弹窗路由不在 AppScope 之下，目录要在这里（页面节点）取好再传进去。
    final catalog = AppScope.maybeOf(context)?.appCatalog;
    return showDialog<void>(
      context: context,
      // 弹窗里有安装/更新等长任务进度：点到遮罩就关会让用户误以为任务丢了，
      // 只允许显式点「关闭」退出。
      barrierDismissible: false,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final slot = _slotById(slotId) ?? initial;
            final selfTerminalId = _credentials?.terminalId;
            Future<void> run(Future<void> Function() action) async {
              await action();
              if (mounted && dialogContext.mounted) {
                setDialogState(() {});
              }
            }

            Future<String?> dispatchAppAction(
              String actionId,
              Map<String, dynamic> args,
            ) async {
              final chat = _chat;
              if (chat == null) {
                return '云端连接不可用';
              }
              if (!chat.isConnected) {
                AppLogger.instance.warn(
                  'TerminalPlatform',
                  '派发应用任务失败：云端连接未就绪（state=${chat.state.name}，lastError=${chat.lastError ?? ''}）',
                );
                return '云端连接已断开';
              }
              final target = _deviceFor(slot);
              if (target == null || !target.online) {
                return '${slot.deviceName} 当前离线';
              }
              ChatBotDef? bot;
              for (final item in chat.bots) {
                if (item.id == target.botId) {
                  bot = item;
                  break;
                }
              }
              if (bot != null && !chat.canDispatchTo(bot)) {
                return chat.serverOwnerId.isEmpty
                    ? '服务器尚未认领主终端'
                    : '只有主终端能给分身派发任务';
              }
              final rawApp = args['app'];
              final taskId = chat.dispatchBotTask(
                botId: target.botId,
                actionId: actionId,
                args: args,
                appId: rawApp is String && rawApp.isNotEmpty ? rawApp : null,
                userConfirmed: true,
              );
              if (taskId == null) {
                AppLogger.instance.warn(
                  'TerminalPlatform',
                  '派发应用任务失败：dispatchBotTask 返回空（state=${chat.state.name}，lastError=${chat.lastError ?? ''}）',
                );
              } else {
                AppLogger.instance.info(
                  'TerminalPlatform',
                  '派发应用任务：$taskId（${target.name} / $actionId / args=$args）',
                );
              }
              return taskId == null ? '派发失败：云端连接已断开' : null;
            }

            return _SatelliteSlotDialog(
              slot: slot,
              catalog: catalog,
              chat: _chat,
              serverUrl: normalizeChatServerUrl(_credentials?.serverUrl ?? ''),
              code: _codeFor(slot),
              invite: _inviteFor(slot),
              busy: _busy,
              isSelf: slot.boundToTerminal(selfTerminalId),
              device: _deviceFor(slot),
              complexTasks: _complexTasksFor(slot),
              versionCheck: resolvePlatformDrift(
                label: slot.deviceName,
                platform: slot.platform,
                versionLabel: slot.version,
                artifacts: _artifacts,
              ),
              onOpenComplexTask: widget.onOpenComplexTask == null
                  ? null
                  : (id) {
                      Navigator.of(dialogContext).pop();
                      widget.onOpenComplexTask!(id);
                    },
              onAppAction: dispatchAppAction,
              onEdit: () => run(() => _editSlot(slot)),
              onPair: () => run(() => _generateInstall(slot)),
              onRegenerate: () => run(() => _generateInstall(slot)),
              onPairAgain: () => run(() => _pairAgain(slot)),
              onUnbind: () => run(() => _unbind(slot)),
              onRevive: () => run(() => _revive(slot)),
              onDelete: () async {
                final deleted = await _delete(slot);
                if (!mounted || !dialogContext.mounted) {
                  return;
                }
                if (deleted) {
                  Navigator.of(dialogContext).pop();
                } else {
                  setDialogState(() {});
                }
              },
              onReissue: () => run(() => _reissue(slot)),
              onRegisterExtra: () => run(() => _registerExtra(slot)),
              onRustdeskConnect: () => run(() => _connectRustdesk(slot)),
              onDetails: () => unawaited(_showDeviceInfo(slot)),
            );
          },
        );
      },
    );
  }

  Future<void> _showDeviceInfo(TerminalSlot slot) {
    return showDialog<void>(
      context: context,
      builder: (_) => _DeviceInfoDialog(
        slot: slot,
        device: _deviceFor(slot),
        lanDirect: _lanDirect,
        latest: latestArtifactForPlatform(_artifacts, slot.platform),
        versionCheck: resolvePlatformDrift(
          label: slot.deviceName,
          platform: slot.platform,
          versionLabel: slot.version,
          artifacts: _artifacts,
        ),
        platform:
            terminalPlatformById(slot.groupingPlatform) ??
            TerminalPlatform(
              id: slot.groupingPlatform,
              label: slot.groupingPlatform.isEmpty
                  ? '未指定'
                  : slot.groupingPlatform,
              role: TerminalRole.satellite,
              status: TerminalPlatformStatus.planned,
            ),
      ),
    );
  }

  /// 打开能力手册整页：目录由房间里的设备能力快照合并而来。
  Future<void> _openCapabilityDocs() async {
    await showCapabilityDocsPage(
      context,
      loadCatalog: () async =>
          capabilityCatalogFromDevices(widget.chatService?.devices ?? const []),
      emptyMessage:
          '这台主力端还没有收到任何终端的能力目录。先登录账号，'
          '让分身/daemon 连上房间后再回来。',
    );
  }

  /// 把本页挂到共享聊天的任务终态广播上；不占用聊天页的一次性回调。
  void _attachDeskflowResultListener() {
    _removeDeskflowResultListener?.call();
    _removeDeskflowResultListener = null;
    final chat = widget.chatService;
    if (chat == null) {
      return;
    }
    _removeDeskflowResultListener = chat.addBotTaskResultListener(
      _handleDeskflowTaskResult,
    );
  }

  /// 消费分身回传的 `bot_task_result`：失败时回滚复选框并重建本机 server，
  /// 保证「被控」勾选状态始终等于真实共享状态。
  void _handleDeskflowTaskResult(
    String clientTaskId,
    String serverTaskId,
    String botId,
    String status,
    String preview,
    String error,
  ) {
    var dispatch = _deskflowPending.remove(clientTaskId);
    if (dispatch == null && clientTaskId.isEmpty && botId.isNotEmpty) {
      // daemon 托管下拿不到 clientTaskId 映射，按目标分身认领在途派发。
      for (final entry in _deskflowPending.entries) {
        if (entry.value.botId == botId) {
          dispatch = entry.value;
          _deskflowPending.remove(entry.key);
          break;
        }
      }
    }
    if (dispatch == null) {
      return;
    }
    String? failure;
    if (status != 'success') {
      final detail = error.isNotEmpty
          ? error
          : (preview.isNotEmpty ? preview : status);
      failure =
          '${dispatch.label}：${dispatch.enabled ? '开启' : '停止'}被控失败（$detail）';
      AppLogger.instance.warn('TerminalPlatform', 'Deskflow 任务失败：$failure');
    }
    if (!dispatch.completer.isCompleted) {
      dispatch.completer.complete(failure);
    }
    if (failure == null || !mounted) {
      return;
    }
    var changed = false;
    _deskflowErrors[dispatch.slotId] = failure;
    if (dispatch.enabled) {
      changed = _deskflowControlled.remove(dispatch.slotId);
      if (changed) {
        unawaited(_saveDeskflowSelection());
        setState(() {});
      }
    }
    context.showAppError(failure);
    if (changed) {
      _enqueueDeskflowSync();
    }
  }

  /// 把 Deskflow 被控启动/停止派发给分身；返回 null 表示分身已成功执行。
  Future<String?> _dispatchDeskflowClient(
    DeskflowPeer peer,
    String remoteHost,
    bool enabled,
  ) async {
    final chat = _chat;
    if (chat == null) {
      AppLogger.instance.warn('TerminalPlatform', '派发 Deskflow 被控失败：云端连接不可用');
      return '云端连接不可用';
    }
    if (!chat.isConnected) {
      AppLogger.instance.warn(
        'TerminalPlatform',
        '派发 Deskflow 被控失败：云端连接未就绪（state=${chat.state.name}，lastError=${chat.lastError ?? ''}）',
      );
      return '云端连接已断开';
    }
    if (peer.botId.isEmpty) {
      return '找不到分身助手';
    }
    ChatDeviceStatus? device;
    for (final item in chat.devices) {
      if (item.botId == peer.botId) {
        device = item;
        break;
      }
    }
    if (device == null || !device.online) {
      return '分身当前离线';
    }
    ChatBotDef? bot;
    for (final item in chat.bots) {
      if (item.id == peer.botId) {
        bot = item;
        break;
      }
    }
    if (bot != null && !chat.canDispatchTo(bot)) {
      return chat.serverOwnerId.isEmpty ? '服务器尚未认领主终端' : '只有主终端能给分身派发任务';
    }
    final clientTaskId =
        'deskflow_${peer.slotId}_${enabled ? 'on' : 'off'}_'
        '${DateTime.now().microsecondsSinceEpoch}';
    final completer = Completer<String?>();
    _deskflowPending[clientTaskId] = _DeskflowDispatch(
      slotId: peer.slotId,
      label: peer.label,
      botId: peer.botId,
      enabled: enabled,
      completer: completer,
    );
    final taskId = chat.dispatchBotTask(
      botId: peer.botId,
      actionId: 'app.invoke',
      taskId: clientTaskId,
      args: <String, dynamic>{
        'app': 'deskflow',
        'action': 'deskflow.client',
        'args': <String, dynamic>{
          if (remoteHost.isNotEmpty) 'remoteHost': remoteHost,
          'slotId': peer.slotId,
          'enabled': enabled,
        },
      },
      appId: 'deskflow',
      // 勾选 / 取消「被控」本身就是主终端的显式确认，服务端不再弹二次审批卡。
      userConfirmed: true,
    );
    if (taskId == null) {
      _deskflowPending.remove(clientTaskId);
      AppLogger.instance.warn(
        'TerminalPlatform',
        '派发 Deskflow 被控失败：dispatchBotTask 返回空（state=${chat.state.name}，lastError=${chat.lastError ?? ''}）',
      );
      return '云端连接已断开';
    }
    AppLogger.instance.info(
      'TerminalPlatform',
      '派发 Deskflow 被控：$taskId（${peer.label} / enabled=$enabled / remoteHost=$remoteHost）',
    );
    // 页面已销毁（如退出时顺手停 server）就不再等回执，避免悬挂等待。
    if (!mounted) {
      _deskflowPending.remove(clientTaskId);
      return null;
    }
    try {
      return await completer.future.timeout(
        const Duration(seconds: 20),
        onTimeout: () => '等待分身回执超时（$taskId）',
      );
    } finally {
      _deskflowPending.remove(clientTaskId);
    }
  }

  /// 构造一条实例行；主终端与分身共用同一套操作入口。
  Widget _instanceTile(
    TerminalSlot slot, {
    required bool isPrimary,
    required String holderTerminalId,
    required bool holderOnline,
    required String? selfTerminalId,
    required String serverUrl,
  }) {
    return _InstanceTile(
      scheme: Theme.of(context).colorScheme,
      slot: slot,
      serverUrl: serverUrl,
      isSelf: slot.boundToTerminal(selfTerminalId),
      isActivePrimary:
          isPrimary &&
          holderOnline &&
          holderTerminalId.isNotEmpty &&
          slot.terminalId == holderTerminalId,
      isStandbyPrimary:
          isPrimary &&
          slot.isOnline &&
          (holderTerminalId.isEmpty || slot.terminalId != holderTerminalId),
      busy: _busy,
      code: _codeFor(slot),
      device: _deviceFor(slot),
      complexTasks: _complexTasksFor(slot),
      expanded: _isPrimaryExpanded(slot),
      onToggleExpanded: () => _togglePrimaryExpanded(slot),
      onOpenComplexTask: widget.onOpenComplexTask,
      onDetails: () => unawaited(_showDeviceInfo(slot)),
      onEdit: () => unawaited(_editSlot(slot)),
      onPair: () => unawaited(_generateInstall(slot)),
      onRegenerate: () => unawaited(_generateInstall(slot)),
      onPairAgain: () => unawaited(_pairAgain(slot)),
      onUnbind: () => unawaited(_unbind(slot)),
      onRevive: () => unawaited(_revive(slot)),
      onDelete: () => unawaited(_delete(slot)),
      onReissue: () => unawaited(_reissue(slot)),
      onRegisterExtra: () => unawaited(_registerExtra(slot)),
      onRustdeskConnect: () => unawaited(_connectRustdesk(slot)),
    );
  }

  Widget _buildHubMode(BuildContext context, HubPairingController hub) {
    return ListenableBuilder(
      listenable: hub,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final connected = hub.isConnected;
        final peers = hub.hubPeers;
        final satelliteController = hub is HubSatelliteController ? hub : null;
        final satellites =
            satelliteController?.hubSatellites ??
            const <Map<String, dynamic>>[];
        final satellitesError =
            satelliteController?.hubSatellitesError?.trim() ?? '';
        final actionError =
            satelliteController?.hubSatelliteActionError?.trim() ?? '';
        final satellitesLoading =
            satelliteController?.hubSatellitesLoading ?? false;
        final satellitesLoaded =
            satelliteController?.hubSatellitesLoaded ?? true;
        final otherPeers = <Map<String, dynamic>>[
          for (final peer in peers)
            if ('${peer['kind'] ?? ''}'.trim() != 'satellite') peer,
        ];
        final resolution = _resolveHubPairing(hub);
        return Padding(
          padding: AppSpacing.pagePadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              PageHeader(
                title: '分身',
                subtitle: '主终端中心化：分身、信任与在线状态都由主终端 Hub 统一维护。',
                actions: <PageHeaderAction>[
                  PageHeaderAction(
                    label: '重新对账',
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    onPressed: () => unawaited(_refreshHubState()),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xxl),
              Expanded(
                child: ListView(
                  key: const PageStorageKey<String>('terminal-hub-list'),
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  children: <Widget>[
                    _HubServiceStatusCard(
                      scheme: scheme,
                      connected: connected,
                      hubId: hub.hubId,
                      onConnect: () => unawaited(_refreshHubState()),
                    ),
                    _HubSatellitesSection(
                      scheme: scheme,
                      resolution: resolution,
                      satellites: satellites,
                      loading: satellitesLoading,
                      loaded: satellitesLoaded,
                      error: satellitesError,
                      actionError: actionError,
                      commands: _hubSatelliteCommands,
                      busy: _busy,
                      onAdd: () => unawaited(_addHubSatellite()),
                      onGenerate: (satellite) =>
                          unawaited(_generateHubSatelliteCommand(satellite)),
                      onRotate: (satellite) => unawaited(
                        _generateHubSatelliteCommand(
                          satellite,
                          forceRotate: true,
                        ),
                      ),
                      onRevoke: (id) => unawaited(_revokeHubSatellite(id)),
                      onRestore: (id) => unawaited(_restoreHubSatellite(id)),
                      onRemove: (id, label) =>
                          unawaited(_removeHubSatellite(id, label)),
                      onRetry: () => unawaited(_refreshHubState()),
                    ),
                    if (widget.networkSupervisor != null)
                      NetworkChannelsPanel(
                        supervisor: widget.networkSupervisor!,
                        title: '网络诊断',
                      ),
                    if (otherPeers.isNotEmpty) ...<Widget>[
                      const SizedBox(height: AppSpacing.sm),
                      Material(
                        type: MaterialType.transparency,
                        child: Theme(
                          data: Theme.of(context)
                              .copyWith(dividerColor: Colors.transparent),
                          child: ExpansionTile(
                            key: const PageStorageKey<String>(
                              'hub-other-terminals',
                            ),
                            tilePadding: EdgeInsets.zero,
                            childrenPadding: EdgeInsets.zero,
                            expandedCrossAxisAlignment:
                                CrossAxisAlignment.stretch,
                            title: Text(
                              '其他终端（UI / 手机 / CLI，${otherPeers.length}）',
                              style: AppTextStyles.small(scheme),
                            ),
                            children: <Widget>[
                              for (final peer in otherPeers)
                                _HubPeerLinkTile(scheme: scheme, peer: peer),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final hub = _hubController;
    if (hub != null) {
      return _buildHubMode(context, hub);
    }
    final scheme = Theme.of(context).colorScheme;
    final selfTerminalId = _credentials?.terminalId;
    final serverUrl = normalizeChatServerUrl(_credentials?.serverUrl ?? '');
    final noSlots = !_loading && _hasCredentials && _slots.isEmpty;
    final primarySlots = _slots
        .where((slot) => slot.isPrimary && !slot.isRevoked)
        .toList(growable: false);
    final desktopPrimarySlots = primarySlots
        .where((slot) => slot.isDesktopPrimary)
        .toList(growable: false);
    final mobilePrimarySlots = primarySlots
        .where((slot) => slot.isMobilePrimary)
        .toList(growable: false);
    final satelliteActiveSlots =
        _slots.where((slot) => !slot.isPrimary && !slot.isRevoked).toList()
          ..sort((a, b) {
            final rank = slotOrderRank(a).compareTo(slotOrderRank(b));
            if (rank != 0) {
              return rank;
            }
            return a.deviceName.toLowerCase().compareTo(
              b.deviceName.toLowerCase(),
            );
          });
    final satelliteRevokedSlots = _slots
        .where((slot) => !slot.isPrimary && slot.isRevoked)
        .toList(growable: false);
    final satelliteLimit = _quota.satellites;
    final satelliteRemaining = satelliteLimit > satelliteActiveSlots.length
        ? satelliteLimit - satelliteActiveSlots.length
        : 0;
    final holderTerminalId = _chat?.control.holderTerminalId ?? '';
    final holderOnline = _chat?.control.holderOnline ?? false;
    final satelliteCells = <Widget>[
      for (final slot in satelliteActiveSlots)
        _SatelliteSlotCard(
          key: ValueKey<String>('satellite-${slot.id}'),
          slot: slot,
          isSelf: slot.boundToTerminal(selfTerminalId),
          device: _deviceFor(slot),
          versionOutdated: _versionOutdated(slot),
          lanDirect: _lanDirect,
          controlled: _deskflowControlled.contains(slot.id),
          deskflowBusy: _deskflowBusySlots.contains(slot.id),
          deskflowError: _deskflowErrors[slot.id] ?? '',
          onControlledChanged: slot.boundToTerminal(selfTerminalId)
              ? null
              : (value) => unawaited(_toggleDeskflow(slot, value)),
          onRustdeskConnect: () => unawaited(_connectRustdesk(slot)),
          onTap: () => unawaited(_showSlotActions(slot)),
        ),
      if (_hasCredentials)
        for (var i = 0; i < satelliteRemaining; i++)
          _EmptySlotCard(
            key: ValueKey<String>('empty-$i'),
            scheme: scheme,
            busy: _busy,
            onAdd: () => unawaited(_createSlot()),
          ),
      for (final slot in satelliteRevokedSlots)
        _SatelliteSlotCard(
          key: ValueKey<String>('satellite-${slot.id}'),
          slot: slot,
          isSelf: slot.boundToTerminal(selfTerminalId),
          device: _deviceFor(slot),
          versionOutdated: _versionOutdated(slot),
          lanDirect: _lanDirect,
          onTap: () => unawaited(_showSlotActions(slot)),
        ),
    ];
    return Padding(
      padding: AppSpacing.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: '分身',
            subtitle: '账号下的分身实例：选择实现、分配平台、下发安装',
            actions: <PageHeaderAction>[
              if (noSlots)
                PageHeaderAction(
                  label: '预置常用分身',
                  icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                  onPressed: _busy ? null : () => unawaited(_preset()),
                ),
              PageHeaderAction(
                label: '重新探测',
                icon: const Icon(Icons.refresh_rounded, size: 16),
                onPressed: () => unawaited(_refreshNetwork()),
              ),
              PageHeaderAction(
                label: '能力手册',
                icon: const Icon(Icons.menu_book_outlined, size: 16),
                onPressed: () => unawaited(_openCapabilityDocs()),
              ),
              PageHeaderAction(
                label: '新增分身',
                icon: const Icon(Icons.add_rounded, size: 16),
                primary: true,
                onPressed: _busy || !_hasCredentials || _quota.isFull
                    ? null
                    : () => unawaited(_createSlot()),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xxl),
          Expanded(
            child: ListView(
              key: const PageStorageKey<String>('terminal-platforms-list'),
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              children: [
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.only(bottom: AppSpacing.md),
                    child: Center(
                      child: AppLoadingIndicator(
                        size: AppLoadingSize.md,
                        strokeWidth: 2,
                      ),
                    ),
                  ),
                if (_error.isNotEmpty)
                  _ErrorBanner(
                    scheme: scheme,
                    message: '读取终端实例失败：$_error',
                    onRetry: () => unawaited(_load()),
                  ),
                if (_credentialUnreadable)
                  _InfoBanner(
                    scheme: scheme,
                    icon: Icons.key_off_outlined,
                    text:
                        '本机已配对，但终端凭据读不出来：请检查系统钥匙串后重启，'
                        '不要删除 chat/credentials.json 重新配对。',
                  ),
                if (!_loading && !_credentialUnreadable && !_hasCredentials)
                  _InfoBanner(
                    scheme: scheme,
                    icon: Icons.cloud_off_outlined,
                    text:
                        '本机还没有终端凭据：先在「智能对话」页接入，'
                        '回来后这里才会显示各平台的实例。',
                  ),
                if (noSlots) _EmptyStateCard(scheme: scheme),
                if (_hasCredentials && _chat != null)
                  _LocalCloudBar(
                    scheme: scheme,
                    connected: _cloudConnected,
                    onConnect: () => unawaited(_chat!.connect()),
                  ),
                if (widget.networkSupervisor != null)
                  NetworkChannelsPanel(supervisor: widget.networkSupervisor!),
                if (_hasCredentials && _chat != null && _selfIsPrimary)
                  _ControlLeaseBar(
                    scheme: scheme,
                    holderLabel: _controlHolderLabel,
                    holdsControl: _selfHoldsControl,
                    holderOnline: _chat?.control.holderOnline ?? false,
                    connected: _cloudConnected,
                  ),
                _SectionLabel(
                  scheme: scheme,
                  icon: Icons.computer_rounded,
                  text: '主终端席位',
                  description:
                      '两个主终端槽位固定占一行：桌面主终端在左、移动主终端在右。'
                      '对应设备登录账号后自动显示实例（移动槽位可能是 Android 或鸿蒙）；'
                      '未登录时只显示空槽位，不显示在线状态。',
                ),
                _PrimarySlotRow(
                  desktop: _PrimarySlotCard(
                    scheme: scheme,
                    icon: Icons.computer_rounded,
                    title: '桌面主终端',
                    emptyHint: '这个槽位还没有终端接入：在桌面设备上登录账号后会自动显示。',
                    platformLabel: desktopPrimarySlots.isEmpty
                        ? ''
                        : desktopPrimarySlots.first.groupingPlatformLabel,
                    children: [
                      for (final slot in desktopPrimarySlots)
                        _instanceTile(
                          slot,
                          isPrimary: true,
                          holderTerminalId: holderTerminalId,
                          holderOnline: holderOnline,
                          selfTerminalId: selfTerminalId,
                          serverUrl: serverUrl,
                        ),
                    ],
                  ),
                  mobile: _PrimarySlotCard(
                    scheme: scheme,
                    icon: Icons.smartphone_rounded,
                    title: '移动主终端',
                    emptyHint: '这个槽位还没有终端接入：在手机（Android / 鸿蒙）上登录账号后会自动显示。',
                    platformLabel: mobilePrimarySlots.isEmpty
                        ? ''
                        : mobilePrimarySlots.first.groupingPlatformLabel,
                    children: [
                      for (final slot in mobilePrimarySlots)
                        _instanceTile(
                          slot,
                          isPrimary: true,
                          holderTerminalId: holderTerminalId,
                          holderOnline: holderOnline,
                          selfTerminalId: selfTerminalId,
                          serverUrl: serverUrl,
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                _SectionLabel(
                  scheme: scheme,
                  icon: Icons.devices_other_rounded,
                  text: '分身网格',
                  description:
                      '勾选分身卡片上的「键鼠被控」即用主端键鼠控制该分身（Deskflow，需同一局域网，'
                      '主端键鼠仍正常控制本机，移到屏幕边缘才切入分身）；同一时刻只接管一台，'
                      '勾选其他分身会自动切换目标；'
                      '「远程桌面」按需用 RustDesk 连接已登记设备号的分身（画面 + 键鼠）。'
                      '点空席位的「添加分身」新建实例，生成安装命令后由分身设备接入，负责执行任务。',
                ),
                if (_hasCredentials &&
                    (satelliteActiveSlots.isNotEmpty || _artifacts.isNotEmpty))
                  SatelliteVersionBar(
                    rollups: rollupPlatformVersions(
                      artifacts: _artifacts,
                      devices: <SatelliteVersionEntry>[
                        for (final slot in satelliteActiveSlots)
                          (platform: slot.platform, versionLabel: slot.version),
                      ],
                    ),
                    artifactsAvailable: _artifactsAvailable,
                  ),
                _SlotGrid(children: satelliteCells),
                const SizedBox(height: AppSpacing.sm),
                _InfoBanner(
                  scheme: scheme,
                  icon: Icons.info_outline_rounded,
                  text:
                      '一个分身实现对应一份可分发的分身程序，实例是账号下的席位：'
                      '主终端负责解析、派发与审批（移动主终端固定优先为控制器），'
                      '分身实例负责执行任务。实现声明支持的平台与架构，新建时选定后不可更换；'
                      '产物 SHA256 属于实现，下载时校验。点主终端行展开配对与操作，'
                      '点分身卡片弹出安装与操作，实现、版本等身份信息在「详情」里。',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _hubLinkTransportText(Map<String, dynamic> peer) {
  final raw = peer['transports'];
  if (raw is! List) {
    return '';
  }
  return <String>[
    for (final item in raw)
      if (item is String && item.trim().isNotEmpty)
        item.trim() == 'lan'
            ? 'LAN'
            : item.trim() == 'relay'
            ? '中转'
            : item.trim(),
  ].join(' / ');
}

class _HubServiceStatusCard extends StatelessWidget {
  const _HubServiceStatusCard({
    required this.scheme,
    required this.connected,
    required this.hubId,
    required this.onConnect,
  });

  final ColorScheme scheme;
  final bool connected;
  final String hubId;
  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) {
    final color = connected
        ? AppColors.success(scheme)
        : AppColors.warning(scheme);
    final id = hubId.trim();
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.hub_outlined, size: 18, color: color),
          const AppGap.sm(),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  connected ? '主终端服务运行中' : '主终端服务未运行',
                  style: AppTextStyles.bodyStrong(scheme),
                ),
                const AppGap.xxs(),
                Text(
                  connected
                      ? (id.isEmpty ? '主终端 Hub 已就绪。' : 'Hub ID：$id')
                      : '请先启动主终端服务（登录自启或运行部署脚本）。',
                  style: AppTextStyles.small(scheme),
                ),
              ],
            ),
          ),
          if (!connected)
            TextButton(onPressed: onConnect, child: const Text('重新连接')),
        ],
      ),
    );
  }
}

/// Hub 模式下为某个分身暂存的安装命令（join code + 命令/短链 + 过期时间）。
class _HubSatelliteInstallEntry {
  const _HubSatelliteInstallEntry({
    required this.joinCode,
    required this.command,
    required this.expiresAt,
    this.installPageUrl = '',
  });

  final String joinCode;
  final String command;
  final DateTime expiresAt;

  /// 安装页地址（`/i/<code>`，仅 macOS / Linux 短链模式）：浏览器打开可
  /// 复制命令、粘贴终端输出上报失败信息。
  final String installPageUrl;

  Duration get remaining {
    final left = expiresAt.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }
}

class _HubSatelliteFormResult {
  const _HubSatelliteFormResult({
    required this.label,
    required this.platform,
    required this.arch,
    required this.approvalMode,
  });

  final String label;
  final String platform;
  final String arch;
  final String approvalMode;
}

class _HubSatelliteDialog extends StatefulWidget {
  const _HubSatelliteDialog();

  @override
  State<_HubSatelliteDialog> createState() => _HubSatelliteDialogState();
}

class _HubSatelliteDialogState extends State<_HubSatelliteDialog> {
  static const Map<String, String> _platformLabels = <String, String>{
    'macos': 'macOS',
    'linux': 'Linux',
    'windows': 'Windows',
  };

  static const Map<String, String> _archLabels = <String, String>{
    '': '不限',
    'arm64': 'arm64',
    'x64': 'x64',
  };

  static const Map<String, String> _defaultLabels = <String, String>{
    'macos': 'Mac mini',
    'linux': '云服务器',
    'windows': 'Windows 分身',
  };

  final TextEditingController _labelController = TextEditingController();
  String _platform = 'macos';
  String _arch = '';
  String _error = '';

  @override
  void dispose() {
    _labelController.dispose();
    super.dispose();
  }

  void _submit() {
    var label = _labelController.text.trim();
    if (label.isEmpty) {
      label = _defaultLabels[_platform] ?? '';
    }
    if (label.isEmpty) {
      setState(() => _error = '请填写分身名称');
      return;
    }
    Navigator.of(context).pop(
      _HubSatelliteFormResult(
        label: label,
        platform: _platform,
        arch: _arch,
        approvalMode: 'confirm',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('添加分身'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            TextField(
              key: const ValueKey<String>('hub-satellite-label'),
              controller: _labelController,
              autofocus: true,
              decoration: InputDecoration(
                labelText: '名称',
                hintText: _defaultLabels[_platform],
              ),
              onSubmitted: (_) => _submit(),
            ),
            const AppGap.sm(),
            DropdownButtonFormField<String>(
              key: const ValueKey<String>('hub-satellite-platform'),
              initialValue: _platform,
              decoration: const InputDecoration(labelText: '平台'),
              items: <DropdownMenuItem<String>>[
                for (final entry in _platformLabels.entries)
                  DropdownMenuItem<String>(
                    value: entry.key,
                    child: Text(entry.value),
                  ),
              ],
              onChanged: (value) {
                if (value != null) {
                  setState(() {
                    _platform = value;
                    _error = '';
                  });
                }
              },
            ),
            const AppGap.sm(),
            DropdownButtonFormField<String>(
              key: const ValueKey<String>('hub-satellite-arch'),
              initialValue: _arch,
              decoration: const InputDecoration(labelText: '架构'),
              items: <DropdownMenuItem<String>>[
                for (final entry in _archLabels.entries)
                  DropdownMenuItem<String>(
                    value: entry.key,
                    child: Text(entry.value),
                  ),
              ],
              onChanged: (value) {
                if (value != null) {
                  setState(() => _arch = value);
                }
              },
            ),
            if (_error.isNotEmpty) ...<Widget>[
              const AppGap.xs(),
              Text(
                _error,
                style: AppTextStyles.small(scheme)
                    .copyWith(color: AppColors.danger(scheme)),
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey<String>('hub-satellite-submit'),
          onPressed: _submit,
          child: const Text('添加'),
        ),
      ],
    );
  }
}

class _HubSatellitesSection extends StatelessWidget {
  const _HubSatellitesSection({
    required this.scheme,
    required this.resolution,
    required this.satellites,
    required this.loading,
    required this.loaded,
    required this.error,
    required this.actionError,
    required this.commands,
    required this.busy,
    required this.onAdd,
    required this.onGenerate,
    required this.onRotate,
    required this.onRevoke,
    required this.onRestore,
    required this.onRemove,
    required this.onRetry,
  });

  final ColorScheme scheme;
  final HubPairResolution resolution;
  final List<Map<String, dynamic>> satellites;
  final bool loading;
  final bool loaded;
  final String error;
  final String actionError;
  final Map<String, _HubSatelliteInstallEntry> commands;
  final bool busy;
  final VoidCallback onAdd;
  final ValueChanged<Map<String, dynamic>> onGenerate;
  final ValueChanged<Map<String, dynamic>> onRotate;
  final ValueChanged<String> onRevoke;
  final ValueChanged<String> onRestore;
  final void Function(String id, String label) onRemove;
  final VoidCallback onRetry;

  Future<void> _copyCommand(BuildContext context, String command) async {
    try {
      await Clipboard.setData(ClipboardData(text: command));
      if (context.mounted) {
        context.showAppMessage('安装 / 配对命令已复制，可在目标设备执行。');
      }
    } on Object catch (error) {
      if (context.mounted) {
        context.showAppError('复制失败：$error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final options = resolution.options;
    final extras = <String>[
      if (options != null && options.relayUrl.isNotEmpty) 'relay 中继',
      if (options != null && options.backupUrl.isNotEmpty) '云端备份',
      if (options != null && options.blobStageUrl.isNotEmpty) 'R2 临时投递',
    ];
    return Container(
      key: const ValueKey<String>('hub-satellites-card'),
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.devices_rounded,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
              const AppGap.sm(),
              Expanded(
                child: Text('分身', style: AppTextStyles.bodyStrong(scheme)),
              ),
              FilledButton.tonalIcon(
                key: const ValueKey<String>('hub-add-satellite'),
                onPressed: busy ? null : onAdd,
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('添加分身'),
              ),
            ],
          ),
          const AppGap.xs(),
          if (options == null)
            Text(
              resolution.guidance,
              key: const ValueKey<String>('hub-install-pair-guidance'),
              style: AppTextStyles.small(scheme),
            )
          else
            Text(
              '一台分身对应一台设备：添加分身并生成安装命令，'
              '命令内含一次性安装码与 Hub 配对码'
              '${extras.isEmpty ? '' : '，并透传 ${extras.join(' / ')} 可选参数'}。',
              style: AppTextStyles.small(scheme),
            ),
          if (error.isNotEmpty && satellites.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: _ErrorBanner(
                scheme: scheme,
                message: '刷新分身列表失败：$error',
                onRetry: onRetry,
              ),
            ),
          if (actionError.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: _ErrorBanner(
                scheme: scheme,
                message: actionError,
                onRetry: onRetry,
              ),
            ),
          const AppGap.sm(),
          if (loading && !loaded)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.md),
              child: Center(
                child: AppLoadingIndicator(
                  size: AppLoadingSize.md,
                  strokeWidth: 2,
                ),
              ),
            )
          else if (error.isNotEmpty && satellites.isEmpty)
            _ErrorBanner(
              scheme: scheme,
              message: '读取分身列表失败：$error',
              onRetry: onRetry,
            )
          else if (satellites.isEmpty)
            Text(
              '还没有分身：点「添加分身」创建后生成安装命令，在空白设备上执行即可接入。',
              style: AppTextStyles.small(scheme),
            )
          else
            for (final satellite in satellites)
              _HubSatelliteTile(
                key: ValueKey<String>('hub-satellite-${satellite['id'] ?? ''}'),
                scheme: scheme,
                satellite: satellite,
                entry: commands['${satellite['id'] ?? ''}'.trim()],
                busy: busy,
                onGenerate: () => onGenerate(satellite),
                onRotate: () => onRotate(satellite),
                onRevoke: () => onRevoke('${satellite['id'] ?? ''}'.trim()),
                onRestore: () => onRestore('${satellite['id'] ?? ''}'.trim()),
                onRemove: () => onRemove(
                  '${satellite['id'] ?? ''}'.trim(),
                  _satelliteLabel(satellite),
                ),
                onCopy: (command) => unawaited(_copyCommand(context, command)),
              ),
          if (options != null) ...<Widget>[
            const AppGap.sm(),
            Material(
              type: MaterialType.transparency,
              child: Theme(
                data: Theme.of(context)
                    .copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  key: const PageStorageKey<String>('hub-manual-pair'),
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: EdgeInsets.zero,
                  expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                  title: Text(
                    '手动配对（目标设备已装分身时）',
                    style: AppTextStyles.small(scheme),
                  ),
                  children: <Widget>[
                    Text(
                      '仅目标设备已装分身且 Hub 已手动加过该设备公钥时可用：',
                      style: AppTextStyles.small(scheme),
                    ),
                    const AppGap.xs(),
                    PageStorage(
                      key: const PageStorageKey<String>('hub-manual-pair-cmd'),
                      bucket: PageStorageBucket(),
                      child: Container(
                        padding: const EdgeInsets.all(AppSpacing.sm),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(AppRadii.sm),
                        ),
                        child: SelectableText(
                          options.pairCommand(),
                          key: const ValueKey<String>(
                            'hub-install-pair-command',
                          ),
                          style: AppTextStyles.code(scheme),
                        ),
                      ),
                    ),
                    const AppGap.xs(),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        key: const ValueKey<String>('hub-install-pair-copy'),
                        onPressed: () => unawaited(
                          _copyCommand(context, options.pairCommand()),
                        ),
                        icon: const Icon(Icons.copy_rounded, size: 16),
                        label: const Text('复制命令'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

String _satelliteLabel(Map<String, dynamic> satellite) {
  final label = '${satellite['label'] ?? ''}'.trim();
  if (label.isNotEmpty) {
    return label;
  }
  final name = '${satellite['name'] ?? ''}'.trim();
  if (name.isNotEmpty) {
    return name;
  }
  final id = '${satellite['id'] ?? ''}'.trim();
  return id.isEmpty ? '未命名分身' : id;
}

class _HubSatelliteTile extends StatefulWidget {
  const _HubSatelliteTile({
    super.key,
    required this.scheme,
    required this.satellite,
    required this.entry,
    required this.busy,
    required this.onGenerate,
    required this.onRotate,
    required this.onRevoke,
    required this.onRestore,
    required this.onRemove,
    required this.onCopy,
  });

  final ColorScheme scheme;
  final Map<String, dynamic> satellite;
  final _HubSatelliteInstallEntry? entry;
  final bool busy;
  final VoidCallback onGenerate;
  final VoidCallback onRotate;
  final VoidCallback onRevoke;
  final VoidCallback onRestore;
  final VoidCallback onRemove;
  final ValueChanged<String> onCopy;

  @override
  State<_HubSatelliteTile> createState() => _HubSatelliteTileState();
}

class _HubSatelliteTileState extends State<_HubSatelliteTile> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant _HubSatelliteTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry?.expiresAt != widget.entry?.expiresAt ||
        oldWidget.entry?.joinCode != widget.entry?.joinCode) {
      _syncTicker();
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  void _syncTicker() {
    _ticker?.cancel();
    _ticker = null;
    final entry = widget.entry;
    if (entry == null || entry.remaining == Duration.zero) {
      return;
    }
    _ticker = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted ||
          widget.entry == null ||
          widget.entry!.remaining == Duration.zero) {
        timer.cancel();
        _ticker = null;
      }
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    final satellite = widget.satellite;
    final id = '${satellite['id'] ?? ''}'.trim();
    final label = _satelliteLabel(satellite);
    final platform = '${satellite['platform'] ?? ''}'.trim();
    final arch = '${satellite['arch'] ?? ''}'.trim();
    final state = '${satellite['state'] ?? ''}'.trim();
    final version = '${satellite['version'] ?? ''}'.trim();
    final revoked = state == 'revoked' || satellite['revoked'] == true;
    final online = !revoked && satellite['online'] == true && state == 'online';
    final stateLabel = switch (state) {
      'pending_install' => '待安装',
      'pending_join' => '待接入',
      'online' => '在线',
      'offline' => '离线',
      'revoked' => '已撤销',
      _ => online ? '在线' : (revoked ? '已撤销' : '离线'),
    };
    final stateColor = revoked
        ? scheme.onSurfaceVariant
        : state == 'online'
        ? AppColors.success(scheme)
        : state == 'offline'
        ? AppColors.warning(scheme)
        : scheme.onSurfaceVariant;
    final transports = _hubLinkTransportText(satellite);
    final meta = <String>[
      if (platform.isNotEmpty) platform,
      if (arch.isNotEmpty) arch,
    ].join(' · ');
    final entry = widget.entry;
    final remaining = entry?.remaining ?? Duration.zero;
    final expired = entry != null && remaining == Duration.zero;
    final canShowCommand = entry != null && !expired;
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                online
                    ? Icons.devices_rounded
                    : revoked
                    ? Icons.block_rounded
                    : Icons.devices_other_rounded,
                size: 18,
                color: stateColor,
              ),
              const AppGap.sm(),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            label,
                            style: AppTextStyles.cardTitle(scheme),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const AppGap.xs(),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                            vertical: AppSpacing.xxs,
                          ),
                          decoration: BoxDecoration(
                            color: stateColor.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(AppRadii.pill),
                            border: Border.all(
                              color: stateColor.withValues(alpha: 0.25),
                            ),
                          ),
                          child: Text(
                            stateLabel,
                            key: ValueKey<String>('hub-satellite-state-$id'),
                            style: AppTextStyles.caption(scheme).copyWith(
                              color: stateColor,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (meta.isNotEmpty) ...<Widget>[
                      const AppGap.xxs(),
                      Text(meta, style: AppTextStyles.small(scheme)),
                    ],
                    const AppGap.xxs(),
                    Text(
                      <String>[
                        '版本：${version.isEmpty ? '—' : version}',
                        if (online)
                          transports.isEmpty ? '在线传输：在线' : '在线传输：$transports'
                        else if (state == 'offline')
                          '在线传输：无',
                      ].join(' · '),
                      style: AppTextStyles.small(scheme),
                    ),
                    if (id.isNotEmpty) ...<Widget>[
                      const AppGap.xxs(),
                      Text('分身 ID：$id', style: AppTextStyles.small(scheme)),
                    ],
                    if (entry != null) ...<Widget>[
                      const AppGap.xxs(),
                      Text(
                        expired
                            ? '安装命令已过期，请换一条。'
                            : '配对码 ${entry.joinCode} · '
                                  '${twoDigits(remaining.inMinutes)}:'
                                  '${twoDigits(remaining.inSeconds % 60)} 后失效',
                        key: ValueKey<String>('hub-satellite-expiry-$id'),
                        style: AppTextStyles.small(scheme).copyWith(
                          color: expired
                              ? AppColors.danger(scheme)
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const AppGap.sm(),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              FilledButton.tonalIcon(
                key: ValueKey<String>('hub-satellite-generate-$id'),
                onPressed: widget.busy || revoked
                    ? null
                    : (entry == null ? widget.onGenerate : widget.onRotate),
                icon: const Icon(Icons.qr_code_2_rounded, size: 16),
                label: Text(
                  entry == null ? '生成安装命令' : (expired ? '重新生成' : '换一条'),
                ),
              ),
              if (!revoked && state != 'pending_install')
                TextButton.icon(
                  key: ValueKey<String>('hub-satellite-revoke-$id'),
                  onPressed: widget.busy ? null : widget.onRevoke,
                  icon: const Icon(Icons.block_rounded, size: 16),
                  label: const Text('撤销'),
                ),
              if (revoked)
                TextButton.icon(
                  key: ValueKey<String>('hub-satellite-restore-$id'),
                  onPressed: widget.busy ? null : widget.onRestore,
                  icon: const Icon(Icons.restore_rounded, size: 16),
                  label: const Text('恢复'),
                ),
              TextButton.icon(
                key: ValueKey<String>('hub-satellite-remove-$id'),
                onPressed: widget.busy ? null : widget.onRemove,
                icon: const Icon(Icons.delete_outline_rounded, size: 16),
                label: const Text('移除'),
              ),
            ],
          ),
          if (canShowCommand) ...<Widget>[
            const AppGap.xs(),
            if (entry.installPageUrl.isNotEmpty) ...<Widget>[
              Container(
                key: ValueKey<String>('hub-satellite-page-$id'),
                padding: const EdgeInsets.all(AppSpacing.sm),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(AppRadii.sm),
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.35),
                  ),
                ),
                child: SelectableText(
                  entry.installPageUrl,
                  key: ValueKey<String>('hub-satellite-page-url-$id'),
                  style: AppTextStyles.code(scheme),
                ),
              ),
              const AppGap.xs(),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: ValueKey<String>('hub-satellite-page-copy-$id'),
                  onPressed: () => widget.onCopy(entry.installPageUrl),
                  icon: const Icon(Icons.link_rounded, size: 16),
                  label: const Text('复制安装页链接'),
                ),
              ),
              Text(
                '在目标分身设备上用浏览器打开安装页，可复制安装命令、粘贴终端输出上报失败信息。',
                key: ValueKey<String>('hub-satellite-page-hint-$id'),
                style: AppTextStyles.small(scheme)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ] else ...<Widget>[
              Container(
                padding: const EdgeInsets.all(AppSpacing.sm),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(AppRadii.sm),
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.35),
                  ),
                ),
                child: SelectableText(
                  entry.command,
                  key: ValueKey<String>('hub-satellite-command-$id'),
                  style: AppTextStyles.code(scheme),
                ),
              ),
              const AppGap.xs(),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: ValueKey<String>('hub-satellite-copy-$id'),
                  onPressed: () => widget.onCopy(entry.command),
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text('复制安装命令'),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _HubPeerLinkTile extends StatelessWidget {
  const _HubPeerLinkTile({required this.scheme, required this.peer});

  final ColorScheme scheme;
  final Map<String, dynamic> peer;

  @override
  Widget build(BuildContext context) {
    final id = '${peer['peerId'] ?? ''}'.trim();
    final name = '${peer['name'] ?? ''}'.trim();
    final label = name.isNotEmpty ? name : (id.isEmpty ? '未命名终端' : id);
    final kind = '${peer['kind'] ?? ''}'.trim();
    final platform = '${peer['platform'] ?? ''}'.trim();
    final revoked = peer['revoked'] == true;
    final online = !revoked && peer['online'] == true;
    final transports = _hubLinkTransportText(peer);
    final pillText = revoked
        ? '已撤销'
        : online
        ? '在线'
        : '未连接主终端';
    final pillColor = revoked
        ? scheme.onSurfaceVariant
        : online
        ? AppColors.success(scheme)
        : AppColors.warning(scheme);
    final meta = <String>[
      if (platform.isNotEmpty) platform,
      if (kind.isNotEmpty) kind,
    ].join(' · ');
    return Container(
      key: ValueKey<String>('hub-peer-link-$id'),
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(
            online ? Icons.link_rounded : Icons.link_off_rounded,
            size: 18,
            color: pillColor,
          ),
          const AppGap.sm(),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(label, style: AppTextStyles.cardTitle(scheme)),
                const AppGap.xxs(),
                Text(
                  id.isEmpty ? 'peerId 缺失' : '设备 ID：$id',
                  style: AppTextStyles.small(scheme),
                ),
                if (meta.isNotEmpty) ...<Widget>[
                  const AppGap.xxs(),
                  Text(meta, style: AppTextStyles.small(scheme)),
                ],
                const AppGap.xs(),
                Text(
                  online
                      ? (transports.isEmpty ? '链路：在线' : '链路：在线 · $transports')
                      : (revoked ? '链路：已撤销' : '链路：未连接主终端'),
                  style: AppTextStyles.small(scheme),
                ),
              ],
            ),
          ),
          const AppGap.sm(),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xxs,
            ),
            decoration: BoxDecoration(
              color: pillColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadii.pill),
              border: Border.all(color: pillColor.withValues(alpha: 0.25)),
            ),
            child: Text(
              pillText,
              style: AppTextStyles.caption(scheme)
                  .copyWith(color: pillColor, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

/// 本机的云端连接状态：在线判定读的是服务端心跳，没连上时本机也会显示离线，
/// 所以这里单独把「云端连接」摆出来，避免「我坐在这台机器前，它却说离线」。
class _LocalCloudBar extends StatelessWidget {
  const _LocalCloudBar({
    required this.scheme,
    required this.connected,
    required this.onConnect,
  });

  final ColorScheme scheme;
  final bool connected;
  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) {
    final color = connected
        ? AppColors.success(scheme)
        : AppColors.warning(scheme);
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            connected ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
            size: 18,
            color: color,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              connected
                  ? '本机云端已连接：这一行的心跳正常，其他终端能看到本机在线。'
                  : '本机云端未连接：在线判定读的是服务端心跳，没连上时'
                        '本机这一行也会显示离线。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (!connected)
            TextButton(onPressed: onConnect, child: const Text('连接云端')),
        ],
      ),
    );
  }
}

/// 控制权横幅：显示当前控制器（移动主终端固定优先）；不提供手动接管/移交/让出。
///
/// 两台主终端同时在线时，只有激活（持权）的一台负责解析、派发与审批；
/// 另一台保持聊天与待机。激活者在线时只能由它主动移交给在线继任；
/// 激活者离线后待机端才能接管（或等宽限后自动接棒）。
class _ControlLeaseBar extends StatelessWidget {
  const _ControlLeaseBar({
    required this.scheme,
    required this.holderLabel,
    required this.holdsControl,
    required this.holderOnline,
    required this.connected,
  });

  final ColorScheme scheme;
  final String holderLabel;
  final bool holdsControl;
  final bool holderOnline;
  final bool connected;

  @override
  Widget build(BuildContext context) {
    final accent = holdsControl ? scheme.primary : scheme.outline;
    final String text;
    if (holdsControl) {
      text =
          '本机是当前控制器：任务解析、派发与审批由本机处理；'
          '移动主终端上线后会自动接管，本机可切换为分身模式。';
    } else if (holderLabel.isEmpty) {
      text =
          '当前没有在线控制器：移动主终端上线时优先由移动主终端控制，'
          '否则由桌面主终端控制。';
    } else if (!holderOnline) {
      text = '「$holderLabel」当前不在线；在线主终端按「移动优先、桌面其次」自动接管控制权。';
    } else {
      text =
          '「$holderLabel」正在控制（移动主终端固定为控制器）；'
          '本机为待机主终端，只保留聊天。';
    }
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            holdsControl
                ? Icons.verified_user_outlined
                : Icons.supervisor_account_outlined,
            size: 18,
            color: accent,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (!connected)
            Text(
              '未连接',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.outline,
              ),
            ),
        ],
      ),
    );
  }
}

/// 主终端两个槽位固定占一行：桌面在左占 2/3、移动在右占 1/3。
///
/// 窄窗口放不下时退化为上下两行，避免移动槽位被挤成细条。
class _PrimarySlotRow extends StatelessWidget {
  const _PrimarySlotRow({required this.desktop, required this.mobile});

  final Widget desktop;
  final Widget mobile;

  @override
  Widget build(BuildContext context) {
    const gap = AppSpacing.md;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 680) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              desktop,
              const SizedBox(height: gap),
              mobile,
            ],
          );
        }
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(flex: 2, child: desktop),
              const SizedBox(width: gap),
              Expanded(flex: 1, child: mobile),
            ],
          ),
        );
      },
    );
  }
}

/// 一个主终端槽位：登录后显示实例（含实际平台），未登录只显示空槽位、不显示在线状态。
class _PrimarySlotCard extends StatelessWidget {
  const _PrimarySlotCard({
    required this.scheme,
    required this.icon,
    required this.title,
    required this.emptyHint,
    required this.children,
    this.platformLabel = '',
  });

  final ColorScheme scheme;
  final IconData icon;
  final String title;
  final String emptyHint;

  /// 已经接入时显示的实际平台名（Android / 鸿蒙 / Windows 等）。
  final String platformLabel;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final hasContent = children.isNotEmpty;
    return Material(
      color: scheme.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(icon, size: 20, color: scheme.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.bodyStrong(scheme),
                  ),
                ),
                if (hasContent && platformLabel.isNotEmpty)
                  _PlatformTag(
                    text: platformLabel,
                    color: scheme.onSurfaceVariant,
                    background: scheme.onSurfaceVariant.withValues(alpha: 0.08),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            if (!hasContent)
              Text(
                emptyHint,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  height: 1.5,
                  color: scheme.onSurfaceVariant,
                ),
              )
            else
              for (var index = 0; index < children.length; index++) ...[
                if (index > 0)
                  Divider(
                    height: 1,
                    color: scheme.outlineVariant.withValues(alpha: 0.3),
                  ),
                children[index],
              ],
          ],
        ),
      ),
    );
  }
}

/// 分身网格：一行最多 4 个槽位，窗口变窄时按可用宽度收列。
///
/// 所有卡片使用同一高度，只是内容不同（实例 / 空席位），网格始终整齐。
class _SlotGrid extends StatelessWidget {
  const _SlotGrid({required this.children});

  final List<Widget> children;

  static const double cardHeight = 190;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (children.isEmpty) return const SizedBox.shrink();
        const gap = AppSpacing.md;
        const minCardWidth = 220.0;
        var columns = (constraints.maxWidth / (minCardWidth + gap)).floor();
        if (columns < 1) columns = 1;
        if (columns > 4) columns = 4;
        final cardWidth =
            (constraints.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final child in children)
              SizedBox(width: cardWidth, height: cardHeight, child: child),
          ],
        );
      },
    );
  }
}

/// 分身卡片：只展示摘要与「被控」复选框，点卡片其余区域弹出安装、配对与操作。
class _SatelliteSlotCard extends StatelessWidget {
  const _SatelliteSlotCard({
    super.key,
    required this.slot,
    required this.isSelf,
    required this.device,
    required this.versionOutdated,
    this.lanDirect = LanDirectSnapshot.none,
    this.controlled = false,
    this.deskflowBusy = false,
    this.deskflowError = '',
    this.onControlledChanged,
    this.onRustdeskConnect,
    required this.onTap,
  });

  final TerminalSlot slot;
  final bool isSelf;
  final ChatDeviceStatus? device;
  final bool versionOutdated;
  final LanDirectSnapshot lanDirect;
  final bool controlled;

  /// 正在等待分身回执（启动 / 停止中），此时卡片显示过渡状态且禁用重复点击。
  final bool deskflowBusy;

  /// 键鼠被控最近一次失败说明；空串表示没有失败需要提示。
  final String deskflowError;

  final ValueChanged<bool>? onControlledChanged;
  final VoidCallback? onRustdeskConnect;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final live = slot.isOnline;
    // 在线绿底、离线红底：一眼区分，不再只靠一个小圆点。
    final accent = live ? AppColors.success(scheme) : AppColors.danger(scheme);
    final cardBackground = accent.withValues(alpha: 0.09);
    final cardBorder = accent.withValues(alpha: 0.42);
    final hint = isSelf
        ? (live ? '' : '本机这一行的心跳来自服务端：云端没连接时这里也会显示离线。')
        : slotNextStepHint(slot);
    final readiness = complexTaskReadinessOf(
      device,
      hasDialogEngine: _dialogEngineEnabled(context),
    );
    final showReadiness = !isSelf && live;
    final missingDeskflow =
        showReadiness &&
        device != null &&
        device!.apps.isNotEmpty &&
        !_TerminalPlatformsPageState._hasDeskflowInstalled(device!);
    final summary = deskflowBusy
        ? (controlled ? '正在通知分身启动键鼠被控，等待分身回执…' : '正在通知分身停止键鼠被控…')
        : (!controlled && deskflowError.isNotEmpty
              ? deskflowError
              : (hint.isNotEmpty
                    ? hint
                    : (showReadiness && !readiness.isReady
                          ? readiness.advice
                          : '点击查看安装、配对与详情。')));
    final statusColor = deskflowBusy
        ? AppColors.warning(scheme)
        : (!controlled && deskflowError.isNotEmpty
              ? AppColors.danger(scheme)
              : scheme.onSurfaceVariant);
    final channels = <_ChannelStatus>[
      _cloudChannelStatus(slot),
      _lanChannelStatus(slot, lanDirect),
      _sshChannelStatus(slot),
    ];
    return Material(
      color: cardBackground,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        side: BorderSide(color: cardBorder),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: accent,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      slot.deviceName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.bodyLarge,
                        fontWeight: FontWeight.w600,
                        color: live || isSelf
                            ? scheme.onSurface
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: scheme.outline,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  if (slot.platformLabel.isNotEmpty)
                    _PlatformTag(
                      text: slot.platformLabel,
                      color: scheme.onSurfaceVariant,
                      background: scheme.onSurfaceVariant.withValues(
                        alpha: 0.08,
                      ),
                    ),
                  _PlatformTag(
                    text: isSelf
                        ? (live ? '在线' : '云端未连接')
                        : slotStateLabel(slot),
                    color: accent,
                    background: accent.withValues(alpha: 0.1),
                  ),
                  if (isSelf)
                    _PlatformTag(
                      text: '本机',
                      color: scheme.primary,
                      background: scheme.primary.withValues(alpha: 0.1),
                    ),
                  if (showReadiness && !readiness.isReady)
                    _PlatformTag(
                      text: readiness.label,
                      color: AppColors.warning(scheme),
                      background: AppColors.warning(scheme)
                          .withValues(alpha: 0.1),
                    ),
                  if (versionOutdated)
                    _PlatformTag(
                      text: '版本落后',
                      color: AppColors.warning(scheme),
                      background: AppColors.warning(scheme)
                          .withValues(alpha: 0.1),
                    ),
                  if (missingDeskflow)
                    _PlatformTag(
                      text: '未装 Deskflow',
                      color: AppColors.warning(scheme),
                      background: AppColors.warning(scheme)
                          .withValues(alpha: 0.1),
                    ),
                  if (deskflowBusy)
                    _PlatformTag(
                      text: controlled ? '被控启动中…' : '被控停止中…',
                      color: AppColors.warning(scheme),
                      background: AppColors.warning(scheme)
                          .withValues(alpha: 0.1),
                    )
                  else ...[
                    if (controlled)
                      _PlatformTag(
                        text: '键鼠被控中',
                        color: scheme.primary,
                        background: scheme.primary.withValues(alpha: 0.1),
                      )
                    else if (deskflowError.isNotEmpty)
                      _PlatformTag(
                        text: '被控失败',
                        color: AppColors.danger(scheme),
                        background: AppColors.danger(scheme)
                            .withValues(alpha: 0.1),
                      ),
                  ],
                ],
              ),
              const SizedBox(height: 6),
              _ChannelStatusRow(scheme: scheme, channels: channels),
              if (onControlledChanged != null) ...<Widget>[
                const SizedBox(height: 6),
                _TakeoverRow(
                  scheme: scheme,
                  controlled: controlled,
                  busy: deskflowBusy,
                  onControlledChanged: (value) =>
                      onControlledChanged?.call(value),
                  rustdeskPeerId: slot
                      .extraValue(TerminalExtraDialog.rustdeskKey)
                      .trim(),
                  onRustdeskConnect: onRustdeskConnect,
                ),
              ],
              const SizedBox(height: 6),
              Expanded(
                child: Tooltip(
                  message: deskflowError.isEmpty ? summary : deskflowError,
                  child: Text(
                    summary,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      height: 1.45,
                      color: statusColor,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 卡片上的「接管方式」：键鼠被控（Deskflow 常驻开关）与远程桌面（RustDesk 按需连接）。
class _TakeoverRow extends StatelessWidget {
  const _TakeoverRow({
    required this.scheme,
    required this.controlled,
    required this.onControlledChanged,
    required this.rustdeskPeerId,
    this.busy = false,
    this.onRustdeskConnect,
  });

  final ColorScheme scheme;
  final bool controlled;
  final bool busy;
  final ValueChanged<bool> onControlledChanged;
  final String rustdeskPeerId;
  final VoidCallback? onRustdeskConnect;

  @override
  Widget build(BuildContext context) {
    final hasRustdesk = rustdeskPeerId.isNotEmpty;
    return Row(
      children: <Widget>[
        Expanded(
          child: Tooltip(
            message: busy
                ? '正在等待分身回执，完成前不能重复操作'
                : controlled
                ? '已开启键鼠被控：主端键盘鼠标可移入这台分身操作；'
                      '同一时刻只接管一台，勾选其他分身会自动切换'
                : '勾选后主端键盘鼠标可移入这台分身操作（Deskflow，同一局域网）；'
                      '同一时刻只接管一台；主端键鼠仍正常控制本机',
            child: InkWell(
              onTap: busy ? null : () => onControlledChanged(!controlled),
              borderRadius: BorderRadius.circular(AppRadii.sm),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: Checkbox(
                      value: controlled,
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onChanged: busy
                          ? null
                          : (value) => onControlledChanged(value ?? false),
                    ),
                  ),
                  const SizedBox(width: 2),
                  Flexible(
                    child: Text(
                      '键鼠被控',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        fontWeight: FontWeight.w500,
                        color: busy
                            ? scheme.outline
                            : controlled
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
        Flexible(
          child: Tooltip(
            message: hasRustdesk
                ? '用 RustDesk 连接这台分身（画面 + 键鼠，按需发起；'
                      '分身侧需运行 RustDesk 并允许连接）'
                : '未登记 RustDesk 设备号：点开卡片，在「更多 → 注册信息」填写',
            child: TextButton.icon(
              onPressed: hasRustdesk ? onRustdeskConnect : null,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                minimumSize: const Size(0, 28),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: TextStyle(fontSize: AppTextSizes.small),
              ),
              icon: const Icon(Icons.desktop_windows_outlined, size: 14),
              label: Text(
                hasRustdesk ? '远程桌面' : '未登记设备号',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 分身卡片的弹窗：安装命令、配对码、远程会话与全部操作都在这里。
class _SatelliteSlotDialog extends StatelessWidget {
  const _SatelliteSlotDialog({
    required this.slot,
    required this.serverUrl,
    required this.code,
    required this.invite,
    required this.busy,
    required this.isSelf,
    required this.device,
    required this.complexTasks,
    required this.versionCheck,
    required this.onOpenComplexTask,
    required this.onDetails,
    required this.onEdit,
    required this.onPair,
    required this.onRegenerate,
    required this.onPairAgain,
    required this.onUnbind,
    required this.onRevive,
    required this.onDelete,
    required this.onReissue,
    required this.onRegisterExtra,
    required this.onRustdeskConnect,
    this.onAppAction,
    this.catalog,
    this.chat,
  });

  final TerminalSlot slot;
  final String serverUrl;
  final PairingCode? code;
  final EnrollInvite? invite;
  final bool busy;
  final bool isSelf;
  final ChatDeviceStatus? device;
  final List<_ComplexTaskEntry> complexTasks;
  final DeviceVersionCheck versionCheck;
  final ValueChanged<String>? onOpenComplexTask;
  final VoidCallback onDetails;
  final VoidCallback onEdit;
  final VoidCallback onPair;
  final VoidCallback onRegenerate;
  final VoidCallback onPairAgain;
  final VoidCallback onUnbind;
  final VoidCallback onRevive;
  final VoidCallback onDelete;
  final VoidCallback onReissue;
  final VoidCallback onRegisterExtra;
  final VoidCallback onRustdeskConnect;

  /// 派发应用安装 / 更新 / 卸载；null 表示当前不提供应用管理。
  final Future<String?> Function(String actionId, Map<String, dynamic> args)?
  onAppAction;

  /// 应用目录；弹窗不在 AppScope 之下，由调用方注入。
  final AppCatalogStore? catalog;

  /// 聊天控制器：应用页用它订阅任务进度，显示安装结果。
  final ChatController? chat;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final live = slot.isOnline;
    final accent = live || isSelf
        ? scheme.primary
        : slot.isPairing || slot.isUnclaimed
        ? AppColors.warning(scheme)
        : scheme.outline;
    final hint = isSelf
        ? (live ? '' : '本机这一行的心跳来自服务端：云端没连接时这里也会显示离线。')
        : slotNextStepHint(slot);
    final readiness = complexTaskReadinessOf(
      device,
      hasDialogEngine: _dialogEngineEnabled(context),
    );
    final showReadiness = !isSelf && live;
    final expected = ExpectedArtifact.fromExtra(slot.extra);
    final planButtonLabel = slot.isUnclaimed ? '生成一键安装命令' : '生成新配对码';
    final shortLinkInstall =
        slot.platform == 'macos' || slot.platform == 'linux';
    return _SlotDialogShell(
      title: slot.deviceName,
      accent: accent,
      appsSection: _appsTab(),
      overview: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              if (slot.platformLabel.isNotEmpty)
                _PlatformTag(
                  text: slot.platformLabel,
                  color: scheme.onSurfaceVariant,
                  background: scheme.onSurfaceVariant.withValues(alpha: 0.08),
                ),
              _PlatformTag(
                text: isSelf ? (live ? '在线' : '云端未连接') : slotStateLabel(slot),
                color: accent,
                background: accent.withValues(alpha: 0.1),
              ),
              if (isSelf)
                _PlatformTag(
                  text: '本机',
                  color: scheme.primary,
                  background: scheme.primary.withValues(alpha: 0.1),
                ),
              if (showReadiness && !readiness.isReady)
                _PlatformTag(
                  text: readiness.label,
                  color: AppColors.warning(scheme),
                  background: AppColors.warning(scheme).withValues(alpha: 0.1),
                ),
            ],
          ),
          if (hint.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              hint,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          if (showReadiness && !readiness.isReady) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              readiness.advice,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.5,
                color: AppColors.warning(scheme),
              ),
            ),
          ],
          if (versionCheck.state == SatelliteVersionState.mismatch) ...[
            const SizedBox(height: AppSpacing.sm),
            Container(
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: BoxDecoration(
                color: AppColors.warning(scheme).withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(AppRadii.sm),
                border: Border.all(
                  color: AppColors.warning(scheme).withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(
                    Icons.system_update_alt_rounded,
                    size: 16,
                    color: AppColors.warning(scheme),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      versionCheck.message,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        height: 1.45,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (complexTasks.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            _ComplexTasksSection(
              tasks: complexTasks,
              onOpen: onOpenComplexTask,
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          if (invite != null)
            EnrollInstallPanel(
              invite: invite!,
              slotLabel: slot.deviceName,
              serverUrl: serverUrl,
              busy: busy,
              onRegenerate: onRegenerate,
            )
          else if (code != null)
            InstallCommandPanel(
              code: code!,
              slotLabel: slot.deviceName,
              serverUrl: serverUrl,
              platform: slot.platform,
              arch: expected?.arch ?? '',
              busy: busy,
              onRegenerate: onRegenerate,
            )
          else if (slot.canPair)
            Container(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(AppRadii.md),
                border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: 0.35),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(
                        Icons.terminal_rounded,
                        size: 16,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Text(
                          '一键安装',
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    slot.platformReady
                        ? (shortLinkInstall
                              ? '生成一条一次性短链安装命令；在目标机器手敲或复制执行，即可自动上报机器信息、下载、安装并配对。'
                              : '生成配对码后会把配对码内嵌进安装命令；在目标机器执行即可自动下载、安装并配对。')
                        : (slot.platformReason.isEmpty
                              ? '该平台暂不支持一键安装命令，可以生成配对码后手动配对。'
                              : slot.platformReason),
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      height: 1.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Tooltip(
                      message: slot.platformReady
                          ? ''
                          : (slot.platformReason.isEmpty
                                ? '该平台暂无无头 Agent'
                                : slot.platformReason),
                      child: FilledButton.tonalIcon(
                        onPressed: busy || !slot.platformReady ? null : onPair,
                        icon: const Icon(Icons.qr_code_2_rounded, size: 16),
                        label: Text(
                          slot.platformReady ? planButtonLabel : '平台未实现',
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            )
          else
            Text(
              '需要重新安装这台设备时，先点下方「重新配对」生成新的安装命令。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          const SizedBox(height: AppSpacing.sm),
          _SlotActions(
            slot: slot,
            busy: busy,
            isSelf: isSelf,
            hasCode: code != null,
            onDetails: onDetails,
            onEdit: onEdit,
            onPair: onPair,
            onRegenerate: onRegenerate,
            onPairAgain: onPairAgain,
            onUnbind: onUnbind,
            onRevive: onRevive,
            onDelete: onDelete,
            onReissue: onReissue,
            onRegisterExtra: onRegisterExtra,
            onRustdeskConnect: onRustdeskConnect,
          ),
        ],
      ),
    );
  }

  /// 「应用」标签页；本机、没有设备或不能派发时不出现。
  Widget? _appsTab() {
    final target = device;
    final dispatch = onAppAction;
    if (isSelf || target == null || dispatch == null) {
      return null;
    }
    final platform = target.platform.isNotEmpty
        ? target.platform
        : slot.platform;
    return SatelliteAppsTab(
      device: target,
      platform: platform,
      catalog: catalog,
      chat: chat,
      onDispatch: dispatch,
    );
  }
}

/// 分身弹窗外壳：标题 + 单页内容（概况在上、已安装应用网格在下）+ 关闭。
///
/// 概况与应用合并成同一滚动页；分身没有可管理的应用时只展示概况。
class _SlotDialogShell extends StatelessWidget {
  const _SlotDialogShell({
    required this.title,
    required this.accent,
    required this.overview,
    required this.appsSection,
  });

  final String title;
  final Color accent;
  final Widget overview;
  final Widget? appsSection;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final section = appsSection;
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600, maxHeight: 680),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xxl,
                AppSpacing.xl,
                AppSpacing.xxl,
                AppSpacing.md,
              ),
              child: Row(
                children: <Widget>[
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: accent,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      title,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.title,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.xxl,
                  AppSpacing.xs,
                  AppSpacing.xxl,
                  AppSpacing.md,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    overview,
                    if (section != null) ...<Widget>[
                      const SizedBox(height: AppSpacing.lg),
                      section,
                    ],
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xxl,
                AppSpacing.sm,
                AppSpacing.xxl,
                AppSpacing.lg,
              ),
              child: Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('关闭'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 分身分组的空席位卡：账号还有空闲席位时的「添加分身」入口。
class _EmptySlotCard extends StatelessWidget {
  const _EmptySlotCard({
    super.key,
    required this.scheme,
    required this.busy,
    required this.onAdd,
  });

  final ColorScheme scheme;
  final bool busy;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: scheme.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.add_circle_outline_rounded,
                  size: 20,
                  color: scheme.outline,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    '空席位',
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.bodyStrong(scheme),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Expanded(
              child: Text(
                '还没有设备占用：点「添加分身」占住席位，再生成安装命令接入。',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  height: 1.45,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                onPressed: busy ? null : onAdd,
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('添加分身'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 终端页的分段标题：平台组名 + 这一组实例的模型说明。
class _SectionLabel extends StatelessWidget {
  const _SectionLabel({
    required this.scheme,
    required this.icon,
    required this.text,
    this.description = '',
  });

  final ColorScheme scheme;
  final IconData icon;
  final String text;
  final String description;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm, top: AppSpacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: 16, color: scheme.onSurfaceVariant),
              const SizedBox(width: AppSpacing.sm),
              Text(
                text,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          if (description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 24, top: 2),
              child: Text(
                description,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  height: 1.5,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.82),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 主终端实例行：状态 + 身份 + 唯一该做的下一步 + 配对码面板（点行展开）。
class _InstanceTile extends StatelessWidget {
  const _InstanceTile({
    required this.scheme,
    required this.slot,
    required this.serverUrl,
    required this.isSelf,
    this.isActivePrimary = false,
    this.isStandbyPrimary = false,
    required this.busy,
    required this.code,
    required this.device,
    required this.complexTasks,
    required this.expanded,
    required this.onToggleExpanded,
    required this.onOpenComplexTask,
    required this.onDetails,
    required this.onEdit,
    required this.onPair,
    required this.onRegenerate,
    required this.onPairAgain,
    required this.onUnbind,
    required this.onRevive,
    required this.onDelete,
    required this.onReissue,
    required this.onRegisterExtra,
    required this.onRustdeskConnect,
  });

  final ColorScheme scheme;
  final TerminalSlot slot;

  /// Worker 地址：配对串与二维码里带的就是它。
  final String serverUrl;
  final bool isSelf;

  /// 主终端实例的激活 / 待机状态；分身实例始终为 false。
  final bool isActivePrimary;
  final bool isStandbyPrimary;

  final bool busy;
  final PairingCode? code;
  final ChatDeviceStatus? device;

  /// 挂在这台执行终端下的远程应用会话；点一项就回到原有会话。
  final List<_ComplexTaskEntry> complexTasks;

  /// 是否展开；闭合时只留「名称 + 状态 + 上次在线」这一行。
  final bool expanded;
  final VoidCallback onToggleExpanded;
  final ValueChanged<String>? onOpenComplexTask;
  final VoidCallback onDetails;
  final VoidCallback onEdit;
  final VoidCallback onPair;
  final VoidCallback onRegenerate;
  final VoidCallback onPairAgain;
  final VoidCallback onUnbind;
  final VoidCallback onRevive;
  final VoidCallback onDelete;
  final VoidCallback onReissue;
  final VoidCallback onRegisterExtra;
  final VoidCallback onRustdeskConnect;

  @override
  Widget build(BuildContext context) {
    final live = slot.isOnline;
    // 状态点与行底色：在线绿、离线红，和分身卡片保持同一套红绿语义。
    final accent = live ? AppColors.success(scheme) : AppColors.danger(scheme);
    final hint = isSelf
        ? (live ? '' : '本机这一行的心跳来自服务端：云端没连接时这里也会显示离线。')
        : slotNextStepHint(slot);
    // 「在线」与「能执行远程应用会话」分开显示：在线只说明有连接，无头 Agent
    // 同样在线但不能 app.invoke。两处都读同一份判定，避免各说各话。
    final readiness = complexTaskReadinessOf(
      device,
      hasDialogEngine: _dialogEngineEnabled(context),
    );
    final showReadiness = !isSelf && !slot.isPrimary && live;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadii.sm),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // 缩略行：名称 + 标签 + 状态 + 上次在线。整行可点，展开后才看详情与操作。
          InkWell(
            onTap: onToggleExpanded,
            borderRadius: BorderRadius.circular(AppRadii.sm),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
              child: Row(
                children: <Widget>[
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: accent,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Wrap(
                      spacing: AppSpacing.xs,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        Text(
                          slot.deviceName,
                          style: TextStyle(
                            fontSize: AppTextSizes.body,
                            fontWeight: isSelf ? FontWeight.w600 : null,
                            color: live || isSelf
                                ? scheme.onSurface
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                        if (isSelf)
                          _PlatformTag(
                            text: '本机',
                            color: scheme.primary,
                            background: scheme.primary.withValues(alpha: 0.1),
                          ),
                        if (isActivePrimary)
                          _PlatformTag(
                            text: '激活',
                            color: scheme.primary,
                            background: scheme.primary.withValues(alpha: 0.12),
                          )
                        else if (isStandbyPrimary)
                          _PlatformTag(
                            text: '待机',
                            color: scheme.onSurfaceVariant,
                            background: scheme.onSurfaceVariant.withValues(
                              alpha: 0.08,
                            ),
                          ),
                        Text(
                          isSelf
                              ? (live ? '在线' : '云端未连接')
                              : slotStateLabel(slot),
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            fontWeight: FontWeight.w600,
                            color: accent,
                          ),
                        ),
                        if (showReadiness && !readiness.isReady)
                          _PlatformTag(
                            text: readiness.label,
                            color: AppColors.warning(scheme),
                            background: AppColors.warning(scheme)
                                .withValues(alpha: 0.1),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xxs),
                  Icon(
                    expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 18,
                    color: scheme.outline,
                  ),
                ],
              ),
            ),
          ),
          if (expanded) ...[
            if (hint.isNotEmpty)
              Padding(
                // 和名称左对齐：状态点 7 + 间距 8 = 15。
                padding: const EdgeInsets.only(left: 15, top: 2),
                child: Text(
                  hint,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    height: 1.5,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
                  ),
                ),
              ),
            if (showReadiness && !readiness.isReady)
              Padding(
                padding: const EdgeInsets.only(left: 15, top: 4),
                child: Text(
                  readiness.advice,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    height: 1.5,
                    color: AppColors.warning(scheme).withValues(alpha: 0.95),
                  ),
                ),
              ),
            if (code != null)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: PairingCodePanel(
                  code: code!,
                  slotLabel: slot.deviceName,
                  serverUrl: serverUrl,
                  busy: busy,
                  onRegenerate: onRegenerate,
                ),
              ),
            if (complexTasks.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 15, top: AppSpacing.sm),
                child: _ComplexTasksSection(
                  tasks: complexTasks,
                  onOpen: onOpenComplexTask,
                ),
              ),
            const SizedBox(height: AppSpacing.xs),
            _SlotActions(
              slot: slot,
              busy: busy,
              isSelf: isSelf,
              hasCode: code != null,
              onDetails: onDetails,
              onEdit: onEdit,
              onPair: onPair,
              onRegenerate: onRegenerate,
              onPairAgain: onPairAgain,
              onUnbind: onUnbind,
              onRevive: onRevive,
              onDelete: onDelete,
              onReissue: onReissue,
              onRegisterExtra: onRegisterExtra,
              onRustdeskConnect: onRustdeskConnect,
            ),
          ],
        ],
      ),
    );
  }
}

/// 实例下挂的远程应用会话：点一行回到原会话（复用，不新建）。
class _ComplexTasksSection extends StatelessWidget {
  const _ComplexTasksSection({required this.tasks, this.onOpen});

  final List<_ComplexTaskEntry> tasks;
  final ValueChanged<String>? onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final canOpen = onOpen != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '远程应用会话',
          style: TextStyle(
            fontSize: AppTextSizes.small,
            fontWeight: FontWeight.w600,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.xxs),
        for (final task in tasks)
          InkWell(
            onTap: canOpen ? () => onOpen!(task.id) : null,
            borderRadius: BorderRadius.circular(AppRadii.sm),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: <Widget>[
                  Icon(
                    Icons.rocket_launch_outlined,
                    size: 15,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          task.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            color: scheme.onSurface,
                          ),
                        ),
                        if (task.subtitle.isNotEmpty)
                          Text(
                            task.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: AppTextSizes.caption,
                              color: scheme.onSurfaceVariant.withValues(
                                alpha: 0.85,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (canOpen)
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 16,
                      color: scheme.outline,
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// 主终端行与分身弹窗共用的一排操作按钮。
class _SlotActions extends StatelessWidget {
  const _SlotActions({
    required this.slot,
    required this.busy,
    required this.isSelf,
    required this.hasCode,
    required this.onDetails,
    required this.onEdit,
    required this.onPair,
    required this.onRegenerate,
    required this.onPairAgain,
    required this.onUnbind,
    required this.onRevive,
    required this.onDelete,
    required this.onReissue,
    required this.onRegisterExtra,
    required this.onRustdeskConnect,
  });

  final TerminalSlot slot;
  final bool busy;
  final bool isSelf;
  final bool hasCode;
  final VoidCallback onDetails;
  final VoidCallback onEdit;
  final VoidCallback onPair;
  final VoidCallback onRegenerate;
  final VoidCallback onPairAgain;
  final VoidCallback onUnbind;
  final VoidCallback onRevive;
  final VoidCallback onDelete;
  final VoidCallback onReissue;
  final VoidCallback onRegisterExtra;
  final VoidCallback onRustdeskConnect;

  /// 已登记 RustDesk 设备号时才给连接按钮；离线也能发起（对方不在线会失败，
  /// 但那是 RustDesk 自己的提示，比按钮直接灰掉更容易理解）。
  bool get _canRustdesk =>
      slot.extraValue(TerminalExtraDialog.rustdeskKey).isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final actions = <Widget>[];
    // 配对、注册信息、远程连接与实例维护统一收进「更多」，避免一排按钮。
    if (!isSelf && slot.isRevoked) {
      actions.add(
        _primaryButton(
          icon: Icons.restore_rounded,
          label: '恢复',
          onPressed: busy ? null : onRevive,
        ),
      );
    }
    actions.add(_detailsButton());
    actions.add(_moreMenu());
    return Align(
      alignment: Alignment.centerRight,
      child: Wrap(
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xs,
        alignment: WrapAlignment.end,
        children: actions,
      ),
    );
  }

  Widget _primaryButton({
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
  }) {
    return FilledButton.tonalIcon(
      style: FilledButton.styleFrom(
        visualDensity: VisualDensity.compact,
        minimumSize: const Size(0, 32),
        padding: const EdgeInsets.symmetric(horizontal: 12),
      ),
      onPressed: onPressed,
      icon: Icon(icon, size: 16),
      label: Text(label),
    );
  }

  Widget _detailsButton() {
    return TextButton.icon(
      onPressed: onDetails,
      icon: const Icon(Icons.info_outline_rounded, size: 15),
      label: const Text('详情'),
    );
  }

  /// 配对、注册信息、远程控制与实例维护统一收进这里，按「接入 / 连接 / 维护」分组。
  Widget _moreMenu() {
    final pairLabel = slot.isUnclaimed ? '生成安装命令' : '换一条码';
    return PopupMenuButton<String>(
      tooltip: '更多操作',
      enabled: !busy,
      icon: const Icon(Icons.more_horiz_rounded, size: 18),
      onSelected: (value) {
        switch (value) {
          case 'pair':
            onPair();
          case 'regenerate':
            onRegenerate();
          case 'pairAgain':
            onPairAgain();
          case 'registerExtra':
            onRegisterExtra();
          case 'rustdesk':
            onRustdeskConnect();
          case 'edit':
            onEdit();
          case 'reissue':
            onReissue();
          case 'unbind':
            onUnbind();
          case 'revive':
            onRevive();
          case 'delete':
            onDelete();
        }
      },
      itemBuilder: (context) {
        final items = <PopupMenuEntry<String>>[];
        void add(
          String value,
          IconData icon,
          String label, {
          bool enabled = true,
        }) {
          items.add(
            PopupMenuItem<String>(
              value: value,
              enabled: enabled,
              child: _MenuAction(icon: icon, label: label),
            ),
          );
        }

        void divider() {
          if (items.isNotEmpty) {
            items.add(const PopupMenuDivider());
          }
        }

        // 接入：未绑定先配对，已绑定重配或换码。
        if (!isSelf && !slot.isRevoked) {
          if (slot.isUnclaimed && !hasCode) {
            add(
              'pair',
              Icons.qr_code_2_rounded,
              slot.platformReady ? pairLabel : '配对 · 平台未实现',
              enabled: slot.platformReady,
            );
          } else if (slot.isPairing || hasCode) {
            add('regenerate', Icons.refresh_rounded, '换一条码');
          } else {
            add('pairAgain', Icons.link_rounded, '重新配对');
          }
        }

        // 注册信息与远程控制：只对已绑定、未停用的实例提供。
        if (slot.claimed && !slot.isRevoked) {
          divider();
          add('registerExtra', Icons.tune_rounded, '注册信息');
          if (_canRustdesk) {
            add('rustdesk', Icons.desktop_windows_outlined, 'RustDesk 连接');
          }
        }

        // 实例维护。
        divider();
        if (slot.isRevoked) {
          add('delete', Icons.delete_outline_rounded, '删除实例');
          return items;
        }
        add(
          'edit',
          isSelf
              ? Icons.drive_file_rename_outline_rounded
              : Icons.edit_outlined,
          isSelf ? '改名称' : '编辑实例',
        );
        if (isSelf) {
          return items;
        }
        if (slot.claimed) {
          add('reissue', Icons.key_outlined, '重新签发凭据');
          add('unbind', Icons.link_off_outlined, '解绑设备');
        }
        add('delete', Icons.delete_outline_rounded, '删除实例');
        return items;
      },
    );
  }
}

/// 实例行里展示的一条远程应用会话：只带展示所需的摘要，点击按 id 回到会话。
class _ComplexTaskEntry {
  const _ComplexTaskEntry({
    required this.id,
    required this.name,
    required this.subtitle,
  });

  final String id;
  final String name;
  final String subtitle;
}

class _MenuAction extends StatelessWidget {
  const _MenuAction({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Icon(icon, size: 16),
        const SizedBox(width: AppSpacing.sm),
        Text(label),
      ],
    );
  }
}

/// 一个实例都没有时的说明卡：解释实例是什么，操作入口在页头。
class _EmptyStateCard extends StatelessWidget {
  const _EmptyStateCard({required this.scheme});

  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '还没有任何终端实例',
            style: TextStyle(
              fontSize: AppTextSizes.body,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '一个实例 = 一个终端席位，都归属当前账号：主终端实例由登录领取，'
            '分身实例用主终端生成的一次性安装命令接入。',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              height: 1.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 设备信息弹窗：只读展示，不提供任何会改动设备的操作。
class _DeviceInfoDialog extends StatelessWidget {
  const _DeviceInfoDialog({
    required this.slot,
    required this.platform,
    this.device,
    this.lanDirect = LanDirectSnapshot.none,
    this.latest,
    this.versionCheck,
  });

  final TerminalSlot slot;
  final TerminalPlatform platform;

  /// 房间推送里的设备快照：只用于补充远程应用会话就绪状态。
  final ChatDeviceStatus? device;

  /// 局域网直连通道快照：只用于展示增强通道状态。
  final LanDirectSnapshot lanDirect;

  /// 该平台最新 agent 产物；读不到时为 null。
  final SatelliteArtifact? latest;

  /// 设备版本与最新产物的对齐结论；与 CLI 共用同一套纯函数。
  final DeviceVersionCheck? versionCheck;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hint = slotNextStepHint(slot);
    // 「在线」与「能执行远程应用会话」是两个维度：详情里也按同一份判定说明，
    // 避免用户看到在线却不知道为什么建不了远程应用会话。
    final readiness = device == null
        ? null
        : complexTaskReadinessOf(
            device,
            hasDialogEngine: _dialogEngineEnabled(context),
          );
    final rows = <(String, String)>[
      ('状态', slotStateLabel(slot)),
      if (!slot.isPrimary)
        ('云端通道', _cloudChannelStatus(slot).label.replaceFirst('云端 ', '')),
      if (!slot.isPrimary)
        (
          '局域网直连',
          _lanChannelStatus(slot, lanDirect).label.replaceFirst('直连 ', ''),
        ),
      if (!slot.isPrimary)
        ('SSH 维护', _sshChannelStatus(slot).label.replaceFirst('SSH ', '')),
      if (!slot.isPrimary && slot.sshReady) ('SSH 目标', slot.sshTarget),
      if (!slot.isPrimary && slot.sshFingerprint.trim().isNotEmpty)
        ('SSH 指纹', slot.sshFingerprint.trim()),
      if (!slot.isPrimary && slot.sshNote.trim().isNotEmpty)
        ('SSH 说明', slot.sshNote.trim()),
      ('别名', slot.deviceName),
      ('主机名', slot.hostnameLabel),
      ('IP', slot.addressDetail),
      ('平台', '${platform.label} · ${platform.role.label}'),
      if (!slot.isPrimary) ('分身实现', satelliteImplementationLabel(slot.implId)),
      if (!slot.isPrimary) ('架构', satelliteArchLabel(slot.arch)),
      ('版本', slot.version.trim().isEmpty ? '未知' : 'v${slot.version.trim()}'),
      if (!slot.isPrimary) ('构建日期', _buildDateLabel(slot.version)),
      if (!slot.isPrimary && latest != null)
        ('最新产物', '${latest!.shortSha} · ${PlatformArtifacts.stamp(latest!)}'),
      if (!slot.isPrimary && latest != null)
        ('版本对齐', versionCheck?.message ?? '未知'),
      ('审批模式', slot.approvalModeLabel),
      ('自动批准写操作', slot.allowWriteAuto ? '允许（仅自动审批生效）' : '不允许'),
      ('自动批准 L2', slot.allowMediumAuto ? '允许' : '不允许'),
      ('聊天通道', slot.chatEnabled ? '开' : '关'),
      (
        '最后在线',
        slot.lastSeenAt == null ? '从未上线' : formatDateTime(slot.lastSeenAt!),
      ),
      ('名称来源', slot.displayName.trim().isEmpty ? '未知' : slot.displayName),
      ('终端 ID', slot.terminalId ?? '未知'),
      ('实例 ID', slot.id),
      if (!slot.platformReady)
        (
          '平台状态',
          slot.platformReason.isEmpty ? '该平台暂无无头 Agent。' : slot.platformReason,
        ),
      if (!slot.isPrimary && readiness != null)
        ('远程应用会话', readiness.isReady ? '支持' : readiness.label),
      if (!slot.isPrimary && readiness != null && !readiness.isReady)
        ('原因', readiness.advice),
      if (hint.isNotEmpty) ('下一步', hint),
    ];
    return AlertDialog(
      title: Row(
        children: [
          Icon(
            slot.isOnline ? Icons.sensors_rounded : Icons.sensors_off_rounded,
            size: 20,
            color: slot.isOnline ? scheme.primary : scheme.outline,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              slot.deviceName,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.title,
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var index = 0; index < rows.length; index++) ...[
                if (index > 0) const SizedBox(height: AppSpacing.sm),
                _InfoRow(
                  scheme: scheme,
                  label: rows[index].$1,
                  value: rows[index].$2,
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.scheme,
    required this.label,
    required this.value,
  });

  final ColorScheme scheme;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 76,
          child: Text(label, style: AppTextStyles.small(scheme)),
        ),
        Expanded(
          child: SelectableText(value, style: AppTextStyles.body(scheme)),
        ),
      ],
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({
    required this.scheme,
    required this.message,
    required this.onRetry,
  });

  final ColorScheme scheme;
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.error.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: scheme.error),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.55,
                color: scheme.onSurface,
              ),
            ),
          ),
          TextButton(onPressed: onRetry, child: const Text('重试')),
        ],
      ),
    );
  }
}

class _PlatformTag extends StatelessWidget {
  const _PlatformTag({
    required this.text,
    required this.color,
    required this.background,
  });

  final String text;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

class _InfoBanner extends StatelessWidget {
  const _InfoBanner({
    required this.scheme,
    required this.text,
    this.icon = Icons.info_outline_rounded,
  });

  final ColorScheme scheme;
  final String text;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.55,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 设备详情里的构建日期：版本标签自带日期段（`0.1.0+sha.20261213`）。
/// 旧构建只报语义版本，明确显示「未上报」，不拿今天兜底。
String _buildDateLabel(String versionLabel) {
  final trimmed = versionLabel.trim();
  final date = buildDateOf(trimmed);
  if (date == null) {
    return trimmed.isEmpty ? '未知' : '未上报（旧构建）';
  }
  String two(int value) => value.toString().padLeft(2, '0');
  return '${date.year}-${two(date.month)}-${two(date.day)}';
}

import 'dart:async';
import 'dart:io';

import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:lgroup_app_kit/core/app_colors.dart';
import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/app_text_styles.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/chat/chat_controller.dart';
import 'package:lgroup_app_kit/services/hub/hub_chat_controller.dart';
import 'package:lgroup_app_kit/services/hub/hub_pairing_controller.dart';
import 'package:lgroup_app_kit/services/hub/hub_relay_defaults.dart';
import 'package:lgroup_app_kit/services/network/network_channel_supervisor.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';
import 'package:lgroup_app_kit/widgets/network_channels_panel.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';

import 'hub_install_code_client.dart';
import 'hub_install_pair_command.dart';

/// 终端（分身）：主终端中心化后的唯一入口，只维护 Hub 本地分身与信任。
///
/// 一台分身对应一台设备：添加分身后生成一次性安装命令（含 Hub 配对参数），
/// 目标设备执行后接入主终端 Hub；分身在线的 LAN / 中继链路与版本都由 Hub 统一维护。
/// 只有主终端能管理分身，本页因此只出现在主力端侧栏。
class TerminalPlatformsPage extends StatefulWidget {
  const TerminalPlatformsPage({
    super.key,
    required this.dataDirectory,
    this.chatService,
    this.networkSupervisor,
    this.account,
    this.onOpenAccount,
    this.installCodeClient,
    this.isActive = true,
  });

  /// 数据目录：Hub 配置与安装凭据读取都按它定位。
  final Directory dataDirectory;

  /// 主壳共享的 Hub 客户端（HubChatController），页面只读 Hub 分身与链路状态。
  final ChatController? chatService;

  /// 内置网络通道统一监督器；为空时不显示网络诊断卡片。
  final NetworkChannelSupervisor? networkSupervisor;

  /// 当前账号：用于生成安装命令时取本机终端凭据；测试可为空。
  final AccountController? account;

  /// 打开账号信息弹窗的入口。
  final VoidCallback? onOpenAccount;

  /// 申请云端安装码 / Hub 安装短链的客户端；测试注入 MockClient 的实例。
  final HubInstallCodeClient? installCodeClient;

  /// 是否是当前可见分区；不可见时不主动刷新。
  final bool isActive;

  @override
  State<TerminalPlatformsPage> createState() => _TerminalPlatformsPageState();
}

class _TerminalPlatformsPageState extends State<TerminalPlatformsPage>
    with WidgetsBindingObserver {
  /// Hub 配置（`config.json` 的 `hub` 区块）：用于可选 relay/backup 参数透传。
  Map<String, dynamic> _hubConfig = const <String, dynamic>{};

  /// Hub 模式下为分身暂存的安装命令：分身 id → join code / 命令 / 过期时间。
  final Map<String, _HubSatelliteInstallEntry> _hubSatelliteCommands =
      <String, _HubSatelliteInstallEntry>{};

  late final HubInstallCodeClient _installCodeClient =
      widget.installCodeClient ?? HubInstallCodeClient();

  bool _busy = false;

  HubPairingController? get _hubController =>
      widget.chatService is HubPairingController
      ? widget.chatService as HubPairingController
      : null;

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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.isActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        final hub = _hubController;
        final satellites = hub is HubSatelliteController ? hub : null;
        if (hub != null &&
            (_hubConfig.isEmpty ||
                (satellites != null && !satellites.hubSatellitesLoaded))) {
          unawaited(_refreshHubState());
        }
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        widget.isActive &&
        _hubController != null) {
      unawaited(_refreshHubState());
    }
  }

  @override
  void didUpdateWidget(covariant TerminalPlatformsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive && _hubController != null) {
      unawaited(_refreshHubState());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }


  HubPairResolution _resolveHubPairing(
    HubPairingController hub, {
    String relayUrlDefault = '',
    String relayTokenDefault = '',
  }) {
    final hubChat = hub is HubChatController ? hub : null;
    final terminal = widget.account?.terminal;
    final fallbackRelayUrl = relayUrlDefault.trim().isNotEmpty
        ? relayUrlDefault.trim()
        : (terminal == null
              ? ''
              : hubRelayUrlForServerUrl(terminal.serverUrl) ?? '');
    final fallbackRelayToken = relayTokenDefault.trim().isNotEmpty
        ? relayTokenDefault.trim()
        : (terminal?.token.trim() ?? '');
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
  Widget _buildHubMode(BuildContext context, HubPairingController hub) {
    return ListenableBuilder(
      listenable: hub,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final connected = hub.isConnected;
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
    final scheme = Theme.of(context).colorScheme;
    if (hub == null) {
      return Padding(
        padding: AppSpacing.pagePadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const PageHeader(
              title: '分身',
              subtitle: '主终端中心化：分身、信任与在线状态都由主终端 Hub 统一维护。',
            ),
            const SizedBox(height: AppSpacing.xxl),
            _InfoBanner(
              scheme: scheme,
              text: '主终端服务尚未就绪，请返回主界面等待连接后重试。',
            ),
          ],
        ),
      );
    }
    return _buildHubMode(context, hub);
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
class _InfoBanner extends StatelessWidget {
  const _InfoBanner({
    required this.scheme,
    required this.text,
  });

  final ColorScheme scheme;
  final String text;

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
          Icon(
            Icons.info_outline_rounded,
            size: 18,
            color: scheme.onSurfaceVariant,
          ),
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

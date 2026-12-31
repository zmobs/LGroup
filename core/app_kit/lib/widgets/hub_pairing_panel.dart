import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_colors.dart';
import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../core/app_text_styles.dart';
import '../core/design_tokens.dart';
import '../services/hub/hub_pairing_controller.dart';
import 'app_async_view.dart';
import 'app_loading.dart';
import 'empty_state.dart';

/// 主终端 Hub 的配对 / 信任管理面板：展示 Hub 公钥与配对引导、手动写入设备
/// pin、列出已配对终端（在线 / 传输 / 撤销）并支持撤销与移除。
///
/// 只依赖 [HubPairingController]；[HubChatController] 实现该接口，测试可注入
/// 轻量假实现。入口在 Hub 模式的设置页「主终端配对」分区。
class HubPairingPanel extends StatefulWidget {
  const HubPairingPanel({super.key, required this.controller});

  final HubPairingController controller;

  @override
  State<HubPairingPanel> createState() => _HubPairingPanelState();
}

class _HubPairingPanelState extends State<HubPairingPanel> {
  static const List<String> _kPeerKinds = <String>[
    'satellite',
    'ui',
    'mobile',
    'cli',
  ];

  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _peerIdController = TextEditingController();
  final TextEditingController _publicKeyController = TextEditingController();
  final TextEditingController _keyIdController = TextEditingController();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _platformController = TextEditingController();
  String _kind = 'satellite';
  bool _showRevoked = false;
  bool _pairBusy = false;
  bool _pairCodeBusy = false;
  Timer? _pairCodeTimer;
  int _pairCodePollTicks = 0;
  final Set<String> _busyPeers = <String>{};

  HubPairingCodeController? get _codeController {
    final controller = widget.controller;
    return controller is HubPairingCodeController ? controller : null;
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_handleControllerChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      if (!widget.controller.hubPeersLoaded) {
        unawaited(_refresh(connect: !widget.controller.isConnected));
      }
      _syncPairCodeTimer();
    });
  }

  @override
  void didUpdateWidget(covariant HubPairingPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleControllerChanged);
      widget.controller.addListener(_handleControllerChanged);
      if (!widget.controller.hubPeersLoaded) {
        unawaited(_refresh(connect: !widget.controller.isConnected));
      }
      _syncPairCodeTimer();
    }
  }

  @override
  void dispose() {
    _stopPairCodeTimer();
    widget.controller.removeListener(_handleControllerChanged);
    _peerIdController.dispose();
    _publicKeyController.dispose();
    _keyIdController.dispose();
    _nameController.dispose();
    _platformController.dispose();
    super.dispose();
  }

  void _handleControllerChanged() {
    if (!mounted) {
      return;
    }
    setState(() {});
    _syncPairCodeTimer();
  }

  DateTime? _pairCodeExpiresAt(Map<String, dynamic> code) {
    final rawMs = code['expiresAtMs'];
    if (rawMs is num) {
      return DateTime.fromMillisecondsSinceEpoch(rawMs.toInt());
    }
    final raw = code['expiresAt'];
    if (raw is String && raw.trim().isNotEmpty) {
      return DateTime.tryParse(raw.trim());
    }
    return null;
  }

  String _effectivePairStatus(Map<String, dynamic> code) {
    final status = '${code['status'] ?? 'pending'}'.trim().toLowerCase();
    if (status == 'approved') {
      return 'consumed';
    }
    if (status == 'pending' || status == 'joined') {
      final expiresAt = _pairCodeExpiresAt(code);
      if (expiresAt != null && !DateTime.now().isBefore(expiresAt)) {
        return 'expired';
      }
    }
    return status;
  }

  String _formatRemaining(Duration duration) {
    final total = duration.isNegative ? 0 : duration.inSeconds;
    final minutes = (total ~/ 60).toString().padLeft(2, '0');
    final seconds = (total % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  void _stopPairCodeTimer() {
    _pairCodeTimer?.cancel();
    _pairCodeTimer = null;
    _pairCodePollTicks = 0;
  }

  void _syncPairCodeTimer() {
    final code = _codeController?.hubPairCode;
    if (!mounted || code == null) {
      _stopPairCodeTimer();
      return;
    }
    final status = _effectivePairStatus(code);
    if (status != 'pending' && status != 'joined') {
      _stopPairCodeTimer();
      return;
    }
    if (_pairCodeTimer != null) {
      return;
    }
    _pairCodePollTicks = 0;
    _pairCodeTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) {
        _stopPairCodeTimer();
        return;
      }
      setState(() {});
      final current = _codeController?.hubPairCode;
      if (current == null) {
        _stopPairCodeTimer();
        return;
      }
      final currentStatus = _effectivePairStatus(current);
      if (currentStatus != 'pending' && currentStatus != 'joined') {
        _stopPairCodeTimer();
        return;
      }
      _pairCodePollTicks++;
      if (_pairCodePollTicks % 2 == 0) {
        unawaited(_pollPairStatus());
      }
    });
  }

  Future<void> _generatePairCode() async {
    final codeController = _codeController;
    if (codeController == null || _pairCodeBusy || codeController.hubPairBusy) {
      return;
    }
    codeController.clearHubPairError();
    setState(() => _pairCodeBusy = true);
    try {
      final result = await codeController.generateHubPairCode();
      if (!mounted) {
        return;
      }
      if (result == null) {
        final error = codeController.hubPairError?.trim() ?? '未知错误';
        AppLogger.instance.warn('Hub', '生成配对码失败：$error');
        context.showAppError('生成配对码失败：$error');
        return;
      }
      context.showAppMessage('已生成一次性配对码，请让目标设备凭码加入。');
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Hub',
        '生成配对码失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('生成配对码失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _pairCodeBusy = false);
        _syncPairCodeTimer();
      }
    }
  }

  Future<void> _pollPairStatus() async {
    final codeController = _codeController;
    if (codeController == null || !codeController.isConnected) {
      return;
    }
    final hadPeer = codeController.hubPairCode?['peer'] is Map;
    try {
      final result = await codeController.refreshHubPairStatus();
      if (!mounted) {
        return;
      }
      if (result == null) {
        final error = codeController.hubPairError?.trim() ?? '';
        if (error.isNotEmpty) {
          AppLogger.instance.warn('Hub', '查询配对码状态失败：$error');
        }
        return;
      }
      final status = _effectivePairStatus(result);
      if (status == 'consumed' && !hadPeer) {
        final peer = result['peer'];
        final name = peer is Map
            ? '${peer['name'] ?? peer['peerId'] ?? ''}'.trim()
            : '';
        context.showAppMessage(
          name.isEmpty ? '配对完成，设备已写入信任列表。' : '配对完成，已添加「$name」。',
        );
      }
      _syncPairCodeTimer();
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '查询配对码状态失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _cancelPairCode() async {
    final codeController = _codeController;
    if (codeController == null || _pairCodeBusy) {
      return;
    }
    setState(() => _pairCodeBusy = true);
    try {
      final ok = await codeController.cancelHubPairCode();
      if (!mounted) {
        return;
      }
      if (ok) {
        context.showAppMessage('已取消配对码。');
      } else {
        final error = codeController.hubPairError?.trim() ?? '';
        if (error.isNotEmpty) {
          context.showAppError('取消配对码失败：$error');
        }
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Hub',
        '取消配对码失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('取消配对码失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _pairCodeBusy = false);
        _syncPairCodeTimer();
      }
    }
  }

  Future<void> _copyPairCode(String code) async {
    if (code.trim().isEmpty) {
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: code.trim()));
      if (mounted) {
        context.showAppMessage('已复制配对码。');
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Hub',
        '复制配对码失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('复制失败：$error');
      }
    }
  }

  Future<void> _refresh({bool connect = false}) async {
    final controller = widget.controller;
    try {
      if (connect && !controller.isConnected) {
        await controller.connect();
      }
      await controller.refreshHubPeers(includeRevoked: _showRevoked);
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '刷新配对终端失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('刷新失败：$error');
      }
    }
  }

  Future<void> _copyPublicKey() async {
    final key = widget.controller.hubPublicKey.trim();
    if (key.isEmpty) {
      context.showAppError('Hub 公钥尚未就绪，请先连接主终端服务。');
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: key));
      if (mounted) {
        context.showAppMessage('已复制 Hub 公钥。');
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Hub',
        '复制 Hub 公钥失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('复制失败：$error');
      }
    }
  }

  static String _peerIdOf(Map<String, dynamic> peer) =>
      '${peer['peerId'] ?? ''}'.trim();

  static String _peerLabel(Map<String, dynamic> peer) {
    final name = '${peer['name'] ?? ''}'.trim();
    final id = _peerIdOf(peer);
    if (name.isNotEmpty) {
      return name;
    }
    return id.isEmpty ? '未命名终端' : id;
  }

  Future<void> _submitPair() async {
    if (_pairBusy) {
      return;
    }
    final form = _formKey.currentState;
    if (form == null || !form.validate()) {
      return;
    }
    final controller = widget.controller;
    controller.clearHubPeerActionError();
    setState(() => _pairBusy = true);
    try {
      final result = await controller.pairHubPeer(
        peerId: _peerIdController.text,
        kind: _kind,
        publicKey: _publicKeyController.text,
        keyId: _keyIdController.text,
        name: _nameController.text,
        platform: _platformController.text,
      );
      if (!mounted) {
        return;
      }
      if (result == null) {
        final error = controller.hubPeerActionError ?? '未知错误';
        AppLogger.instance.warn('Hub', '配对终端失败：$error');
        context.showAppError('配对失败：$error');
        return;
      }
      final label = _peerLabel(result);
      _peerIdController.clear();
      _publicKeyController.clear();
      _keyIdController.clear();
      _nameController.clear();
      _platformController.clear();
      _kind = 'satellite';
      context.showAppMessage('已配对待配对终端「$label」。');
      if (mounted) {
        setState(() {});
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Hub',
        '配对终端失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('配对失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _pairBusy = false);
      }
    }
  }

  Future<void> _revokePeer(Map<String, dynamic> peer) async {
    final id = _peerIdOf(peer);
    if (id.isEmpty || _busyPeers.contains(id)) {
      return;
    }
    final label = _peerLabel(peer);
    final confirmed = await showAppConfirm(
      context,
      title: '撤销「$label」的配对？',
      message: '撤销后该设备会立即断开且无法再连入主终端；记录会保留用于审计，之后可移除。',
      actionLabel: '撤销',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    final controller = widget.controller;
    controller.clearHubPeerActionError();
    setState(() => _busyPeers.add(id));
    try {
      final ok = await controller.revokeHubPeer(id);
      if (!mounted) {
        return;
      }
      if (ok) {
        context.showAppMessage('已撤销「$label」的配对。');
      } else {
        final error = controller.hubPeerActionError ?? '未知错误';
        AppLogger.instance.warn('Hub', '撤销配对终端失败：$error');
        context.showAppError('撤销失败：$error');
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Hub',
        '撤销配对终端失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('撤销失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busyPeers.remove(id));
      }
    }
  }

  Future<void> _removePeer(Map<String, dynamic> peer) async {
    final id = _peerIdOf(peer);
    if (id.isEmpty || _busyPeers.contains(id)) {
      return;
    }
    final label = _peerLabel(peer);
    final confirmed = await showAppConfirm(
      context,
      title: '移除「$label」的配对记录？',
      message: '会彻底删除该设备的信任 pin（含撤销记录），之后需重新配对才能接入；此操作无法恢复。',
      actionLabel: '移除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    final controller = widget.controller;
    controller.clearHubPeerActionError();
    setState(() => _busyPeers.add(id));
    try {
      final ok = await controller.removeHubPeer(id);
      if (!mounted) {
        return;
      }
      if (ok) {
        context.showAppMessage('已移除「$label」的配对记录。');
      } else {
        final error = controller.hubPeerActionError ?? '未知错误';
        AppLogger.instance.warn('Hub', '移除配对终端失败：$error');
        context.showAppError('移除失败：$error');
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Hub',
        '移除配对终端失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('移除失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busyPeers.remove(id));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildIdentityCard(scheme),
        const AppGap.lg(),
        _buildGuideCard(scheme),
        if (_codeController != null) ...<Widget>[
          const AppGap.lg(),
          _buildPairCodeCard(scheme),
        ],
        const AppGap.lg(),
        _buildPairFormCard(scheme),
        const AppGap.lg(),
        _buildPeersCard(scheme),
      ],
    );
  }

  Widget _card(ColorScheme scheme, {required List<Widget> children}) {
    return Material(
      color: scheme.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }

  Widget _sectionHeader(
    ColorScheme scheme, {
    required IconData icon,
    required String title,
    String subtitle = '',
    Widget? trailing,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Icon(icon, size: 20, color: scheme.primary),
        const AppGap.md(),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(title, style: AppTextStyles.sectionTitle(scheme)),
              if (subtitle.isNotEmpty) ...<Widget>[
                const AppGap.xs(),
                Text(subtitle, style: AppTextStyles.small(scheme)),
              ],
            ],
          ),
        ),
        if (trailing != null) ...<Widget>[const AppGap.sm(), trailing],
      ],
    );
  }

  Widget _statusPill(
    ColorScheme scheme,
    String label, {
    required Color foreground,
    required Color background,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xxs,
      ),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Text(
        label,
        style: AppTextStyles.caption(scheme)
            .copyWith(color: foreground, fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _buildIdentityCard(ColorScheme scheme) {
    final controller = widget.controller;
    final connected = controller.isConnected;
    final key = controller.hubPublicKey.trim();
    return _card(
      scheme,
      children: <Widget>[
        _sectionHeader(
          scheme,
          icon: Icons.vpn_key_outlined,
          title: '主终端 Hub 身份',
          subtitle: connected ? '已连接主终端服务，可在此 pin 住设备公钥。' : '未连接到主终端服务，正在自动重连…',
          trailing: AppBusyButton(
            label: '刷新',
            icon: Icons.refresh_rounded,
            compact: true,
            busy: controller.hubPeersLoading,
            onPressed: () => _refresh(connect: !connected),
          ),
        ),
        const AppGap.md(),
        if (!connected) ...<Widget>[
          AppErrorBanner(
            message: controller.hubPeersError ?? '未连接到主终端服务',
            actionLabel: '重试',
            onRetry: () => unawaited(_refresh(connect: true)),
          ),
          const AppGap.md(),
        ],
        _identityRow(scheme, label: 'Hub ID', value: controller.hubId),
        _identityRow(scheme, label: 'Key ID', value: controller.hubKeyId),
        const AppGap.sm(),
        Text('Hub 公钥（base64 Ed25519）', style: AppTextStyles.label(scheme)),
        const AppGap.xs(),
        Container(
          padding: const EdgeInsets.all(AppSpacing.sm),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(AppRadii.sm),
          ),
          child: SelectableText(
            key.isEmpty ? '连接主终端服务后显示' : key,
            style: key.isEmpty
                ? AppTextStyles.small(scheme)
                : AppTextStyles.code(scheme),
          ),
        ),
        const AppGap.sm(),
        Align(
          alignment: Alignment.centerLeft,
          child: AppBusyButton(
            label: '复制公钥',
            icon: Icons.copy_rounded,
            compact: true,
            enabled: key.isNotEmpty,
            onPressed: _copyPublicKey,
          ),
        ),
      ],
    );
  }

  Widget _identityRow(
    ColorScheme scheme, {
    required String label,
    required String value,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 72),
            child: Text(label, style: AppTextStyles.label(scheme)),
          ),
          const AppGap.sm(),
          Expanded(
            child: SelectableText(
              value.trim().isEmpty ? '—' : value.trim(),
              style: AppTextStyles.body(scheme),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGuideCard(ColorScheme scheme) {
    return _card(
      scheme,
      children: <Widget>[
        _sectionHeader(
          scheme,
          icon: Icons.link_rounded,
          title: '配对引导',
          subtitle: '在目标设备或安装脚本里 pin 住上面的 Hub 公钥，再把设备公钥写入 Hub 信任列表。',
        ),
        const AppGap.md(),
        Text(
          '1. 复制 Hub 公钥，填入目标设备或安装脚本的 Hub 公钥配置。\n'
          '2. 在目标设备生成/导出设备公钥。\n'
          '3. 在本页「添加已配对终端」填写设备 ID、类型、设备公钥；或使用命令：',
          style: AppTextStyles.small(scheme),
        ),
        const AppGap.sm(),
        Container(
          padding: const EdgeInsets.all(AppSpacing.sm),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(AppRadii.sm),
          ),
          child: SelectableText(
            'lgctl hub pair --peer-id <设备 ID> --kind satellite --public-key <设备公钥>',
            style: AppTextStyles.code(scheme),
          ),
        ),
        const AppGap.sm(),
        Text(
          '安装脚本自动写入 hub.peers.pair 需与 worker 侧配合；未接入前可先用本页手动配对。',
          style: AppTextStyles.smallFaint(scheme),
        ),
      ],
    );
  }

  Widget _buildPairCodeCard(ColorScheme scheme) {
    final controller = _codeController!;
    final connected = controller.isConnected;
    final code = controller.hubPairCode;
    final error = controller.hubPairError?.trim() ?? '';
    final busy = _pairCodeBusy || controller.hubPairBusy;
    final children = <Widget>[
      _sectionHeader(
        scheme,
        icon: Icons.qr_code_2_rounded,
        title: '一次性配对码',
        subtitle: '生成一次性配对码，目标设备凭码 join；Hub 自动轮询认领并写入信任 pin。',
        trailing: code == null
            ? null
            : AppBusyButton(
                key: const ValueKey('hub-pair-code-regenerate'),
                label: '重新生成',
                icon: Icons.refresh_rounded,
                compact: true,
                busyLabel: '生成中…',
                busy: busy,
                enabled: connected && !busy,
                onPressed: () => unawaited(_generatePairCode()),
              ),
      ),
      const AppGap.md(),
    ];
    if (!connected) {
      children.add(
        AppErrorBanner(
          message: controller.hubPeersError ?? '未连接到主终端服务，无法生成配对码。',
          actionLabel: '重试',
          onRetry: () => unawaited(_refresh(connect: true)),
        ),
      );
      children.add(const AppGap.md());
    }
    if (code == null) {
      children.addAll(<Widget>[
        Text(
          '点击生成后，把配对码交给目标设备或 worker，设备用配对码 + 自身公钥 join；Hub 会在倒计时内自动认领。',
          style: AppTextStyles.small(scheme),
        ),
        const AppGap.md(),
        if (error.isNotEmpty) ...<Widget>[
          AppErrorBanner(
            message: '生成配对码失败：$error',
            actionLabel: '重试',
            onRetry: () => unawaited(_generatePairCode()),
          ),
          const AppGap.md(),
        ],
        Align(
          alignment: Alignment.centerLeft,
          child: AppBusyButton(
            key: const ValueKey('hub-pair-code-generate'),
            label: '生成配对码',
            icon: Icons.qr_code_2_rounded,
            variant: AppButtonVariant.primary,
            busyLabel: '生成中…',
            busy: busy,
            enabled: connected && !busy,
            onPressed: () => unawaited(_generatePairCode()),
          ),
        ),
      ]);
      return _card(scheme, children: children);
    }
    final codeText = '${code['code'] ?? ''}'.trim();
    final status = _effectivePairStatus(code);
    final expiresAt = _pairCodeExpiresAt(code);
    final remainingText = switch (status) {
      'consumed' => '已完成配对',
      'expired' => '配对码已过期，请重新生成',
      'error' => '配对码会话已失效，请重新生成',
      _ =>
        expiresAt == null
            ? '等待设备加入…'
            : '有效期剩余 ${_formatRemaining(expiresAt.difference(DateTime.now()))}',
    };
    final statusLabel = switch (status) {
      'joined' => '设备已加入，认领中',
      'consumed' => '配对完成',
      'expired' => '已过期',
      'error' => '失败',
      _ => '等待设备加入',
    };
    final statusForeground = switch (status) {
      'consumed' || 'joined' => scheme.onPrimaryContainer,
      'expired' || 'error' => scheme.onErrorContainer,
      _ => scheme.onSurfaceVariant,
    };
    final statusBackground = switch (status) {
      'consumed' ||
      'joined' => AppColors.success(scheme).withValues(alpha: 0.18),
      'expired' || 'error' => scheme.errorContainer,
      _ => scheme.surfaceContainerHighest,
    };
    final peerRaw = code['peer'];
    final peer = peerRaw is Map ? Map<String, dynamic>.from(peerRaw) : null;
    final peerName = peer == null ? '' : '${peer['name'] ?? ''}'.trim();
    final peerId = peer == null
        ? ''
        : '${peer['peerId'] ?? peer['deviceId'] ?? ''}'.trim();
    final peerLabel = peerName.isNotEmpty ? peerName : peerId;
    final pending = status == 'pending' || status == 'joined';
    children.addAll(<Widget>[
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: Container(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(AppRadii.md),
              ),
              child: SelectableText(
                codeText.isEmpty ? '—' : codeText,
                key: const ValueKey('hub-pair-code-value'),
                style: AppTextStyles.code(scheme).copyWith(
                  fontSize: AppTextSizes.display,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 4,
                ),
              ),
            ),
          ),
          const AppGap.sm(),
          _statusPill(
            scheme,
            statusLabel,
            foreground: statusForeground,
            background: statusBackground,
          ),
        ],
      ),
      const AppGap.sm(),
      Text(remainingText, style: AppTextStyles.small(scheme)),
      if (peer != null && peerLabel.isNotEmpty) ...<Widget>[
        const AppGap.xs(),
        Text(
          peerId.isNotEmpty ? '已配对：$peerLabel（$peerId）' : '已配对：$peerLabel',
          style: AppTextStyles.small(scheme),
        ),
      ],
      if (error.isNotEmpty) ...<Widget>[
        const AppGap.sm(),
        AppErrorBanner(
          message: '配对码失败：$error',
          actionLabel: '重新生成',
          onRetry: () => unawaited(_generatePairCode()),
        ),
      ],
      const AppGap.md(),
      Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.sm,
        children: <Widget>[
          AppBusyButton(
            key: const ValueKey('hub-pair-code-copy'),
            label: '复制配对码',
            icon: Icons.copy_rounded,
            compact: true,
            enabled: codeText.isNotEmpty,
            onPressed: () => unawaited(_copyPairCode(codeText)),
          ),
          if (pending)
            AppBusyButton(
              key: const ValueKey('hub-pair-code-cancel'),
              label: '取消',
              compact: true,
              busyLabel: '取消中…',
              busy: busy,
              enabled: !busy,
              onPressed: () => unawaited(_cancelPairCode()),
            ),
          if (!pending)
            AppBusyButton(
              key: const ValueKey('hub-pair-code-regenerate-bottom'),
              label: '重新生成',
              icon: Icons.refresh_rounded,
              variant: AppButtonVariant.primary,
              compact: true,
              busyLabel: '生成中…',
              busy: busy,
              enabled: connected && !busy,
              onPressed: () => unawaited(_generatePairCode()),
            ),
        ],
      ),
      if (status == 'expired' || status == 'error') ...<Widget>[
        const AppGap.sm(),
        Text(
          '配对码已失效，请重新生成后再让设备加入。',
          style: AppTextStyles.small(scheme).copyWith(color: scheme.error),
        ),
      ],
    ]);
    return _card(scheme, children: children);
  }

  Widget _buildPairFormCard(ColorScheme scheme) {
    final controller = widget.controller;
    final actionError = controller.hubPeerActionError?.trim() ?? '';
    return _card(
      scheme,
      children: <Widget>[
        _sectionHeader(
          scheme,
          icon: Icons.add_link_rounded,
          title: '添加已配对终端',
          subtitle: '写入设备公钥 pin（hub.peers.pair），peerId / kind / publicKey 必填。',
        ),
        const AppGap.md(),
        Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: TextFormField(
                      key: const ValueKey('hub-pair-peer-id'),
                      controller: _peerIdController,
                      decoration: const InputDecoration(
                        labelText: '设备 ID *',
                        hintText: '例如 phone_ui / mac-mini',
                      ),
                      validator: (value) =>
                          (value ?? '').trim().isEmpty ? '请输入设备 ID' : null,
                    ),
                  ),
                  const AppGap.md(),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      key: const ValueKey('hub-pair-kind'),
                      initialValue: _kind,
                      decoration: const InputDecoration(labelText: '类型 *'),
                      items: <DropdownMenuItem<String>>[
                        for (final kind in _kPeerKinds)
                          DropdownMenuItem<String>(
                            value: kind,
                            child: Text(kind),
                          ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setState(() => _kind = value);
                        }
                      },
                    ),
                  ),
                ],
              ),
              const AppGap.md(),
              TextFormField(
                key: const ValueKey('hub-pair-public-key'),
                controller: _publicKeyController,
                minLines: 1,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: '设备公钥 *',
                  hintText: 'base64 Ed25519 签名公钥',
                ),
                validator: (value) =>
                    (value ?? '').trim().isEmpty ? '请输入设备公钥' : null,
              ),
              const AppGap.md(),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: TextFormField(
                      key: const ValueKey('hub-pair-name'),
                      controller: _nameController,
                      decoration: const InputDecoration(
                        labelText: '名称',
                        hintText: '例如 客厅 Mac mini',
                      ),
                    ),
                  ),
                  const AppGap.md(),
                  Expanded(
                    child: TextFormField(
                      key: const ValueKey('hub-pair-platform'),
                      controller: _platformController,
                      decoration: const InputDecoration(
                        labelText: '平台',
                        hintText: 'macos / linux / windows / harmonyos',
                      ),
                    ),
                  ),
                  const AppGap.md(),
                  Expanded(
                    child: TextFormField(
                      key: const ValueKey('hub-pair-key-id'),
                      controller: _keyIdController,
                      decoration: const InputDecoration(
                        labelText: 'Key ID（可选）',
                        hintText: '设备公钥指纹',
                      ),
                    ),
                  ),
                ],
              ),
              const AppGap.md(),
              if (actionError.isNotEmpty) ...<Widget>[
                AppErrorBanner(message: '配对失败：$actionError'),
                const AppGap.md(),
              ],
              Align(
                alignment: Alignment.centerLeft,
                child: AppBusyButton(
                  key: const ValueKey('hub-pair-submit'),
                  label: '配对',
                  icon: Icons.link_rounded,
                  variant: AppButtonVariant.primary,
                  busyLabel: '配对中…',
                  busy: _pairBusy,
                  enabled: controller.isConnected,
                  onPressed: _submitPair,
                ),
              ),
              if (!controller.isConnected) ...<Widget>[
                const AppGap.sm(),
                Text('连接主终端服务后才能配对。', style: AppTextStyles.small(scheme)),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPeersCard(ColorScheme scheme) {
    final controller = widget.controller;
    final peers = controller.hubPeers;
    final error = controller.hubPeersError?.trim() ?? '';
    final loading = controller.hubPeersLoading;
    return _card(
      scheme,
      children: <Widget>[
        _sectionHeader(
          scheme,
          icon: Icons.devices_rounded,
          title: '已配对终端',
          subtitle: '共 ${peers.length} 个；在线状态与可用传输来自 Hub 链路。',
        ),
        const AppGap.sm(),
        Row(
          children: <Widget>[
            Expanded(child: Text('显示已撤销记录', style: AppTextStyles.body(scheme))),
            Switch(
              key: const ValueKey('hub-peers-show-revoked'),
              value: _showRevoked,
              onChanged: (value) {
                setState(() => _showRevoked = value);
                unawaited(controller.refreshHubPeers(includeRevoked: value));
              },
            ),
          ],
        ),
        const AppGap.sm(),
        if (error.isNotEmpty && peers.isNotEmpty) ...<Widget>[
          AppErrorBanner(
            message: '刷新配对终端失败：$error',
            onRetry: () => unawaited(_refresh()),
          ),
          const AppGap.sm(),
        ],
        if (loading && !controller.hubPeersLoaded)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
            child: Center(child: AppLoadingIndicator(size: AppLoadingSize.md)),
          )
        else if (error.isNotEmpty && peers.isEmpty)
          AppErrorBanner(
            message: '加载配对终端失败：$error',
            onRetry: () =>
                unawaited(_refresh(connect: !controller.isConnected)),
          )
        else if (peers.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
            child: EmptyState(
              icon: Icons.link_off_rounded,
              title: '还没有已配对终端',
              message: '先复制 Hub 公钥到目标设备并完成配对，或在上方手动添加设备公钥。',
              compact: true,
            ),
          )
        else
          for (var i = 0; i < peers.length; i++) ...<Widget>[
            if (i > 0) const AppGap.sm(),
            _buildPeerTile(scheme, peers[i]),
          ],
        if (controller.hubPeerActionError != null &&
            controller.hubPeerActionError!.trim().isNotEmpty &&
            controller.hubPeerActionError!.trim() !=
                (controller.hubPeersError?.trim() ?? '') &&
            _busyPeers.isEmpty) ...<Widget>[
          const AppGap.sm(),
          Text(
            controller.hubPeerActionError!,
            style: AppTextStyles.small(scheme).copyWith(color: scheme.error),
          ),
        ],
      ],
    );
  }

  Widget _buildPeerTile(ColorScheme scheme, Map<String, dynamic> peer) {
    final id = _peerIdOf(peer);
    final label = _peerLabel(peer);
    final revoked = peer['revoked'] == true;
    final online = !revoked && peer['online'] == true;
    final platform = '${peer['platform'] ?? ''}'.trim();
    final kind = '${peer['kind'] ?? ''}'.trim();
    final keyId = '${peer['keyId'] ?? ''}'.trim();
    final transportsRaw = peer['transports'];
    final transports = <String>[
      if (transportsRaw is List)
        for (final item in transportsRaw)
          if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
    final busy = _busyPeers.contains(id);
    final meta = <String>[
      if (platform.isNotEmpty) platform,
      if (kind.isNotEmpty) kind,
      if (keyId.isNotEmpty) 'key $keyId',
    ].join(' · ');
    final transportText = transports.isEmpty
        ? '传输：暂无在线链路'
        : '传输：${transports.map((t) => t == 'lan' ? 'LAN' : t).join(' / ')}';
    return Container(
      key: ValueKey('hub-peer-$id'),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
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
                  ],
                ),
              ),
              const AppGap.sm(),
              if (revoked)
                _statusPill(
                  scheme,
                  '已撤销',
                  foreground: scheme.onSurfaceVariant,
                  background: scheme.surfaceContainerHighest,
                )
              else
                _statusPill(
                  scheme,
                  online ? '在线' : '未连接主终端',
                  foreground: online
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant,
                  background: online
                      ? AppColors.success(scheme).withValues(alpha: 0.18)
                      : scheme.surfaceContainerHighest,
                ),
            ],
          ),
          const AppGap.sm(),
          Text(transportText, style: AppTextStyles.small(scheme)),
          const AppGap.sm(),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: <Widget>[
              if (!revoked)
                AppBusyButton(
                  key: ValueKey('hub-peer-revoke-$id'),
                  label: '撤销',
                  compact: true,
                  busyLabel: '撤销中…',
                  busy: busy,
                  enabled: !busy,
                  onPressed: () {
                    unawaited(_revokePeer(peer));
                  },
                ),
              AppBusyButton(
                key: ValueKey('hub-peer-remove-$id'),
                label: '移除',
                variant: AppButtonVariant.danger,
                compact: true,
                busyLabel: '移除中…',
                busy: busy,
                enabled: !busy,
                onPressed: () {
                  unawaited(_removePeer(peer));
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

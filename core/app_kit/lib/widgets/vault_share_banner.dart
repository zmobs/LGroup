import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_confirm.dart';
import '../core/design_tokens.dart';
import '../core/vault_state.dart';
import '../services/vault/vault_cli_keypass_store.dart';

/// 保险箱对外分享状态条：只要存在有效 share/keypass 就常驻在首页顶部。
///
/// 显示字段数、最近到期时间与 secret 剩余次数，并提供「立即撤销」。
/// 由 [VaultCliKeypassStore] 的 listener 驱动；到期自动消失，解锁 / 锁箱
/// 事件通过 [VaultState] 实时刷新。
class VaultShareBanner extends StatefulWidget {
  const VaultShareBanner({super.key, this.onManage});

  /// 打开分享管理入口；为空时只显示倒计时与撤销。
  final VoidCallback? onManage;

  @override
  State<VaultShareBanner> createState() => _VaultShareBannerState();
}

class _VaultShareBannerState extends State<VaultShareBanner> {
  final VaultCliKeypassStore _store = VaultCliKeypassStore.instance;
  final VaultState _vaultState = VaultState.instance;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _store.addListener(_onChanged);
    _vaultState.addListener(_onChanged);
    // 到期不会自动 notifyListeners，用秒级 ticker 驱动倒计时与自动消失。
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _store.removeListener(_onChanged);
    _vaultState.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _revokeAll(List<VaultKeypass> active) async {
    final confirmed = await showAppConfirm(
      context,
      title: '立即撤销全部分享？',
      message: '撤销后使用这些 keypass 的 CLI 会立即失败，本地 keypass 文件也会删除。',
      actionLabel: '立即撤销',
      destructive: true,
    );
    if (!confirmed) {
      return;
    }
    for (final keypass in active) {
      await _store.revoke(keypass.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final active = <VaultKeypass>[
      for (final keypass in _store.keypasses)
        if (keypass.isActive(now)) keypass,
    ];
    if (active.isEmpty) {
      return const SizedBox.shrink();
    }
    var earliest = active.first.expiresAt;
    var shares = 0;
    var allowSecret = false;
    var secretLimit = 0;
    for (final keypass in active) {
      shares += keypass.shares.length;
      allowSecret = allowSecret || keypass.allowSecret;
      if (keypass.allowSecret && keypass.secretReadLimit > secretLimit) {
        secretLimit = keypass.secretReadLimit;
      }
      if (keypass.expiresAt.isBefore(earliest)) {
        earliest = keypass.expiresAt;
      }
    }
    final unlocked = _vaultState.unlocked;
    final parts = <String>[
      if (!unlocked) '保险箱已锁定 · 分享暂不可用' else '本次分享仅 $shares 个字段',
      '剩余 ${_formatRemaining(earliest.difference(now))}',
      if (allowSecret && secretLimit > 0) '最多 $secretLimit 次',
    ];
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.primaryContainer.withValues(alpha: 0.55),
      child: SizedBox(
        height: 38,
        child: Row(
          children: [
            const SizedBox(width: 14),
            Icon(Icons.terminal_rounded, size: 18, color: scheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                parts.join(' · '),
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onPrimaryContainer,
                ),
              ),
            ),
            if (widget.onManage != null)
              TextButton(onPressed: widget.onManage, child: const Text('管理')),
            TextButton(
              onPressed: () => unawaited(_revokeAll(active)),
              style: TextButton.styleFrom(foregroundColor: scheme.error),
              child: const Text('立即撤销'),
            ),
            const SizedBox(width: 6),
          ],
        ),
      ),
    );
  }

  static String _formatRemaining(Duration duration) {
    final total = duration.inSeconds < 0 ? 0 : duration.inSeconds;
    final hours = total ~/ 3600;
    final minutes = (total % 3600) ~/ 60;
    final seconds = total % 60;
    final mm = minutes.toString().padLeft(2, '0');
    final ss = seconds.toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss';
  }
}

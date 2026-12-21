import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../core/app_colors.dart';
import '../core/app_feedback.dart';
import '../core/design_tokens.dart';
import '../core/formatters.dart';
import '../services/chat/pairing_service.dart';

/// 一次性配对码的就地面板。
///
/// 生成配对码之后**码就长在实例行下面**，不再被塞到列表末尾或弹窗里：
/// 换分区、滚动、20 秒轮询都不会让它消失，只有服务端确认过期、或名额被认领
/// 之后才收起。码本身由 [PairingCode] 带过来（新生成的，或服务端回读的）。
class PairingCodePanel extends StatefulWidget {
  const PairingCodePanel({
    super.key,
    required this.code,
    required this.slotLabel,
    required this.serverUrl,
    required this.onRegenerate,
    this.busy = false,
  });

  /// 当前有效的码。过期后由本控件自己切到「已过期」态。
  final PairingCode code;

  /// 名额名，用于面板标题。
  final String slotLabel;

  /// Worker 地址；与码拼成 `dobuilder://pair?u=&c=` 配对串。
  final String serverUrl;

  /// 重新生成：服务端会作废旧码并返回一条新码。
  final VoidCallback onRegenerate;

  final bool busy;

  @override
  State<PairingCodePanel> createState() => _PairingCodePanelState();
}

class _PairingCodePanelState extends State<PairingCodePanel> {
  /// 倒计时用的秒级重建；过期后自动停掉，避免空转。
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _startTicker();
  }

  @override
  void didUpdateWidget(covariant PairingCodePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code.code != widget.code.code) {
      _startTicker();
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  void _startTicker() {
    _ticker?.cancel();
    if (widget.code.remaining == Duration.zero) {
      return;
    }
    _ticker = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || widget.code.remaining == Duration.zero) {
        timer.cancel();
        _ticker = null;
      }
      if (mounted) {
        setState(() {});
      }
    });
  }

  String get _link =>
      PairingLink(serverUrl: widget.serverUrl, code: widget.code.code).encode();

  Future<void> _copyLink() async {
    await Clipboard.setData(ClipboardData(text: _link));
    if (mounted) {
      context.showAppMessage('完整配对串已复制，可在分身端直接粘贴。');
    }
  }

  void _showFullscreen() {
    unawaited(
      showDialog<void>(
        context: context,
        builder: (dialogContext) => Dialog(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.xl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    '「${widget.slotLabel}」的配对码',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: AppTextSizes.titleLarge,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(dialogContext).colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Center(
                    child: SelectableText(
                      groupPairingCode(widget.code.code),
                      style: TextStyle(
                        fontSize: AppTextSizes.displayXl,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 10,
                        fontFeatures: const <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                        color: Theme.of(dialogContext).colorScheme.onSurface,
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(AppSpacing.sm),
                      color: Colors.white,
                      child: QrImageView(
                        data: _link,
                        size: 240,
                        padding: EdgeInsets.zero,
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  TextButton.icon(
                    onPressed: () => unawaited(_copyLink()),
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('复制完整配对串'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final remaining = widget.code.remaining;
    final expired = remaining == Duration.zero;
    final urgent = !expired && remaining.inSeconds < 60;
    final countColor = expired
        ? AppColors.danger(scheme)
        : urgent
        ? AppColors.warning(scheme)
        : scheme.onSurfaceVariant;
    return Container(
      margin: const EdgeInsets.only(top: AppSpacing.sm),
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.qr_code_2_rounded,
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  '「${widget.slotLabel}」的配对码',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              Text(
                expired
                    ? '已过期'
                    : '${twoDigits(remaining.inMinutes)}:'
                          '${twoDigits(remaining.inSeconds % 60)} 后失效',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  fontWeight: FontWeight.w600,
                  color: countColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Expanded(
                child: Text(
                  expired ? '------' : groupPairingCode(widget.code.code),
                  style: TextStyle(
                    fontSize: AppTextSizes.display,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 8,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                    color: expired ? scheme.outline : scheme.onSurface,
                  ),
                ),
              ),
              if (!expired)
                Container(
                  padding: const EdgeInsets.all(AppSpacing.xs),
                  color: Colors.white,
                  child: QrImageView(
                    data: _link,
                    size: 96,
                    padding: EdgeInsets.zero,
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            expired
                ? '这条码已经失效。重新生成一条再输入到分身端。'
                : '在分身应用里输入这 6 位码；也可以复制配对串粘贴过去，免得手抄。',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              height: 1.5,
              color: expired
                  ? AppColors.danger(scheme)
                  : scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: <Widget>[
              if (!expired)
                OutlinedButton.icon(
                  onPressed: widget.busy ? null : () => unawaited(_copyLink()),
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text('复制配对串'),
                ),
              if (!expired)
                TextButton.icon(
                  onPressed: _showFullscreen,
                  icon: const Icon(Icons.fullscreen_rounded, size: 16),
                  label: const Text('放大显示'),
                ),
              TextButton.icon(
                onPressed: widget.busy ? null : widget.onRegenerate,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: Text(expired ? '重新生成' : '换一条'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 6 位码按三位一组显示（`428 137`），远看和口述都更省事。
String groupPairingCode(String code) {
  final digits = code.trim();
  if (digits.length != 6) {
    return digits;
  }
  return '${digits.substring(0, 3)} ${digits.substring(3)}';
}

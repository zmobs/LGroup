import 'dart:async';

import 'package:dobuilder_satellite_core/dobuilder_satellite_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_colors.dart';
import '../core/app_feedback.dart';
import '../core/design_tokens.dart';
import '../core/formatters.dart';
import '../services/chat/pairing_service.dart';
import 'pairing_code_panel.dart';

/// 一键安装面板：把一次性配对码藏进安装命令里，目标机器执行后自动下载、
/// 安装并写入凭据；手动配对收在折叠区里作为兜底。
class InstallCommandPanel extends StatefulWidget {
  const InstallCommandPanel({
    super.key,
    required this.code,
    required this.slotLabel,
    required this.serverUrl,
    required this.platform,
    this.arch = '',
    required this.onRegenerate,
    this.busy = false,
  });

  final PairingCode code;
  final String slotLabel;
  final String serverUrl;
  final String platform;
  final String arch;
  final VoidCallback onRegenerate;
  final bool busy;

  @override
  State<InstallCommandPanel> createState() => _InstallCommandPanelState();
}

class _InstallCommandPanelState extends State<InstallCommandPanel> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _startTicker();
  }

  @override
  void didUpdateWidget(covariant InstallCommandPanel oldWidget) {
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

  Future<void> _copyCommand(String command) async {
    await Clipboard.setData(ClipboardData(text: command));
    if (mounted) {
      context.showAppMessage('安装命令已复制，在目标机器终端执行即可。');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final command = buildInstallCommand(
      serverUrl: widget.serverUrl,
      platform: widget.platform,
      code: widget.code.code,
      arch: widget.arch,
    );
    if (command.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '该平台暂不支持一键安装命令，请手动配对。',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant,
            ),
          ),
          PairingCodePanel(
            code: widget.code,
            slotLabel: widget.slotLabel,
            serverUrl: widget.serverUrl,
            onRegenerate: widget.onRegenerate,
            busy: widget.busy,
          ),
        ],
      );
    }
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
      child: Material(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.md),
          side: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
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
                      '「${widget.slotLabel}」一键安装',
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
              if (expired)
                Text(
                  '配对码已过期，重新生成一条新的安装命令。',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    height: 1.5,
                    color: AppColors.danger(scheme),
                  ),
                )
              else ...<Widget>[
                Text(
                  '在目标机器终端执行下面的命令：自动下载分身产物、校验 SHA256、安装为常驻服务并写入配对凭据。',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    height: 1.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Container(
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  decoration: BoxDecoration(
                    color: scheme.surface.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(AppRadii.sm),
                    border: Border.all(
                      color: scheme.outlineVariant.withValues(alpha: 0.35),
                    ),
                  ),
                  child: SelectableText(
                    command,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      height: 1.5,
                      fontFamily: 'monospace',
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                children: <Widget>[
                  if (!expired)
                    FilledButton.icon(
                      onPressed: widget.busy
                          ? null
                          : () => unawaited(_copyCommand(command)),
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      label: const Text('复制安装命令'),
                    ),
                  TextButton.icon(
                    onPressed: widget.busy ? null : widget.onRegenerate,
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: Text(expired ? '重新生成' : '换一条'),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              Theme(
                data: Theme.of(context)
                    .copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: EdgeInsets.zero,
                  expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                  title: Text(
                    '手动配对（没有一键安装时）',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  children: <Widget>[
                    PairingCodePanel(
                      code: widget.code,
                      slotLabel: widget.slotLabel,
                      serverUrl: widget.serverUrl,
                      onRegenerate: widget.onRegenerate,
                      busy: widget.busy,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

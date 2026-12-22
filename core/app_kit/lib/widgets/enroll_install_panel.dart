import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';

import '../core/app_colors.dart';
import '../core/app_feedback.dart';
import '../core/design_tokens.dart';
import '../core/formatters.dart';
import '../services/chat/enroll_service.dart';

/// 短链一键安装面板：把「生成配对码 + 长安装命令」替换成一条手敲短链
/// `curl -fsSL <server>/j/<code> | sh`。
///
/// 目标机执行后自动上报主机名 / 平台 / 架构，服务端把绑定的席位签给这台
/// 设备并下发配对码，脚本再走原有安装链路完成下载、校验、安装与配对。
class EnrollInstallPanel extends StatefulWidget {
  const EnrollInstallPanel({
    super.key,
    required this.invite,
    required this.slotLabel,
    required this.serverUrl,
    required this.onRegenerate,
    this.busy = false,
  });

  final EnrollInvite invite;
  final String slotLabel;
  final String serverUrl;
  final VoidCallback onRegenerate;
  final bool busy;

  @override
  State<EnrollInstallPanel> createState() => _EnrollInstallPanelState();
}

class _EnrollInstallPanelState extends State<EnrollInstallPanel> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _startTicker();
  }

  @override
  void didUpdateWidget(covariant EnrollInstallPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.invite.code != widget.invite.code) {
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
    if (widget.invite.remaining == Duration.zero) {
      return;
    }
    _ticker = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || widget.invite.remaining == Duration.zero) {
        timer.cancel();
        _ticker = null;
      }
      if (mounted) {
        setState(() {});
      }
    });
  }

  Future<void> _copy(String text, String toast) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      context.showAppMessage(toast);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final curlCommand = buildJoinCommand(
      serverUrl: widget.serverUrl,
      code: widget.invite.code,
    );
    final wgetCommand = buildJoinCommand(
      serverUrl: widget.serverUrl,
      code: widget.invite.code,
      wget: true,
    );
    final remaining = widget.invite.remaining;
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
                  '短链已过期，重新生成一条新的安装命令。',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    height: 1.5,
                    color: AppColors.danger(scheme),
                  ),
                )
              else ...<Widget>[
                Text(
                  '在目标机器终端手敲或复制下面的命令：机器会自报主机名、系统与架构，'
                  '服务端把该席位签给它，自动下载分身产物、校验 SHA256、安装为常驻服务并配对。'
                  '内网机器会自动开启 SSH 维护（仅密钥登录），失败不影响安装。',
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
                    curlCommand,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      height: 1.5,
                      fontFamily: 'monospace',
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Container(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.sm,
                    AppSpacing.xs,
                    AppSpacing.xs,
                    AppSpacing.xs,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(
                      alpha: 0.4,
                    ),
                    borderRadius: BorderRadius.circular(AppRadii.sm),
                    border: Border.all(
                      color: scheme.outlineVariant.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              '没有 curl 时（如精简 Debian）改用：',
                              style: TextStyle(
                                fontSize: AppTextSizes.small,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 2),
                            SelectableText(
                              wgetCommand,
                              style: TextStyle(
                                fontSize: AppTextSizes.small,
                                height: 1.5,
                                fontFamily: 'monospace',
                                color: scheme.onSurface,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '复制 wget 命令',
                        onPressed: () =>
                            unawaited(_copy(wgetCommand, 'wget 命令已复制。')),
                        icon: const Icon(Icons.copy_rounded, size: 16),
                      ),
                    ],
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
                          : () => unawaited(_copy(curlCommand, '短链安装命令已复制。')),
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
            ],
          ),
        ),
      ),
    );
  }
}

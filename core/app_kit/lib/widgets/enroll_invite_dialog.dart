import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';

import '../core/app_colors.dart';
import '../core/app_feedback.dart';
import '../core/design_tokens.dart';
import '../core/formatters.dart';
import '../models/chat_models.dart';
import '../services/chat/enroll_service.dart';
import '../services/chat/ssh_maintenance_key.dart';

/// 短链邀请弹窗：生成一次性 `/j/<code>` 短链，展示可在空白 Mac / Debian
/// 上手敲的命令；目标机上报后自动建席位（autoApprove）并完成安装。
///
/// 返回 true 表示期间有设备接入或状态变化，调用方应重新拉取席位列表。
class EnrollInviteDialog extends StatefulWidget {
  const EnrollInviteDialog({
    super.key,
    required this.credentials,
    required this.dataDirectory,
  });

  final ChatCredentials credentials;
  final Directory dataDirectory;

  @override
  State<EnrollInviteDialog> createState() => _EnrollInviteDialogState();
}

class _EnrollInviteDialogState extends State<EnrollInviteDialog> {
  EnrollService? _service;
  EnrollInvite? _invite;
  SshMaintenanceKey? _key;
  List<PendingEnrollment> _pending = const <PendingEnrollment>[];
  Timer? _poll;
  String _error = '';
  bool _loading = true;
  bool _busy = false;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _service = EnrollService();
    unawaited(_start());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _service?.close();
    super.dispose();
  }

  Future<void> _start() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final key = await SshMaintenanceKeyStore.loadOrCreate(
        widget.dataDirectory,
      );
      if (!mounted) {
        return;
      }
      _key = key;
      final invite = await _service!.createInvite(
        credentials: widget.credentials,
        autoApprove: true,
        sshEnabled: true,
        sshPublicKey: key.publicKeyOpenSsh,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _invite = invite;
        _loading = false;
      });
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 3), (_) {
        if (mounted) {
          setState(() {});
          unawaited(_refreshPending());
        }
      });
      unawaited(_refreshPending());
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _refreshPending() async {
    if (_busy || _service == null) {
      return;
    }
    try {
      final pending = await _service!.listPending(
        credentials: widget.credentials,
      );
      if (!mounted) {
        return;
      }
      setState(() => _pending = pending);
    } catch (_) {
      // 轮询失败静默：不打断已经展示的短链。
    }
  }

  Future<void> _approve(PendingEnrollment item) async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await _service!.approve(
        credentials: widget.credentials,
        sessionId: item.id,
      );
      _changed = true;
      if (mounted) {
        context.showAppMessage('已接入「${item.hostname}」，正在安装分身。');
      }
      await _refreshPending();
    } catch (error) {
      if (mounted) {
        context.showAppError('接入失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _reject(PendingEnrollment item) async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await _service!.reject(
        credentials: widget.credentials,
        sessionId: item.id,
      );
      _changed = true;
      await _refreshPending();
    } catch (error) {
      if (mounted) {
        context.showAppError('忽略失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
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
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(Icons.link_rounded, size: 20, color: scheme.primary),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      '邀请新设备',
                      style: TextStyle(
                        fontSize: AppTextSizes.titleLarge,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(_changed),
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
                  child: Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              else if (_error.isNotEmpty)
                _buildError(scheme)
              else if (_invite != null)
                ..._buildInvite(scheme, _invite!),
              if (_pending.isNotEmpty) ...<Widget>[
                const SizedBox(height: AppSpacing.lg),
                _buildPending(scheme),
              ],
              const SizedBox(height: AppSpacing.lg),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(_changed),
                  child: const Text('关闭'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildError(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          _error,
          style: TextStyle(
            fontSize: AppTextSizes.small,
            height: 1.5,
            color: AppColors.danger(scheme),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: () => unawaited(_start()),
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('重试'),
          ),
        ),
      ],
    );
  }

  List<Widget> _buildInvite(ColorScheme scheme, EnrollInvite invite) {
    final serverUrl = widget.credentials.normalizedServerUrl;
    final curlCommand = buildJoinCommand(
      serverUrl: serverUrl,
      code: invite.code,
    );
    final wgetCommand = buildJoinCommand(
      serverUrl: serverUrl,
      code: invite.code,
      wget: true,
    );
    final remaining = invite.remaining;
    final expired = remaining == Duration.zero;
    final key = _key;
    return <Widget>[
      Text(
        '在目标机器的终端里手敲下面这条命令（macOS / Debian 均可）。'
        '机器会自报主机名、系统与架构，服务端自动建好实例、下载并安装分身。',
        style: TextStyle(
          fontSize: AppTextSizes.small,
          height: 1.55,
          color: scheme.onSurfaceVariant,
        ),
      ),
      const SizedBox(height: AppSpacing.md),
      if (expired)
        Text(
          '短链已过期，请关闭后重新生成。',
          style: TextStyle(
            fontSize: AppTextSizes.small,
            color: AppColors.danger(scheme),
          ),
        )
      else ...<Widget>[
        _commandBox(scheme, curlCommand),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                '${twoDigits(remaining.inMinutes)}:'
                '${twoDigits(remaining.inSeconds % 60)} 后失效 · 仅可使用一次',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            FilledButton.icon(
              onPressed: () => unawaited(_copy(curlCommand, '短链命令已复制。')),
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: const Text('复制命令'),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(AppRadii.md),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.35),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '没有 curl 时（如精简 Debian）改用：',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Row(
                children: <Widget>[
                  Expanded(child: _commandBox(scheme, wgetCommand)),
                  const SizedBox(width: AppSpacing.xs),
                  IconButton(
                    tooltip: '复制 wget 命令',
                    onPressed: () =>
                        unawaited(_copy(wgetCommand, 'wget 命令已复制。')),
                    icon: const Icon(Icons.copy_rounded, size: 16),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          '内网机器会自动开启 SSH 维护（仅密钥登录，禁密码）；公网机器不开启，'
          '避免暴露端口。SSH 开启失败不影响分身安装。',
          style: TextStyle(
            fontSize: AppTextSizes.small,
            height: 1.5,
            color: scheme.onSurfaceVariant,
          ),
        ),
        if (key != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: SelectableText(
                  '维护私钥：${key.privateKeyPath}\n指纹：${key.fingerprint}',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    height: 1.5,
                    fontFamily: 'monospace',
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              IconButton(
                tooltip: '复制私钥路径',
                onPressed: () =>
                    unawaited(_copy(key.privateKeyPath, '维护私钥路径已复制。')),
                icon: const Icon(Icons.key_rounded, size: 16),
              ),
            ],
          ),
        ],
      ],
    ];
  }

  Widget _commandBox(ColorScheme scheme, String command) {
    return Container(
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
    );
  }

  Widget _buildPending(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '待确认设备',
          style: TextStyle(
            fontSize: AppTextSizes.small,
            fontWeight: FontWeight.w600,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        for (final item in _pending)
          Container(
            margin: const EdgeInsets.only(bottom: AppSpacing.xs),
            padding: const EdgeInsets.all(AppSpacing.sm),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(AppRadii.sm),
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        item.hostname.isEmpty ? '未命名设备' : item.hostname,
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                      Text(
                        '${item.platformLabel}/${item.arch}'
                        '${item.loginUser.isEmpty ? '' : ' · ${item.loginUser}'}'
                        '${item.clientIp.isEmpty ? '' : ' · ${item.clientIp}'}',
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: _busy ? null : () => unawaited(_reject(item)),
                  child: const Text('忽略'),
                ),
                const SizedBox(width: AppSpacing.xs),
                FilledButton(
                  onPressed: _busy ? null : () => unawaited(_approve(item)),
                  child: const Text('接入'),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

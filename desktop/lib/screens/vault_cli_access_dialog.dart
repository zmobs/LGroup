import 'dart:async';
import 'dart:io';

import 'package:dobuilder_app_kit/core/app_confirm.dart';
import 'package:dobuilder_app_kit/core/app_feedback.dart';
import 'package:dobuilder_app_kit/core/design_tokens.dart';
import 'package:dobuilder_app_kit/core/formatters.dart';
import 'package:dobuilder_app_kit/core/vault_state.dart';
import 'package:dobuilder_app_kit/services/vault/vault_cli_keypass_store.dart';
import 'package:dobuilder_app_kit/services/vault/vault_cli_service.dart';
import 'package:dobuilder_vault_access_core/vault_access_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

Future<void> showVaultCliAccessDialog(
  BuildContext context, {
  required Directory dataDirectory,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => VaultCliAccessDialog(dataDirectory: dataDirectory),
  );
}

class VaultCliAccessDialog extends StatefulWidget {
  const VaultCliAccessDialog({super.key, required this.dataDirectory});

  final Directory dataDirectory;

  @override
  State<VaultCliAccessDialog> createState() => _VaultCliAccessDialogState();
}

class _VaultCliAccessDialogState extends State<VaultCliAccessDialog> {
  final VaultCliService _service = VaultCliService.instance;
  final VaultCliKeypassStore _store = VaultCliKeypassStore.instance;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _store.addListener(_onStoreChanged);
    unawaited(_prepare());
  }

  @override
  void dispose() {
    _store.removeListener(_onStoreChanged);
    super.dispose();
  }

  void _onStoreChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _prepare() async {
    if (!_store.isReady) {
      await _store.init(widget.dataDirectory);
    }
  }

  Future<void> _toggleEnabled(bool enabled) async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await _store.setEnabled(enabled);
      final error = await _service.applySettings();
      if (error != null && mounted) {
        context.showAppError(error);
      }
    } on Object catch (error) {
      if (mounted) {
        context.showAppError('保存开关失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _generate() async {
    final draft = await showDialog<_KeypassDraft>(
      context: context,
      builder: (_) => const _GenerateKeypassDialog(),
    );
    if (draft == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final shares = await _service.collectShares(
        allowSecret: draft.allowSecret,
      );
      final issued = await _store.issue(
        label: draft.label,
        ttl: draft.ttl,
        allowSecret: draft.allowSecret,
        shares: shares,
      );
      final file = await _store.saveKeypassFile(issued);
      if (!mounted) {
        return;
      }
      await _showIssued(issued, file);
    } on VaultCliKeypassException catch (error) {
      if (mounted) {
        context.showAppError(error.message);
      }
    } on Object catch (error) {
      if (mounted) {
        context.showAppError('生成 keypass 失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  static String _vaultCommand(String shareId, String keypassPath) {
    final executable = Platform.isWindows
        ? r'dist\vault\vault.exe'
        : 'dist/vault/vault';
    return '$executable get $shareId --keypass-file "$keypassPath"';
  }

  Future<void> _showIssued(IssuedVaultKeypass issued, File file) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final dialogScheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          title: const Text('分享已开启'),
          content: SizedBox(
            width: 560,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'keypass 已保存到数据目录，只复制下面的读取命令即可；'
                    '命令里没有明文口令，但 shareId 与本地 keypass 文件组合后就是读取权限，'
                    '同样不要发到聊天或群。',
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      height: 1.55,
                      color: dialogScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'keypass 文件',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      fontWeight: FontWeight.w600,
                      color: dialogScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    file.path,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: AppTextSizes.small,
                    ),
                  ),
                  const SizedBox(height: 14),
                  for (final share in issued.record.shares) ...[
                    Container(
                      padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
                      margin: const EdgeInsets.only(bottom: 8),
                      decoration: BoxDecoration(
                        color: dialogScheme.surfaceContainerHighest.withValues(
                          alpha: 0.45,
                        ),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  share.label,
                                  style: TextStyle(
                                    fontSize: AppTextSizes.small,
                                    fontWeight: FontWeight.w600,
                                    color: dialogScheme.onSurface,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                SelectableText(
                                  share.id,
                                  style: TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: AppTextSizes.small,
                                    color: dialogScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: '复制命令',
                            icon: const Icon(Icons.copy_rounded, size: 18),
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(
                                  text: _vaultCommand(share.id, file.path),
                                ),
                              );
                              if (dialogContext.mounted) {
                                dialogContext.showAppMessage('已复制命令');
                              }
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 4),
                  Text(
                    issued.record.allowSecret
                        ? '这是 secret keypass：5 分钟后过期，最多读取 '
                              '${issued.record.secretReadLimit} 次密钥项。'
                        : '有效期至 ${formatDateTime(issued.record.expiresAt)}，'
                              '共 ${issued.record.shares.length} 个字段。',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: dialogScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'shareId 和明文 keypass 都等同读取权限：不要发到聊天、群或工单。'
                    '模型一旦读取到值，值会永久留在它的上下文里，无法靠撤销收回。'
                    '需要撤销时可在顶部提示条或本机 CLI 访问里操作，撤销会同时删除文件。',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      height: 1.5,
                      color: dialogScheme.error,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: issued.plaintext));
                if (dialogContext.mounted) {
                  dialogContext.showAppMessage('已复制 keypass（会进入聊天历史）');
                }
              },
              icon: const Icon(Icons.key_rounded, size: 18),
              label: const Text('复制 keypass（会进入聊天历史）'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('完成'),
            ),
            FilledButton.icon(
              onPressed: () async {
                final commands = <String>[
                  for (final share in issued.record.shares)
                    _vaultCommand(share.id, file.path),
                ];
                await Clipboard.setData(
                  ClipboardData(text: commands.join('\n')),
                );
                if (dialogContext.mounted) {
                  dialogContext.showAppMessage('已复制读取命令（不含明文口令）');
                }
              },
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('复制读取命令'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _revoke(VaultKeypass keypass) async {
    final confirmed = await showAppConfirm(
      context,
      title: '撤销 keypass？',
      message: '撤销后使用「${keypass.label}」的 CLI 会立即失败，无法恢复；需要重新生成。',
      actionLabel: '撤销',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    await _store.revoke(keypass.id);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final unlocked = VaultState.instance.unlocked;
    final keypasses = _store.keypasses;
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.terminal_rounded, size: 22),
          SizedBox(width: 8),
          Text('本机 CLI 访问'),
        ],
      ),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _service.isRunning
                    ? '服务运行中：127.0.0.1:${_service.boundPort ?? '-'}'
                    : unlocked
                    ? '服务未启动'
                    : '保险箱未解锁，服务不会启动。',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (_service.lastError != null) ...[
                const SizedBox(height: 6),
                Text(
                  _service.lastError!,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.error,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('启用本机 CLI 访问'),
                subtitle: const Text('关闭后不监听任何端口，已生成的 keypass 保留但不可用'),
                value: _store.enabled,
                onChanged: _store.isReady && !_busy ? _toggleEnabled : null,
              ),
              const SizedBox(height: 4),
              Text(
                '每个 keypass 只绑定签发时选中的字段，读取时使用临时 shareId。'
                'shareId 与本地 keypass 文件组合后才有效，两者都按密钥对待，'
                '不要发到聊天或群；密码字段永不返回，锁箱后服务立即停止。',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  height: 1.55,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'keypass',
                      style: TextStyle(
                        fontSize: AppTextSizes.title,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: _busy || !_store.isReady ? null : _generate,
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('生成并保存到本地'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (keypasses.isEmpty)
                Text(
                  '还没有 keypass。',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                )
              else
                for (final keypass in keypasses)
                  _KeypassTile(
                    keypass: keypass,
                    onRevoke: _busy ? null : () => unawaited(_revoke(keypass)),
                  ),
              const SizedBox(height: 14),
              Divider(color: scheme.outlineVariant.withValues(alpha: 0.45)),
              const SizedBox(height: 10),
              Text(
                'CLI：dist/vault/vault.exe status --json\n'
                'keypass 通过 --keypass-file 或 DOBUILDER_VAULT_KEYPASS 提供。',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  height: 1.5,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ),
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

class _KeypassTile extends StatelessWidget {
  const _KeypassTile({required this.keypass, required this.onRevoke});

  final VaultKeypass keypass;
  final VoidCallback? onRevoke;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final now = DateTime.now();
    final active = keypass.isActive(now);
    final state = keypass.isRevoked
        ? '已撤销'
        : keypass.isExpired(now)
        ? '已过期'
        : '有效至 ${formatDateTime(keypass.expiresAt)}';
    final bits = <String>[
      '${keypass.shares.length} 个字段',
      state,
      if (keypass.allowSecret) 'secret · 5 分钟',
    ];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(
            keypass.allowSecret
                ? Icons.vpn_key_outlined
                : Icons.terminal_outlined,
            size: 18,
            color: active ? scheme.primary : scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  keypass.label,
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  bits.join(' · '),
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                  ),
                ),
              ],
            ),
          ),
          if (active)
            TextButton(
              onPressed: onRevoke,
              style: TextButton.styleFrom(foregroundColor: scheme.error),
              child: const Text('撤销'),
            )
          else
            Text(
              '已失效',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            ),
        ],
      ),
    );
  }
}

class _KeypassDraft {
  const _KeypassDraft({
    required this.label,
    required this.ttl,
    required this.allowSecret,
  });

  final String label;
  final Duration ttl;
  final bool allowSecret;
}

class _GenerateKeypassDialog extends StatefulWidget {
  const _GenerateKeypassDialog();

  @override
  State<_GenerateKeypassDialog> createState() => _GenerateKeypassDialogState();
}

class _GenerateKeypassDialogState extends State<_GenerateKeypassDialog> {
  final TextEditingController _label = TextEditingController(text: '本机 CLI');
  Duration _ttl = vaultDefaultKeypassTtl;
  bool _allowSecret = false;
  String? _labelError;

  static const List<Duration> _ttlOptions = <Duration>[
    Duration(minutes: 5),
    Duration(minutes: 30),
    Duration(hours: 2),
    Duration(hours: 24),
    Duration(days: 7),
  ];

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  void _submit() {
    final label = _label.text.trim();
    if (label.isEmpty) {
      setState(() => _labelError = '请填写 keypass 名称');
      return;
    }
    Navigator.of(context).pop(
      _KeypassDraft(
        label: label,
        ttl: _allowSecret ? vaultSecretKeypassTtl : _ttl,
        allowSecret: _allowSecret,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('生成 keypass'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _label,
              autofocus: true,
              decoration: InputDecoration(
                labelText: '名称',
                hintText: '例如：本地助手',
                errorText: _labelError,
              ),
              onChanged: (_) {
                if (_labelError != null) {
                  setState(() => _labelError = null);
                }
              },
            ),
            const SizedBox(height: 14),
            DropdownButtonFormField<Duration>(
              initialValue: _ttl,
              decoration: const InputDecoration(labelText: '有效期'),
              items: <DropdownMenuItem<Duration>>[
                for (final ttl
                    in _allowSecret
                        ? const <Duration>[vaultSecretKeypassTtl]
                        : _ttlOptions)
                  DropdownMenuItem<Duration>(
                    value: ttl,
                    child: Text(_ttlLabel(ttl)),
                  ),
              ],
              onChanged: _allowSecret
                  ? null
                  : (value) {
                      if (value != null) {
                        setState(() => _ttl = value);
                      }
                    },
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('允许读取密钥项'),
              subtitle: Text(
                '密钥项（PEM / 长令牌）风险最高；开启后有效期固定 5 分钟，最多读 '
                '$vaultSecretReadLimit 次。',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              value: _allowSecret,
              onChanged: (value) {
                setState(() {
                  _allowSecret = value;
                  _ttl = value ? vaultSecretKeypassTtl : vaultDefaultKeypassTtl;
                });
              },
            ),
            const SizedBox(height: 4),
            Text(
              'keypass 只显示一次；本机同用户程序都可能使用保存它的文件。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.5,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('生成')),
      ],
    );
  }

  static String _ttlLabel(Duration ttl) {
    if (ttl.inDays >= 1) {
      return '${ttl.inDays} 天';
    }
    if (ttl.inHours >= 1) {
      return '${ttl.inHours} 小时';
    }
    return '${ttl.inMinutes} 分钟';
  }
}

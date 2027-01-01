import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/vault/vault_cli_keypass_store.dart';
import 'package:lgroup_app_kit/services/vault/vault_cli_service.dart';
import 'package:lgroup_app_kit/services/vault/vault_ctl_grant_store.dart';

/// 账号面板 → 授权管理：集中管理敏感本机 CLI 授权（lgctl vault）与旧 keypass。
///
/// 签发新的敏感 CLI 授权必须在「账号已登录 + 保险箱已解锁」状态下由用户手动点击；
/// CLI 本身不能自签发授权。
class CliAccessPage extends StatefulWidget {
  const CliAccessPage({super.key, required this.dataDirectory, this.account});

  final Directory dataDirectory;
  final AccountController? account;

  @override
  State<CliAccessPage> createState() => _CliAccessPageState();
}

class _CliAccessPageState extends State<CliAccessPage> {
  static const List<({String label, Duration ttl})> _ttlOptions =
      <({String label, Duration ttl})>[
        (label: '15 分钟', ttl: Duration(minutes: 15)),
        (label: '30 分钟', ttl: Duration(minutes: 30)),
        (label: '1 小时', ttl: Duration(hours: 1)),
        (label: '24 小时', ttl: Duration(hours: 24)),
        (label: '7 天', ttl: Duration(days: 7)),
      ];

  final VaultCtlGrantStore _grantStore = VaultCtlGrantStore.instance;
  final VaultCliKeypassStore _keypassStore = VaultCliKeypassStore.instance;
  final TextEditingController _labelController = TextEditingController(
    text: 'lgctl vault',
  );

  bool _allowWrite = false;
  Duration _ttl = const Duration(minutes: 30);
  IssuedVaultCtlGrant? _issued;
  bool _issuing = false;
  bool _keypassBusy = false;

  bool get _signedIn => widget.account?.signedIn ?? false;

  @override
  void initState() {
    super.initState();
    _grantStore.addListener(_onStoreChanged);
    _keypassStore.addListener(_onStoreChanged);
    widget.account?.addListener(_onStoreChanged);
    unawaited(_grantStore.ensure(widget.dataDirectory));
    if (!_keypassStore.isReady) {
      unawaited(_keypassStore.init(widget.dataDirectory));
    }
  }

  @override
  void didUpdateWidget(covariant CliAccessPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account != widget.account) {
      oldWidget.account?.removeListener(_onStoreChanged);
      widget.account?.addListener(_onStoreChanged);
    }
    if (oldWidget.dataDirectory.path != widget.dataDirectory.path) {
      unawaited(_grantStore.ensure(widget.dataDirectory));
    }
  }

  @override
  void dispose() {
    _grantStore.removeListener(_onStoreChanged);
    _keypassStore.removeListener(_onStoreChanged);
    widget.account?.removeListener(_onStoreChanged);
    _labelController.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _issueGrant() async {
    if (!_signedIn) {
      context.showAppError('请先在左下角账号入口登录账号，再生成敏感 CLI 授权');
      return;
    }
    setState(() => _issuing = true);
    try {
      final issued = await _grantStore.issue(
        label: _labelController.text,
        allowWrite: _allowWrite,
        ttl: _ttl,
        accountLabel: 'signed-in',
      );
      if (!mounted) {
        return;
      }
      setState(() => _issued = issued);
      showGlobalAppMessage('授权已生成并保存到本机令牌文件');
    } on VaultCtlGrantException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'CliAccess',
        '生成 CLI 授权失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('生成授权失败：${error.message}');
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'CliAccess',
        '生成 CLI 授权异常',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('生成授权失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _issuing = false);
      }
    }
  }

  Future<void> _revokeGrant(String id) async {
    try {
      await _grantStore.revoke(id);
      if (!mounted) {
        return;
      }
      if (_issued?.record.id == id) {
        setState(() => _issued = null);
      }
      showGlobalAppMessage('已撤销授权 $id');
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'CliAccess',
        '撤销 CLI 授权失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('撤销授权失败：$error');
      }
    }
  }

  Future<void> _toggleLegacyKeypass(bool enabled) async {
    setState(() => _keypassBusy = true);
    try {
      await _keypassStore.setEnabled(enabled);
      final error = await VaultCliService.instance.applySettings();
      if (!mounted) {
        return;
      }
      if (error != null) {
        context.showAppError(error);
      } else {
        showGlobalAppMessage(enabled ? '已开启字段级只读访问' : '已关闭字段级只读访问');
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'CliAccess',
        '切换旧 keypass 开关失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('切换失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _keypassBusy = false);
      }
    }
  }

  Future<void> _revokeLegacyKeypass(String id) async {
    try {
      await _keypassStore.revoke(id);
      if (mounted) {
        showGlobalAppMessage('已撤销 keypass $id');
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'CliAccess',
        '撤销 keypass 失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('撤销失败：$error');
      }
    }
  }

  Future<void> _copy(String text, String message) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      showGlobalAppMessage(message);
    }
  }

  String _folderCommand(VaultCtlGrant grant) {
    final path = _grantStore.tokenFileFor(grant.id).path;
    return 'lgctl vault folders list --grant-file "$path"';
  }

  String _formatTime(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }

  String _grantStatus(VaultCtlGrant grant, DateTime now) {
    if (grant.isRevoked) {
      return '已撤销';
    }
    if (grant.isExpired(now)) {
      return '已过期';
    }
    return '有效';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final now = DateTime.now();
    final grants = _grantStore.grants;
    final keypasses = _keypassStore.keypasses;

    return ListView(
      padding: AppSpacing.pagePadding,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(Icons.verified_user_rounded, color: colors.primary),
            const SizedBox(width: 8),
            Text('授权管理', style: theme.textTheme.headlineSmall),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '集中管理本机敏感 CLI 的访问授权。保险箱的 lgctl vault 命令（文件夹凭据 / 密码凭据的读写）'
          '属于敏感 CLI：令牌只能在账号已登录、保险箱已解锁时由你在此手动生成，CLI 不能自行申请。',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        Card(
          color: _signedIn
              ? colors.surfaceContainerHighest
              : colors.errorContainer,
          child: ListTile(
            leading: Icon(
              _signedIn
                  ? Icons.account_circle_rounded
                  : Icons.warning_amber_rounded,
              color: _signedIn ? colors.primary : colors.onErrorContainer,
            ),
            title: Text(
              _signedIn ? '账号已登录：可以生成敏感 CLI 授权' : '账号未登录：暂不能生成敏感 CLI 授权',
            ),
            subtitle: Text(
              _signedIn
                  ? '授权文件只保存在本机数据目录（0600），可随时在此撤销；退出登录后敏感 CLI 立即不可用。'
                  : '请先在左下角账号入口登录，再回到本页点击「生成授权」。',
            ),
          ),
        ),
        const SizedBox(height: 20),
        Text('敏感 CLI 授权（lgctl vault）', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                TextField(
                  controller: _labelController,
                  enabled: !_issuing,
                  decoration: const InputDecoration(
                    labelText: '授权名称',
                    helperText: '只用于在列表中辨认，例如 lgctl vault',
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    ChoiceChip(
                      label: const Text('只读'),
                      selected: !_allowWrite,
                      onSelected: _issuing
                          ? null
                          : (_) => setState(() => _allowWrite = false),
                    ),
                    ChoiceChip(
                      label: const Text('读写（可写入 / 删除）'),
                      selected: _allowWrite,
                      onSelected: _issuing
                          ? null
                          : (_) => setState(() => _allowWrite = true),
                    ),
                    DropdownButton<Duration>(
                      value: _ttl,
                      onChanged: _issuing
                          ? null
                          : (value) {
                              if (value != null) {
                                setState(() => _ttl = value);
                              }
                            },
                      items: <DropdownMenuItem<Duration>>[
                        for (final option in _ttlOptions)
                          DropdownMenuItem<Duration>(
                            value: option.ttl,
                            child: Text('有效期 ${option.label}'),
                          ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: <Widget>[
                    FilledButton.icon(
                      onPressed: (!_signedIn || _issuing) ? null : _issueGrant,
                      icon: const Icon(Icons.add_moderator_outlined),
                      label: const Text('生成授权'),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      _allowWrite ? '将签发：读取 + 写入' : '将签发：仅读取',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
                if (_issued != null) ...<Widget>[
                  const Divider(height: 24),
                  Text(
                    '本次授权令牌（只显示这一次，已写入本机文件）',
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 6),
                  SelectableText(
                    _issued!.plaintext,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
                  ),
                  const SizedBox(height: 6),
                  SelectableText(
                    '令牌文件：${_issued!.file.path}',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: <Widget>[
                      OutlinedButton.icon(
                        onPressed: () => _copy(
                          _folderCommand(_issued!.record),
                          '已复制 lgctl 示例命令',
                        ),
                        icon: const Icon(Icons.terminal_outlined),
                        label: const Text('复制示例命令'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _copy(_issued!.plaintext, '已复制授权令牌'),
                        icon: const Icon(Icons.copy_rounded),
                        label: const Text('复制令牌'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text('已生成的敏感 CLI 授权', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        if (grants.isEmpty)
          Text(
            '暂无敏感 CLI 授权。生成后，lgctl vault 命令会自动使用最新的授权文件，'
            '也可以用 --grant-file 明确指定。',
            style: theme.textTheme.bodySmall,
          )
        else
          for (final grant in grants)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: Icon(
                  grant.isActive(now)
                      ? Icons.key_rounded
                      : Icons.key_off_outlined,
                  color: grant.isActive(now)
                      ? colors.primary
                      : colors.onSurfaceVariant,
                ),
                title: Text('${grant.label} · ${grant.canWrite ? '读写' : '只读'}'),
                subtitle: Text(
                  '状态：${_grantStatus(grant, now)} · 到期：${_formatTime(grant.expiresAt)}\n'
                  '令牌文件：${_grantStore.tokenFileFor(grant.id).path}',
                ),
                isThreeLine: true,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (grant.isActive(now))
                      IconButton(
                        tooltip: '复制示例命令',
                        onPressed: () =>
                            _copy(_folderCommand(grant), '已复制 lgctl 示例命令'),
                        icon: const Icon(Icons.terminal_outlined),
                      ),
                    if (!grant.isRevoked)
                      TextButton(
                        onPressed: () => _revokeGrant(grant.id),
                        child: const Text('撤销'),
                      ),
                  ],
                ),
              ),
            ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('常用命令示例', style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                SelectableText(
                  'lgctl vault folders list --grant-file "<令牌文件>"\n'
                  'lgctl vault folders create --name 资料 --yes --grant-file "<令牌文件>"\n'
                  'lgctl vault folders mount <folderId> --yes --grant-file "<令牌文件>"\n'
                  'lgctl vault folders extend <folderId> --yes --grant-file "<令牌文件>"\n'
                  'lgctl vault folders lock <folderId> --yes --grant-file "<令牌文件>"\n'
                  'lgctl vault folders putFile <folderId> <本机文件> --yes --grant-file "<令牌文件>"\n'
                  'lgctl vault folders listFiles <folderId> --grant-file "<令牌文件>"\n'
                  'lgctl vault folders getFile <folderId> <相对路径> --out <导出文件> --grant-file "<令牌文件>"\n'
                  'lgctl vault items list --grant-file "<令牌文件>"\n'
                  '写入/删除命令需要「读写」授权并加 --yes（删除还需 --force）。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
        Text('字段级只读授权（旧 vault CLI）', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        Card(
          child: Column(
            children: <Widget>[
              SwitchListTile(
                title: const Text('允许本机 vault CLI 只读访问已开放字段'),
                subtitle: const Text(
                  '对应保险箱条目里的「允许本机 CLI 读取」；关闭后已有 keypass 保留但不可用。',
                ),
                value: _keypassStore.enabled,
                onChanged: _keypassBusy ? null : _toggleLegacyKeypass,
              ),
              if (keypasses.isNotEmpty) const Divider(height: 1),
              for (final keypass in keypasses)
                ListTile(
                  dense: true,
                  title: Text(
                    '${keypass.label} · ${keypass.allowSecret ? '含密钥项' : '普通字段'}',
                  ),
                  subtitle: Text(
                    '状态：${keypass.isRevoked ? '已撤销' : (keypass.isExpired(now) ? '已过期' : '有效')} · '
                    '到期：${_formatTime(keypass.expiresAt)} · 字段数：${keypass.shares.length}',
                  ),
                  trailing: keypass.isRevoked
                      ? null
                      : TextButton(
                          onPressed: () => _revokeLegacyKeypass(keypass.id),
                          child: const Text('撤销'),
                        ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

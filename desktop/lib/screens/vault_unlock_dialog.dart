import 'package:flutter/material.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';

import 'package:lgroup_app_kit/core/design_tokens.dart';

/// 主密码输入弹窗。
///
/// 启动时不再要求输入密码，第一次打开保险箱、备份或回收站时由这里统一
/// 解锁；本次运行内只需要输入一次。没有密码库时切换为「设置主密码」。
class VaultUnlockDialog extends StatefulWidget {
  const VaultUnlockDialog({
    super.key,
    required this.setup,
    required this.onSubmit,
    this.onRestoreRequested,
  });

  /// 还没有加密密码库，需要新建主密码。
  final bool setup;

  /// 返回 null 表示成功，否则返回要展示给用户的错误信息。
  final Future<String?> Function(String password) onSubmit;

  /// 首次使用时从已有备份恢复，而不是新建密码库。
  final VoidCallback? onRestoreRequested;

  @override
  State<VaultUnlockDialog> createState() => _VaultUnlockDialogState();
}

class _VaultUnlockDialogState extends State<VaultUnlockDialog> {
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _confirmController = TextEditingController();
  final FocusNode _passwordFocus = FocusNode();

  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _passwordFocus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _passwordController.dispose();
    _confirmController.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  String? _validate() {
    final password = _passwordController.text;
    if (password.isEmpty) {
      setState(() => _error = '请输入主密码');
      _passwordFocus.requestFocus();
      return null;
    }
    if (widget.setup) {
      if (password.length < 6) {
        setState(() => _error = '主密码至少需要 6 位');
        _passwordFocus.requestFocus();
        return null;
      }
      if (password != _confirmController.text) {
        setState(() => _error = '两次输入的主密码不一致');
        return null;
      }
    }
    setState(() => _error = null);
    return password;
  }

  Future<void> _submit() async {
    if (_busy) {
      return;
    }
    final password = _validate();
    if (password == null) {
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await widget.onSubmit(password);
    if (!mounted) {
      return;
    }
    if (error == null) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _busy = false;
      _error = error;
    });
    _passwordFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return AlertDialog(
      title: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
            ),
            alignment: Alignment.center,
            child: Icon(
              widget.setup
                  ? Icons.enhanced_encryption_rounded
                  : Icons.lock_rounded,
              size: 20,
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              widget.setup ? '设置主密码' : '解锁保险箱',
              style: const TextStyle(
                fontSize: AppTextSizes.heading,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.setup
                  ? '主密码用于加密密码库，并作为日记备份的加密密钥。'
                        '设置后请妥善保管，忘记后无法恢复已加密的数据。'
                  : '输入主密码后即可查看保险箱，本次运行内备份和回收站也会一起启用。',
              style: TextStyle(
                fontSize: AppTextSizes.body,
                height: 1.6,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 18),
            TextField(
              controller: _passwordController,
              focusNode: _passwordFocus,
              obscureText: _obscure,
              autofillHints: const [AutofillHints.password],
              textInputAction: widget.setup
                  ? TextInputAction.next
                  : TextInputAction.done,
              onChanged: (_) {
                if (_error != null) {
                  setState(() => _error = null);
                }
              },
              onSubmitted: widget.setup ? null : (_) => _submit(),
              decoration: InputDecoration(
                hintText: '主密码',
                prefixIcon: const Icon(Icons.key_rounded, size: 19),
                suffixIcon: IconButton(
                  tooltip: _obscure ? '显示密码' : '隐藏密码',
                  onPressed: () => setState(() => _obscure = !_obscure),
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 19,
                  ),
                ),
              ),
            ),
            if (widget.setup) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _confirmController,
                obscureText: _obscure,
                autofillHints: const [AutofillHints.password],
                textInputAction: TextInputAction.done,
                onChanged: (_) {
                  if (_error != null) {
                    setState(() => _error = null);
                  }
                },
                onSubmitted: (_) => _submit(),
                decoration: const InputDecoration(
                  hintText: '确认主密码',
                  prefixIcon: Icon(Icons.lock_outline_rounded, size: 19),
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  color: scheme.error,
                ),
              ),
            ],
            if (widget.setup) ...[
              if (widget.onRestoreRequested != null) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _busy
                        ? null
                        : () {
                            Navigator.of(context).pop(false);
                            widget.onRestoreRequested?.call();
                          },
                    icon: const Icon(Icons.restore_rounded, size: 16),
                    label: const Text('已有备份？从备份恢复'),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const AppLoadingIndicator(
                  size: AppLoadingSize.md,
                  strokeWidth: 2,
                )
              : Text(widget.setup ? '设置并解锁' : '解锁'),
        ),
      ],
    );
  }
}

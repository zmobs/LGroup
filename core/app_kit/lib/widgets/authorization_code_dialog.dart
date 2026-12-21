import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app_feedback.dart';
import '../core/design_tokens.dart';

class AuthorizationCodeDialog extends StatefulWidget {
  const AuthorizationCodeDialog({super.key, required this.authorizationUri});

  final Uri authorizationUri;

  @override
  State<AuthorizationCodeDialog> createState() =>
      _AuthorizationCodeDialogState();
}

class _AuthorizationCodeDialogState extends State<AuthorizationCodeDialog> {
  final TextEditingController _controller = TextEditingController();
  bool _canSubmit = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_handleChanged);
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_handleChanged)
      ..dispose();
    super.dispose();
  }

  void _handleChanged() {
    final canSubmit = _controller.text.trim().isNotEmpty;
    if (canSubmit != _canSubmit) {
      setState(() => _canSubmit = canSubmit);
    }
  }

  Future<void> _openAuthorizationPage() async {
    final opened = await launchUrl(
      widget.authorizationUri,
      mode: LaunchMode.externalApplication,
    );
    if (!opened && mounted) {
      context.showAppError('无法打开浏览器，请手动访问授权链接');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('粘贴百度授权码'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '1. 在浏览器中登录百度账号并同意授权。\n'
              '2. 页面会显示 Authorization Code，复制后粘贴到下方。\n'
              '3. 授权码 10 分钟内有效。',
              style: TextStyle(
                fontSize: AppTextSizes.body,
                height: 1.6,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '如果浏览器提示「应用不存在」，请确认填写的是 AppKey，而不是 AppId 或 SecretKey。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.5,
                color: scheme.error,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _controller,
              autofocus: true,
              minLines: 1,
              maxLines: 3,
              enableSuggestions: false,
              autocorrect: false,
              style: const TextStyle(fontSize: AppTextSizes.bodyLarge),
              decoration: const InputDecoration(
                hintText: '粘贴授权码，或包含 code 的回调链接',
                prefixIcon: Icon(Icons.password_rounded, size: 18),
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _openAuthorizationPage,
                icon: const Icon(Icons.open_in_browser_rounded, size: 17),
                label: const Text('重新打开授权页'),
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
        FilledButton(
          onPressed: _canSubmit
              ? () => Navigator.of(context).pop(_controller.text.trim())
              : null,
          child: const Text('完成授权'),
        ),
      ],
    );
  }
}

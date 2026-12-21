import 'package:flutter/material.dart';

import '../core/design_tokens.dart';

class RemoteUrlDialog extends StatefulWidget {
  const RemoteUrlDialog({super.key, required this.initialUrl});

  final String initialUrl;

  @override
  State<RemoteUrlDialog> createState() => _RemoteUrlDialogState();
}

class _RemoteUrlDialogState extends State<RemoteUrlDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialUrl,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _controller.text.trim();
    if (value.isEmpty) {
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final canSave = _controller.text.trim().isNotEmpty;

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.link_rounded, size: 20, color: scheme.primary),
          const SizedBox(width: 8),
          const Text(
            '远程仓库',
            style: TextStyle(
              fontSize: AppTextSizes.titleLarge,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
              decoration: const InputDecoration(
                labelText: 'origin 地址',
                hintText: 'https://example.com/team/repo.git',
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '支持 HTTPS 或 SSH 地址，例如 git@example.com:team/repo.git。'
              '保存后会用于推送当前分支。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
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
          onPressed: canSave ? _submit : null,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

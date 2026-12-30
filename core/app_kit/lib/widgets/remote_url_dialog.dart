import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import 'app_form_dialog.dart';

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

    return AppFormDialog(
      title: '远程仓库',
      icon: Icons.link_rounded,
      width: 460,
      confirmLabel: '保存',
      confirmEnabled: canSave,
      onConfirm: _submit,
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
    );
  }
}

import 'package:flutter/material.dart';

import '../core/design_tokens.dart';

/// 输入工程别名；返回别名文本（空串表示清除别名），取消返回 null。
Future<String?> showProjectAliasDialog(
  BuildContext context, {
  required String projectName,
  required String initialAlias,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _ProjectAliasDialog(
      projectName: projectName,
      initialAlias: initialAlias,
    ),
  );
}

class _ProjectAliasDialog extends StatefulWidget {
  const _ProjectAliasDialog({
    required this.projectName,
    required this.initialAlias,
  });

  /// 工程目录名；没有别名时作为提示文案展示。
  final String projectName;

  /// 已设置的别名，用于回填输入框。
  final String initialAlias;

  @override
  State<_ProjectAliasDialog> createState() => _ProjectAliasDialogState();
}

class _ProjectAliasDialogState extends State<_ProjectAliasDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialAlias,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _confirm() {
    Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasAlias = widget.initialAlias.trim().isNotEmpty;

    return AlertDialog(
      title: const Text('设置工程别名'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '目录名：${widget.projectName}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '别名',
                hintText: '给工程起一个好认的名字',
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _confirm(),
            ),
            const SizedBox(height: 10),
            Text(
              '别名只在本机显示，用来区分工程，不改变磁盘上的目录。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.5,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
              ),
            ),
          ],
        ),
      ),
      actions: [
        if (hasAlias)
          TextButton(
            onPressed: () => Navigator.of(context).pop(''),
            child: const Text('清除别名'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _confirm, child: const Text('保存')),
      ],
    );
  }
}

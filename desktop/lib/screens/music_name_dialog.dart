import 'package:flutter/material.dart';

/// 音乐模块通用的名称输入对话框，用于新建 / 重命名分组和标签。
///
/// 分组与标签的重名规则一致（大小写不敏感唯一），只是标题和提示文案不同，
/// 所以共用一套校验，避免两处各写一份还容易写歪。
class MusicNameDialog extends StatefulWidget {
  const MusicNameDialog({
    super.key,
    required this.title,
    required this.fieldLabel,
    required this.hintText,
    required this.existingNames,
    required this.duplicateMessage,
    this.initialName,
    this.maxLength = 40,
  });

  /// 新建时的标题，例如「新建分组」；传了 [initialName] 时自动把前缀
  /// 「新建」替换成「重命名」，所以调用方只需要描述新建场景。
  final String title;
  final String fieldLabel;
  final String hintText;

  /// 已存在名字的小写形式，用于大小写不敏感的重名校验。
  final Set<String> existingNames;

  /// 重名时的提示文案，例如「已存在同名分组」。
  final String duplicateMessage;

  final String? initialName;
  final int maxLength;

  /// 返回填写并校验通过的名称，取消时返回 null。
  static Future<String?> show(
    BuildContext context, {
    required String title,
    required String fieldLabel,
    required String hintText,
    required Set<String> existingNames,
    required String duplicateMessage,
    String? initialName,
    int maxLength = 40,
  }) {
    return showDialog<String>(
      context: context,
      builder: (_) => MusicNameDialog(
        title: title,
        fieldLabel: fieldLabel,
        hintText: hintText,
        existingNames: existingNames,
        duplicateMessage: duplicateMessage,
        initialName: initialName,
        maxLength: maxLength,
      ),
    );
  }

  @override
  State<MusicNameDialog> createState() => _MusicNameDialogState();
}

class _MusicNameDialogState extends State<MusicNameDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialName ?? '',
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) {
      return;
    }
    Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final renaming = widget.initialName != null;
    final title = renaming && widget.title.startsWith('新建')
        ? '重命名${widget.title.substring(2)}'
        : widget.title;
    return AlertDialog(
      title: Text(title),
      content: Form(
        key: _formKey,
        child: TextFormField(
          controller: _controller,
          autofocus: true,
          maxLength: widget.maxLength,
          decoration: InputDecoration(
            labelText: widget.fieldLabel,
            hintText: widget.hintText,
            border: const OutlineInputBorder(),
          ),
          validator: (value) {
            final name = value?.trim() ?? '';
            if (name.isEmpty) {
              return '请输入${widget.fieldLabel}';
            }
            if (name.toLowerCase() !=
                    widget.initialName?.trim().toLowerCase() &&
                widget.existingNames.contains(name.toLowerCase())) {
              return widget.duplicateMessage;
            }
            return null;
          },
          onFieldSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('保存')),
      ],
    );
  }
}

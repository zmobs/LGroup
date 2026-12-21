import 'package:flutter/material.dart';

/// 单行文本输入对话框：自己持有并释放 TextEditingController。
///
/// 不能在 `showDialog` 返回后立刻 dispose：关闭动画期间 TextField 还挂在
/// 路由上，会在下一帧触发「Controller used after being disposed」。
///
/// 账号对话框（邀请用户）与用户聊天室（新建聊天室）共用这一个对话框，避免
/// 两处各写一份、行为慢慢漂移。
class TextPromptDialog extends StatefulWidget {
  const TextPromptDialog({
    super.key,
    required this.title,
    required this.label,
    required this.confirmLabel,
    this.helperText,
    this.keyboardType,
    this.maxLength = 120,
    this.initialValue = '',
  });

  final String title;
  final String label;
  final String confirmLabel;
  final String? helperText;
  final TextInputType? keyboardType;
  final int maxLength;

  /// 打开时预填的内容（例如修改昵称）。
  final String initialValue;

  @override
  State<TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<TextPromptDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _controller.text.trim());

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: widget.maxLength,
        keyboardType: widget.keyboardType,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: widget.label,
          helperText: widget.helperText,
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: Text(widget.confirmLabel)),
      ],
    );
  }
}

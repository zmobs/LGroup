import 'package:flutter/material.dart';

import '../core/design_tokens.dart';

/// 文件夹凭据的名称输入弹窗。
///
/// 名称是**给人看的别名**，与它托管的目录没有必然关系：它不参与加密、
/// 不进密文存储，也不会因为改名而让已经交给外部软件的稳定路径失效。
///
/// 控制器由弹窗自己持有并释放：`showDialog` 的 Future 在路由 pop 时就完成，
/// 直接由调用方 dispose 会在退出动画里访问已释放的 controller。
class VaultNameDialog extends StatefulWidget {
  const VaultNameDialog({
    super.key,
    required this.title,
    required this.initialName,
    this.helper,
    this.confirmLabel = '保存',
  });

  final String title;

  /// 打开弹窗时带出的名称；已全选，直接输入即可替换。
  final String initialName;

  /// 弹窗里的一行说明，讲清这个名称会不会影响别的东西。
  final String? helper;

  final String confirmLabel;

  /// 弹出输入框。返回 null 表示用户取消。
  ///
  /// 名称为空时弹窗自己拦住（错误提示贴着输入框），不会返回空串。
  static Future<String?> show(
    BuildContext context, {
    required String title,
    required String initialName,
    String? helper,
    String confirmLabel = '保存',
  }) {
    return showDialog<String>(
      context: context,
      builder: (_) => VaultNameDialog(
        title: title,
        initialName: initialName,
        helper: helper,
        confirmLabel: confirmLabel,
      ),
    );
  }

  @override
  State<VaultNameDialog> createState() => _VaultNameDialogState();
}

class _VaultNameDialogState extends State<VaultNameDialog> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialName,
  );

  @override
  void initState() {
    super.initState();
    // 全选旧名称：直接输入即可替换，和系统重命名的习惯一致。
    _controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _controller.text.length,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    // 名称为空就地提示，不弹出去、不把错误抛给调用方。
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(widget.title),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFormField(
              controller: _controller,
              autofocus: true,
              maxLength: 60,
              decoration: const InputDecoration(labelText: '名称'),
              validator: (value) =>
                  (value ?? '').trim().isEmpty ? '名称不能为空' : null,
              onFieldSubmitted: (_) => _submit(),
            ),
            if (widget.helper != null)
              Text(
                widget.helper!,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  height: 1.5,
                  color: scheme.onSurfaceVariant,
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
        FilledButton(onPressed: _submit, child: Text(widget.confirmLabel)),
      ],
    );
  }
}

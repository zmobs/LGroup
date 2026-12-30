import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/app_feedback.dart';
import '../core/design_tokens.dart';
import '../services/backup/backup_provider.dart';

/// 通用备份供应商表单的提交结果。
class BackupProviderFormResult {
  const BackupProviderFormResult({required this.config, required this.secrets});

  final Map<String, Object?> config;
  final Map<String, Object?> secrets;
}

/// 按供应商描述符渲染配置表单。
///
/// 校验在弹窗内完成（必填项贴在输入框下方报错），只有全部通过才返回结果；
/// 取消返回 null。新增与恢复两个入口共用同一套表单交互，避免各写一份校验
/// 逻辑把错误丢到弹窗外的 SnackBar 上。
Future<BackupProviderFormResult?> showBackupProviderFormDialog(
  BuildContext context, {
  required BackupProviderDescriptor descriptor,
  required String title,
  String confirmLabel = '保存',
  bool showDescription = false,
}) {
  return showDialog<BackupProviderFormResult>(
    context: context,
    builder: (_) => _BackupProviderFormDialog(
      descriptor: descriptor,
      title: title,
      confirmLabel: confirmLabel,
      showDescription: showDescription,
    ),
  );
}

class _BackupProviderFormDialog extends StatefulWidget {
  const _BackupProviderFormDialog({
    required this.descriptor,
    required this.title,
    required this.confirmLabel,
    required this.showDescription,
  });

  final BackupProviderDescriptor descriptor;
  final String title;
  final String confirmLabel;
  final bool showDescription;

  @override
  State<_BackupProviderFormDialog> createState() =>
      _BackupProviderFormDialogState();
}

class _BackupProviderFormDialogState extends State<_BackupProviderFormDialog> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  late final Map<String, TextEditingController> _controllers;

  @override
  void initState() {
    super.initState();
    _controllers = <String, TextEditingController>{
      for (final field in widget.descriptor.fields)
        field.key: TextEditingController(),
    };
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _pickDirectory(String key) async {
    try {
      final path = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择本地备份目录',
      );
      final trimmed = path?.trim();
      if (trimmed != null && trimmed.isNotEmpty && mounted) {
        _controllers[key]?.text = trimmed;
      }
    } catch (error) {
      if (mounted) {
        context.showAppError('无法打开目录选择器：$error');
      }
    }
  }

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    final config = <String, Object?>{};
    final secrets = <String, Object?>{};
    for (final field in widget.descriptor.fields) {
      final value = _controllers[field.key]?.text.trim() ?? '';
      if (field.kind == BackupProviderFieldKind.capacityLimit) {
        if (value.isEmpty) {
          continue;
        }
        final gb = double.tryParse(value);
        if (gb == null || gb <= 0) {
          return;
        }
        config[field.key] = (gb * 1024 * 1024 * 1024).round();
      } else if (field.secret) {
        secrets[field.key] = value;
      } else {
        config[field.key] = value;
      }
    }
    Navigator.of(context)
        .pop(BackupProviderFormResult(config: config, secrets: secrets));
  }

  @override
  Widget build(BuildContext context) {
    final descriptor = widget.descriptor;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.showDescription &&
                    descriptor.description.isNotEmpty) ...[
                  Text(descriptor.description),
                  const AppGap.md(),
                ],
                for (final field in descriptor.fields) ...[
                  TextFormField(
                    controller: _controllers[field.key],
                    obscureText: field.secret,
                    readOnly: field.kind == BackupProviderFieldKind.directory,
                    onTap: field.kind == BackupProviderFieldKind.directory
                        ? () => _pickDirectory(field.key)
                        : null,
                    keyboardType:
                        field.kind == BackupProviderFieldKind.capacityLimit
                        ? const TextInputType.numberWithOptions(decimal: true)
                        : null,
                    decoration: InputDecoration(
                      labelText: field.label,
                      hintText: field.hint.isEmpty ? null : field.hint,
                      suffixText:
                          field.kind == BackupProviderFieldKind.capacityLimit
                          ? 'GB'
                          : null,
                      suffixIcon:
                          field.kind == BackupProviderFieldKind.directory
                          ? IconButton(
                              tooltip: '选择目录',
                              onPressed: () => _pickDirectory(field.key),
                              icon: const Icon(
                                Icons.folder_open_rounded,
                                size: 18,
                              ),
                            )
                          : null,
                    ),
                    validator: (value) {
                      final text = (value ?? '').trim();
                      if (field.required && text.isEmpty) {
                        return '请填写${field.label}';
                      }
                      if (field.kind == BackupProviderFieldKind.capacityLimit &&
                          text.isNotEmpty) {
                        final gb = double.tryParse(text);
                        if (gb == null || gb <= 0) {
                          return '请输入大于 0 的数字';
                        }
                      }
                      return null;
                    },
                  ),
                  const AppGap.sm(),
                ],
              ],
            ),
          ),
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

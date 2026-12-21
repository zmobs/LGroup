import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../models/library_group.dart';

/// 文件夹编辑结果。
class LibraryGroupEdit {
  const LibraryGroupEdit({required this.name, required this.note});

  final String name;
  final String note;
}

/// 新建/编辑资料库文件夹。文件夹跨四个分类桶共享，所以没有「类型」选项。
Future<LibraryGroupEdit?> showLibraryGroupDialog(
  BuildContext context, {
  LibraryGroup? group,
  String? parentLabel,
}) {
  final nameController = TextEditingController(text: group?.name ?? '');
  final noteController = TextEditingController(text: group?.note ?? '');
  final formKey = GlobalKey<FormState>();

  return showDialog<LibraryGroupEdit>(
    context: context,
    builder: (dialogContext) {
      final scheme = Theme.of(dialogContext).colorScheme;
      return AlertDialog(
        title: Text(group == null ? '新建文件夹' : '编辑文件夹'),
        content: SizedBox(
          width: 380,
          child: Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: nameController,
                  autofocus: true,
                  maxLength: 40,
                  decoration: const InputDecoration(
                    labelText: '文件夹名称',
                    hintText: '例如：项目资料、素材归档',
                  ),
                  validator: (value) {
                    final text = value?.trim() ?? '';
                    if (text.isEmpty) {
                      return '请输入文件夹名称';
                    }
                    return null;
                  },
                ),
                if (parentLabel != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    '位置：$parentLabel',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: AppSpacing.sm),
                TextFormField(
                  controller: noteController,
                  maxLength: 200,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: '说明（可选）',
                    hintText: '这个文件夹放什么',
                    alignLabelWithHint: true,
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (!(formKey.currentState?.validate() ?? false)) {
                return;
              }
              Navigator.of(dialogContext).pop(
                LibraryGroupEdit(
                  name: nameController.text.trim(),
                  note: noteController.text.trim(),
                ),
              );
            },
            child: const Text('保存'),
          ),
        ],
      );
    },
  ).whenComplete(() {
    nameController.dispose();
    noteController.dispose();
  });
}

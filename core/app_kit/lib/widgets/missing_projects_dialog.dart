import 'package:flutter/material.dart';

import '../core/app_colors.dart';
import '../core/design_tokens.dart';
import '../models/project_record.dart';

/// 工程目录已不存在时的清理确认。
///
/// 返回 true 表示用户选择移除这些失效记录；取消或关闭返回 false，记录保留。
Future<bool> showMissingProjectsDialog(
  BuildContext context, {
  required List<ProjectRecord> projects,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => _MissingProjectsDialog(projects: projects),
  );
  return result ?? false;
}

class _MissingProjectsDialog extends StatelessWidget {
  const _MissingProjectsDialog({required this.projects});

  final List<ProjectRecord> projects;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final warning = AppColors.warning(scheme);
    final count = projects.length;

    return AlertDialog(
      title: Text(count == 1 ? '有 1 个工程目录已不存在' : '有 $count 个工程目录已不存在'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              count == 1
                  ? '这个工程的目录已被删除或移动，应用里还留着指向旧路径的记录：'
                  : '这些工程的目录已被删除或移动，应用里还留着指向旧路径的记录：',
              style: TextStyle(
                fontSize: AppTextSizes.body,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final project in projects) ...[
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.error_outline_rounded,
                            size: 16,
                            color: warning,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  project.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: AppTextSizes.body,
                                    fontWeight: FontWeight.w700,
                                    color: scheme.onSurface,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  project.path,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: AppTextSizes.small,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                    ],
                  ],
                ),
              ),
            ),
            Text(
              '移除记录只会清理应用里的历史记录，不会删除磁盘上的任何文件。',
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
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('稍后处理'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          style: FilledButton.styleFrom(
            backgroundColor: scheme.error,
            foregroundColor: scheme.onError,
          ),
          child: Text(count == 1 ? '移除记录' : '移除 $count 条记录'),
        ),
      ],
    );
  }
}

import 'package:dobuilder_app_core/app_core.dart';
import 'package:dobuilder_app_kit/core/design_tokens.dart';
import 'package:flutter/material.dart';

/// 账号清单在其它设备更新时的取舍弹窗。
///
/// 返回要保留本机选择的 appId 集合；返回 null 表示放弃本地改动。
Future<Set<String>?> showAppManifestConflictDialog(
  BuildContext context,
  AppManifestConflictException conflict,
) {
  final localIds = conflict.local.entries.map((entry) => entry.appId).toSet();
  final selected = <String>{...localIds};
  return showDialog<Set<String>>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        title: const Text('应用清单已在其它设备更新'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '差异：${conflict.diff.summary}',
                style: const TextStyle(fontSize: AppTextSizes.body),
              ),
              const SizedBox(height: AppSpacing.md),
              Text(
                '勾选要保留本机选择的软件，未勾选的采用服务端版本。',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              for (final appId in localIds)
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(appId),
                  value: selected.contains(appId),
                  onChanged: (value) => setDialogState(() {
                    if (value == true) {
                      selected.add(appId);
                    } else {
                      selected.remove(appId);
                    }
                  }),
                ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(null),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(selected),
            child: const Text('保存'),
          ),
        ],
      ),
    ),
  );
}

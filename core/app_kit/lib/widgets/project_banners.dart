import 'package:flutter/material.dart';

import 'git_sync_badge.dart';
import '../core/app_colors.dart';
import '../core/design_tokens.dart';

class ProjectGitMissingBanner extends StatelessWidget {
  const ProjectGitMissingBanner({super.key, required this.onRecheck});

  final VoidCallback onRecheck;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline_rounded, size: 18, color: scheme.tertiary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '未检测到 Git。工程仍可正常浏览和编辑，但不会显示分支和文件变更状态。'
              '安装 Git 并加入 PATH 后，点击右侧按钮即可重新检测。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.6,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(onPressed: onRecheck, child: const Text('重新检测')),
        ],
      ),
    );
  }
}

class ProjectPushAllBanner extends StatelessWidget {
  const ProjectPushAllBanner({
    super.key,
    required this.count,
    required this.busy,
    required this.onPushAll,
  });

  final int count;
  final bool busy;
  final VoidCallback onPushAll;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = gitAheadColor(scheme);
    final dark = scheme.brightness == Brightness.dark;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 9, 8, 9),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: dark ? 0.16 : 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: accent.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_upload_outlined, size: 19, color: accent),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$count 个工程有未推送的提交',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '可以逐个推送，也可以一键推送全部工程。',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          FilledButton.icon(
            onPressed: busy ? null : onPushAll,
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: AppColors.onAccent(scheme),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              textStyle: const TextStyle(
                fontSize: AppTextSizes.body,
                fontWeight: FontWeight.w700,
              ),
            ),
            icon: busy
                ? SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: dark ? accent : AppColors.onAccent(scheme),
                    ),
                  )
                : const Icon(Icons.rocket_launch_outlined, size: 17),
            label: Text(busy ? '推送中…' : '一键推送'),
          ),
        ],
      ),
    );
  }
}

/// 账号里有、但本机还没下载的工程提示。
class ProjectCloudBanner extends StatelessWidget {
  const ProjectCloudBanner({
    super.key,
    required this.count,
    required this.onOpen,
  });

  final int count;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_download_outlined, size: 18, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '账号里还有 $count 个工程未下载：换设备登录主账号后可以在这里克隆。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.6,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(onPressed: onOpen, child: const Text('查看')),
        ],
      ),
    );
  }
}

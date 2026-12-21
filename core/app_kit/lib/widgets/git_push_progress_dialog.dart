import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/git_status_service.dart';
import '../core/design_tokens.dart';

const kPushBackgroundHint = '可以先关闭这个窗口，推送会在后台继续。';

/// 批量推送时的整体进度：当前处理到第几个工程，以及该工程的推送进度。
class GitBatchPushProgress {
  const GitBatchPushProgress({
    required this.currentIndex,
    required this.totalProjects,
    required this.projectName,
    required this.progress,
  });

  /// 当前工程的下标（从 0 开始）。
  final int currentIndex;
  final int totalProjects;
  final String projectName;
  final GitPushProgress progress;

  /// 所有工程合并后的整体完成比例（0~1）。
  double get overallPercent {
    if (totalProjects <= 0) {
      return 0;
    }
    final current = progress.percent ?? 0;
    return ((currentIndex + current) / totalProjects).clamp(0.0, 1.0);
  }
}

/// 推送进行中的进度弹窗。
///
/// 通过 [ValueListenable] 实时刷新阶段和百分比；用户可以选择「在后台继续」，
/// 推送本身不会中断，结束后由调用方给出结果提示。
class GitPushProgressDialog extends StatelessWidget {
  const GitPushProgressDialog({
    super.key,
    required this.projectName,
    required this.progress,
  });

  final String projectName;
  final ValueListenable<GitPushProgress> progress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Row(
          children: [
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: scheme.primary,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '正在推送 $projectName',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: AppTextSizes.titleLarge,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 440,
          child: ValueListenableBuilder<GitPushProgress>(
            valueListenable: progress,
            builder: (context, value, _) {
              final percent = value.percent;
              final detail = value.detail;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          value.stage,
                          style: TextStyle(
                            fontSize: AppTextSizes.body,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      if (percent != null)
                        Text(
                          '${(percent * 100).round()}%',
                          style: TextStyle(
                            fontSize: AppTextSizes.bodyLarge,
                            fontWeight: FontWeight.w800,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            color: scheme.primary,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: percent,
                      minHeight: 7,
                      backgroundColor: scheme.surfaceContainerHighest,
                    ),
                  ),
                  if (detail != null && detail.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      detail,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        height: 1.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(
                    '推送较大仓库时可能需要较长时间，请保持网络连接。$kPushBackgroundHint',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      height: 1.6,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('在后台继续'),
          ),
        ],
      ),
    );
  }
}

/// 一键推送多个工程时的进度弹窗，额外展示整体进度和当前工程序号。
class GitBatchPushProgressDialog extends StatelessWidget {
  const GitBatchPushProgressDialog({super.key, required this.progress});

  final ValueListenable<GitBatchPushProgress> progress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Row(
          children: [
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: scheme.primary,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '正在推送 ${progress.value.totalProjects} 个工程',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: AppTextSizes.titleLarge,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 440,
          child: ValueListenableBuilder<GitBatchPushProgress>(
            valueListenable: progress,
            builder: (context, value, _) {
              final overall = value.overallPercent;
              final percent = value.progress.percent;
              final detail = value.progress.detail;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '第 ${value.currentIndex + 1}/${value.totalProjects} 个：'
                          '${value.projectName}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTextSizes.body,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      Text(
                        '${(overall * 100).round()}%',
                        style: TextStyle(
                          fontSize: AppTextSizes.bodyLarge,
                          fontWeight: FontWeight.w800,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: scheme.primary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: overall,
                      minHeight: 7,
                      backgroundColor: scheme.surfaceContainerHighest,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          value.progress.stage,
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (percent != null)
                        Text(
                          '${(percent * 100).round()}%',
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: percent,
                      minHeight: 4,
                      backgroundColor: scheme.surfaceContainerHighest,
                    ),
                  ),
                  if (detail != null && detail.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      detail,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        height: 1.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(
                    '推送会依次处理每个工程。$kPushBackgroundHint',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      height: 1.6,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('在后台继续'),
          ),
        ],
      ),
    );
  }
}

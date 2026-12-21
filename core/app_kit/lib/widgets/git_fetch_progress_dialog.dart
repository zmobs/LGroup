import 'package:flutter/material.dart';

import '../core/design_tokens.dart';

/// 「获取远端更新」进行中的进度弹窗。
///
/// fetch 只更新本地的远端分支引用，没有可解析的百分比进度，所以只做不确定
/// 进度指示；用户可以选择「在后台继续」，获取本身不会中断，结束后由调用方
/// 给出结果提示。
class GitFetchProgressDialog extends StatelessWidget {
  const GitFetchProgressDialog({super.key, required this.projectName});

  final String projectName;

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
                '正在获取 $projectName 的远端更新',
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
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '只更新本地的远端分支引用，不会改动工作区文件，也不会自动合并。',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  height: 1.6,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                '仓库较大或网络较慢时可能需要几十秒。'
                '可以先关闭这个窗口，获取会在后台继续。',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  height: 1.6,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                ),
              ),
            ],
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

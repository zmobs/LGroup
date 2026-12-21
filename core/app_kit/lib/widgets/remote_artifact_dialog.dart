import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_colors.dart';
import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../core/design_tokens.dart';
import '../core/formatters.dart';
import '../core/web_link.dart';
import '../models/project_artifact_status.dart';
import '../models/project_health.dart';

/// GitHub 产物详情：本地 HEAD 对应的最新运行与各平台产物是否齐全。
///
/// 只读展示；「刷新」会重新走一遍检查，不触发构建。
class RemoteArtifactDialog extends StatefulWidget {
  const RemoteArtifactDialog({
    super.key,
    required this.projectName,
    required this.health,
    this.onRefresh,
  });

  final String projectName;
  final RemoteArtifactHealth health;

  /// 重新检查并返回新的展示结果；为空时不显示刷新按钮。
  final Future<RemoteArtifactHealth> Function()? onRefresh;

  @override
  State<RemoteArtifactDialog> createState() => _RemoteArtifactDialogState();
}

class _RemoteArtifactDialogState extends State<RemoteArtifactDialog> {
  late RemoteArtifactHealth _health = widget.health;
  bool _refreshing = false;

  Future<void> _refresh() async {
    final callback = widget.onRefresh;
    if (callback == null || _refreshing) {
      return;
    }
    setState(() => _refreshing = true);
    try {
      final next = await callback();
      if (!mounted) {
        return;
      }
      setState(() => _health = next);
    } finally {
      if (mounted) {
        setState(() => _refreshing = false);
      }
    }
  }

  String? _openUrl() {
    final check = _health.check;
    if (check == null) {
      return null;
    }
    final runUrl = check.run?.url.trim() ?? '';
    if (runUrl.isNotEmpty) {
      return runUrl;
    }
    if (check.repo.isNotEmpty && check.workflow.isNotEmpty) {
      return 'https://github.com/${check.repo}/actions/workflows/'
          '${Uri.encodeComponent(check.workflow)}';
    }
    return null;
  }

  Future<void> _openInBrowser(String url) async {
    final opened = await openWebLink(url);
    if (opened) {
      return;
    }
    AppLogger.instance.error('RemoteArtifact', '打开 GitHub 产物页面失败', error: url);
    if (mounted) {
      context.showAppError('打开 GitHub 页面失败：$url');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final check = _health.check;
    final state = _health.state;
    final stateColor = switch (state) {
      RemoteArtifactState.ready => AppColors.success(scheme),
      RemoteArtifactState.failed => AppColors.danger(scheme),
      RemoteArtifactState.partial ||
      RemoteArtifactState.missing => AppColors.warning(scheme),
      RemoteArtifactState.building ||
      RemoteArtifactState.checking => scheme.primary,
      RemoteArtifactState.unavailable ||
      RemoteArtifactState.notConfigured => scheme.onSurfaceVariant,
    };
    final targetUrl = _openUrl();

    return AlertDialog(
      title: Text('「${widget.projectName}」GitHub 产物'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                !_health.isConfigured
                    ? '未配置'
                    : _health.state == RemoteArtifactState.checking
                    ? '正在检查 GitHub 产物…'
                    : _health.state == RemoteArtifactState.unavailable
                    ? '检查失败'
                    : '${_health.state.label} · ${check?.readyCount ?? 0}/'
                          '${check?.totalCount ?? 0}',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  fontWeight: FontWeight.w700,
                  color: stateColor,
                ),
              ),
              const SizedBox(height: 10),
              if (!_health.isConfigured)
                Text(
                  '这个工程没有声明 lifecycle.artifacts。',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                )
              else if (check == null)
                Text(
                  '检查完成后会列出每个平台的产物状态。',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                )
              else
                ..._buildCheckBody(context, scheme, check),
              if (_health.isConfigured) ...[
                const SizedBox(height: 12),
                Text(
                  '检查只读取 GitHub，不会触发构建或下载产物。'
                  '${check == null ? '' : '· 最后检查：${formatDateTime(check.checkedAt)}'}',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (widget.onRefresh != null)
          TextButton.icon(
            onPressed: _refreshing ? null : () => unawaited(_refresh()),
            icon: _refreshing
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded, size: 16),
            label: Text(_refreshing ? '检查中' : '刷新'),
          ),
        if (targetUrl != null)
          Tooltip(
            message: targetUrl,
            child: TextButton.icon(
              onPressed: () => unawaited(_openInBrowser(targetUrl)),
              icon: const Icon(Icons.open_in_new_rounded, size: 16),
              label: Text(check?.run == null ? '打开 Actions' : '打开运行'),
            ),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  List<Widget> _buildCheckBody(
    BuildContext context,
    ColorScheme scheme,
    RemoteArtifactCheck check,
  ) {
    final children = <Widget>[];
    if (!check.succeeded) {
      children.add(
        Text(
          check.error ?? '检查 GitHub 产物失败。',
          style: TextStyle(
            fontSize: AppTextSizes.small,
            color: AppColors.danger(scheme),
          ),
        ),
      );
      if (check.headCommit.isNotEmpty) {
        children.add(_detailLine(scheme, '本地提交 ${check.shortHeadCommit}'));
      }
      return children;
    }

    final lines = <String>[
      if (check.repo.isNotEmpty) '仓库 ${check.repo}',
      if (check.workflow.isNotEmpty) '工作流 ${check.workflow}',
      '本地提交 ${check.shortHeadCommit}',
    ];
    for (final line in lines) {
      children.add(_detailLine(scheme, line));
    }
    final run = check.run;
    if (run != null) {
      final runParts = <String>[
        '最新运行 ${run.statusLabel}',
        if (run.branch.isNotEmpty) '分支 ${run.branch}',
        if (run.event.isNotEmpty) '事件 ${run.event}',
      ];
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            runParts.join(' · '),
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    } else {
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            _health.localHeadUnpushed
                ? '本地分支可能尚未推送；GitHub 上没有找到对应的运行，推送后由 CI 产生构建。'
                : 'GitHub 上没有找到这个提交对应的运行。',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    if (check.targets.isNotEmpty) {
      children.add(const SizedBox(height: 12));
      for (final target in check.targets) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _TargetRow(target: target),
          ),
        );
      }
    }
    return children;
  }

  Widget _detailLine(ColorScheme scheme, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Text(
        text,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _TargetRow extends StatelessWidget {
  const _TargetRow({required this.target});

  final RemoteArtifactTargetResult target;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (target.state) {
      RemoteArtifactTargetState.ready => AppColors.success(scheme),
      RemoteArtifactTargetState.failed => AppColors.danger(scheme),
      RemoteArtifactTargetState.missing ||
      RemoteArtifactTargetState.expired => AppColors.warning(scheme),
      RemoteArtifactTargetState.building => scheme.primary,
      RemoteArtifactTargetState.noRun ||
      RemoteArtifactTargetState.unknown => scheme.onSurfaceVariant,
    };
    final icon = switch (target.state) {
      RemoteArtifactTargetState.ready => Icons.check_circle_outline_rounded,
      RemoteArtifactTargetState.failed => Icons.error_outline_rounded,
      RemoteArtifactTargetState.missing ||
      RemoteArtifactTargetState.expired => Icons.inventory_2_outlined,
      RemoteArtifactTargetState.building => Icons.hourglass_top_rounded,
      RemoteArtifactTargetState.noRun ||
      RemoteArtifactTargetState.unknown => Icons.circle_outlined,
    };
    final meta = <String>[
      target.artifact,
      if (target.sizeBytes > 0) formatBytes(target.sizeBytes),
      if (target.createdAt != null) formatDateTime(target.createdAt!),
    ];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(AppRadii.sm),
        border: Border.all(color: color.withValues(alpha: 0.16)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  target.platform,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  meta.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            target.state.label,
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

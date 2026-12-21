import 'package:flutter/material.dart';

import '../core/app_colors.dart';
import '../core/design_tokens.dart';
import '../models/project_artifact_status.dart';
import '../models/project_health.dart';
import '../services/remote_version_service.dart';
import 'git_sync_badge.dart';

/// 各语义分组对应的取色。
///
/// [HealthTone] 只表达语义，颜色在这里按明暗主题给出，切换主题不散落到
/// 各个页面。三个维度各用各的 tone，互不归约。
Color healthToneColor(ColorScheme scheme, HealthTone tone) {
  return switch (tone) {
    HealthTone.success => AppColors.success(scheme),
    HealthTone.push => gitAheadColor(scheme),
    HealthTone.attention => AppColors.warning(scheme),
    HealthTone.error => AppColors.danger(scheme),
    HealthTone.info => scheme.primary,
    HealthTone.neutral => scheme.onSurfaceVariant,
  };
}

/// 卡片左下角的代码状态行：状态灯 + 分支/领先落后/改动数 + 推送按钮。
///
/// 代码是卡片主状态：整卡底色与左竖条也只由它决定，所以推送入口必须和
/// 这行数字在一起，不能再分到右侧按钮区。
class CodeStatusRow extends StatelessWidget {
  const CodeStatusRow({
    super.key,
    required this.code,
    this.onPush,
    this.pushing = false,
    this.pushDisabled = false,
  });

  final CodeHealth code;
  final VoidCallback? onPush;
  final bool pushing;
  final bool pushDisabled;

  static const double _kPushSlot = 24;
  static const double _kPushIcon = 15;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = healthToneColor(scheme, code.tone);
    final summary = code.summary;
    final muted = scheme.onSurfaceVariant.withValues(alpha: 0.9);
    final showPush = onPush != null;
    final canPush = code.canPush && !pushing && !pushDisabled;

    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: color.withValues(alpha: 0.35),
                blurRadius: 4,
                spreadRadius: 0.5,
              ),
            ],
          ),
        ),
        if (summary.isNotEmpty) ...[
          const SizedBox(width: AppSpacing.sm),
          Flexible(
            child: Text(
              summary,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                fontWeight: FontWeight.w600,
                color: muted,
              ),
            ),
          ),
        ],
        if (showPush) ...[
          const SizedBox(width: AppSpacing.xxs),
          IconButton(
            onPressed: canPush ? onPush : null,
            tooltip: pushing
                ? '推送中'
                : pushDisabled
                ? '批量推送中'
                : code.canPush
                ? '推送'
                : '已是最新，没有需要推送的内容',
            style: IconButton.styleFrom(
              minimumSize: const Size(_kPushSlot, _kPushSlot),
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
              disabledForegroundColor: scheme.onSurface.withValues(alpha: 0.22),
            ),
            icon: pushing
                ? const SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    Icons.cloud_upload_outlined,
                    size: _kPushIcon,
                    color: canPush ? gitAheadColor(scheme) : null,
                  ),
          ),
        ],
      ],
    );

    return Tooltip(
      message: '代码：${code.detail}',
      child: Container(
        padding: const EdgeInsets.only(
          left: AppSpacing.sm,
          right: AppSpacing.xxs,
          top: AppSpacing.xxs,
          bottom: AppSpacing.xxs,
        ),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(AppRadii.pill),
          border: Border.all(color: color.withValues(alpha: 0.18)),
        ),
        child: content,
      ),
    );
  }
}

/// 卡片右侧的「构建 + 运行」双图标框。
///
/// 两个入口共享一个描边框：左边构建（点击打开能力菜单，颜色表示构建状态），
/// 右边运行（当前指纹没构建过时置灰）。运行不再是菜单里的一项。
class ProjectActionGroup extends StatelessWidget {
  const ProjectActionGroup({
    super.key,
    required this.buildSlot,
    required this.runSlot,
  });

  final Widget buildSlot;
  final Widget runSlot;

  static const double slot = 30;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final border = scheme.outlineVariant.withValues(alpha: 0.55);
    return Container(
      height: slot,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(AppRadii.sm),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: slot,
            height: slot,
            child: Center(child: buildSlot),
          ),
          Container(width: 1, height: 14, color: border),
          SizedBox(
            width: slot,
            height: slot,
            child: Center(child: runSlot),
          ),
        ],
      ),
    );
  }
}

/// 标题 / 别名后面的 GitHub 产物徽标：图标 + 齐全度（如 `3/3`）。
///
/// 只在工程声明了 `lifecycle.artifacts` 时出现；与本地构建图标分开，不合并判定。
class RemoteArtifactChip extends StatelessWidget {
  const RemoteArtifactChip({super.key, required this.artifacts, this.onTap});

  final RemoteArtifactHealth artifacts;
  final VoidCallback? onTap;

  static const double _kIcon = 15;

  IconData _iconFor(RemoteArtifactState state) => switch (state) {
    RemoteArtifactState.checking => Icons.sync_rounded,
    RemoteArtifactState.ready => Icons.inventory_2_outlined,
    RemoteArtifactState.partial ||
    RemoteArtifactState.missing => Icons.inventory_2_outlined,
    RemoteArtifactState.building => Icons.hourglass_top_rounded,
    RemoteArtifactState.failed => Icons.error_outline_rounded,
    RemoteArtifactState.unavailable => Icons.cloud_off_outlined,
    RemoteArtifactState.notConfigured => Icons.inventory_2_outlined,
  };

  @override
  Widget build(BuildContext context) {
    if (!artifacts.isConfigured) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    final color = healthToneColor(scheme, artifacts.tone);
    final label = artifacts.chipLabel;
    return Tooltip(
      message: 'GitHub 产物：${artifacts.detail}',
      child: IconButton(
        onPressed: onTap,
        style: IconButton.styleFrom(
          minimumSize: const Size(24, 24),
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        icon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(_iconFor(artifacts.state), size: _kIcon, color: color),
            if (label.isNotEmpty) ...[
              const SizedBox(width: 2),
              Text(
                label,
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 标题 / 别名后面紧跟的部署状态位；未启用部署验证时整块不渲染。
class DeployStatusChip extends StatelessWidget {
  const DeployStatusChip({super.key, required this.deploy, this.onTap});

  final DeployHealth deploy;
  final VoidCallback? onTap;

  static const double _kIcon = 15;

  @override
  Widget build(BuildContext context) {
    if (!deploy.isConfigured) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    final color = healthToneColor(scheme, deploy.tone);
    final icon = switch (deploy.state) {
      RemoteDeployState.checking => Icons.sync_rounded,
      RemoteDeployState.synced => Icons.cloud_done_outlined,
      RemoteDeployState.localAhead => Icons.cloud_upload_outlined,
      RemoteDeployState.localBehind => Icons.cloud_download_outlined,
      RemoteDeployState.notDeployed => Icons.cloud_off_outlined,
      RemoteDeployState.diverged ||
      RemoteDeployState.remoteNotInLocal ||
      RemoteDeployState.failed => Icons.cloud_off_outlined,
      RemoteDeployState.notConfigured => Icons.cloud_outlined,
    };
    return Tooltip(
      message: '部署：${deploy.detail}',
      child: IconButton(
        onPressed: onTap,
        style: IconButton.styleFrom(
          minimumSize: const Size(24, 24),
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.compact,
        ),
        icon: Icon(icon, size: _kIcon, color: color),
      ),
    );
  }
}

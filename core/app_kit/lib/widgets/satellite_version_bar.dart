import 'package:flutter/material.dart';
import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';

import '../core/app_colors.dart';
import '../core/design_tokens.dart';
import '../core/terminal_platforms.dart';

/// 分身版本条：每个平台一行「最新产物 + 在场分身版本分布」。
///
/// 只做展示——最新产物与设备结论由 [rollupPlatformVersions] 汇总（与设备详情、
/// `dobuilder-version` CLI 同源）。升级仍是逐台设备手工替换，这里不触发。
class SatelliteVersionBar extends StatelessWidget {
  const SatelliteVersionBar({
    super.key,
    required this.rollups,
    required this.artifactsAvailable,
    this.platformLabelOf,
    this.margin = const EdgeInsets.only(bottom: AppSpacing.sm),
  });

  /// 已按展示顺序排好的平台汇总。
  final List<PlatformVersionRollup> rollups;

  /// 产物索引是否读到。为 false 时只提示「无法判断」，不给落后结论。
  final bool artifactsAvailable;

  /// 平台 id → 展示名；默认查 [kTerminalPlatforms]。
  final String Function(String platform)? platformLabelOf;

  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final outdatedTotal = rollups.fold<int>(
      0,
      (sum, item) => sum + item.outdated,
    );
    final hasDevices = rollups.any((item) => item.slotCount > 0);
    final chip = !artifactsAvailable
        ? ('产物索引不可用', scheme.outline)
        : outdatedTotal > 0
        ? ('$outdatedTotal 台待升级', AppColors.warning(scheme))
        : !hasDevices
        ? ('仅展示最新产物', scheme.onSurfaceVariant)
        : ('全部一致', scheme.primary);

    return Container(
      margin: margin,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.upgrade_rounded,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 10),
              Text(
                '分身版本',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const Spacer(),
              _VersionChip(text: chip.$1, color: chip.$2),
            ],
          ),
          if (!artifactsAvailable)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(
                '读不到产物索引：暂时无法判断分身是否落后最新版本（不影响收任务）。',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          for (final rollup in rollups)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: _row(context, rollup),
            ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, PlatformVersionRollup item) {
    final scheme = Theme.of(context).colorScheme;
    final label =
        platformLabelOf?.call(item.platform) ??
        terminalPlatformById(item.platform)?.label ??
        item.platform;
    final latest = item.latest;
    final latestText = latest == null
        ? (artifactsAvailable ? '暂无产物' : '未知')
        : '${latest.shortSha} · ${latest.arch} · 构建 '
              '${PlatformArtifacts.stamp(latest)}';
    final counts = <String>[
      if (item.consistent > 0) '${item.consistent} 台一致',
      if (item.outdated > 0) '${item.outdated} 台待升级',
      if (item.unknown > 0) '${item.unknown} 台未上报',
    ];
    final detail = item.slotCount == 0
        ? '还没有分身实例'
        : '${item.slotCount} 台：${counts.join(' · ')}'
              '${item.runningLabel.isEmpty ? '' : '｜运行 ${item.runningLabel}'}';
    final color = item.hasDrift
        ? AppColors.warning(scheme)
        : scheme.onSurfaceVariant;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SizedBox(
          width: 64,
          child: Text(
            label,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '最新 $latestText',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                detail,
                style: TextStyle(fontSize: AppTextSizes.caption, color: color),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _VersionChip extends StatelessWidget {
  const _VersionChip({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

import 'dart:async';

import 'package:lgroup_vision_core/lgroup_vision_core.dart';
import 'package:flutter/material.dart';

import '../../../../core/design_tokens.dart';
import '../../../../services/calendar/workday_calendar_service.dart';
import '../../../../services/plugins/plugin_catalog_service.dart';
import '../application/custom_vision_point_service.dart';
import '../application/vision_service.dart';
import '../domain/custom_vision_point.dart';
import 'custom_vision_point_dialog.dart';
import 'workday_calendar_view.dart';

/// 观测点方块网格：用紧凑小方块展示注册观测点，与 240×140 的插件卡片区分开。
///
/// 方块只展示图标、名称与状态色点（取全指标最坏严重度，告警不被主指标掩盖），
/// 来源与详情走悬浮提示；点击打开弹窗查看全部指标并手动刷新。
class VisionPointGrid extends StatelessWidget {
  const VisionPointGrid({super.key, required this.vision});

  final VisionService vision;

  static const double tileSize = 72;

  @override
  Widget build(BuildContext context) {
    final customService = CustomVisionPointService.instance;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        vision,
        PluginCatalogService.instance,
        customService,
      ]),
      builder: (context, _) {
        final points = vision.points;
        final canCreate = customService.isAttached;
        if (points.isEmpty && !canCreate) {
          return const SizedBox.shrink();
        }
        return Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (final point in points)
              SizedBox.square(
                dimension: tileSize,
                child: _VisionPointCell(point: point, vision: vision),
              ),
            if (canCreate)
              SizedBox.square(
                dimension: tileSize,
                child: _AddVisionPointCell(service: customService),
              ),
          ],
        );
      },
    );
  }
}

class _VisionPointCell extends StatelessWidget {
  const _VisionPointCell({required this.point, required this.vision});

  final ObservationPoint point;
  final VisionService vision;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final snapshot = vision.snapshotFor(point.id);
    final samples = snapshot?.metrics ?? const <String, MetricSample>{};

    // 格子严重度取全指标最坏（含 stale/error 态），告警不被主指标掩盖。
    var worst = Severity.ok;
    for (final metric in point.metrics) {
      final sample = samples[metric.id];
      if (sample == null) {
        continue;
      }
      final severity = metric.severityOf(sample);
      if (severity.rank > worst.rank) {
        worst = severity;
      }
    }
    if (snapshot != null &&
        snapshot.freshness != Freshness.fresh &&
        worst.rank < Severity.warning.rank) {
      worst = Severity.warning;
    }
    final accent = _colorForSeverity(worst, scheme);
    final isCustom = point.owner == CustomVisionPoint.owner;
    final isBuiltin = point.builtin || point.owner == 'builtin';
    final sourceLabel = _sourceLabel(point, isBuiltin, isCustom);
    final iconColor = worst == Severity.ok ? scheme.onSurfaceVariant : accent;
    final fill = Color.alphaBlend(
      accent.withValues(alpha: worst == Severity.ok ? 0.05 : 0.16),
      scheme.surface,
    );

    return Tooltip(
      message: '${point.title} · $sourceLabel\n点击查看全部指标',
      child: Material(
        color: fill,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _showMetricsDialog(context),
          child: Stack(
            children: [
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.xs,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isCustom
                            ? Icons.auto_awesome_rounded
                            : isBuiltin
                            ? Icons.computer_rounded
                            : Icons.extension_rounded,
                        size: 22,
                        color: iconColor,
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        point.title,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          fontWeight: FontWeight.w600,
                          height: 1.15,
                          color: scheme.onSurface,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Positioned(
                top: AppSpacing.sm,
                right: AppSpacing.sm,
                child: Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: accent,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _sourceLabel(ObservationPoint point, bool isBuiltin, bool isCustom) {
    if (isCustom) {
      return '自定义';
    }
    if (isBuiltin) {
      return '主终端';
    }
    final entry = PluginCatalogService.instance.entryFor(point.owner);
    final name = entry?.manifest.name;
    return '插件 · ${(name == null || name.isEmpty) ? point.owner : name}';
  }

  void _showMetricsDialog(BuildContext hostContext) {
    // 法定工作日的「指标」就是一张日历：点开按月查看工作日/节假日/调休，
    // 比罗列几个字符串指标直观得多。
    if (point.id == WorkdayCalendarService.sourceId ||
        point.id == WorkdayCalendarService.cnPluginPointId) {
      unawaited(showWorkdayCalendarDialog(hostContext));
      return;
    }
    final scheme = Theme.of(hostContext).colorScheme;
    final snapshot = vision.snapshotFor(point.id);
    final samples = snapshot?.metrics ?? const <String, MetricSample>{};
    showDialog<void>(
      context: hostContext,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(point.title),
          content: SizedBox(
            width: 360,
            child: samples.isEmpty
                ? Text(
                    snapshot?.error ?? '暂无数据',
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: AppTextSizes.small,
                    ),
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final metric in point.metrics)
                        _MetricRow(
                          descriptor: metric,
                          sample: samples[metric.id],
                        ),
                    ],
                  ),
          ),
          actions: [
            if (CustomVisionPointService.instance.pointForObservationId(
                  point.id,
                ) !=
                null)
              TextButton(
                onPressed: () {
                  final custom = CustomVisionPointService.instance
                      .pointForObservationId(point.id);
                  Navigator.of(dialogContext).pop();
                  unawaited(
                    showCustomVisionPointDialog(hostContext, existing: custom),
                  );
                },
                child: const Text('编辑'),
              ),
            TextButton(
              onPressed: () => unawaited(vision.refreshPoint(point.id)),
              child: const Text('手动刷新'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    );
  }
}

class _AddVisionPointCell extends StatelessWidget {
  const _AddVisionPointCell({required this.service});

  final CustomVisionPointService service;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: '用自然语言新建自定义观测点',
      child: Material(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () =>
              unawaited(showCustomVisionPointDialog(context, service: service)),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.add_rounded, size: 22, color: scheme.primary),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '新建观测点',
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    fontWeight: FontWeight.w600,
                    height: 1.15,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MetricRow extends StatelessWidget {
  const _MetricRow({required this.descriptor, required this.sample});

  final MetricDescriptor descriptor;
  final MetricSample? sample;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final severity = sample == null
        ? Severity.warning
        : descriptor.severityOf(sample!);
    final value = sample == null ? '暂无数据' : descriptor.format(sample!);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(
            Icons.circle,
            size: 8,
            color: _colorForSeverity(severity, scheme),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              descriptor.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurface,
              ),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

Color _colorForSeverity(Severity severity, ColorScheme scheme) {
  return switch (severity) {
    Severity.critical => scheme.error,
    Severity.warning => Colors.orange,
    Severity.info => scheme.tertiary,
    Severity.ok => scheme.outlineVariant,
  };
}

import 'dart:async';

import 'package:lgroup_vision_core/lgroup_vision_core.dart';
import 'package:flutter/material.dart';

import '../../../../core/design_tokens.dart';
import '../../../../services/calendar/workday_calendar_service.dart';
import '../../../../services/plugins/plugin_catalog_service.dart';
import '../application/vision_service.dart';
import 'workday_calendar_view.dart';

/// 观测点网格：数据大盘作为千里眼的 UI 层，按注册观测点逐格展示。
///
/// 格子只展示观测点名称与任务来源（主终端或插件），保持紧凑；边框取全指标
/// 最坏严重度，告警不被主指标掩盖。点击格子打开弹窗查看全部指标并手动刷新。
class VisionPointGrid extends StatelessWidget {
  const VisionPointGrid({super.key, required this.vision});

  final VisionService vision;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        vision,
        PluginCatalogService.instance,
      ]),
      builder: (context, _) {
        final points = vision.points;
        if (points.isEmpty) {
          return const SizedBox.shrink();
        }
        const gap = 8.0;
        return LayoutBuilder(
          builder: (context, constraints) {
            var columns = (constraints.maxWidth / 220).floor();
            if (columns < 1) {
              columns = 1;
            }
            if (columns > 6) {
              columns = 6;
            }
            final cellWidth =
                (constraints.maxWidth - gap * (columns - 1)) / columns;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final point in points)
                  SizedBox(
                    width: cellWidth,
                    height: 58,
                    child: _VisionPointCell(point: point, vision: vision),
                  ),
              ],
            );
          },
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
    final isBuiltin = point.builtin || point.owner == 'builtin';
    final sourceLabel = _sourceLabel(point, isBuiltin);

    return Material(
      color: scheme.surface,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _showMetricsDialog(context),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: accent, width: 1.2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                point.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 3),
              Row(
                children: [
                  Icon(
                    isBuiltin
                        ? Icons.computer_outlined
                        : Icons.extension_outlined,
                    size: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      sourceLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _sourceLabel(ObservationPoint point, bool isBuiltin) {
    if (isBuiltin) {
      return '主终端';
    }
    final entry = PluginCatalogService.instance.entryFor(point.owner);
    final name = entry?.manifest.name;
    return '插件 · ${(name == null || name.isEmpty) ? point.owner : name}';
  }

  void _showMetricsDialog(BuildContext context) {
    // 法定工作日的「指标」就是一张日历：点开按月查看工作日/节假日/调休，
    // 比罗列几个字符串指标直观得多。
    if (point.id == WorkdayCalendarService.sourceId ||
        point.id == WorkdayCalendarService.cnPluginPointId) {
      unawaited(showWorkdayCalendarDialog(context));
      return;
    }
    final scheme = Theme.of(context).colorScheme;
    final snapshot = vision.snapshotFor(point.id);
    final samples = snapshot?.metrics ?? const <String, MetricSample>{};
    showDialog<void>(
      context: context,
      builder: (context) {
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
            TextButton(
              onPressed: () => unawaited(vision.refreshPoint(point.id)),
              child: const Text('手动刷新'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('关闭'),
            ),
          ],
        );
      },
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

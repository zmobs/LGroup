import 'dart:async';

import 'package:lgroup_vision_core/lgroup_vision_core.dart';
import 'package:flutter/material.dart';

import '../../../../core/design_tokens.dart';
import '../application/vision_service.dart';

/// 观测点网格：数据大盘作为千里眼的 UI 层，按注册观测点逐格展示。
///
/// 格子 = 观测点：默认展示主指标，格子严重度取全指标最坏；剩余指标在
/// 弹窗里展开（P3 验收口径「多指标点告警不被主指标掩盖」）。旧插件 DSL
/// 卡片继续由下面的面板网格渲染，迁移期并存。
class VisionPointGrid extends StatelessWidget {
  const VisionPointGrid({super.key, required this.vision});

  final VisionService vision;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: vision,
      builder: (context, _) {
        final points = vision.points;
        if (points.isEmpty) {
          return const SizedBox.shrink();
        }
        final gap = 10.0;
        return LayoutBuilder(
          builder: (context, constraints) {
            var columns = (constraints.maxWidth / 290).floor();
            if (columns < 1) {
              columns = 1;
            }
            if (columns > 4) {
              columns = 4;
            }
            final cardWidth =
                (constraints.maxWidth - gap * (columns - 1)) / columns;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final point in points)
                  SizedBox(
                    width: cardWidth,
                    height: 168,
                    child: _VisionPointCard(point: point, vision: vision),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

class _VisionPointCard extends StatelessWidget {
  const _VisionPointCard({required this.point, required this.vision});

  final ObservationPoint point;
  final VisionService vision;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final snapshot = vision.snapshotFor(point.id);
    final descriptors = <String, MetricDescriptor>{
      for (final metric in point.metrics) metric.id: metric,
    };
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

    final primaryMetricId = point.primaryId;
    final primarySample = samples[primaryMetricId];
    final primaryDescriptor = descriptors[primaryMetricId];
    final accent = _colorForSeverity(worst, scheme);
    final stale = vision.isStale(point.id);
    final nextDue = vision.nextDueAtFor(point.id);

    return Material(
      color: scheme.surface,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: samples.length > 1 ? () => _showMetricsDialog(context) : null,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: accent, width: 1.4),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    point.builtin
                        ? Icons.verified_outlined
                        : Icons.monitor_heart_outlined,
                    size: 14,
                    color: accent,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      point.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                  if (point.builtin)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '内置',
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  else if (samples.length > 1)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${samples.length} 项',
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Expanded(
                child: _PrimaryMetricBody(
                  snapshot: snapshot,
                  descriptor: primaryDescriptor,
                  sample: primarySample,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _footerText(
                        stale: stale,
                        snapshot: snapshot,
                        nextDue: nextDue,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: stale || snapshot?.error != null
                            ? scheme.error
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _RefreshButton(point: point, vision: vision),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _footerText({
    required bool stale,
    required ObservationSnapshot? snapshot,
    required DateTime? nextDue,
  }) {
    if (snapshot == null) {
      return '等待首次采集';
    }
    if (snapshot.error != null) {
      return snapshot.error!;
    }
    if (stale) {
      return '观察中断';
    }
    if (nextDue != null) {
      final now = DateTime.now();
      final delta = nextDue.difference(now);
      if (delta <= Duration.zero) {
        return '即将刷新';
      }
      if (delta.inHours >= 1) {
        return '下次 ${delta.inHours} 小时后';
      }
      return '下次 ${delta.inMinutes} 分钟后';
    }
    return '已更新 ${_timeText(snapshot.observedAt)}';
  }

  String _timeText(DateTime time) {
    return '${time.hour.toString().padLeft(2, '0')}:'
        '${time.minute.toString().padLeft(2, '0')}';
  }

  void _showMetricsDialog(BuildContext context) {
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

class _PrimaryMetricBody extends StatelessWidget {
  const _PrimaryMetricBody({
    required this.snapshot,
    required this.descriptor,
    required this.sample,
  });

  final ObservationSnapshot? snapshot;
  final MetricDescriptor? descriptor;
  final MetricSample? sample;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (snapshot?.error != null) {
      return Center(
        child: Text(
          snapshot!.error!,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: AppTextSizes.small, color: scheme.error),
        ),
      );
    }
    if (descriptor == null || sample == null) {
      return Center(
        child: Text(
          '暂无数据',
          style: TextStyle(
            fontSize: AppTextSizes.caption,
            color: scheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return Center(
      child: Text(
        descriptor!.format(sample!),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: AppTextSizes.display,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
      ),
    );
  }
}

class _RefreshButton extends StatelessWidget {
  const _RefreshButton({required this.point, required this.vision});

  final ObservationPoint point;
  final VisionService vision;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: () => unawaited(vision.refreshPoint(point.id)),
      borderRadius: BorderRadius.circular(999),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Icon(Icons.refresh, size: 16, color: scheme.onSurfaceVariant),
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

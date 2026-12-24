import 'package:flutter/material.dart';

import '../../../../core/design_tokens.dart';
import '../../../../services/calendar/workday_calendar_service.dart';
import '../../application/dashboard_service.dart';
import '../../domain/dashboard_metric.dart';
import '../../domain/dashboard_panel.dart';
import '../workday_calendar_view.dart';
import 'dashboard_metrics_dialog.dart';

/// 插件贡献面板的统一卡片。
///
/// 卡片外壳、标题、状态与错误态由数据大盘统一渲染；插件只能通过
/// [DashboardPanel.style] 影响颜色、图标与数字格式。
class DashboardMetricCard extends StatelessWidget {
  const DashboardMetricCard({
    super.key,
    required this.service,
    required this.panel,
    this.compact = false,
  });

  final DashboardService service;
  final DashboardPanel panel;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final metrics = service.metricsForPanel(panel).values.toList();
        final scheme = Theme.of(context).colorScheme;
        final worst = _worstStatus(metrics);
        final accent = _colorForStatus(worst, panel, scheme);
        final icon = panel.style.icon ?? panel.icon;
        final openCalendar = panel.id == WorkdayCalendarService.sourceId;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: openCalendar
              ? () => showWorkdayCalendarDialog(context)
              : metrics.length > 1
              ? () => showDashboardMetricsDialog(
                  context,
                  panel: panel,
                  metrics: metrics,
                )
              : null,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              compact ? 10 : 12,
              compact ? 8 : 10,
              compact ? 10 : 12,
              compact ? 8 : 10,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(icon, size: compact ? 13 : 14, color: accent),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        panel.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: compact
                              ? AppTextSizes.caption
                              : AppTextSizes.small,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    if (metrics.length > 1 && !openCalendar)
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
                          '${metrics.length} 项',
                          style: TextStyle(
                            fontSize: AppTextSizes.caption,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                if (metrics.isEmpty)
                  Expanded(
                    child: Center(
                      child: Text(
                        '等待数据',
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  )
                else
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: _MetricBody(
                            metrics: metrics,
                            panel: panel,
                            compact: compact,
                          ),
                        ),
                        if (_firstExpiry(metrics) case final expiresAt?)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              '到期 ${formatDashboardExpiry(expiresAt)}',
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
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _MetricBody extends StatelessWidget {
  const _MetricBody({
    required this.metrics,
    required this.panel,
    required this.compact,
  });

  final List<DashboardMetric> metrics;
  final DashboardPanel panel;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final metric = metrics.first;
    final value = _formatMetric(metric, panel);
    final accent = _colorForStatus(_worstStatus(metrics), panel, scheme);
    if (panel.display == DashboardDisplayKind.progress) {
      final ratio = metric.ratio ?? _ratioOf(metric);
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _ValueText(
                text: value,
                color: accent,
                size: compact ? AppTextSizes.title : AppTextSizes.display,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  metric.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          if (ratio != null) ...[
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: ratio.clamp(0, 1),
                minHeight: 5,
                backgroundColor: scheme.surfaceContainerHighest,
                color: panel.style.progressColor ?? accent,
              ),
            ),
          ],
        ],
      );
    }
    if (panel.display == DashboardDisplayKind.number) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _ValueText(
            text: value,
            color: accent,
            size: compact ? AppTextSizes.title : AppTextSizes.display,
          ),
          const SizedBox(height: 2),
          Text(
            metric.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    }
    if (panel.display == DashboardDisplayKind.status) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            metric.text.isEmpty ? value : metric.text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: AppTextSizes.bodyLarge,
              fontWeight: FontWeight.w600,
              color: accent,
            ),
          ),
          if (metric.text.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              value,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      );
    }
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          metric.text.isEmpty ? value : metric.text,
          maxLines: compact ? 2 : 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: compact ? AppTextSizes.small : AppTextSizes.body,
            color: scheme.onSurface,
          ),
        ),
        if (metric.text.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  String _formatMetric(DashboardMetric metric, DashboardPanel panel) {
    if (metric.value == null) {
      return metric.text;
    }
    final precision = panel.style.precision.clamp(0, 4);
    final number = metric.value!.toStringAsFixed(precision);
    final format = panel.style.valueFormat;
    if (format != null && format.contains('{}')) {
      return format.replaceFirst('{}', number);
    }
    return '$number${metric.unit}';
  }

  double? _ratioOf(DashboardMetric metric) {
    final value = metric.value;
    if (value == null) {
      return null;
    }
    return (value / 100).clamp(0, 1).toDouble();
  }
}

DateTime? _firstExpiry(List<DashboardMetric> metrics) {
  for (final metric in metrics) {
    final expiresAt = metric.expiresAt;
    if (expiresAt != null) {
      return expiresAt;
    }
  }
  return null;
}

DashboardMetricStatus _worstStatus(List<DashboardMetric> metrics) {
  var result = DashboardMetricStatus.normal;
  int rank(DashboardMetricStatus status) => switch (status) {
    DashboardMetricStatus.normal => 0,
    DashboardMetricStatus.unavailable => 1,
    DashboardMetricStatus.warning => 2,
    DashboardMetricStatus.error => 3,
  };
  for (final metric in metrics) {
    if (rank(metric.status) > rank(result)) {
      result = metric.status;
    }
  }
  return result;
}

Color _colorForStatus(
  DashboardMetricStatus status,
  DashboardPanel panel,
  ColorScheme scheme,
) {
  if (status == DashboardMetricStatus.error) {
    return scheme.error;
  }
  if (status == DashboardMetricStatus.warning) {
    return scheme.tertiary;
  }
  if (status == DashboardMetricStatus.unavailable) {
    return scheme.onSurfaceVariant;
  }
  return panel.style.accent ?? scheme.primary;
}

class _ValueText extends StatelessWidget {
  const _ValueText({
    required this.text,
    required this.color,
    required this.size,
  });

  final String text;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: size,
        fontWeight: FontWeight.w700,
        color: color,
        height: 1,
      ),
    );
  }
}

import 'package:flutter/material.dart';

import '../../../../core/design_tokens.dart';
import '../../domain/dashboard_metric.dart';
import '../../domain/dashboard_panel.dart';

/// 多指标观测点的弹窗：首页只展示主指标，其余指标在这里展开。
Future<void> showDashboardMetricsDialog(
  BuildContext context, {
  required DashboardPanel panel,
  required List<DashboardMetric> metrics,
}) {
  return showDialog<void>(
    context: context,
    builder: (context) {
      final scheme = Theme.of(context).colorScheme;
      return AlertDialog(
        title: Row(
          children: [
            Icon(panel.icon, size: 20, color: scheme.primary),
            const SizedBox(width: 8),
            Expanded(child: Text(panel.title)),
          ],
        ),
        content: SizedBox(
          width: 420,
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: metrics.length,
            separatorBuilder: (_, _) => const Divider(height: 16),
            itemBuilder: (context, index) {
              final metric = metrics[index];
              final status = _statusLabel(metric.status);
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _StatusDot(status: metric.status),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          metric.label,
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          formatDashboardMetric(metric, panel),
                          style: TextStyle(
                            fontSize: AppTextSizes.body,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        if (metric.expiresAt case final expiresAt?) ...[
                          const SizedBox(height: 2),
                          Text(
                            '到期 ${formatDashboardExpiry(expiresAt)}',
                            style: TextStyle(
                              fontSize: AppTextSizes.caption,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Text(
                    status,
                    style: TextStyle(
                      fontSize: AppTextSizes.caption,
                      color: _statusColor(metric.status, scheme),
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
            child: const Text('关闭'),
          ),
        ],
      );
    },
  );
}

String formatDashboardMetric(DashboardMetric metric, DashboardPanel panel) {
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

class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.status});

  final DashboardMetricStatus status;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 8,
      height: 8,
      margin: const EdgeInsets.only(top: 5),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: _statusColor(status, Theme.of(context).colorScheme),
      ),
    );
  }
}

Color _statusColor(DashboardMetricStatus status, ColorScheme scheme) {
  return switch (status) {
    DashboardMetricStatus.error => scheme.error,
    DashboardMetricStatus.warning => scheme.tertiary,
    DashboardMetricStatus.unavailable => scheme.onSurfaceVariant,
    DashboardMetricStatus.normal => scheme.primary,
  };
}

String _statusLabel(DashboardMetricStatus status) {
  return switch (status) {
    DashboardMetricStatus.error => '异常',
    DashboardMetricStatus.warning => '注意',
    DashboardMetricStatus.unavailable => '观察中断',
    DashboardMetricStatus.normal => '正常',
  };
}

/// 数据大盘指标已下沉到 `packages/module_core`，这里保留 Flutter 侧转发入口。
library;

export 'package:lgroup_module_core/lgroup_module_core.dart'
    show DashboardMetric, DashboardMetricStatus;

/// 面板展示用的到期时间短文案（本地时区，`MM-dd HH:mm`）。
String formatDashboardExpiry(DateTime time) {
  final local = time.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(local.month)}-${two(local.day)} ${two(local.hour)}:'
      '${two(local.minute)}';
}

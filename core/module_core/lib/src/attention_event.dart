import 'attention_rule.dart';
import 'dashboard_snapshot.dart';

/// 一次条件提醒触发。
///
/// 事件本身只描述“谁触发了、当前值多少、用什么方式提醒”，不持有 Widget。
class AttentionEvent {
  const AttentionEvent({
    required this.id,
    required this.rule,
    required this.panelTitle,
    required this.metric,
    required this.firedAt,
  });

  final String id;
  final AttentionRule rule;
  final String panelTitle;
  final DashboardMetric metric;
  final DateTime firedAt;

  String get message {
    final valueText = metric.value == null
        ? metric.text
        : '${_formatNumber(metric.value!)}${metric.unit}';
    return '$panelTitle · ${metric.label} $valueText '
        '（${rule.comparatorLabel} ${_formatNumber(rule.threshold)}${metric.unit}）';
  }

  Map<String, Object?> toJson() {
    return {
      'id': id,
      'rule': rule.toJson(),
      'panelTitle': panelTitle,
      'metric': metric.toJson(),
      'firedAt': firedAt.toIso8601String(),
    };
  }

  static AttentionEvent? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final rule = AttentionRule.fromJson(raw['rule']);
    final metric = DashboardMetric.fromJson(raw['metric']);
    final id = raw['id'];
    final firedAt = DateTime.tryParse('${raw['firedAt'] ?? ''}');
    if (rule == null || metric == null || id is! String || firedAt == null) {
      return null;
    }
    return AttentionEvent(
      id: id,
      rule: rule,
      panelTitle: '${raw['panelTitle'] ?? ''}',
      metric: metric,
      firedAt: firedAt,
    );
  }

  static String _formatNumber(num value) {
    if (value == value.roundToDouble()) {
      return value.toInt().toString();
    }
    return value.toString();
  }
}

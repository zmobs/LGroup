/// OpenCode Go 套餐的单个额度窗口。
class QuotaWindow {
  const QuotaWindow({
    required this.status,
    required this.percent,
    this.resetsAt,
  });

  /// `ok` 或 `rate-limited`。
  final String status;

  /// 已用百分比，接口返回整数，可能因为取整而比实际少 1%。
  final int percent;

  final DateTime? resetsAt;

  bool get isRateLimited => status == 'rate-limited';

  bool get isExhausted => isRateLimited || percent >= 100;

  bool get isWarning => !isExhausted && percent >= 75;

  factory QuotaWindow.fromJson(Object? json) {
    if (json is! Map) {
      throw const FormatException('额度窗口格式无法识别');
    }
    final values = Map<String, dynamic>.from(json);
    final rawPercent = values['percent'];
    final rawStatus = values['status'];
    final rawResetsAt = values['resetsAt'];
    return QuotaWindow(
      status: rawStatus is String && rawStatus.isNotEmpty ? rawStatus : 'ok',
      percent: rawPercent is num ? rawPercent.round().clamp(0, 100).toInt() : 0,
      resetsAt: rawResetsAt is String
          ? DateTime.tryParse(rawResetsAt)?.toLocal()
          : null,
    );
  }
}

class OpencodeQuota {
  const OpencodeQuota({
    required this.rolling,
    required this.weekly,
    required this.monthly,
    required this.fetchedAt,
  });

  final QuotaWindow rolling;
  final QuotaWindow weekly;
  final QuotaWindow monthly;
  final DateTime fetchedAt;

  factory OpencodeQuota.fromJson(Object? json) {
    if (json is! Map) {
      throw const FormatException('额度数据格式无法识别');
    }
    final values = Map<String, dynamic>.from(json);
    final usage = values['usage'];
    if (usage is! Map) {
      throw const FormatException('额度数据缺少 usage 字段');
    }
    final windows = Map<String, dynamic>.from(usage);
    return OpencodeQuota(
      rolling: QuotaWindow.fromJson(windows['rolling']),
      weekly: QuotaWindow.fromJson(windows['weekly']),
      monthly: QuotaWindow.fromJson(windows['monthly']),
      fetchedAt: DateTime.now(),
    );
  }
}

/// 把重置剩余时间压缩成适合面板展示的短文案。
String formatQuotaCountdown(DateTime resetsAt, DateTime now) {
  final remaining = resetsAt.difference(now);
  if (remaining.isNegative || remaining.inMinutes == 0) {
    return '即将重置';
  }
  if (remaining.inDays >= 1) {
    final hours = remaining.inHours % 24;
    return '${remaining.inDays}d ${hours}h';
  }
  if (remaining.inHours >= 1) {
    return '${remaining.inHours}h ${remaining.inMinutes % 60}m';
  }
  return '${remaining.inMinutes}m';
}

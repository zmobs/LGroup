// 提醒的相对时间解析：把「5 分钟后」「十分钟后」「2 天后」这类
// 自然语言时长换算成 Duration，再叠加到当前时间得到计划时间。
//
// 只负责解析时长，不持久化相对表达：提醒落库时统一存绝对时间，这样
// 编辑、备份和跨设备调用都不依赖解析规则的版本。
//
// 支持阿拉伯数字与中文数字（含「两」「十」「百」「半」），可组合多个
// 单位，例如「1 小时 30 分钟后」「半小时后」「两天后」。单位支持
// 秒、分钟、小时、天/日、周，且必须以「后」结尾。

/// 相对时间解析失败时抛出的异常，文案可直接展示给用户。
class ReminderRelativeTimeException implements Exception {
  const ReminderRelativeTimeException(this.reason);

  final String reason;

  @override
  String toString() => 'ReminderRelativeTimeException: $reason';
}

const Duration _maxRelativeDuration = Duration(days: 3650);

/// 把相对时间文本解析成时长。
///
/// 失败时抛 [ReminderRelativeTimeException]，reason 已是中文提示。
Duration parseReminderRelativeDuration(Object? raw) {
  if (raw is! String) {
    throw const ReminderRelativeTimeException('请输入相对时间，例如「5 分钟后」');
  }
  var text = raw.trim().replaceAll(RegExp(r'\s+'), '');
  if (text.startsWith('在')) {
    text = text.substring(1);
  }
  if (!text.endsWith('后') || text.length <= 1) {
    throw const ReminderRelativeTimeException('相对时间要以「后」结尾，例如「5 分钟后」「2 天后」');
  }
  final body = text.substring(0, text.length - 1);

  // 长单位放在前面，避免「分钟」被「分」先匹配掉。
  final pattern = RegExp(
    r'(\d+(?:\.\d+)?|[零〇一二两三四五六七八九十百千半]+)'
    r'(秒钟|分钟|小时|周|天|日|秒|分|时)',
  );
  var total = Duration.zero;
  var consumed = 0;
  for (final match in pattern.allMatches(body)) {
    if (match.start != consumed) {
      throw const ReminderRelativeTimeException(
        '无法识别的时间，例如「5 分钟后」「十分钟后」「2 天后」',
      );
    }
    final value = _parseNumber(match.group(1)!);
    total += _unitDuration(match.group(2)!) * value;
    consumed = match.end;
  }
  if (consumed != body.length || total <= Duration.zero) {
    throw const ReminderRelativeTimeException('无法识别的时间，例如「5 分钟后」「十分钟后」「2 天后」');
  }
  if (total > _maxRelativeDuration) {
    throw const ReminderRelativeTimeException('相对时间不能超过 10 年');
  }
  return total;
}

/// 以 [now] 为基准计算相对时间对应的计划时刻。
DateTime resolveReminderRelativeTime(Object? raw, DateTime now) {
  return now.add(parseReminderRelativeDuration(raw));
}

/// 把时长显示成简短的中文相对时间，用于表单预览和提醒通知。
String formatReminderRelativeDuration(Duration duration) {
  final seconds = duration.inSeconds;
  if (seconds <= 0) {
    return '不到 1 秒后';
  }
  if (seconds % (7 * 24 * 3600) == 0) {
    return '${duration.inDays ~/ 7} 周后';
  }
  if (seconds % (24 * 3600) == 0) {
    return '${duration.inDays} 天后';
  }
  if (seconds % 3600 == 0) {
    return '${duration.inHours} 小时后';
  }
  if (seconds % 60 == 0) {
    return '${duration.inMinutes} 分钟后';
  }
  return '$seconds 秒后';
}

double _parseNumber(String text) {
  final arabic = double.tryParse(text);
  if (arabic != null) {
    return arabic;
  }
  if (text == '半') {
    return 0.5;
  }
  if (text.contains('半')) {
    throw const ReminderRelativeTimeException('「半」只能单独使用，例如「半小时后」');
  }

  var total = 0;
  var current = 0;
  for (final rune in text.runes) {
    final character = String.fromCharCode(rune);
    final digit = _chineseDigit(character);
    if (digit != null) {
      current = digit;
      continue;
    }
    final unit = _chineseUnit(character);
    if (unit == null) {
      throw ReminderRelativeTimeException('无法识别的数字：$text');
    }
    // 「十分钟后」里的十前面没有数字，按 1 个十计算。
    total += (current == 0 ? 1 : current) * unit;
    current = 0;
  }
  final result = total + current;
  if (result <= 0) {
    throw const ReminderRelativeTimeException('时间数量必须大于 0');
  }
  return result.toDouble();
}

int? _chineseDigit(String character) {
  const digits = <String, int>{
    '零': 0,
    '〇': 0,
    '一': 1,
    '二': 2,
    '两': 2,
    '三': 3,
    '四': 4,
    '五': 5,
    '六': 6,
    '七': 7,
    '八': 8,
    '九': 9,
  };
  return digits[character];
}

int? _chineseUnit(String character) {
  const units = <String, int>{'十': 10, '百': 100, '千': 1000};
  return units[character];
}

Duration _unitDuration(String unit) {
  switch (unit) {
    case '秒钟':
    case '秒':
      return const Duration(seconds: 1);
    case '分钟':
    case '分':
      return const Duration(minutes: 1);
    case '小时':
    case '时':
      return const Duration(hours: 1);
    case '天':
    case '日':
      return const Duration(days: 1);
    case '周':
      return const Duration(days: 7);
    default:
      throw ReminderRelativeTimeException('不支持的时间单位：$unit');
  }
}

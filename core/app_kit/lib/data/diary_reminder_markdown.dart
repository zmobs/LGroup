import '../models/diary_reminder.dart';

/// 一条无法识别的提醒文本，用于在界面上提示而不是静默删除用户内容。
class DiaryReminderIssue {
  const DiaryReminderIssue({
    required this.dateKey,
    required this.lineNumber,
    required this.line,
    required this.reason,
  });

  final String dateKey;
  final int lineNumber;
  final String line;
  final String reason;
}

class DiaryReminderParseResult {
  const DiaryReminderParseResult({
    required this.reminders,
    required this.issues,
  });

  final List<DiaryReminder> reminders;
  final List<DiaryReminderIssue> issues;
}

/// 旧版日记正文中的提醒文本格式，只用于一次性迁移解析。
///
/// 每一行都是一条可见的待办事项，并在末尾带一个隐藏的稳定编号：
///
/// ```markdown
/// - [ ] 09:00 写周报 <!-- r:8f3a -->
/// - [x] 18:30 健身 <!-- r:8f3b -->
/// - [ ] 20:00 交房租 <!-- r:8f3c daily -->
/// ```
///
/// 只有带 `<!-- r:... -->` 编号的行才会被当作提醒，普通待办事项不受影响。
/// `[x]` 表示已经完成；编号后面的 `daily` 表示未到提醒日期之前每天提前
/// 提醒一次。迁移完成后提醒保存在数据库里，正文不再出现这些行。
class DiaryReminderMarkdown {
  DiaryReminderMarkdown._();

  static final RegExp _linePattern = RegExp(
    r'^(\s*)[-*]\s+\[([ xX])\]\s+(\d{1,2}):(\d{2})\s+(.*?)\s*'
    r'<!--\s*r:([A-Za-z0-9_-]+)(?:\s+(daily))?\s*-->\s*$',
  );
  static final RegExp _markerPattern = RegExp(
    r'<!--\s*r:([A-Za-z0-9_-]+)(?:\s+[A-Za-z0-9_-]+)*\s*-->',
  );

  static DiaryReminderParseResult parse(String dateKey, String content) {
    final reminders = <DiaryReminder>[];
    final issues = <DiaryReminderIssue>[];
    final seenIds = <String>{};
    final date = _parseDateKey(dateKey);
    if (date == null) {
      return const DiaryReminderParseResult(reminders: [], issues: []);
    }

    final lines = content.split(RegExp(r'\r?\n'));
    for (var index = 0; index < lines.length; index++) {
      final line = lines[index];
      final marker = _markerPattern.firstMatch(line);
      if (marker == null) {
        continue;
      }

      final match = _linePattern.firstMatch(line);
      if (match == null) {
        issues.add(
          DiaryReminderIssue(
            dateKey: dateKey,
            lineNumber: index + 1,
            line: line,
            reason: '提醒格式无法识别',
          ),
        );
        continue;
      }

      final id = match.group(6)!;
      if (!seenIds.add(id)) {
        issues.add(
          DiaryReminderIssue(
            dateKey: dateKey,
            lineNumber: index + 1,
            line: line,
            reason: '提醒编号重复',
          ),
        );
        continue;
      }

      final hour = int.tryParse(match.group(3)!);
      final minute = int.tryParse(match.group(4)!);
      if (hour == null || minute == null || hour > 23 || minute > 59) {
        issues.add(
          DiaryReminderIssue(
            dateKey: dateKey,
            lineNumber: index + 1,
            line: line,
            reason: '提醒时间无效',
          ),
        );
        continue;
      }

      final message = match.group(5)!.trim();
      final scheduledAt = DateTime(
        date.year,
        date.month,
        date.day,
        hour,
        minute,
      );
      final done = match.group(2)!.toLowerCase() == 'x';
      reminders.add(
        DiaryReminder(
          id: id,
          scheduledAt: scheduledAt,
          message: message.isEmpty ? '该写日记了' : message,
          status: done ? DiaryReminder.statusDone : DiaryReminder.statusPending,
          completedAt: done ? scheduledAt : null,
          notifiedAt: done ? scheduledAt : null,
          remindDaily: match.group(7) == 'daily',
        ),
      );
    }

    reminders.sort((a, b) => a.scheduledAt.compareTo(b.scheduledAt));
    return DiaryReminderParseResult(reminders: reminders, issues: issues);
  }

  /// 一行是否是可直接识别的提醒定义。
  static bool isReminderLine(String line) => _linePattern.hasMatch(line);

  /// 去掉提醒行末尾的内部编号，用于界面上的只读展示。
  static String stripMarker(String line) {
    return line.replaceFirst(_markerPattern, '').trimRight();
  }

  /// 一次性迁移时从正文中剥离提醒数据。
  ///
  /// 能识别的提醒行整行删除；带着编号但格式无法识别的行只去掉编号，
  /// 保留用户写下的文字，避免迁移丢内容。
  static String stripReminderLines(String content) {
    if (!_markerPattern.hasMatch(content)) {
      return content;
    }
    final kept = <String>[];
    for (final line in content.split(RegExp(r'\r?\n'))) {
      if (_markerPattern.firstMatch(line) == null) {
        kept.add(line);
      } else if (!_linePattern.hasMatch(line)) {
        kept.add(stripMarker(line));
      }
    }
    var body = kept.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n');
    body = body.replaceFirst(RegExp(r'^\n+'), '').trimRight();
    return body;
  }

  static DateTime? _parseDateKey(String dateKey) {
    final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(dateKey);
    if (match == null) {
      return null;
    }
    final year = int.parse(match.group(1)!);
    final month = int.parse(match.group(2)!);
    final day = int.parse(match.group(3)!);
    final date = DateTime(year, month, day);
    if (date.year != year || date.month != month || date.day != day) {
      return null;
    }
    return date;
  }
}

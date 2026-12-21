import 'reminder.dart';

/// 兼容旧的文件投递格式：`{"id","message","scheduledAt","source","url"}`。
///
/// 构建守望最早把结果写成 JSON 投进 `<数据目录>/reminder_inbox/`，这里保留
/// 同一套解析，让老文件能直接被 CLI/应用导入，不用重发。
class LegacyInboxEntry {
  const LegacyInboxEntry({
    required this.id,
    required this.title,
    required this.body,
    required this.scheduledAt,
    this.url,
    this.source = 'inbox',
    this.severity = ReminderSeverity.info,
  });

  final String id;
  final String title;
  final String body;
  final DateTime scheduledAt;
  final String? url;
  final String source;
  final ReminderSeverity severity;
}

/// 解析一条旧格式投递；格式不对抛 [FormatException]（调用方负责隔离文件）。
///
/// `message` 的第一行当标题，其余行当正文——构建守望就是这么写的
/// （摘要 + Actions 链接各占一行）。
LegacyInboxEntry parseLegacyInbox(
  Object? decoded, {
  required String fallbackId,
  required DateTime now,
}) {
  if (decoded is! Map) {
    throw const FormatException('不是 JSON 对象');
  }
  final message = '${decoded['message'] ?? ''}'.trim();
  if (message.isEmpty) {
    throw const FormatException('缺少 message');
  }
  final lines = message
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
  final rawId = '${decoded['id'] ?? ''}'.trim();
  final rawUrl = '${decoded['url'] ?? ''}'.trim();
  final rawTime = '${decoded['scheduledAt'] ?? ''}'.trim();
  final rawSource = '${decoded['source'] ?? ''}'.trim();
  return LegacyInboxEntry(
    id: rawId.isEmpty ? fallbackId : rawId,
    title: lines.first,
    body: lines.length > 1 ? lines.skip(1).join('\n') : '',
    scheduledAt:
        (rawTime.isEmpty ? null : DateTime.tryParse(rawTime))?.toLocal() ?? now,
    url: rawUrl.isEmpty ? null : rawUrl,
    source: rawSource.isEmpty ? 'inbox' : rawSource,
    severity: _severityFromName('${decoded['severity'] ?? ''}'),
  );
}

ReminderSeverity _severityFromName(String name) {
  for (final severity in ReminderSeverity.values) {
    if (severity.name == name) {
      return severity;
    }
  }
  return ReminderSeverity.info;
}

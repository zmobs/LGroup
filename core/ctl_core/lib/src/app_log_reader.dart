import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 解析后的单条应用日志（一条日志可带多行续行：error 与堆栈）。
class AppLogEntry {
  const AppLogEntry({
    required this.timestamp,
    required this.level,
    required this.tag,
    required this.message,
    required this.rawLines,
  });

  final DateTime timestamp;
  final String level;
  final String tag;
  final String message;
  final List<String> rawLines;

  String get detail {
    if (rawLines.length <= 1) {
      return '';
    }
    return rawLines.skip(1).join('\n');
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'ts': timestamp.toIso8601String(),
      'level': level,
      'tag': tag,
      'message': message,
      if (rawLines.length > 1) 'detail': detail,
    };
  }
}

/// 日志查询条件（命令行参数解析后传入）。
class AppLogQuery {
  const AppLogQuery({
    this.levels = const <String>[],
    this.tag,
    this.since,
    this.until,
    this.grep,
    this.lines = 80,
    this.file = 'all',
    this.raw = false,
  });

  final List<String> levels;
  final String? tag;
  final DateTime? since;
  final DateTime? until;
  final String? grep;
  final int lines;
  final String file;
  final bool raw;

  bool matches(AppLogEntry entry) {
    if (levels.isNotEmpty && !levels.contains(entry.level.toUpperCase())) {
      return false;
    }
    if (tag != null && tag!.isNotEmpty && entry.tag != tag) {
      return false;
    }
    if (since != null && entry.timestamp.isBefore(since!)) {
      return false;
    }
    if (until != null && entry.timestamp.isAfter(until!)) {
      return false;
    }
    if (grep != null && grep!.isNotEmpty) {
      final haystack = entry.rawLines.join('\n').toLowerCase();
      if (!haystack.contains(grep!.toLowerCase())) {
        return false;
      }
    }
    return true;
  }
}

class AppLogReadResult {
  const AppLogReadResult({
    required this.entries,
    required this.totalEntries,
    required this.matchedEntries,
    required this.truncated,
    required this.filesRead,
  });

  final List<AppLogEntry> entries;
  final int totalEntries;
  final int matchedEntries;
  final bool truncated;
  final List<String> filesRead;
}

final RegExp _logHeader = RegExp(
  r'^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2}):(\d{2})\.(\d{3}) \[([A-Za-z]+)\] \[([^\]]+)\] ?(.*)$',
);

/// 按从旧到新返回日志文件：`dobuilder.3.log` → `.2` → `.previous` → `dobuilder.log`。
List<File> appLogFiles(Directory dataDirectory, {String file = 'all'}) {
  final directory = Directory(p.join(dataDirectory.path, 'logs'));
  String path(String name) => p.join(directory.path, name);
  switch (file) {
    case 'current':
      return <File>[File(path('dobuilder.log'))];
    case 'previous':
      return <File>[File(path('dobuilder.previous.log'))];
    case 'all':
    default:
      return <File>[
        File(path('dobuilder.3.log')),
        File(path('dobuilder.2.log')),
        File(path('dobuilder.previous.log')),
        File(path('dobuilder.log')),
      ];
  }
}

/// 解析一段日志文本；续行（行首空白）归入上一条的 `rawLines`。
List<AppLogEntry> parseAppLogLines(List<String> lines) {
  final entries = <AppLogEntry>[];
  var builder = _EntryBuilder();
  void flush() {
    final built = builder.build();
    if (built != null) {
      entries.add(built);
    }
    builder = _EntryBuilder();
  }

  for (final line in lines) {
    final match = _logHeader.firstMatch(line);
    if (match != null) {
      flush();
      final timestamp = DateTime(
        int.parse(match.group(1)!),
        int.parse(match.group(2)!),
        int.parse(match.group(3)!),
        int.parse(match.group(4)!),
        int.parse(match.group(5)!),
        int.parse(match.group(6)!),
        int.parse(match.group(7)!),
      );
      builder = _EntryBuilder()
        ..timestamp = timestamp
        ..level = match.group(8)!
        ..tag = match.group(9)!
        ..message = match.group(10)!
        ..rawLines.add(line);
      continue;
    }
    if (builder.rawLines.isNotEmpty && line.trim().isNotEmpty) {
      builder.rawLines.add(line);
      continue;
    }
    if (builder.rawLines.isNotEmpty) {
      flush();
    }
  }
  flush();
  return entries;
}

class _EntryBuilder {
  DateTime? timestamp;
  String level = '';
  String tag = '';
  String message = '';
  final List<String> rawLines = <String>[];

  AppLogEntry? build() {
    final ts = timestamp;
    if (ts == null) {
      return null;
    }
    return AppLogEntry(
      timestamp: ts,
      level: level,
      tag: tag,
      message: message,
      rawLines: List<String>.unmodifiable(rawLines),
    );
  }
}

/// 读取日志并应用过滤，返回最后 [AppLogQuery.lines] 条。
Future<AppLogReadResult> readAppLogs(
  Directory dataDirectory, {
  AppLogQuery query = const AppLogQuery(),
}) async {
  final files = appLogFiles(dataDirectory, file: query.file);
  final all = <AppLogEntry>[];
  final filesRead = <String>[];
  for (final file in files) {
    if (!await file.exists()) {
      continue;
    }
    filesRead.add(file.path);
    try {
      final text = await file.readAsString();
      all.addAll(parseAppLogLines(const LineSplitter().convert(text)));
    } on Object {
      // 单个历史文件不可读时跳过，不让整个查询失败。
    }
  }
  final matched = all.where(query.matches).toList();
  final limit = query.lines <= 0 ? 80 : query.lines;
  final truncated = matched.length > limit;
  final tail = truncated ? matched.sublist(matched.length - limit) : matched;
  return AppLogReadResult(
    entries: List<AppLogEntry>.unmodifiable(tail),
    totalEntries: all.length,
    matchedEntries: matched.length,
    truncated: truncated,
    filesRead: List<String>.unmodifiable(filesRead),
  );
}

/// 把条目转成原始多行文本（`--raw` 输出）。
String formatAppLogEntryRaw(AppLogEntry entry) => entry.rawLines.join('\n');

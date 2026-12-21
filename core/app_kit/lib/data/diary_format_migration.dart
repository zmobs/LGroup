import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../core/atomic_file.dart';
import 'diary_meta_database.dart';
import 'diary_reminder_markdown.dart';
import 'diary_repository.dart';

/// 把日记目录里的历史 Markdown 一次性改写成当前规范格式。
///
/// 运行时解析器只认规范格式（`segment:*` 标记 + 规范属性）；读到旧格式时
/// 按普通文本处理，不再做兼容解析。因此这里在解锁时扫一遍日记目录，把旧写法
/// 改写成规范写法后再交给正常读写路径：
///
/// | 旧写法 | 规范写法 |
/// |---|---|
/// | `<!-- task:start/log/end -->` | `<!-- segment:start/log/end -->` |
/// | `status="in_progress"` / `done="true"` / `state=` | `status="todo/doing/done"` |
/// | 未知属性（`done`、`completed`、`isDone` 等） | 丢弃 |
/// | `[#标签]文本[/#]` | 纯文本 |
/// | `- [ ] 09:00 事项 <!-- r:xxx -->`（提醒已迁库） | 整行删除 |
///
/// 只改主文件、平铺碎片文件与碎片正文；资料条目里的普通文档是用户自己的
/// Markdown，原样保留。迁移幂等，标记写入 `app_meta.diary_format_v2`。
///
/// 迁移完成后本文件即可删除——它是旧格式唯一残留，不再被运行时路径引用。
class DiaryFormatMigration {
  DiaryFormatMigration({required this.repository, required this.metaDatabase});

  static const String markerKey = 'diary_format_v2';

  /// 提醒迁移标记：只有提醒确实入库后才敢删正文里的提醒行。
  static const String reminderMarkerKey = 'reminder_migration_v1';

  static final RegExp _dateKeyPattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  final DiaryRepository repository;
  final DiaryMetaDatabase metaDatabase;

  /// 返回本次改写的文件数；已迁移过返回 0。
  Future<int> run() async {
    if (await metaDatabase.readMeta(markerKey) == '1') {
      return 0;
    }

    final stripReminders =
        await metaDatabase.readMeta(reminderMarkerKey) == '1';
    var changed = 0;
    for (final file in await _documents()) {
      final text = await file.readAsString();
      final normalized = normalizeDocument(
        text,
        stripReminders: stripReminders,
      );
      if (normalized == text) {
        continue;
      }
      await writeStringAtomically(file, normalized);
      changed++;
    }

    // 改写后旧平铺碎片与旧布局都能被规范解析器读懂，再统一搬进目录形态。
    await repository.migrateToDirectoryLayout();
    await metaDatabase.writeMeta(markerKey, '1');
    AppLogger.instance.info('Diary', '日记格式迁移完成：$changed 个文件已规范化');
    return changed;
  }

  /// 需要规范化的文件：主文件、平铺碎片、碎片正文。
  Future<List<File>> _documents() async {
    final root = repository.dataDirectory;
    if (!await root.exists()) {
      return const [];
    }
    final files = <File>[];
    await for (final entity in root.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (entity is File) {
        if (p.extension(name).toLowerCase() == '.md' &&
            _dateKeyPattern.hasMatch(p.basenameWithoutExtension(name))) {
          files.add(entity);
        }
        continue;
      }
      if (entity is! Directory || !_dateKeyPattern.hasMatch(name)) {
        continue;
      }
      final main = File(p.join(entity.path, '$name.md'));
      if (await main.exists()) {
        files.add(main);
      }
      await for (final child in entity.list(followLinks: false)) {
        final childName = p.basename(child.path);
        if (child is File &&
            child.path != main.path &&
            p.extension(childName).toLowerCase() == '.md') {
          files.add(child);
          continue;
        }
        if (child is! Directory || childName == 'attachments') {
          continue;
        }
        final content = File(p.join(child.path, 'content.md'));
        if (await content.exists()) {
          files.add(content);
        }
      }
    }
    return files;
  }

  // ---- 规范化 ----

  static final RegExp _taskStartPattern = RegExp(
    r'^\s*<!--\s*task:start(?:\s+([^>]*))?\s*-->\s*$',
  );
  static final RegExp _taskLogPattern = RegExp(
    r'^\s*<!--\s*task:log(?:\s+([^>]*))?\s*-->\s*$',
  );
  static final RegExp _taskEndPattern = RegExp(
    r'^\s*<!--\s*task:end\s*-->\s*$',
  );
  static final RegExp _segmentStartPattern = RegExp(
    r'^\s*<!--\s*segment:start(?:\s+([^>]*))?\s*-->\s*$',
  );
  static final RegExp _segmentLogPattern = RegExp(
    r'^\s*<!--\s*segment:log(?:\s+([^>]*))?\s*-->\s*$',
  );
  static final RegExp _segmentEndPattern = RegExp(
    r'^\s*<!--\s*segment:end\s*-->\s*$',
  );
  static final RegExp _attrPattern = RegExp(r'(\w+)\s*=\s*"((?:\\.|[^"\\])*)"');
  static final RegExp _inlineTagPattern = RegExp(
    r'\[#([^\]]+)\](.+?)\[/#\]',
    dotAll: true,
  );

  /// 规范化的纯文本变换：只重写结构标记行与历史内联标签，正文内容不重排。
  static String normalizeDocument(String text, {required bool stripReminders}) {
    final lines = text.split('\n');
    final out = <String>[];
    for (final line in lines) {
      final taskStart = _taskStartPattern.firstMatch(line);
      final segmentStart = _segmentStartPattern.firstMatch(line);
      if (taskStart != null || segmentStart != null) {
        out.add(_startMarker((taskStart ?? segmentStart)!.group(1)));
        continue;
      }
      final taskLog = _taskLogPattern.firstMatch(line);
      final segmentLog = _segmentLogPattern.firstMatch(line);
      if (taskLog != null || segmentLog != null) {
        out.add(_logMarker((taskLog ?? segmentLog)!.group(1)));
        continue;
      }
      if (_taskEndPattern.hasMatch(line) || _segmentEndPattern.hasMatch(line)) {
        out.add('<!-- segment:end -->');
        continue;
      }
      if (stripReminders && DiaryReminderMarkdown.isReminderLine(line)) {
        continue;
      }
      out.add(stripInlineTags(line));
    }
    return out.join('\n');
  }

  /// 去掉旧版内联标签标记，只保留被标记的文本。
  static String stripInlineTags(String line) {
    if (!line.contains('[#')) {
      return line;
    }
    return line.replaceAllMapped(_inlineTagPattern, (match) => match.group(2)!);
  }

  static String _startMarker(String? raw) {
    final attrs = _parseAttrs(raw);
    final parts = <String>[];
    void add(String key, String value) {
      if (value.trim().isEmpty) {
        return;
      }
      parts.add('$key="${_escapeAttr(value)}"');
    }

    add('id', attrs['id'] ?? '');
    add('title', attrs['title'] ?? '');
    final status = _canonicalStatus(attrs);
    if (status != null) {
      parts.add('status="$status"');
    }
    add('topic', attrs['topic'] ?? '');
    add('topicName', attrs['topicName'] ?? '');
    if (_attrTrue(attrs['global'])) {
      parts.add('global="1"');
    }
    add('tags', attrs['tags'] ?? '');
    add('created', attrs['created'] ?? '');
    add('vars', attrs['vars'] ?? '');
    add('deltas', attrs['deltas'] ?? '');
    if (_attrTrue(attrs['collapsed'])) {
      parts.add('collapsed="true"');
    }
    return parts.isEmpty
        ? '<!-- segment:start -->'
        : '<!-- segment:start ${parts.join(' ')} -->';
  }

  static String _logMarker(String? raw) {
    final attrs = _parseAttrs(raw);
    final parts = <String>[];
    final id = attrs['id'] ?? '';
    if (id.trim().isNotEmpty) {
      parts.add('id="${_escapeAttr(id)}"');
    }
    final time = attrs['time'] ?? '';
    if (time.trim().isNotEmpty) {
      parts.add('time="${_escapeAttr(time)}"');
    }
    return parts.isEmpty
        ? '<!-- segment:log -->'
        : '<!-- segment:log ${parts.join(' ')} -->';
  }

  /// 状态只保留 todo / doing / done；未知值返回 null，属性随之丢弃。
  static String? _canonicalStatus(Map<String, String> attrs) {
    for (final key in const ['status', 'state']) {
      final raw = attrs[key];
      if (raw == null || raw.trim().isEmpty) {
        continue;
      }
      final normalized = _statusValue(raw);
      if (normalized != null) {
        return normalized;
      }
    }
    for (final key in const ['done', 'completed', 'finished', 'isDone']) {
      final raw = attrs[key];
      if (raw == null) {
        continue;
      }
      final value = raw.trim().toLowerCase();
      if (value == 'true' || value == '1' || value == 'yes') {
        return 'done';
      }
    }
    return null;
  }

  static String? _statusValue(String raw) {
    return switch (raw.trim().toLowerCase()) {
      'todo' || 'pending' || 'open' || '待办' || '未完成' => 'todo',
      'doing' || 'in_progress' || 'inprogress' || '进行中' => 'doing',
      'done' || 'completed' || 'finished' || '已完' || '已完成' => 'done',
      _ => null,
    };
  }

  static bool _attrTrue(String? value) {
    final normalized = value?.trim().toLowerCase() ?? '';
    return normalized == '1' || normalized == 'true' || normalized == 'yes';
  }

  static Map<String, String> _parseAttrs(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return const {};
    }
    final result = <String, String>{};
    for (final match in _attrPattern.allMatches(raw)) {
      result[match.group(1)!] = _unescapeAttr(match.group(2)!);
    }
    return result;
  }

  static String _escapeAttr(String value) {
    return value
        .replaceAll('\\', '\\\\')
        .replaceAll('"', '\\"')
        .replaceAll('\n', '\\n')
        .replaceAll('\r', '\\r')
        .replaceAll('\t', '\\t');
  }

  static String _unescapeAttr(String value) {
    final buffer = StringBuffer();
    for (var i = 0; i < value.length; i++) {
      final char = value[i];
      if (char == '\\' && i + 1 < value.length) {
        final next = value[++i];
        buffer.write(switch (next) {
          'n' => '\n',
          'r' => '\r',
          't' => '\t',
          _ => next,
        });
      } else {
        buffer.write(char);
      }
    }
    return buffer.toString();
  }
}

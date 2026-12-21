import 'diary_pages.dart';

/// 一页的磁盘形态：`<日期>/pages/<页 id>/content.md`。
///
/// 文件头部用一行 HTML 注释保存元信息（复用日记一贯的属性解析方式，不引入
/// YAML 依赖），正文是纯 Markdown：
///
/// ```markdown
/// <!-- page id="pg_1a2b3c4d" title="上午" status="todo" tags="会议,排期" created="…" -->
/// 正文
/// ```
///
/// 目录名就是页 id，所以一页可以连同自己的额外文档整体搬走。
class DiaryPageFile {
  DiaryPageFile._();

  static const String pagesDirectoryName = 'pages';
  static const String contentFileName = 'content.md';

  static final RegExp _attrPattern = RegExp(r'(\w+)\s*=\s*"((?:\\.|[^"\\])*)"');
  static final RegExp _startPattern = RegExp(
    r'^\s*<!--\s*page(?:\s+([^>]*))?\s*-->\s*$',
  );
  static final RegExp _unsafeIdPattern = RegExp(r'[^A-Za-z0-9_-]');

  /// 页 id 派生的目录名；id 里不能进文件名的字符换成下划线。
  static String directoryNameFor(String id) {
    final safe = id.trim().replaceAll(_unsafeIdPattern, '_');
    return safe.isEmpty ? 'page' : safe;
  }

  /// 页正文相对日期目录的路径：`pages/<id>/content.md`。
  static String contentPathFor(String id) {
    return '$pagesDirectoryName/${directoryNameFor(id)}/$contentFileName';
  }

  /// 日索引里的引用行。标题只是投影，改标题时重写这一行。
  static String referenceLine(String title, String id) {
    final trimmed = title.trim();
    final label = trimmed.isEmpty ? '未命名页' : trimmed;
    return '- [${_escapeLabel(label)}](${contentPathFor(id)})';
  }

  /// 解析日索引里的引用行，返回页 id；不是引用行时返回 null。
  static String? referencePageId(String line) {
    final target = _parseLinkTarget(line);
    if (target == null) {
      return null;
    }
    final parts = target.split('/');
    if (parts.length != 3 ||
        parts[0] != pagesDirectoryName ||
        parts[2] != contentFileName) {
      return null;
    }
    if (parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
      return null;
    }
    return parts[1];
  }

  /// 引用行里的显示标题；解析失败返回 null。
  static String? referenceTitle(String line) {
    final match = RegExp(r'^\s*[-*]\s+\[((?:\\.|[^\]\\])*)\]').firstMatch(line);
    if (match == null) {
      return null;
    }
    return _unescapeLabel(match.group(1)!);
  }

  /// 序列化一页：头部 + 正文。
  static String serialize(DiaryPage page) {
    final attrs = <String>['id="${_escapeAttr(page.id)}"'];
    if (page.hasTitle) {
      attrs.add('title="${_escapeAttr(page.title.trim())}"');
    }
    if (page.hasStatus) {
      attrs.add('status="${_escapeAttr(page.status.trim())}"');
    }
    final tags = [
      for (final tag in page.tags)
        if (tag.trim().isNotEmpty) tag.trim(),
    ];
    if (tags.isNotEmpty) {
      attrs.add('tags="${_escapeAttr(tags.join(','))}"');
    }
    if (page.created.trim().isNotEmpty) {
      attrs.add('created="${_escapeAttr(page.created.trim())}"');
    }
    final buffer = StringBuffer('<!-- page ${attrs.join(' ')} -->');
    final body = _escapeBody(page.body);
    if (body.isNotEmpty) {
      buffer.write('\n$body');
    }
    return buffer.toString();
  }

  /// 解析页正文文件；无法识别头部时整段当正文（不吞内容）。
  static DiaryPage parse(String raw, {required String fallbackId}) {
    final lines = raw.split('\n');
    if (lines.isEmpty || !_startPattern.hasMatch(lines.first)) {
      return DiaryPage(id: fallbackId, title: '', body: raw);
    }
    final attrs = _parseAttrs(_startPattern.firstMatch(lines.first)?.group(1));
    final body = _unescapeBody(lines.skip(1).join('\n'));
    return DiaryPage(
      id: (attrs['id'] ?? '').trim().isEmpty ? fallbackId : attrs['id']!.trim(),
      title: attrs['title'] ?? '',
      status: _normalizeStatus(attrs['status']),
      tags: _parseTags(attrs['tags']),
      created: attrs['created'] ?? '',
      body: body,
    );
  }

  static String _normalizeStatus(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'todo' => 'todo',
      'doing' => 'doing',
      'done' => 'done',
      _ => '',
    };
  }

  static List<String> _parseTags(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return const [];
    }
    return [
      for (final part in raw.split(','))
        if (part.trim().isNotEmpty) part.trim(),
    ];
  }

  static String? _parseLinkTarget(String line) {
    final match = RegExp(r'^\s*[-*]\s+\[(?:\\.|[^\]\\])*\]\(([^)\s]+)\)\s*$')
        .firstMatch(line);
    return match?.group(1);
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

  static String _escapeBody(String body) {
    return body
        .split('\n')
        .map((line) => _startPattern.hasMatch(line) ? '\\$line' : line)
        .join('\n');
  }

  static String _unescapeBody(String body) {
    return body
        .split('\n')
        .map((line) {
          if (line.startsWith('\\')) {
            final rest = line.substring(1);
            if (_startPattern.hasMatch(rest)) {
              return rest;
            }
          }
          return line;
        })
        .join('\n');
  }

  static String _escapeLabel(String value) {
    return value.replaceAll('\\', '\\\\').replaceAll(']', '\\]');
  }

  static String _unescapeLabel(String value) {
    return value.replaceAll('\\]', ']').replaceAll('\\\\', '\\');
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

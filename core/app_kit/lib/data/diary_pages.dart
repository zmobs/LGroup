import 'dart:math';

/// 日记的一页。
///
/// 一页就是一个碎片：标题、正文、状态、标签、创建时间都属于它。
/// 旧文件里的隐式单页（没有页标记）也用它表示，[id] 为空只出现在迁移前的
/// 内存态；落盘时一律分配 `pg_` 开头的稳定 id。
class DiaryPage {
  const DiaryPage({
    required this.id,
    required this.title,
    required this.body,
    this.status = '',
    this.tags = const <String>[],
    this.created = '',
  });

  /// `pg_xxxxxxxx`，空串表示尚未分配（旧文件的隐式页 / 新建页）。
  final String id;
  final String title;

  /// 这一页的可编辑正文。
  final String body;

  /// `todo` / `doing` / `done`；空串表示无状态。
  final String status;

  /// 标签名列表，文件名以外的地方都存名字。
  final List<String> tags;

  /// 创建时间（ISO-8601），空串表示未知。
  final String created;

  bool get hasTitle => title.trim().isNotEmpty;
  bool get hasStatus => status.trim().isNotEmpty;
  DateTime? get createdAt => DateTime.tryParse(created);

  /// 是否需要写出页标记（仅旧格式兼容与 `contentFor` 拼装读取用）。
  bool get isMarked => id.trim().isNotEmpty || hasTitle;

  DiaryPage copyWith({
    String? id,
    String? title,
    String? body,
    String? status,
    List<String>? tags,
    String? created,
  }) {
    return DiaryPage(
      id: id ?? this.id,
      title: title ?? this.title,
      body: body ?? this.body,
      status: status ?? this.status,
      tags: tags ?? this.tags,
      created: created ?? this.created,
    );
  }
}

/// 一天的全部页，按显示顺序排列。
class DiaryDay {
  const DiaryDay({required this.dateKey, required this.pages});

  final String dateKey;
  final List<DiaryPage> pages;

  DiaryDay copyWith({List<DiaryPage>? pages}) {
    return DiaryDay(dateKey: dateKey, pages: pages ?? this.pages);
  }
}

/// 日记主文件的页标记解析与序列化（**仅旧格式兼容与只读拼装**）。
///
/// 新存储里一页一个目录（见 `diary_page_file.dart`），页标记只用于：
/// 1. 迁移时解析旧文件；
/// 2. `contentFor` 把多页拼成一段供搜索 / CLI / 机器人只读消费的正文。
/// 写入端不再产出页标记。
///
/// 格式：
///
/// ```markdown
/// <!-- page:start id="pg_abc12345" title="上午" -->
/// 页正文
/// <!-- page:end -->
/// ```
///
/// 页不能嵌套；嵌套的 start 标记按普通正文处理并在序列化时转义。页标记是纯
/// Dart 实现，不依赖 Flutter，可放在数据层。与 DiarySegmentMarkdown 是上下层
/// 关系：先按页切开，再对每页正文做块解析（由调用方衔接）。
class DiaryPages {
  DiaryPages._();

  static final RegExp _startPattern = RegExp(
    r'^\s*<!--\s*page:start(?:\s+([^>]*))?\s*-->\s*$',
  );
  static final RegExp _endPattern = RegExp(r'^\s*<!--\s*page:end\s*-->\s*$');
  static final RegExp _attrPattern = RegExp(r'(\w+)\s*=\s*"((?:\\.|[^"\\])*)"');

  /// 把完整正文拆成页。
  ///
  /// 没有页标记时返回唯一一个隐式空 id 页，body 与原串完全相同。标记之外的
  /// 首尾文字会并入相邻页正文，避免直接调用本类时丢内容。
  static List<DiaryPage> split(String text) {
    final lines = text.split('\n');
    final pages = <DiaryPage>[];
    final prelude = <String>[];
    final trailing = <String>[];
    List<String>? body;
    var id = '';
    var title = '';
    var status = '';
    var tags = <String>[];
    var created = '';
    var started = false;

    void finishPage() {
      if (body == null) {
        return;
      }
      pages.add(
        DiaryPage(
          id: id,
          title: title,
          body: body!.join('\n'),
          status: status,
          tags: tags,
          created: created,
        ),
      );
      body = null;
      id = '';
      title = '';
      status = '';
      tags = <String>[];
      created = '';
    }

    void appendToLastPage(Iterable<String> extra) {
      if (pages.isEmpty) {
        return;
      }
      final values = extra.map(_unescapeBodyLine).toList();
      if (values.isEmpty) {
        return;
      }
      final last = pages.last;
      final added = values.join('\n');
      pages.last = last.copyWith(
        body: last.body.isEmpty ? added : '${last.body}\n$added',
      );
    }

    for (final line in lines) {
      final start = _startPattern.firstMatch(line);
      if (start != null) {
        if (body != null) {
          // 页不嵌套：内层 start 当作正文，序列化时会被转义。
          body!.add(line);
          continue;
        }
        if (started) {
          appendToLastPage(trailing);
          trailing.clear();
        } else {
          started = true;
        }
        final attrs = _parseAttrs(start.group(1));
        id = attrs['id'] ?? '';
        title = attrs['title'] ?? '';
        status = switch (attrs['status']?.trim().toLowerCase()) {
          'todo' => 'todo',
          'doing' => 'doing',
          'done' => 'done',
          _ => '',
        };
        tags = [
          for (final part in (attrs['tags'] ?? '').split(','))
            if (part.trim().isNotEmpty) part.trim(),
        ];
        created = attrs['created'] ?? '';
        body = <String>[for (final value in prelude) _unescapeBodyLine(value)];
        prelude.clear();
        continue;
      }

      if (_endPattern.hasMatch(line)) {
        if (body != null) {
          finishPage();
        } else if (started) {
          trailing.add(line);
        } else {
          prelude.add(line);
        }
        continue;
      }

      if (body != null) {
        body!.add(_unescapeBodyLine(line));
      } else if (started) {
        trailing.add(line);
      } else {
        prelude.add(line);
      }
    }
    finishPage();
    appendToLastPage(trailing);

    if (!started) {
      return [DiaryPage(id: '', title: '', body: text)];
    }
    return pages;
  }

  /// 把页列表序列化回完整正文。
  ///
  /// 单个隐式空页（老文件）原样返回 body；其余情况写出页标记，缺 id 的页
  /// 自动补 `pg_` 前缀 id。页之间以单个换行连接，split/join 互为逆操作。
  static String join(List<DiaryPage> pages) {
    if (pages.isEmpty) {
      return '';
    }
    final needMarkers = pages.length > 1 || pages.any((page) => page.isMarked);
    if (!needMarkers) {
      return pages.single.body;
    }

    final marked = ensureIds(pages);
    final parts = <String>[];
    for (final page in marked) {
      final attrs = <String>['id="${_escapeAttr(page.id.trim())}"'];
      if (page.hasTitle) {
        attrs.add('title="${_escapeAttr(page.title.trim())}"');
      }
      if (page.hasStatus) {
        attrs.add('status="${_escapeAttr(page.status.trim())}"');
      }
      if (page.tags.isNotEmpty) {
        attrs.add('tags="${_escapeAttr(page.tags.join(','))}"');
      }
      if (page.created.trim().isNotEmpty) {
        attrs.add('created="${_escapeAttr(page.created.trim())}"');
      }
      final buffer = StringBuffer('<!-- page:start ${attrs.join(' ')} -->');
      final body = _escapeBody(page.body);
      if (body.isNotEmpty) {
        buffer.write('\n$body');
      }
      buffer.write('\n<!-- page:end -->');
      parts.add(buffer.toString());
    }
    return parts.join('\n');
  }

  /// 新建一页并分配 id；显式传入 id 时原样使用。
  static DiaryPage newPage({
    String id = '',
    String title = '',
    String body = '',
  }) {
    return DiaryPage(
      id: id.isEmpty ? _newId('pg_') : id,
      title: title,
      body: body,
    );
  }

  /// 给缺 id 的页补齐 id，用于把老文件的隐式页升级成显式页。
  static List<DiaryPage> ensureIds(List<DiaryPage> pages) {
    return [
      for (final page in pages)
        page.id.trim().isEmpty ? page.copyWith(id: _newId('pg_')) : page,
    ];
  }

  /// 页签上的显示名：空标题时退回「第 N 页」。
  static String titleFor(DiaryPage page, int index) {
    final title = page.title.trim();
    return title.isEmpty ? '第 ${index + 1} 页' : title;
  }

  /// 去掉页标记，只保留各页正文，用于字数统计与搜索。
  static String plainText(String text) {
    return split(text).map((page) => page.body).join('\n');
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

  static bool _isStructureMarker(String line) {
    return _startPattern.hasMatch(line) || _endPattern.hasMatch(line);
  }

  static String _escapeBody(String body) {
    return body
        .split('\n')
        .map((line) => _isStructureMarker(line) ? '\\$line' : line)
        .join('\n');
  }

  static String _unescapeBodyLine(String line) {
    if (line.startsWith('\\')) {
      final rest = line.substring(1);
      if (_isStructureMarker(rest)) {
        return rest;
      }
    }
    return line;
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

  static String _newId(String prefix) {
    final random = Random();
    final buffer = StringBuffer(prefix);
    for (var i = 0; i < 8; i++) {
      buffer.write(random.nextInt(16).toRadixString(16));
    }
    return buffer.toString();
  }
}

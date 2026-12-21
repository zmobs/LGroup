import 'dart:math';

/// 日记正文中的 Segment（可折叠卡片）块。
///
/// 一个 Segment 在 Markdown 中以 HTML 注释对包裹：
///
/// ```markdown
/// <!-- segment:start id="seg_abc" title="标题" status="doing" -->
/// segment 正文
/// <!-- segment:log id="log_1" time="2026-11-05T09:30:00.000" -->
/// 进展内容
/// <!-- segment:end -->
/// ```
///
/// `status` 只在用户显式把这一段设为「未完成」后才出现；没有这个属性就是
/// 无状态，标记保持最简。标记行本身是 HTML 注释，预览模式下不可见；编辑模式
/// 下由块编辑器解析成卡片渲染。
sealed class DiaryBlock {
  const DiaryBlock();
}

class DiaryTextBlock extends DiaryBlock {
  DiaryTextBlock(this.text);

  String text;
}

/// 日记正文中的 JSON 块，以 ```jsonc 围栏代码块保存。
///
/// [code] 是围栏内的原始内容，允许注释与尾逗号；围栏标记只由序列化逻辑
/// 写入，编辑器把它渲染成可折叠的代码块。
class DiaryJsonBlock extends DiaryBlock {
  DiaryJsonBlock(this.code);

  String code;
}

/// Segment 的进度状态。
///
/// [none] 表示这一段没有状态：Segment 默认就是无状态的，只有用户显式把它设为
/// 「未完成」后才进入 todo/doing/done 的流程。状态只是给人看的标记，不驱动任何
/// 自动化，也不与到点提醒（`reminders`）联动。
class DiarySegmentStatus {
  const DiarySegmentStatus._();

  /// 无状态。用空串表示，序列化时不写 `status` 属性。
  static const String none = '';
  static const String todo = 'todo';
  static const String doing = 'doing';
  static const String done = 'done';

  /// 可选状态（不含 [none]），用于状态菜单。
  static const List<String> values = [todo, doing, done];

  static bool hasStatus(String status) => status.isNotEmpty;

  static String label(String status) {
    return switch (status) {
      none => '无状态',
      todo => '未完成',
      doing => '进行中',
      done => '已完成',
      _ => status,
    };
  }
}

/// Segment 下的一条进展记录，时间在创建时写入，后续编辑不改变。
///
/// 进展只有时间和文本，没有自己的状态——状态是 Segment 唯一的属性。
class DiarySegmentLog {
  DiarySegmentLog({required this.id, required this.time, this.text = ''});

  String id;

  /// ISO-8601 时间字符串，保留原始值以便精确往返。
  String time;
  String text;

  DateTime? get at => DateTime.tryParse(time);
}

/// 日记正文中的 Segment 块：标题 + 正文 + 可选状态 + 可选进展。
///
/// 这是日记里唯一的内容容器，不再区分"任务块"与"片段块"。
class DiarySegmentBlock extends DiaryBlock {
  DiarySegmentBlock({
    required this.id,
    this.title = '',
    this.status = DiarySegmentStatus.none,
    this.collapsed = false,
    this.body = '',
    this.topic = '',
    this.topicName = '',
    this.global = false,
    List<String>? tags,
    this.created = '',
    this.variables = '',
    this.deltas = '',
    List<DiarySegmentLog>? logs,
  }) : tags = tags ?? <String>[],
       logs = logs ?? <DiarySegmentLog>[];

  String id;
  String title;

  /// 缺省为 [DiarySegmentStatus.none]，即默认没有状态。
  String status;
  bool collapsed;
  String body;

  /// 归属主题的连接键（0..1）。空串表示没有主题。
  ///
  /// 新格式存主题 id（`tp_xxx`），主题名与变量定义在 `topics` 表里；
  /// 改名因此不需要重写任何碎片（见 doc/diary-topic-entity.md）。
  /// 旧格式存的是主题名，读端按名查表降级解析，迁移时一次性改写。
  String topic;

  /// 归属主题的显示名快照，可为空，**允许过期**。
  ///
  /// 只用于两种情况：① [topic] 在数据库里查不到时的降级显示；
  /// ② 外部编辑器直接看文件时的可读性。查询与展示一律以数据库为准，
  /// 该碎片下次保存时顺带刷新。
  String topicName;

  /// 是否全局 Segment。**已退役**：主题身份改为数据库记录。
  ///
  /// 只做旧数据保留：解析旧文件、原样写回（避免迁移失败时一次保存丢身份）；
  /// 新代码不再把它设为 true，迁移会清掉。
  bool global;

  /// 标签名列表（0..N）。标签名里不能出现英文逗号，它用于分隔。
  List<String> tags;

  /// 创建时间（ISO-8601），空串表示未知。
  String created;

  /// 主题变量定义原文（`名称:单位:小数位,...`），**已退役**：变量定义搬到
  /// `topic_variables` 表。
  ///
  /// 只做旧数据保留：解析旧文件、原样写回，等迁移搬进数据库后清空；
  /// 新代码不再写入。空串表示没有变量定义。
  String variables;

  /// 变量增量原文（`名称:数值,...`），只写在归属主题的进展上，可正可负。
  String deltas;

  List<DiarySegmentLog> logs;

  bool get done => status == DiarySegmentStatus.done;
  bool get doing => status == DiarySegmentStatus.doing;
  bool get hasStatus => DiarySegmentStatus.hasStatus(status);
  bool get hasTopic => topic.trim().isNotEmpty;
  bool get hasTopicName => topicName.trim().isNotEmpty;
  bool get isGlobal => global;
  bool get hasVariables => variables.trim().isNotEmpty;
  bool get hasDeltas => deltas.trim().isNotEmpty;

  DateTime? get createdAt => DateTime.tryParse(created);
}

/// segment 标记的解析与序列化。历史 `task:` 标记由 `DiaryFormatMigration`
/// 在解锁时改写，这里不再兼容。
///
/// 文本块保留原始空白，块之间以单个换行连接，因此 [splitBlocks] 与
/// [joinBlocks] 互为逆操作（块正文中的标记行会被转义）。
class DiarySegmentMarkdown {
  DiarySegmentMarkdown._();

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
  static final RegExp _jsonFenceOpenPattern = RegExp(r'^\s*(`{3,})jsonc\s*$');
  static final RegExp _backtickOnlyLinePattern = RegExp(r'^\s*(`{3,})\s*$');

  /// 解析属性字符串为 Map。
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

  static bool isSegmentStartMarker(String line) =>
      _segmentStartPattern.hasMatch(line);
  static bool isSegmentLogMarker(String line) =>
      _segmentLogPattern.hasMatch(line);
  static bool isSegmentEndMarker(String line) =>
      _segmentEndPattern.hasMatch(line);

  static bool _isStructureMarker(String line) {
    return isSegmentStartMarker(line) ||
        isSegmentLogMarker(line) ||
        isSegmentEndMarker(line);
  }

  /// 解析状态属性；只认 `todo` / `doing` / `done`，其它值一律视为无状态。
  ///
  /// 历史别名（`in_progress`、`done="true"`、`state=` 等）由
  /// `DiaryFormatMigration` 在解锁时改写；这里不再兼容。
  static String _statusFromAttrs(Map<String, String> attrs) {
    return switch (attrs['status']?.trim().toLowerCase()) {
      DiarySegmentStatus.todo => DiarySegmentStatus.todo,
      DiarySegmentStatus.doing => DiarySegmentStatus.doing,
      DiarySegmentStatus.done => DiarySegmentStatus.done,
      _ => DiarySegmentStatus.none,
    };
  }

  static bool _attrTrue(String? value) {
    final normalized = value?.trim().toLowerCase() ?? '';
    return normalized == '1' || normalized == 'true' || normalized == 'yes';
  }

  /// 把正文拆成块列表。
  static List<DiaryBlock> splitBlocks(String text) {
    final blocks = <DiaryBlock>[];
    final textBuffer = <String>[];

    void flushText() {
      if (textBuffer.isEmpty) {
        return;
      }
      blocks.add(DiaryTextBlock(textBuffer.join('\n')));
      textBuffer.clear();
    }

    final lines = text.split('\n');
    var i = 0;
    while (i < lines.length) {
      final line = lines[i];
      final jsonFenceMatch = _jsonFenceOpenPattern.firstMatch(line);
      if (jsonFenceMatch != null) {
        flushText();
        final fenceLength = jsonFenceMatch.group(1)!.length;
        final codeLines = <String>[];
        i++;
        while (i < lines.length) {
          final closeMatch = _backtickOnlyLinePattern.firstMatch(lines[i]);
          if (closeMatch != null &&
              closeMatch.group(1)!.length >= fenceLength) {
            i++;
            break;
          }
          codeLines.add(lines[i]);
          i++;
        }
        // 未闭合时消费到文件末尾，与 segment 的行为一致。
        blocks.add(DiaryJsonBlock(codeLines.join('\n')));
        continue;
      }
      final segmentStartMatch = _segmentStartPattern.firstMatch(line);
      if (segmentStartMatch != null) {
        flushText();
        final attrs = _parseAttrs(segmentStartMatch.group(1));
        final logs = <DiarySegmentLog>[];
        final bodyLines = <String>[];
        var segmentBody = '';
        DiarySegmentLog? currentLog;

        i++;
        final logPattern = _segmentLogPattern;
        while (i < lines.length && !_segmentEndPattern.hasMatch(lines[i])) {
          final logMatch = logPattern.firstMatch(lines[i]);
          if (logMatch != null) {
            final pendingLog = currentLog;
            if (pendingLog != null) {
              pendingLog.text = bodyLines.join('\n');
              logs.add(pendingLog);
            } else {
              // 第一条进展之前的行是 segment 正文，不能并入进展文本。
              segmentBody = bodyLines.join('\n');
            }
            bodyLines.clear();
            final logAttrs = _parseAttrs(logMatch.group(1));
            // 旧数据里的 log 状态不再读取：状态只归属 Segment。
            currentLog = DiarySegmentLog(
              id: logAttrs['id'] ?? _newId('log_'),
              time: logAttrs['time'] ?? '',
            );
            i++;
            continue;
          }
          bodyLines.add(_unescapeBodyLine(lines[i]));
          i++;
        }
        final lastLog = currentLog;
        if (lastLog != null) {
          lastLog.text = bodyLines.join('\n');
          logs.add(lastLog);
          bodyLines.clear();
        }
        final bodyText = logs.isEmpty ? bodyLines.join('\n') : segmentBody;
        // 跳过 end marker；未闭合时消费到文件末尾。
        if (i < lines.length) {
          i++;
        }
        blocks.add(
          DiarySegmentBlock(
            id: attrs['id'] ?? _newId('seg_'),
            title: attrs['title'] ?? '',
            status: _statusFromAttrs(attrs),
            collapsed: attrs['collapsed']?.toLowerCase() == 'true',
            body: bodyText,
            topic: attrs['topic']?.trim() ?? '',
            topicName: attrs['topicName']?.trim() ?? '',
            global: _attrTrue(attrs['global']),
            tags: _parseTags(attrs['tags']),
            created: attrs['created'] ?? '',
            variables: attrs['vars'] ?? '',
            deltas: attrs['deltas'] ?? '',
            logs: logs,
          ),
        );
        continue;
      }
      textBuffer.add(line);
      i++;
    }
    flushText();

    if (blocks.isEmpty) {
      blocks.add(DiaryTextBlock(''));
    }
    return blocks;
  }

  /// 把块列表序列化回 Markdown 正文。
  static String joinBlocks(List<DiaryBlock> blocks) {
    if (blocks.isEmpty) {
      return '';
    }
    final parts = <String>[];
    for (final block in blocks) {
      if (block is DiaryTextBlock) {
        parts.add(block.text);
      } else if (block is DiaryJsonBlock) {
        // 代码里出现纯反引号行时加长围栏，保证往返不被提前闭合。
        var fenceLength = 3;
        for (final line in block.code.split('\n')) {
          final match = _backtickOnlyLinePattern.firstMatch(line);
          if (match != null && match.group(1)!.length >= fenceLength) {
            fenceLength = match.group(1)!.length + 1;
          }
        }
        final fence = '`' * fenceLength;
        parts.add('${fence}jsonc\n${block.code}\n$fence');
      } else if (block is DiarySegmentBlock) {
        final attrs = <String>[
          'id="${_escapeAttr(block.id)}"',
          if (block.title.isNotEmpty) 'title="${_escapeAttr(block.title)}"',
          // 无状态时不写 status，普通 Segment 的标记保持最简。
          if (block.hasStatus) 'status="${_escapeAttr(block.status)}"',
          if (block.hasTopic) 'topic="${_escapeAttr(block.topic.trim())}"',
          if (block.hasTopicName)
            'topicName="${_escapeAttr(block.topicName.trim())}"',
          // `global` / `vars` 已退役，但仍是"旧数据保留"：只有值本来就存在时才写回，
          // 新代码不再产生它们。迁移失败时也不会因为一次保存丢掉主题身份/变量定义。
          if (block.global) 'global="1"',
          if (block.tags.isNotEmpty)
            'tags="${_escapeAttr(block.tags.join(','))}"',
          if (block.created.isNotEmpty)
            'created="${_escapeAttr(block.created)}"',
          if (block.hasVariables) 'vars="${_escapeAttr(block.variables)}"',
          if (block.hasDeltas) 'deltas="${_escapeAttr(block.deltas)}"',
          if (block.collapsed) 'collapsed="true"',
        ].join(' ');
        final buffer = StringBuffer('<!-- segment:start $attrs -->');
        if (block.body.isNotEmpty) {
          buffer.write('\n${_escapeBody(block.body)}');
        }
        for (final log in block.logs) {
          final logAttrs = <String>[
            'id="${_escapeAttr(log.id)}"',
            if (log.time.isNotEmpty) 'time="${_escapeAttr(log.time)}"',
          ].join(' ');
          buffer
            ..write('\n<!-- segment:log $logAttrs -->')
            ..write('\n${_escapeBody(log.text)}');
        }
        buffer.write('\n<!-- segment:end -->');
        parts.add(buffer.toString());
      }
    }
    return parts.join('\n');
  }

  /// 把 Segment 的标题、正文、进展文本展平成普通文本，用于「取消 Segment」。
  ///
  /// 降级回正文时只保留可读文字：状态、标签、话题、创建时间和进展时间都是
  /// Segment 的属性，没有对应的正文形态，随块一起丢弃；文字本身一条不落。
  static String segmentToPlainText(DiarySegmentBlock segment) {
    final parts = <String>[];
    for (final text in [
      segment.title,
      segment.body,
      for (final log in segment.logs) log.text,
    ]) {
      // 只去掉尾部空白：行首缩进在 Markdown 里有语义（列表、代码块），
      // 还原时不能顺手抹掉。
      final value = text.trimRight();
      if (value.trim().isNotEmpty) {
        parts.add(value);
      }
    }
    return parts.join('\n');
  }

  /// 取消指定 Segment：剥掉标记，把内容还原成正文里的普通文本。
  ///
  /// 用 [target] 的 id 定位块，用 [target] 的当前内容生成文本（弹窗里改过
  /// 的正文也算数）。相邻的文本块会合并，避免还原后多出空行；找不到目标
  /// 时返回 null，调用方据此判断块已被其他操作移除。
  static String? unwrapSegment(String text, DiarySegmentBlock target) {
    final result = <DiaryBlock>[];
    var found = false;
    for (final block in splitBlocks(text)) {
      if (block is DiarySegmentBlock && block.id == target.id) {
        found = true;
        final restored = segmentToPlainText(target);
        if (restored.isEmpty) {
          continue;
        }
        if (result.isNotEmpty && result.last is DiaryTextBlock) {
          final previous = result.last as DiaryTextBlock;
          previous.text = previous.text.endsWith('\n')
              ? '${previous.text}$restored'
              : '${previous.text}\n$restored';
        } else {
          result.add(DiaryTextBlock(restored));
        }
        continue;
      }
      result.add(block);
    }
    return found ? joinBlocks(result) : null;
  }

  /// 去掉 segment 标记、只保留可读文本，用于预览字数等场景。
  ///
  /// [includeCode] 为 false 时不把 JSON 块代码计入（字数统计用）。
  static String plainText(String text, {bool includeCode = true}) {
    final buffer = StringBuffer();
    for (final block in splitBlocks(text)) {
      if (block is DiaryTextBlock) {
        buffer.write(block.text);
      } else if (block is DiaryJsonBlock) {
        if (includeCode && block.code.trim().isNotEmpty) {
          buffer.writeln(block.code);
        }
      } else if (block is DiarySegmentBlock) {
        if (block.title.isNotEmpty) {
          buffer.writeln(block.title);
        }
        if (block.body.isNotEmpty) {
          buffer.writeln(block.body);
        }
        for (final log in block.logs) {
          buffer.writeln(log.text);
        }
      }
    }
    return buffer.toString();
  }

  /// 新建一个 Segment。默认无状态，需要用户显式设为"未完成"才进入任务流程。
  static DiarySegmentBlock newSegment({
    String title = '',
    String status = DiarySegmentStatus.none,
    String body = '',
    String topic = '',
    String topicName = '',
    bool global = false,
    List<String> tags = const [],
    DateTime? created,
    String variables = '',
    String deltas = '',
  }) {
    return DiarySegmentBlock(
      id: _newId('seg_'),
      title: title,
      status: status,
      body: body,
      topic: topic,
      topicName: topicName,
      global: global,
      tags: [...tags],
      created: (created ?? DateTime.now()).toIso8601String(),
      variables: variables,
      deltas: deltas,
    );
  }

  static DiarySegmentLog newSegmentLog({DateTime? time}) {
    return DiarySegmentLog(
      id: _newId('log_'),
      time: (time ?? DateTime.now()).toIso8601String(),
    );
  }

  /// 从正文取首个非空行作为标题；正文为空时退回 [fallback]。
  ///
  /// 供「新增进展」这类没有选区可借的入口使用：标题过长截断并补省略号。
  static const int titleLimit = 40;

  static String titleFromBody(String body, [String fallback = '']) {
    for (final line in body.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      return trimmed.length <= titleLimit
          ? trimmed
          : '${trimmed.substring(0, titleLimit)}…';
    }
    return fallback;
  }

  static String _newId(String prefix) {
    final rand = Random();
    final buffer = StringBuffer(prefix);
    for (var i = 0; i < 8; i++) {
      buffer.write(rand.nextInt(16).toRadixString(16));
    }
    return buffer.toString();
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

  /// 解析 `tags="a,b"` 形式的标签列表，去空白、丢空项。
  static List<String> _parseTags(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return const [];
    }
    return [
      for (final part in raw.split(','))
        if (part.trim().isNotEmpty) part.trim(),
    ];
  }

  /// 正文里出现与标记相同的行时加反斜杠转义，避免被当成结构标记。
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
}

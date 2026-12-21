import 'diary_segment_markdown.dart';

/// 一个 Segment 独占一份 Markdown 内容的读写规则。
///
/// 文件内容就是一段 `<!-- segment:start … --> … <!-- segment:end -->`，与主日记
/// 文件里的内联块**完全一致**，所以解析与序列化直接复用
/// [DiarySegmentMarkdown]，不引入第二套格式。
///
/// **平铺形态**：一个碎片一个 `seg_xxx.md` 文件，与主文件同级（旧数据）。
///
/// **目录形态**：一个碎片是一个目录——正文放在 `content.md`，资料文档是同一
/// 目录下平铺的其它 `*.md`：
///
/// ```
/// 2026-11-11/
///   2026-11-11.md            # 主文件：`- [标题](seg_1a2b3c4d/content.md)`
///   seg_1a2b3c4d/
///     content.md             # 碎片正文
///     会议记录.md             # 资料文档，0..n 份
/// ```
///
/// 文件本体不放在碎片目录里：二进制都进资料库，正文只写 `library://item/<id>`。
/// 历史的 `attachments/` 由 `DiaryLocalAttachmentMigration` 迁走。
///
/// 两种形态读端都认；目录名沿用碎片 id，所以碎片目录同样自描述、可整体搬走。
class DiarySegmentFile {
  DiarySegmentFile._();

  static const String extension = '.md';

  /// 目录形态里碎片正文的文件名。
  static const String contentFileName = 'content.md';

  /// 主文件里的引用行：`- [标题](seg_1a2b3c4d.md)`，目录形态是
  /// `- [标题](seg_1a2b3c4d/content.md)`。
  ///
  /// 标题只是投影，改标题时由 App 重写这一行；真正的内容与 id 都在碎片
  /// 文件里，引用行丢了也不会影响碎片本身。
  /// 只认"当天目录里的普通文件名"和"当天目录里的一层碎片目录"：带协议、
  /// 绝对路径、越界路径或其它子目录的链接一律不当引用，避免把用户的外链
  /// 误当成 Segment。
  static final RegExp _referencePattern = RegExp(
    r'^\s*[-*]\s+\[(?:\\.|[^\]\\])*\]\(([^)\s]+)\)\s*$',
  );

  /// 平铺形态的文件名：当天目录下的一个普通 Markdown 文件。
  static final RegExp _flatNamePattern = RegExp(r'^[^)\s:/\\]+\.md$');

  /// 目录形态的目录名。
  static final RegExp _folderNamePattern = RegExp(r'^[A-Za-z0-9_-]+$');

  static final RegExp _unsafeIdPattern = RegExp(r'[^A-Za-z0-9_-]');

  /// 由 Segment id 推出文件名；id 里不能进文件名的字符换成下划线。
  static String fileNameFor(String id) {
    return '${directoryNameFor(id)}$extension';
  }

  /// 由 Segment id 推出目录名；与文件名同一套清洗规则。
  static String directoryNameFor(String id) {
    final safe = id.trim().replaceAll(_unsafeIdPattern, '_');
    return safe.isEmpty ? 'segment' : safe;
  }

  /// 目录形态的正文相对路径：`seg_xxx/content.md`。
  static String contentPathFor(String id) {
    return '${directoryNameFor(id)}/$contentFileName';
  }

  /// 引用目标是否合法：平铺的 `xxx.md`，或目录形态的 `<目录>/content.md`。
  ///
  /// 只认这两种形态：用户自己写的 `docs/notes.md` 之类仍然只是普通链接，
  /// 不会被当成碎片引用。
  static bool isValidTarget(String target) {
    if (target.isEmpty || target.contains(':') || target.contains('\\')) {
      return false;
    }
    final parts = target.split('/');
    if (parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
      return false;
    }
    if (parts.length == 1) {
      return _flatNamePattern.hasMatch(parts.first);
    }
    if (parts.length == 2) {
      return _folderNamePattern.hasMatch(parts[0]) &&
          parts[1] == contentFileName;
    }
    return false;
  }

  /// 把引用目标拆成路径片段；不合法时返回 null。
  static List<String>? targetSegments(String target) {
    if (!isValidTarget(target)) {
      return null;
    }
    return target.split('/');
  }

  /// 生成主文件里的引用行。
  static String referenceLine(String title, String fileName) {
    final trimmed = title.trim();
    final label = trimmed.isEmpty ? '未命名碎片' : trimmed;
    return '- [${_escapeLabel(label)}]($fileName)';
  }

  /// 解析引用行，返回碎片的目标路径；不是引用行时返回 null。
  static String? referenceTarget(String line) {
    final match = _referencePattern.firstMatch(line);
    if (match == null) {
      return null;
    }
    final target = match.group(1)!;
    return isValidTarget(target) ? target : null;
  }

  /// 引用行里的显示标题；解析失败返回 null。
  static String? referenceTitle(String line) {
    final match = _referencePattern.firstMatch(line);
    if (match == null) {
      return null;
    }
    if (!isValidTarget(match.group(1)!)) {
      return null;
    }
    final start = line.indexOf('[', line.indexOf(match.group(0)!));
    final end = line.lastIndexOf('](');
    if (start == -1 || end <= start) {
      return null;
    }
    final label = line.substring(start + 1, end);
    final unescaped = label
        .replaceAll(r'\[', '[')
        .replaceAll(r'\]', ']')
        .replaceAll(r'\\', r'\')
        .trim();
    return unescaped.isEmpty ? null : unescaped;
  }

  /// 解析 Segment 文件内容；不是合法的 Segment 文件时返回 null。
  static DiarySegmentBlock? parse(String text) {
    for (final block in DiarySegmentMarkdown.splitBlocks(text)) {
      if (block is DiarySegmentBlock) {
        return block;
      }
    }
    return null;
  }

  /// 序列化成文件内容。
  static String serialize(DiarySegmentBlock segment) {
    return DiarySegmentMarkdown.joinBlocks([segment]);
  }

  static String _escapeLabel(String label) {
    return label
        .replaceAll(r'\', r'\\')
        .replaceAll('[', r'\[')
        .replaceAll(']', r'\]');
  }
}

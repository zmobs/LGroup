import 'package:path/path.dart' as p;

import 'diary_segment_file.dart';

/// 资料条目（碎片）里的一个 Markdown 文档。
///
/// 一个资料条目是一个目录，目录里可以有 **一份主文档 + 任意多份普通文档**：
/// - 主文档固定是 [DiarySegmentFile.contentFileName]（`content.md`），承载
///   segment 头（标题、状态、标签、主题、变量增量），当天日记主文件只引用它；
/// - 普通文档是同目录下的其它 `*.md`，内容就是纯 Markdown，不参与标签/主题/
///   索引，只在这个资料条目的文件列表里出现。
///
/// 不支持子目录：所有文档平铺在资料条目目录下，[fileName] 只是文件名。
class DiarySegmentDoc {
  const DiarySegmentDoc({
    required this.fileName,
    required this.title,
    required this.size,
    required this.modifiedAt,
    required this.isPrimary,
  });

  /// 文件名，例如 `content.md`、`会议记录.md`。
  final String fileName;

  /// 展示标题：主文档取 segment 头里的标题由调用方覆盖，额外文档取首个
  /// Markdown 标题（没有则取文件名去掉 `.md`）。
  final String title;

  final int size;

  final DateTime modifiedAt;

  /// 是否是主文档（`content.md`）。
  final bool isPrimary;
}

/// 资料条目的“厚度”：额外文档数 + 正文里引用资料库文件的次数。
///
/// 卡片角标与主题时间线都用它，避免每张卡片各自读一遍目录。
class SegmentDocStats {
  const SegmentDocStats({this.extraDocs = 0, this.libraryRefs = 0});

  /// 主文档之外的额外 Markdown 文档数。
  final int extraDocs;

  /// 全部文档里 `library://item/...` 引用出现的次数。
  final int libraryRefs;

  bool get isEmpty => extraDocs == 0 && libraryRefs == 0;
}

/// 资料条目文档操作的错误：文件名非法、主文档受保护、还没落盘等。
class DiarySegmentDocException implements Exception {
  const DiarySegmentDocException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 资料条目里文档的命名规则与标题推导。
///
/// 文档平铺、只收 `.md`、不允许路径分隔符，规则集中在 `lib/data/`，
/// UI 只负责把用户输入交给这里清洗，避免两处各写一套。
class DiarySegmentDocNames {
  DiarySegmentDocNames._();

  static const String extension = '.md';
  static const String defaultStem = '新文档';
  static const String fallbackTitle = '未命名文档';

  /// 文件名主体最大长度（不含 `.md`），给 Windows 路径留出余量。
  static const int maxStemLength = 60;

  static final RegExp _invalidChars = RegExp(r'[<>:"/\\|?*\x00-\x1F]');
  static final RegExp _heading = RegExp(r'^\s{0,3}#{1,6}\s+(.+?)\s*#*\s*$');

  /// Windows 保留设备名；作为文件名主体时前缀下划线。
  static const Set<String> _reservedStems = <String>{
    'CON',
    'PRN',
    'AUX',
    'NUL',
    'COM1',
    'COM2',
    'COM3',
    'COM4',
    'COM5',
    'COM6',
    'COM7',
    'COM8',
    'COM9',
    'LPT1',
    'LPT2',
    'LPT3',
    'LPT4',
    'LPT5',
    'LPT6',
    'LPT7',
    'LPT8',
    'LPT9',
  };

  /// 是否主文档（大小写不敏感，兼容用户在外部编辑器改过大小写）。
  static bool isPrimary(String fileName) {
    return p.basename(fileName).toLowerCase() ==
        DiarySegmentFile.contentFileName.toLowerCase();
  }

  /// 文件名是否是资料条目里的合法文档名。
  static bool isValid(String fileName) {
    if (fileName.isEmpty || fileName != p.basename(fileName)) {
      return false;
    }
    if (!fileName.toLowerCase().endsWith(extension)) {
      return false;
    }
    if (fileName.startsWith('.') || fileName.endsWith(' ')) {
      return false;
    }
    final stem = fileName.substring(0, fileName.length - extension.length);
    if (stem.isEmpty || stem.length > maxStemLength) {
      return false;
    }
    if (stem != stem.trim() || stem.endsWith('.')) {
      return false;
    }
    return !_invalidChars.hasMatch(stem);
  }

  /// 把用户输入清洗成一个合法的文档文件名（含 `.md`）。
  ///
  /// 空输入、非法输入都会退化成 [defaultStem]，不抛异常——新建文档是低风险
  /// 操作，静默纠正比弹错更顺手；真正撞名由调用方按 [uniqueName] 编号。
  static String sanitize(String raw) {
    var value = raw.trim();
    if (value.toLowerCase().endsWith(extension)) {
      value = value.substring(0, value.length - extension.length);
    }
    // 用户可能粘贴了路径：只保留最后一段。
    value = value.split(RegExp(r'[\\/]')).last;
    value = value.replaceAll(_invalidChars, '_');
    value = value.trim().replaceAll(RegExp(r'\s{2,}'), ' ');
    value = value.replaceFirst(RegExp(r'^[.\s]+'), '');
    value = value.replaceFirst(RegExp(r'[.\s]+$'), '');
    if (value.length > maxStemLength) {
      value = value.substring(0, maxStemLength).trim();
    }
    if (value.isEmpty) {
      value = defaultStem;
    }
    if (_reservedStems.contains(value.toUpperCase())) {
      value = '_$value';
    }
    return '$value$extension';
  }

  /// 在已有文件名里挑一个不冲突的名字：`新文档.md`、`新文档 2.md`……
  static String uniqueName(Iterable<String> existing, String desired) {
    final taken = <String>{for (final name in existing) name.toLowerCase()};
    if (!taken.contains(desired.toLowerCase())) {
      return desired;
    }
    final stem = desired.substring(0, desired.length - extension.length);
    for (var index = 2; ; index++) {
      final candidate = '$stem $index$extension';
      if (!taken.contains(candidate.toLowerCase())) {
        return candidate;
      }
    }
  }

  /// 从文档内容推导展示标题：首个 Markdown 标题，否则文件名去后缀。
  ///
  /// 只扫前 40 行：文档可能很大，而标题只可能出现在开头。
  static String titleFrom(String fileName, String content) {
    var lines = 0;
    for (final line in content.split('\n')) {
      if (++lines > 40) {
        break;
      }
      final match = _heading.firstMatch(line);
      if (match != null) {
        final title = match.group(1)?.trim() ?? '';
        if (title.isNotEmpty) {
          return title;
        }
      }
    }
    final stem = p.basenameWithoutExtension(fileName).trim();
    return stem.isEmpty ? fallbackTitle : stem;
  }
}

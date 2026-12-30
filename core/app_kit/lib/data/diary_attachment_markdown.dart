import 'package:path/path.dart' as p;

import '../core/app_logger.dart';

/// 从正文中解析出的一条文件引用：显示名 + Markdown 链接目标。
typedef AttachmentReferenceLine = ({String label, String target});

/// 日记正文里的文件引用规则。
///
/// 文件本体只放在资料库，正文写 `library://item/<id>`：图片用
/// `![显示名](...)`，其它文件用 `[显示名](...)`。链接目标只依赖条目 id，
/// 所以显示名可以随意改，文件在资料库里移动也不会让引用失效。
///
/// 历史版本把文件复制在日记目录里，链接是 `attachments/<file>` 或
/// `attachments/<日期>/<file>`。这类链接仍然能被识别、渲染和解析路径，用来
/// 兜住尚未迁移的旧数据；迁移完成后正文里只会剩下资料库引用。
class DiaryAttachmentMarkdown {
  DiaryAttachmentMarkdown._();

  /// 历史本地附件目录名，只用于迁移与只读兜底解析。
  static const String attachmentsFolder = 'attachments';

  /// 资料库引用的 URI：`library://item/<id>`。
  static const String libraryScheme = 'library';
  static const String libraryHost = 'item';

  static const Set<String> _imageExtensions = {
    '.png',
    '.jpg',
    '.jpeg',
    '.gif',
    '.webp',
    '.bmp',
  };

  static bool isImage(String fileName) {
    return _imageExtensions.contains(p.extension(fileName).toLowerCase());
  }

  /// 链接目标是否指向资料库条目。
  static bool isLibraryTarget(String target) {
    return parseLibraryItemId(target) != null;
  }

  /// 从 `library://item/<id>` 中解析条目 id；不是资料库目标返回 null。
  static String? parseLibraryItemId(String target) {
    final uri = Uri.tryParse(target.trim());
    if (uri == null ||
        uri.scheme != libraryScheme ||
        uri.host != libraryHost ||
        uri.pathSegments.length != 1) {
      return null;
    }
    final id = uri.pathSegments.first;
    return id.isEmpty ? null : id;
  }

  static String libraryTarget(String itemId) {
    return '$libraryScheme://$libraryHost/$itemId';
  }

  /// 生成资料库条目的 Markdown 引用：图片用 `![]()`，其它文件用 `[]()`。
  static String libraryReference(
    String itemId, {
    required String label,
    required bool isImage,
  }) {
    final text = _escapeLabel(label);
    final target = libraryTarget(itemId);
    return isImage ? '![$text]($target)' : '[$text]($target)';
  }

  /// 碎片目录名的合法形态。
  static final RegExp _fragmentFolderPattern = RegExp(r'^[A-Za-z0-9_-]+$');

  /// 把正文里指向附件目录的链接目标加上碎片目录前缀。
  ///
  /// 只改链接目标（`](attachments/…`），链接文字不动。碎片正文里的附件链接
  /// 在磁盘上相对碎片目录（`attachments/x.png`），在内存里相对当天目录
  /// （`seg_xxx/attachments/x.png`），见方案文档 D6。
  static String addFolderPrefix(String text, String folder) {
    if (folder.isEmpty) {
      return text;
    }
    return text.replaceAll(
      ']($attachmentsFolder/',
      ']($folder/$attachmentsFolder/',
    );
  }

  /// 去掉碎片目录前缀：`<碎片目录>/attachments/…` → `attachments/…`。
  static String removeFolderPrefix(String text, String folder) {
    if (folder.isEmpty) {
      return text;
    }
    return text.replaceAll(
      ']($folder/$attachmentsFolder/',
      ']($attachmentsFolder/',
    );
  }

  /// 把多个资料库引用拼成一个独立段落块。
  static String libraryReferenceBlock(
    Iterable<({String itemId, String label, bool isImage})> references,
  ) {
    return references
        .map(
          (reference) => libraryReference(
            reference.itemId,
            label: reference.label,
            isImage: reference.isImage,
          ),
        )
        .join('\n\n');
  }

  /// 在 [start]–[end] 位置插入引用块，返回新正文和光标位置。
  ///
  /// 引用块会与上下文之间保留空行，确保图片和链接按独立段落渲染。
  static ({String text, int offset}) insertReferenceBlock({
    required String text,
    required int start,
    required int end,
    required String block,
  }) {
    final safeStart = start.clamp(0, text.length);
    final safeEnd = end.clamp(safeStart, text.length);
    final before = text.substring(0, safeStart);
    final after = text.substring(safeEnd);

    final prefix = before.isEmpty || before.endsWith('\n\n')
        ? ''
        : before.endsWith('\n')
        ? '\n'
        : '\n\n';
    final suffix = after.isEmpty || after.startsWith('\n\n')
        ? ''
        : after.startsWith('\n')
        ? '\n'
        : '\n\n';

    return (
      text: '$before$prefix$block$suffix$after',
      offset: before.length + prefix.length + block.length,
    );
  }

  /// 一行是否只包含一个指向资料库的引用。
  ///
  /// 只把独立成行的引用视为「特殊内容」，正文句子中的内联引用保持原样，
  /// 避免把用户写的说明文字一起搬走。
  static bool isReferenceLine(String line) {
    final trimmed = line.trim();
    if ((!trimmed.startsWith('[') && !trimmed.startsWith('![')) ||
        !trimmed.endsWith(')')) {
      return false;
    }
    final marker = trimmed.indexOf('](');
    if (marker == -1 || trimmed.indexOf('](', marker + 2) != -1) {
      return false;
    }
    final target = trimmed.substring(marker + 2, trimmed.length - 1).trim();
    return isLibraryTarget(target);
  }

  /// 解析一整行文件引用；不是独立引用行时返回 null。
  static AttachmentReferenceLine? parseReferenceLine(String line) {
    if (!isReferenceLine(line)) {
      return null;
    }
    final trimmed = line.trim();
    final labelStart = trimmed.startsWith('![') ? 2 : 1;
    final marker = trimmed.indexOf('](');
    final close = trimmed.lastIndexOf(')');
    final label = _unescapeLabel(trimmed.substring(labelStart, marker).trim());
    final target = trimmed.substring(marker + 2, close).trim();
    var fallback = target;
    try {
      fallback = p.basename(Uri.decodeComponent(Uri.parse(target).path));
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'DiaryAttachmentMarkdown',
        '解析链接目标 URI 失败，保留原始文字：$target',
        error: error,
        stackTrace: stackTrace,
      );
      // 链接目标不是合法 URI 时保留原始文字，至少仍能识别和删除。
    }
    return (label: label.isEmpty ? fallback : label, target: target);
  }

  /// 把正文里的链接目标按映射改写（只改链接目标，链接文字不动）。
  static String applyTargetRewrites(String text, Map<String, String> rewrites) {
    if (rewrites.isEmpty) {
      return text;
    }
    var result = text;
    for (final entry in rewrites.entries) {
      result = result.replaceAll('](${entry.key})', '](${entry.value})');
    }
    return result;
  }

  /// 把正文中指向 [oldTarget] 的引用改写成 [newTarget]，链接文字保持不变。
  ///
  /// 只替换完整链接里的目标，避免误伤 `a.png` 与 `a.png.bak` 这类前缀。
  static String replaceTarget(String text, String oldTarget, String newTarget) {
    var result = text;
    var searchFrom = 0;

    while (searchFrom < result.length) {
      final index = result.indexOf(oldTarget, searchFrom);
      if (index == -1) {
        break;
      }
      if (_referenceAt(result, index, oldTarget.length) == null) {
        searchFrom = index + oldTarget.length;
        continue;
      }
      result = result.replaceRange(index, index + oldTarget.length, newTarget);
      searchFrom = index + newTarget.length;
    }

    return result;
  }

  /// 删除正文中指向某个链接目标的引用。
  static String removeTargetReferences(String text, String target) {
    final result = _removeTarget(text, target);
    return result.replaceAll(RegExp(r'\n{3,}'), '\n\n');
  }

  /// 按目标删除完整链接，只动链接本身。
  static String _removeTarget(String text, String target) {
    var result = text;
    var searchFrom = 0;
    while (searchFrom < result.length) {
      final targetIndex = result.indexOf(target, searchFrom);
      if (targetIndex == -1) {
        break;
      }
      final reference = _referenceAt(result, targetIndex, target.length);
      if (reference == null) {
        searchFrom = targetIndex + target.length;
        continue;
      }

      final removeStart =
          reference.labelStart > 0 && result[reference.labelStart - 1] == '!'
          ? reference.labelStart - 1
          : reference.labelStart;
      result = result.replaceRange(removeStart, reference.close + 1, '');
      searchFrom = removeStart;
    }
    return result;
  }

  /// 把正文中的相对链接解析为本地文件路径。
  ///
  /// [diaryDirectory] 是日记根目录（`<数据目录>/diary`），[dateKey] 是正文
  /// 所属的日期。新格式相对当天目录解析，旧格式相对日记根目录解析；
  /// 碎片私有附件 `<碎片目录>/attachments/<file>` 相对当天目录解析。
  /// 带协议、绝对路径或 `..` 逃逸的链接一律拒绝。
  static String? resolveLocalPath(
    String diaryDirectory,
    String dateKey,
    String href,
  ) {
    final trimmed = href.trim();
    if (trimmed.isEmpty ||
        trimmed.startsWith('/') ||
        trimmed.startsWith(r'\')) {
      return null;
    }

    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.hasScheme || uri.hasAuthority) {
      return null;
    }

    final segments = uri.pathSegments;
    if (segments.isEmpty) {
      return null;
    }

    // 页私有附件：pages/<页 id>/attachments/<file>，相对当天目录。
    if (segments.length == 4 &&
        segments[0] == 'pages' &&
        segments[2] == attachmentsFolder &&
        _fragmentFolderPattern.hasMatch(segments[1])) {
      final root = p.join(
        diaryDirectory,
        dateKey,
        'pages',
        segments[1],
        attachmentsFolder,
      );
      final candidatePath = p.joinAll([diaryDirectory, dateKey, ...segments]);
      return _within(root, candidatePath);
    }

    // 旧碎片私有附件：<碎片目录>/attachments/<file>，相对当天目录。
    if (segments.length == 3 &&
        segments[1] == attachmentsFolder &&
        _fragmentFolderPattern.hasMatch(segments[0])) {
      final root = p.join(
        diaryDirectory,
        dateKey,
        segments[0],
        attachmentsFolder,
      );
      final candidatePath = p.joinAll([diaryDirectory, dateKey, ...segments]);
      return _within(root, candidatePath);
    }

    if (segments.first != attachmentsFolder) {
      return null;
    }

    final String root;
    final String candidatePath;
    if (segments.length == 2) {
      // 新格式：attachments/<file>，相对当天目录。
      root = p.join(diaryDirectory, dateKey, attachmentsFolder);
      candidatePath = p.joinAll([diaryDirectory, dateKey, ...segments]);
    } else if (segments.length == 3 && segments[1] == dateKey) {
      // 旧格式：attachments/<date>/<file>，相对日记根目录。
      root = p.join(diaryDirectory, attachmentsFolder, dateKey);
      candidatePath = p.joinAll([diaryDirectory, ...segments]);
    } else {
      return null;
    }

    return _within(root, candidatePath);
  }

  /// 候选路径必须落在附件根目录里，越界一律拒绝。
  static String? _within(String root, String candidatePath) {
    final normalizedRoot = p.normalize(p.absolute(root));
    final candidate = p.normalize(p.absolute(candidatePath));
    return p.isWithin(normalizedRoot, candidate) ? candidate : null;
  }

  /// 校验 [targetIndex] 处确实位于一个完整的 Markdown 链接目标中。
  static ({int labelStart, int labelEnd, int close})? _referenceAt(
    String text,
    int targetIndex,
    int targetLength,
  ) {
    final targetEnd = targetIndex + targetLength;
    var marker = text.lastIndexOf('](', targetIndex);
    while (marker != -1 &&
        text.substring(marker + 2, targetIndex).trim().isNotEmpty) {
      marker = marker == 0 ? -1 : text.lastIndexOf('](', marker - 1);
    }
    final close = text.indexOf(')', targetEnd);
    if (marker == -1 ||
        close == -1 ||
        !_isReferenceBoundary(text, targetEnd, close)) {
      return null;
    }

    var linkStart = marker;
    while (linkStart > 0) {
      linkStart--;
      if (text[linkStart] == '[' &&
          (linkStart == 0 || text[linkStart - 1] != '\\')) {
        break;
      }
    }
    if (linkStart < 0 || text[linkStart] != '[') {
      return null;
    }

    return (labelStart: linkStart, labelEnd: marker, close: close);
  }

  static bool _isReferenceBoundary(String text, int start, int end) {
    if (start > end) {
      return false;
    }
    final between = text.substring(start, end).trim();
    return between.isEmpty ||
        between.startsWith('"') ||
        between.startsWith("'");
  }

  static String _escapeLabel(String name) {
    return name
        .replaceAll(r'\', r'\\')
        .replaceAll('[', r'\[')
        .replaceAll(']', r'\]');
  }

  static String _unescapeLabel(String label) {
    final buffer = StringBuffer();
    for (var i = 0; i < label.length; i++) {
      final char = label[i];
      if (char == r'\' && i + 1 < label.length) {
        final next = label[i + 1];
        if (next == '[' || next == ']' || next == r'\') {
          buffer.write(next);
          i++;
          continue;
        }
      }
      buffer.write(char);
    }
    return buffer.toString();
  }
}

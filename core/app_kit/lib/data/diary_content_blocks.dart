import 'diary_attachment_markdown.dart';

/// 日记正文中由界面管理的「特殊内容」。
///
/// 当前只剩资料库引用：它仍保存在 Markdown 文件里，兼容备份和旧版本，
/// 但编辑器只呈现 [body]，引用行固定放在编辑区底部只读展示，只能通过
/// 右侧面板增删。
///
/// 旧版本写在正文里的提醒行由 `DiaryFormatMigration` 一次性清理。
class DiaryContentBlocks {
  const DiaryContentBlocks({required this.body, required this.referenceLines});

  static const DiaryContentBlocks empty = DiaryContentBlocks(
    body: '',
    referenceLines: <String>[],
  );

  /// 用户可编辑的正文，不含资料库引用行。
  final String body;

  /// 资料库引用行，保留 Markdown 链接，写回文件时原样保存。
  final List<String> referenceLines;

  bool get hasSpecial => referenceLines.isNotEmpty;

  /// 写回 Markdown 文件时的完整内容：正文在前，引用固定在后。
  String get fullText {
    final parts = <String>[];
    final trimmedBody = body.trimRight();
    if (trimmedBody.trim().isNotEmpty) {
      parts.add(trimmedBody);
    }
    if (referenceLines.isNotEmpty) {
      parts.add(referenceLines.join('\n\n'));
    }
    return parts.isEmpty ? '' : parts.join('\n\n');
  }

  DiaryContentBlocks withBody(String value) {
    return DiaryContentBlocks(body: value, referenceLines: referenceLines);
  }

  /// 在特殊内容末尾追加一批资料库引用。
  DiaryContentBlocks appendLibraryReferences(
    Iterable<({String itemId, String label, bool isImage})> references,
  ) {
    final block = DiaryAttachmentMarkdown.libraryReferenceBlock(references);
    return DiaryContentBlocks(
      body: body,
      referenceLines: [...referenceLines, ..._nonEmptyLines(block)],
    );
  }

  /// 删除某条资料库引用后重新拆分。
  DiaryContentBlocks withoutLibraryReference(String itemId) {
    final target = DiaryAttachmentMarkdown.libraryTarget(itemId);
    return split(
      DiaryAttachmentMarkdown.removeTargetReferences(fullText, target),
    );
  }

  /// 把 Markdown 完整正文拆成可编辑正文和只读特殊内容。
  static DiaryContentBlocks split(String content) {
    final references = <String>[];
    final bodyLines = <String>[];
    var removedSpecial = false;

    for (final line in content.split('\n')) {
      if (DiaryAttachmentMarkdown.parseReferenceLine(line) != null) {
        removedSpecial = true;
        references.add(line.trim());
      } else {
        bodyLines.add(line);
      }
    }

    var body = bodyLines.join('\n').trimRight();
    if (removedSpecial) {
      // 只有确实移除了特殊行才压缩连续空行；纯正文保持用户原样，避免
      // 打开一篇手写 Markdown 就悄悄改掉内部空行结构。
      body = body.replaceFirst(RegExp(r'^\n+'), '');
      body = body.replaceAll(RegExp(r'\n{3,}'), '\n\n');
    }
    return DiaryContentBlocks(body: body, referenceLines: references);
  }

  static List<String> _nonEmptyLines(String value) {
    return [
      for (final line in value.split('\n'))
        if (line.trim().isNotEmpty) line.trimRight(),
    ];
  }
}

import 'package:dobuilder_app_kit/data/diary_attachment_markdown.dart';
import 'package:dobuilder_app_kit/data/diary_content_blocks.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const itemId = 'abc123';

  test('资料库 target 可生成、识别与解析', () {
    final target = DiaryAttachmentMarkdown.libraryTarget(itemId);
    expect(target, 'library://item/abc123');
    expect(DiaryAttachmentMarkdown.isLibraryTarget(target), isTrue);
    expect(DiaryAttachmentMarkdown.parseLibraryItemId(target), itemId);
    expect(DiaryAttachmentMarkdown.isLibraryTarget('library://item/'), isFalse);
    expect(
      DiaryAttachmentMarkdown.isLibraryTarget('library://album/abc123'),
      isFalse,
    );
    expect(
      DiaryAttachmentMarkdown.isLibraryTarget('attachments/abc123.png'),
      isFalse,
    );
  });

  test('资料库引用行会归入底部只读区，并可按条目移除', () {
    final reference = DiaryAttachmentMarkdown.libraryReference(
      itemId,
      label: '照片',
      isImage: true,
    );
    final content = '正文\n\n$reference';

    final blocks = DiaryContentBlocks.split(content);
    expect(blocks.body, '正文');
    expect(blocks.referenceLines, hasLength(1));

    final parsed = DiaryAttachmentMarkdown.parseReferenceLine(
      blocks.referenceLines.single,
    );
    expect(parsed, isNotNull);
    expect(parsed!.label, '照片');
    expect(
      parsed.target,
      reference.substring(reference.indexOf('](') + 2, reference.length - 1),
    );

    final updated = blocks.withoutLibraryReference(itemId);
    expect(updated.referenceLines, isEmpty);
    expect(updated.body, '正文');
  });

  test('未迁移的本地附件行按普通 Markdown 留在正文', () {
    final blocks = DiaryContentBlocks.split('正文\n\n[文件](attachments/abc.pdf)');
    expect(blocks.body, '正文\n\n[文件](attachments/abc.pdf)');
    expect(blocks.referenceLines, isEmpty);
  });
}

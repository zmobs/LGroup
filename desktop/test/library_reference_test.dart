import 'package:lgroup_app_kit/data/diary_attachment_markdown.dart';
import 'package:lgroup_app_kit/data/diary_content_blocks.dart';
import 'package:lgroup_app_kit/services/library/library_reference_index.dart';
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

  test('按日期聚合引用条目：同日去重、跳过无日期引用', () {
    final index = LibraryReferenceIndex(<String, List<DiaryReferenceLocation>>{
      'a': const <DiaryReferenceLocation>[
        DiaryReferenceLocation(
          dateKey: '2026-12-09',
          relativePath: '2026-12-09.md',
          line: 1,
        ),
        DiaryReferenceLocation(
          dateKey: '2026-12-09',
          relativePath: '2026-12-09.md',
          line: 3,
        ),
        DiaryReferenceLocation(dateKey: '', relativePath: 'misc.md', line: 2),
      ],
      'b': const <DiaryReferenceLocation>[
        DiaryReferenceLocation(
          dateKey: '2026-12-09',
          relativePath: '2026-12-09.md',
          line: 5,
        ),
        DiaryReferenceLocation(
          dateKey: '2026-12-11',
          relativePath: '2026-12-11.md',
          line: 1,
        ),
      ],
    });

    expect(index.referencedDates, {'2026-12-09', '2026-12-11'});
    final byDate = index.itemIdsByDate();
    expect(byDate['2026-12-09'], ['a', 'b']);
    expect(byDate['2026-12-11'], ['b']);
    expect(byDate.containsKey(''), isFalse);
  });
}

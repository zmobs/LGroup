import 'package:dobuilder_app_kit/data/diary_content_blocks.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const reminder = '- [ ] 08:30 写周报 <!-- r:abc -->';
  const reference = '![截图](library://item/3f2a9c4b7d6e8f10)';

  test('separates editable body from reference lines', () {
    final blocks = DiaryContentBlocks.split(
      '# 今天\n\n$reminder\n\n$reference\n\n后文',
    );

    expect(blocks.body, '# 今天\n\n$reminder\n\n后文');
    expect(blocks.referenceLines, [reference]);
    expect(blocks.hasSpecial, isTrue);
    expect(blocks.fullText, '# 今天\n\n$reminder\n\n后文\n\n$reference');
  });

  test('keeps inline reference links in the editable body', () {
    final blocks = DiaryContentBlocks.split('正文 $reference 结束');

    expect(blocks.body, '正文 $reference 结束');
    expect(blocks.referenceLines, isEmpty);
  });

  test('appends references after the body', () {
    final blocks = DiaryContentBlocks.split('正文').appendLibraryReferences([
      (itemId: 'abc', label: '报告.pdf', isImage: false),
    ]);

    expect(blocks.body, '正文');
    expect(blocks.referenceLines, ['[报告.pdf](library://item/abc)']);
    expect(blocks.fullText, startsWith('正文\n\n'));
    expect(blocks.fullText, endsWith('library://item/abc)'));
  });

  test('纯正文不会被压缩空行或改写内部结构', () {
    final blocks = DiaryContentBlocks.split('# 标题\n\n\n\n正文  ');

    expect(blocks.body, '# 标题\n\n\n\n正文');
  });

  test('removes a library reference and keeps the rest intact', () {
    final blocks = DiaryContentBlocks.split('正文\n\n$reference')
        .withoutLibraryReference('3f2a9c4b7d6e8f10');

    expect(blocks.body, '正文');
    expect(blocks.referenceLines, isEmpty);
    expect(blocks.fullText, '正文');
  });
}

import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_attachment_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  const dateKey = '2026-10-29';

  test('资料库引用写成 library://item/<id>', () {
    expect(
      DiaryAttachmentMarkdown.libraryReference(
        'item_1',
        label: '截图 (1).png',
        isImage: true,
      ),
      '![截图 (1).png](library://item/item_1)',
    );
    expect(
      DiaryAttachmentMarkdown.libraryReference(
        'item_2',
        label: '报告[最终].pdf',
        isImage: false,
      ),
      r'[报告\[最终\].pdf](library://item/item_2)',
    );
    expect(
      DiaryAttachmentMarkdown.parseLibraryItemId('library://item/item_1'),
      'item_1',
    );
    expect(
      DiaryAttachmentMarkdown.parseLibraryItemId('attachments/a.png'),
      isNull,
    );
  });

  test('inserts a reference block at the cursor with blank lines', () {
    final middle = DiaryAttachmentMarkdown.insertReferenceBlock(
      text: '前文后文',
      start: 2,
      end: 2,
      block: '![图](library://item/abc)',
    );
    expect(middle.text, '前文\n\n![图](library://item/abc)\n\n后文');
    expect(middle.offset, '前文\n\n![图](library://item/abc)'.length);

    final appended = DiaryAttachmentMarkdown.insertReferenceBlock(
      text: '前文',
      start: 2,
      end: 2,
      block: '[文件](library://item/def)',
    );
    expect(appended.text, '前文\n\n[文件](library://item/def)');
    expect(appended.offset, appended.text.length);
  });

  test('只把独立成行的资料库引用当成特殊内容', () {
    const reference = '![截图](library://item/3f2a9c4b7d6e8f10)';
    const localReference = '![截图](attachments/3f2a9c4b7d6e8f10.png)';

    expect(DiaryAttachmentMarkdown.isReferenceLine(reference), isTrue);
    expect(DiaryAttachmentMarkdown.isReferenceLine(localReference), isFalse);
    expect(
      DiaryAttachmentMarkdown.isReferenceLine('正文 $reference 结尾'),
      isFalse,
    );
    expect(DiaryAttachmentMarkdown.parseReferenceLine(reference), (
      label: '截图',
      target: 'library://item/3f2a9c4b7d6e8f10',
    ));
    expect(DiaryAttachmentMarkdown.parseReferenceLine(localReference), isNull);
  });

  test('按目标删除引用只动链接本身', () {
    const text =
        '前文\n\n'
        r'[报告\[最终\].pdf](library://item/abc)'
        '\n\n后文';

    expect(
      DiaryAttachmentMarkdown.removeTargetReferences(
        text,
        'library://item/abc',
      ),
      '前文\n\n后文',
    );
  });

  test('applyTargetRewrites 与 replaceTarget 只改链接目标', () {
    const text =
        '正文里提到 attachments/a.png 不算引用\n\n'
        '![图](attachments/a.png)\n\n'
        '[文件](attachments/b.pdf)';

    expect(
      DiaryAttachmentMarkdown.applyTargetRewrites(text, {
        'attachments/a.png': 'library://item/aaa',
        'attachments/b.pdf': 'library://item/bbb',
      }),
      '正文里提到 attachments/a.png 不算引用\n\n'
      '![图](library://item/aaa)\n\n'
      '[文件](library://item/bbb)',
    );
    expect(
      DiaryAttachmentMarkdown.replaceTarget(
        text,
        'attachments/a.png',
        'library://item/aaa',
      ),
      '正文里提到 attachments/a.png 不算引用\n\n'
      '![图](library://item/aaa)\n\n'
      '[文件](attachments/b.pdf)',
    );
    // 前缀相同的另一个文件不受影响。
    expect(
      DiaryAttachmentMarkdown.replaceTarget(
        '[备份](attachments/a.png.bak)',
        'attachments/a.png',
        'library://item/aaa',
      ),
      '[备份](attachments/a.png.bak)',
    );
  });

  test('碎片目录前缀在两个基准之间来回改写', () {
    const text = '正文\n\n![图](attachments/abc.png)\n\n结束';

    expect(
      DiaryAttachmentMarkdown.addFolderPrefix(text, 'seg_x'),
      '正文\n\n![图](seg_x/attachments/abc.png)\n\n结束',
    );
    expect(
      DiaryAttachmentMarkdown.removeFolderPrefix(
        DiaryAttachmentMarkdown.addFolderPrefix(text, 'seg_x'),
        'seg_x',
      ),
      text,
    );
    // 只改链接目标，链接文字不动。
    expect(
      DiaryAttachmentMarkdown.addFolderPrefix('见 attachments/abc.png', 'seg_x'),
      '见 attachments/abc.png',
    );
  });

  test('未迁移的本地链接仍能解析成只读路径', () {
    final diary = p.join(Directory.systemTemp.path, 'diary');

    // 新格式：相对当天的日期目录。
    expect(
      DiaryAttachmentMarkdown.resolveLocalPath(
        diary,
        dateKey,
        'attachments/%E6%88%AA%E5%9B%BE%20%281%29.png',
      ),
      p.normalize(
        p.absolute(p.join(diary, dateKey, 'attachments', '截图 (1).png')),
      ),
    );
    // 旧格式：相对日记根目录。
    expect(
      DiaryAttachmentMarkdown.resolveLocalPath(
        diary,
        dateKey,
        'attachments/2026-10-29/pic.png',
      ),
      p.normalize(
        p.absolute(p.join(diary, 'attachments', '2026-10-29', 'pic.png')),
      ),
    );
    // 碎片私有附件：相对当天目录的碎片目录。
    expect(
      DiaryAttachmentMarkdown.resolveLocalPath(
        diary,
        dateKey,
        'seg_x/attachments/pic.png',
      ),
      p.normalize(
        p.absolute(p.join(diary, dateKey, 'seg_x', 'attachments', 'pic.png')),
      ),
    );
    // 页私有附件：相对当天目录的 pages/<页 id>/attachments。
    expect(
      DiaryAttachmentMarkdown.resolveLocalPath(
        diary,
        dateKey,
        'pages/pg_x/attachments/pic.png',
      ),
      p.normalize(
        p.absolute(
          p.join(diary, dateKey, 'pages', 'pg_x', 'attachments', 'pic.png'),
        ),
      ),
    );
    // 越界、别的日期、外链一律不解析。
    expect(
      DiaryAttachmentMarkdown.resolveLocalPath(
        diary,
        dateKey,
        'attachments/../secret.txt',
      ),
      isNull,
    );
    expect(
      DiaryAttachmentMarkdown.resolveLocalPath(
        diary,
        dateKey,
        'attachments/2026-10-28/pic.png',
      ),
      isNull,
    );
    expect(
      DiaryAttachmentMarkdown.resolveLocalPath(
        diary,
        dateKey,
        'https://example.com/a.png',
      ),
      isNull,
    );
  });
}

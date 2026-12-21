import 'package:dobuilder_app_kit/data/diary_segment_markdown.dart';
import 'package:dobuilder_app_kit/data/diary_segment_tags.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('合并文件与数据库的标签名，忽略大小写去重', () {
    expect(DiarySegmentTags.mergeNames(['利率', '宏观'], ['宏观', ' 利率 ', '新增']), [
      '利率',
      '宏观',
      '新增',
    ]);
    expect(DiarySegmentTags.mergeNames(const [], ['  ', 'a']), ['a']);
  });
  test('标签改名会改掉 Segment 文件头部的名字', () {
    const content =
        '<!-- segment:start id="seg_a" tags="利率,宏观" -->\n'
        '<!-- segment:end -->';

    final result = DiarySegmentTags.renameTag(content, '利率', '利率水平');
    expect(result.changed, isTrue);

    final block = DiarySegmentMarkdown.splitBlocks(result.content)
        .whereType<DiarySegmentBlock>()
        .single;
    expect(block.tags, ['利率水平', '宏观']);
  });

  test('标签改名忽略大小写，改到已有标签时合并不重复', () {
    const content =
        '<!-- segment:start id="seg_a" tags="Focus,其他" -->\n'
        '<!-- segment:end -->';

    final block = DiarySegmentMarkdown.splitBlocks(
      DiarySegmentTags.renameTag(content, 'focus', '其他').content,
    ).whereType<DiarySegmentBlock>().single;
    expect(block.tags, ['其他']);
  });

  test('标签删除会从文件头部去掉同名标签', () {
    const content =
        '<!-- segment:start id="seg_a" tags="利率,宏观" -->\n'
        '<!-- segment:end -->';

    final result = DiarySegmentTags.removeTag(content, '宏观');
    expect(result.changed, isTrue);
    final block = DiarySegmentMarkdown.splitBlocks(result.content)
        .whereType<DiarySegmentBlock>()
        .single;
    expect(block.tags, ['利率']);

    // 删掉最后一个标签后，属性整体消失。
    final cleared = DiarySegmentTags.removeTag(result.content, '利率');
    expect(cleared.content, isNot(contains('tags=')));
  });

  test('名字不匹配或没有 Segment 时原样返回', () {
    const content =
        '<!-- segment:start id="seg_a" tags="利率" -->\n<!-- segment:end -->';

    expect(DiarySegmentTags.renameTag(content, '宏观', 'x').changed, isFalse);
    expect(DiarySegmentTags.removeTag(content, '宏观').changed, isFalse);
    expect(DiarySegmentTags.renameTag('纯文本', 'a', 'b').changed, isFalse);
    expect(DiarySegmentTags.renameTag(content, '  ', 'x').changed, isFalse);
  });
  test('把数据库里的标签补进 Segment 块', () {
    const content =
        '<!-- segment:start id="seg_a" title="国债利率" -->\n'
        '正文\n'
        '<!-- segment:end -->';

    final merged = DiarySegmentTags.mergeIntoContent(content, {
      'seg_a': ['利率', '宏观'],
    });

    expect(merged.changed, isTrue);
    expect(merged.content, contains('tags="利率,宏观"'));
    expect(merged.content, contains('正文'));
  });

  test('不覆盖文件里已有的标签，只补缺的', () {
    const content =
        '<!-- segment:start id="seg_a" title="国债利率" tags="利率" -->\n'
        '<!-- segment:end -->';

    final merged = DiarySegmentTags.mergeIntoContent(content, {
      'seg_a': ['利率', '宏观'],
    });

    expect(merged.changed, isTrue);
    final block = DiarySegmentMarkdown.splitBlocks(merged.content)
        .whereType<DiarySegmentBlock>()
        .single;
    expect(block.tags, ['利率', '宏观']);
  });

  test('两边一致时不产生改动，调用方不必写盘', () {
    const content =
        '<!-- segment:start id="seg_a" tags="利率" -->\n'
        '<!-- segment:end -->';

    final merged = DiarySegmentTags.mergeIntoContent(content, {
      'seg_a': ['利率'],
    });

    expect(merged.changed, isFalse);
    expect(merged.content, same(content));
  });

  test('没有对应 Segment 或没有标签时原样返回', () {
    const content = '<!-- segment:start id="seg_a" -->\n<!-- segment:end -->';

    expect(
      DiarySegmentTags.mergeIntoContent(content, {
        'seg_x': ['利率'],
      }).changed,
      isFalse,
    );
    expect(
      DiarySegmentTags.mergeIntoContent(content, const {}).changed,
      isFalse,
    );
    expect(
      DiarySegmentTags.mergeIntoContent('纯文本', {
        'seg_a': ['利率'],
      }).changed,
      isFalse,
    );
  });
}

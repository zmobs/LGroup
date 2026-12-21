import 'package:dobuilder_app_kit/data/diary_segment_markdown.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('global="1" 经 joinBlocks/splitBlocks 往返保留（旧数据垫片）', () {
    final segment = DiarySegmentMarkdown.newSegment(
      title: '全局记录',
      global: true,
      tags: const ['投资'],
    );
    expect(segment.global, isTrue);
    expect(segment.isGlobal, isTrue);

    final text = DiarySegmentMarkdown.joinBlocks([segment]);
    expect(text, contains('global="1"'));

    final blocks = DiarySegmentMarkdown.splitBlocks(text);
    expect(blocks, hasLength(1));
    final parsed = blocks.single as DiarySegmentBlock;
    expect(parsed.id, segment.id);
    expect(parsed.title, '全局记录');
    expect(parsed.global, isTrue);
    expect(parsed.isGlobal, isTrue);
    expect(parsed.tags, ['投资']);
    expect(DiarySegmentMarkdown.joinBlocks(blocks), text);
  });

  test('本地 Segment 不写 global 属性，解析后仍为 false', () {
    final local = DiarySegmentMarkdown.newSegment(title: '当天私事');
    expect(local.global, isFalse);

    final text = DiarySegmentMarkdown.joinBlocks([local]);
    expect(text, isNot(contains('global')));

    final parsed =
        DiarySegmentMarkdown.splitBlocks(text).single as DiarySegmentBlock;
    expect(parsed.global, isFalse);
    expect(parsed.isGlobal, isFalse);
  });

  test('兼容 global="true" 与 global="1" 两种写法', () {
    for (final value in ['1', 'true']) {
      final text =
          '<!-- segment:start id="seg_1" title="全局" global="$value" -->\n'
          '正文\n'
          '<!-- segment:end -->';
      final parsed =
          DiarySegmentMarkdown.splitBlocks(text).single as DiarySegmentBlock;
      expect(parsed.global, isTrue, reason: 'global="$value" 应识别为全局');
      expect(parsed.topic, isEmpty);
    }
  });
}

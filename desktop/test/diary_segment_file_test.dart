import 'package:dobuilder_app_kit/data/diary_segment_file.dart';
import 'package:dobuilder_app_kit/data/diary_segment_markdown.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('文件名由 id 推出，非法字符替换成下划线', () {
    expect(DiarySegmentFile.fileNameFor('seg_1a2b3c4d'), 'seg_1a2b3c4d.md');
    expect(DiarySegmentFile.fileNameFor('seg:1/2'), 'seg_1_2.md');
    expect(DiarySegmentFile.fileNameFor('   '), 'segment.md');
  });

  test('引用行带标题，能被解析回来', () {
    final line = DiarySegmentFile.referenceLine('国债利率', 'seg_1a2b.md');
    expect(line, '- [国债利率](seg_1a2b.md)');
    expect(DiarySegmentFile.referenceTarget(line), 'seg_1a2b.md');
    expect(DiarySegmentFile.referenceTitle(line), '国债利率');
  });

  test('空标题回退成「未命名碎片」', () {
    final line = DiarySegmentFile.referenceLine('   ', 'seg_x.md');
    expect(line, '- [未命名碎片](seg_x.md)');
    expect(DiarySegmentFile.referenceTitle(line), '未命名碎片');
  });

  test('标题里的方括号被转义，不会截断链接', () {
    final line = DiarySegmentFile.referenceLine('报告[最终]', 'seg_x.md');
    expect(line, r'- [报告\[最终\]](seg_x.md)');
    expect(DiarySegmentFile.referenceTarget(line), 'seg_x.md');
    expect(DiarySegmentFile.referenceTitle(line), '报告[最终]');
  });

  test('普通链接行不会被误判成 Segment 引用', () {
    expect(DiarySegmentFile.referenceTarget('- [文档](notes.md)'), 'notes.md');
    expect(
      DiarySegmentFile.referenceTarget('- [外链](https://a.com/x.md)'),
      isNull,
    );
    expect(DiarySegmentFile.referenceTarget('正文里提到 seg_1.md'), isNull);
    expect(DiarySegmentFile.referenceTarget('| 表格 | seg_1.md |'), isNull);
  });

  test('目录形态的引用行能被解析回来', () {
    final line = DiarySegmentFile.referenceLine('国债利率', 'seg_1a2b/content.md');
    expect(line, '- [国债利率](seg_1a2b/content.md)');
    expect(DiarySegmentFile.referenceTarget(line), 'seg_1a2b/content.md');
    expect(DiarySegmentFile.referenceTitle(line), '国债利率');
  });

  test('只有 <目录>/content.md 才算目录形态的碎片引用', () {
    expect(
      DiarySegmentFile.referenceTarget('- [文档](seg_x/content.md)'),
      'seg_x/content.md',
    );
    expect(DiarySegmentFile.referenceTarget('- [文档](docs/notes.md)'), isNull);
    expect(DiarySegmentFile.referenceTarget('- [文档](seg_x/other.md)'), isNull);
    expect(DiarySegmentFile.referenceTarget('- [文档](a/b/c.md)'), isNull);
    expect(DiarySegmentFile.referenceTarget('- [文档](../notes.md)'), isNull);
    expect(DiarySegmentFile.referenceTarget('- [文档](/notes.md)'), isNull);
    expect(
      DiarySegmentFile.referenceTarget('- [文档](C:/notes/content.md)'),
      isNull,
    );
  });

  test('目录名与正文路径由 id 推出', () {
    expect(DiarySegmentFile.directoryNameFor('seg_1a2b3c4d'), 'seg_1a2b3c4d');
    expect(
      DiarySegmentFile.contentPathFor('seg_1a2b3c4d'),
      'seg_1a2b3c4d/content.md',
    );
    expect(DiarySegmentFile.contentPathFor('seg:1/2'), 'seg_1_2/content.md');
    expect(DiarySegmentFile.contentPathFor('   '), 'segment/content.md');
  });

  test('Segment 文件序列化后能解析回同样的内容', () {
    final original = DiarySegmentBlock(
      id: 'seg_1a2b3c4d',
      title: '国债利率',
      status: DiarySegmentStatus.doing,
      body: '正文\n第二行',
      logs: [
        DiarySegmentLog(
          id: 'log_1',
          time: '2026-11-12T09:10:00.000',
          text: '降了 3bp',
        ),
      ],
    );

    final text = DiarySegmentFile.serialize(original);
    final parsed = DiarySegmentFile.parse(text);

    expect(parsed, isNotNull);
    expect(parsed!.id, 'seg_1a2b3c4d');
    expect(parsed.title, '国债利率');
    expect(parsed.status, DiarySegmentStatus.doing);
    expect(parsed.body, '正文\n第二行');
    expect(parsed.logs.single.text, '降了 3bp');
    // 文件内容就是一段内联标记块，不需要第二套格式。
    expect(text, startsWith('<!-- segment:start '));
    expect(text, endsWith('<!-- segment:end -->'));
  });

  test('不是 Segment 文件时解析返回 null', () {
    expect(DiarySegmentFile.parse('# 普通 Markdown'), isNull);
  });
}

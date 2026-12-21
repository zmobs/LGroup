import 'package:dobuilder_app_kit/data/diary_segment_markdown.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('标题取正文首行', () {
    test('跳过空行，过长截断并补省略号', () {
      expect(DiarySegmentMarkdown.titleFromBody('\n\n  下午拿铁\n又一杯'), '下午拿铁');
      final long = 'a' * 60;
      expect(
        DiarySegmentMarkdown.titleFromBody(long),
        '${long.substring(0, DiarySegmentMarkdown.titleLimit)}…',
      );
    });

    test('正文为空时退回兜底值', () {
      expect(DiarySegmentMarkdown.titleFromBody('  \n '), '');
      expect(DiarySegmentMarkdown.titleFromBody('', '兜底'), '兜底');
    });
  });

  group('DiarySegmentMarkdown 往返', () {
    test('正文与多条进展各自保留，不互相串块', () {
      final original = DiarySegmentBlock(
        id: 'seg1',
        title: '周报',
        status: DiarySegmentStatus.doing,
        body: '这是正文\n第二行',
        logs: [
          DiarySegmentLog(
            id: 'log1',
            time: '2026-11-10T09:00:00.000',
            text: '进展一',
          ),
          DiarySegmentLog(
            id: 'log2',
            time: '2026-11-10T10:00:00.000',
            text: '进展二\n补充',
          ),
        ],
      );
      final serialized = DiarySegmentMarkdown.joinBlocks([original]);
      final parsed = DiarySegmentMarkdown.splitBlocks(serialized);
      final segment = parsed.whereType<DiarySegmentBlock>().single;
      expect(segment.body, '这是正文\n第二行');
      expect(segment.status, DiarySegmentStatus.doing);
      expect(segment.logs.length, 2);
      expect(segment.logs[0].text, '进展一');
      expect(segment.logs[1].text, '进展二\n补充');
      expect(DiarySegmentMarkdown.joinBlocks(parsed), serialized);
    });

    test('进展不带独立状态：旧数据里的 log status 不再读回', () {
      const legacy =
          '<!-- segment:start id="s1" title="标题" -->\n'
          '<!-- segment:log id="l1" time="2026-11-10T09:00:00.000" '
          'status="done" -->\n'
          '进展一\n'
          '<!-- segment:end -->';
      final segment = DiarySegmentMarkdown.splitBlocks(legacy)
          .whereType<DiarySegmentBlock>()
          .single;
      expect(segment.logs.single.text, '进展一');
      expect(
        DiarySegmentMarkdown.joinBlocks([segment]),
        isNot(
          contains(
            'segment:log id="l1" time="2026-11-10T09:00:00.000" '
            'status="done"',
          ),
        ),
      );
    });

    test('只有进展没有正文时正文保持为空', () {
      final original = DiarySegmentBlock(
        id: 'seg1',
        title: '周报',
        logs: [DiarySegmentLog(id: 'log1', time: '', text: '进展一')],
      );
      final serialized = DiarySegmentMarkdown.joinBlocks([original]);
      final segment = DiarySegmentMarkdown.splitBlocks(serialized)
          .whereType<DiarySegmentBlock>()
          .single;
      expect(segment.body, '');
      expect(segment.logs.single.text, '进展一');
    });

    test('只有正文没有进展时正文完整保留', () {
      final original = DiarySegmentBlock(id: 'seg1', title: '周报', body: '只有正文');
      final serialized = DiarySegmentMarkdown.joinBlocks([original]);
      final segment = DiarySegmentMarkdown.splitBlocks(serialized)
          .whereType<DiarySegmentBlock>()
          .single;
      expect(segment.body, '只有正文');
      expect(segment.logs, isEmpty);
    });

    test('旧 task 标记不再解析成 Segment，按普通文本保留', () {
      const legacy =
          '<!-- task:start id="t1" title="旧任务" status="doing" -->\n'
          '旧正文\n'
          '<!-- task:end -->';
      final blocks = DiarySegmentMarkdown.splitBlocks(legacy);
      expect(blocks.whereType<DiarySegmentBlock>(), isEmpty);
      expect(blocks.single, isA<DiaryTextBlock>());
      expect((blocks.single as DiaryTextBlock).text, legacy);
    });

    test('历史状态别名不再识别，未知值视为无状态', () {
      const raw =
          '<!-- segment:start id="s1" status="in_progress" -->\n正文\n'
          '<!-- segment:end -->';
      final segment = DiarySegmentMarkdown.splitBlocks(raw)
          .whereType<DiarySegmentBlock>()
          .single;
      expect(segment.status, DiarySegmentStatus.none);
    });

    test('正文中的标记行转义后不会被当成结构', () {
      final original = DiarySegmentBlock(
        id: 'seg1',
        title: '周报',
        body: '<!-- segment:end -->\n普通行',
      );
      final serialized = DiarySegmentMarkdown.joinBlocks([original]);
      final parsed = DiarySegmentMarkdown.splitBlocks(serialized);
      final segment = parsed.whereType<DiarySegmentBlock>().single;
      expect(segment.body, '<!-- segment:end -->\n普通行');
      expect(DiarySegmentMarkdown.joinBlocks(parsed), serialized);
    });
  });

  group('Segment 状态', () {
    test('默认无状态，且序列化不写 status 属性', () {
      final segment = DiarySegmentMarkdown.newSegment(title: '随手记', body: '正文');
      expect(segment.status, DiarySegmentStatus.none);
      expect(segment.hasStatus, isFalse);
      final serialized = DiarySegmentMarkdown.joinBlocks([segment]);
      expect(serialized, isNot(contains('status=')));
      final parsed = DiarySegmentMarkdown.splitBlocks(serialized)
          .whereType<DiarySegmentBlock>()
          .single;
      expect(parsed.status, DiarySegmentStatus.none);
      expect(parsed.hasStatus, isFalse);
    });

    test('没有 status 属性的旧 segment 解析为无状态', () {
      const raw =
          '<!-- segment:start id="s1" title="旧片段" -->\n正文\n'
          '<!-- segment:end -->';
      final segment = DiarySegmentMarkdown.splitBlocks(raw)
          .whereType<DiarySegmentBlock>()
          .single;
      expect(segment.status, DiarySegmentStatus.none);
    });

    test('显式设为未完成后往返保留', () {
      final segment = DiarySegmentMarkdown.newSegment(title: '修 Wi-Fi')
        ..status = DiarySegmentStatus.todo;
      final serialized = DiarySegmentMarkdown.joinBlocks([segment]);
      expect(serialized, contains('status="todo"'));
      final parsed = DiarySegmentMarkdown.splitBlocks(serialized)
          .whereType<DiarySegmentBlock>()
          .single;
      expect(parsed.status, DiarySegmentStatus.todo);
      expect(parsed.hasStatus, isTrue);
    });

    test('清除状态后不再写 status 属性', () {
      final segment = DiarySegmentMarkdown.newSegment(title: '修 Wi-Fi')
        ..status = DiarySegmentStatus.done;
      expect(
        DiarySegmentMarkdown.joinBlocks([segment]),
        contains('status="done"'),
      );
      segment.status = DiarySegmentStatus.none;
      expect(
        DiarySegmentMarkdown.joinBlocks([segment]),
        isNot(contains('status=')),
      );
    });

    test('状态文案：未完成 / 进行中 / 已完成 / 无状态', () {
      expect(DiarySegmentStatus.label(DiarySegmentStatus.todo), '未完成');
      expect(DiarySegmentStatus.label(DiarySegmentStatus.doing), '进行中');
      expect(DiarySegmentStatus.label(DiarySegmentStatus.done), '已完成');
      expect(DiarySegmentStatus.label(DiarySegmentStatus.none), '无状态');
    });
  });

  group('Segment 分类属性', () {
    test('topic / tags / created 往返保留', () {
      final segment = DiarySegmentBlock(
        id: 'seg_1',
        title: '国债利率',
        topic: '投资',
        tags: ['利率', '宏观'],
        created: '2026-11-11T21:04:00.000',
        body: '正文',
      );
      final serialized = DiarySegmentMarkdown.joinBlocks([segment]);
      expect(serialized, contains('topic="投资"'));
      expect(serialized, contains('tags="利率,宏观"'));
      expect(serialized, contains('created="2026-11-11T21:04:00.000"'));

      final parsed = DiarySegmentMarkdown.splitBlocks(serialized)
          .whereType<DiarySegmentBlock>()
          .single;
      expect(parsed.topic, '投资');
      expect(parsed.tags, ['利率', '宏观']);
      expect(parsed.created, '2026-11-11T21:04:00.000');
      expect(DiarySegmentMarkdown.joinBlocks([parsed]), serialized);
    });

    test('没有分类信息时不写这些属性', () {
      final segment = DiarySegmentBlock(id: 'seg_1', title: '随手记');
      final serialized = DiarySegmentMarkdown.joinBlocks([segment]);
      expect(serialized, isNot(contains('topic=')));
      expect(serialized, isNot(contains('tags=')));
      expect(serialized, isNot(contains('created=')));
    });

    test('tags 解析去空白、丢掉空项', () {
      const raw =
          '<!-- segment:start id="s" tags=" 利率 , ,宏观 " -->\n'
          '<!-- segment:end -->';
      final segment = DiarySegmentMarkdown.splitBlocks(raw)
          .whereType<DiarySegmentBlock>()
          .single;
      expect(segment.tags, ['利率', '宏观']);
    });

    test('newSegment 默认写入创建时间，可覆盖', () {
      final created = DateTime(2026, 11, 11, 21, 4);
      final segment = DiarySegmentMarkdown.newSegment(
        title: '随手记',
        created: created,
      );
      expect(segment.created, created.toIso8601String());
      expect(segment.topic, '');
      expect(segment.tags, isEmpty);
      expect(segment.hasTopic, isFalse);
    });
  });

  group('Segment 主题变量（vars / deltas）', () {
    test('旧数据的 vars 原样写回，deltas 正常往返', () {
      final topic = DiarySegmentMarkdown.newSegment(
        title: '咖啡记录',
        global: true,
        variables: '杯数:杯:0,花费:元:2',
      );
      final progress = DiarySegmentMarkdown.newSegment(
        title: '下午拿铁',
        topic: '咖啡记录',
        deltas: '杯数:2,花费:-35.5',
      );
      final serialized = DiarySegmentMarkdown.joinBlocks([topic, progress]);
      expect(serialized, contains('vars="杯数:杯:0,花费:元:2"'));
      expect(serialized, contains('deltas="杯数:2,花费:-35.5"'));

      final parsed = DiarySegmentMarkdown.splitBlocks(serialized)
          .whereType<DiarySegmentBlock>()
          .toList();
      expect(parsed, hasLength(2));
      expect(parsed[0].variables, '杯数:杯:0,花费:元:2');
      expect(parsed[0].hasVariables, isTrue);
      expect(parsed[1].deltas, '杯数:2,花费:-35.5');
      expect(parsed[1].hasDeltas, isTrue);
      expect(DiarySegmentMarkdown.joinBlocks(parsed), serialized);
    });

    test('没有变量时头部不写 vars / deltas', () {
      final segment = DiarySegmentBlock(id: 'seg_1', title: '随手记');
      final serialized = DiarySegmentMarkdown.joinBlocks([segment]);
      expect(serialized, isNot(contains('vars=')));
      expect(serialized, isNot(contains('deltas=')));
    });

    test('增量含负数与小数时属性转义往返不丢', () {
      final segment = DiarySegmentBlock(
        id: 'seg_1',
        title: '支出',
        topic: '记账',
        deltas: '余额:-0.01',
      );
      final parsed = DiarySegmentMarkdown.splitBlocks(
        DiarySegmentMarkdown.joinBlocks([segment]),
      ).whereType<DiarySegmentBlock>().single;
      expect(parsed.deltas, '余额:-0.01');
    });
  });
  group('JSON 块 jsonc 围栏', () {
    test('代码含注释与尾逗号时往返一致', () {
      final original = DiaryJsonBlock('{\n  // 注释\n  "a": 1,\n}');
      final serialized = DiarySegmentMarkdown.joinBlocks([original]);
      expect(serialized, '```jsonc\n{\n  // 注释\n  "a": 1,\n}\n```');
      final parsed = DiarySegmentMarkdown.splitBlocks(serialized);
      final block = parsed.whereType<DiaryJsonBlock>().single;
      expect(block.code, original.code);
      expect(DiarySegmentMarkdown.joinBlocks(parsed), serialized);
    });

    test('与文本块、segment 混排往返', () {
      final blocks = <DiaryBlock>[
        DiaryTextBlock('前记'),
        DiaryJsonBlock('{"a": 1}'),
        DiarySegmentBlock(id: 'seg1', title: '任务'),
        DiaryTextBlock('后记'),
      ];
      final serialized = DiarySegmentMarkdown.joinBlocks(blocks);
      final parsed = DiarySegmentMarkdown.splitBlocks(serialized);
      expect(parsed.length, 4);
      expect((parsed[1] as DiaryJsonBlock).code, '{"a": 1}');
      expect(parsed[2], isA<DiarySegmentBlock>());
      expect(DiarySegmentMarkdown.joinBlocks(parsed), serialized);
    });

    test('代码中的纯反引号行用更长围栏保护', () {
      final original = DiaryJsonBlock('{"md": "x"}\n```\n{"y": 2}');
      final serialized = DiarySegmentMarkdown.joinBlocks([original]);
      expect(serialized.startsWith('````jsonc\n'), isTrue);
      final parsed = DiarySegmentMarkdown.splitBlocks(serialized);
      expect((parsed.single as DiaryJsonBlock).code, original.code);
      expect(DiarySegmentMarkdown.joinBlocks(parsed), serialized);
    });

    test('未闭合围栏消费到文件末尾', () {
      const text = '前文\n```jsonc\n{"a": 1}';
      final parsed = DiarySegmentMarkdown.splitBlocks(text);
      expect(parsed.length, 2);
      expect((parsed[1] as DiaryJsonBlock).code, '{"a": 1}');
    });

    test('空代码块往返稳定', () {
      final serialized = DiarySegmentMarkdown.joinBlocks([DiaryJsonBlock('')]);
      final parsed = DiarySegmentMarkdown.splitBlocks(serialized);
      expect((parsed.single as DiaryJsonBlock).code, '');
      expect(DiarySegmentMarkdown.joinBlocks(parsed), serialized);
    });

    test('普通 json 围栏仍是文本块', () {
      const text = '```json\n{"a": 1}\n```';
      final parsed = DiarySegmentMarkdown.splitBlocks(text);
      expect(parsed.single, isA<DiaryTextBlock>());
      expect(DiarySegmentMarkdown.joinBlocks(parsed), text);
    });

    test('segment 正文里的围栏行不被当成 JSON 块', () {
      final original = DiarySegmentBlock(
        id: 'seg1',
        title: '周报',
        body: '```jsonc\n{"a": 1}\n```',
      );
      final serialized = DiarySegmentMarkdown.joinBlocks([original]);
      final parsed = DiarySegmentMarkdown.splitBlocks(serialized);
      expect(parsed.whereType<DiaryJsonBlock>(), isEmpty);
      expect(parsed.whereType<DiarySegmentBlock>().single.body, original.body);
    });

    test('plainText 包含 JSON 内容用于字数统计', () {
      const text = '前文\n```jsonc\n{"a": 1}\n```';
      expect(DiarySegmentMarkdown.plainText(text), contains('{"a": 1}'));
    });
  });

  group('取消 Segment 还原正文', () {
    test('segmentToPlainText 汇总标题、正文与进展，保留行首缩进', () {
      final segment = DiarySegmentBlock(
        id: 'seg1',
        title: '周报',
        body: '正文第一行\n  缩进第二行',
        logs: [
          DiarySegmentLog(id: 'l1', time: '', text: '进展一'),
          DiarySegmentLog(id: 'l2', time: '', text: '  '),
        ],
      );
      expect(
        DiarySegmentMarkdown.segmentToPlainText(segment),
        '周报\n正文第一行\n  缩进第二行\n进展一',
      );
    });

    test('只有正文时标题不占位', () {
      final segment = DiarySegmentMarkdown.newSegment(body: '选中的正文');
      expect(DiarySegmentMarkdown.segmentToPlainText(segment), '选中的正文');
    });

    test('unwrapSegment 把文字放回原位置，其余块原样保留', () {
      const text =
          '前文\n'
          '<!-- segment:start id="seg1" title="标题" status="doing" -->\n'
          '原文\n'
          '<!-- segment:log id="l1" time="2026-11-10T09:00:00.000" -->\n'
          '进展一\n'
          '<!-- segment:end -->\n'
          '后文';
      final target = DiarySegmentMarkdown.splitBlocks(text)
          .whereType<DiarySegmentBlock>()
          .single;

      final restored = DiarySegmentMarkdown.unwrapSegment(text, target);
      expect(restored, isNotNull);
      expect(restored, isNot(contains('segment:start')));
      expect(restored, isNot(contains('segment:log')));
      expect(restored, isNot(contains('status="doing"')));
      expect(restored, contains('标题'));
      expect(restored, contains('原文'));
      expect(restored, contains('进展一'));
      final blocks = DiarySegmentMarkdown.splitBlocks(restored!);
      expect(blocks.whereType<DiarySegmentBlock>(), isEmpty);
      // 相邻文本块序列化后自然合并：还原的文字和上下文连成一段正文。
      expect(blocks, hasLength(1));
      expect((blocks.single as DiaryTextBlock).text, '前文\n标题\n原文\n进展一\n后文');
    });

    test('取消时用传入块的当前内容，弹窗里改过的正文不丢', () {
      const text =
          '<!-- segment:start id="seg1" title="标题" -->\n'
          '旧正文\n'
          '<!-- segment:end -->';
      final target = DiarySegmentBlock(id: 'seg1', title: '标题', body: '新正文');
      final restored = DiarySegmentMarkdown.unwrapSegment(text, target);
      expect(restored, isNot(contains('旧正文')));
      expect(restored, '标题\n新正文');
    });

    test('空 Segment 取消后只剩相邻正文，不生成空文本块', () {
      const text =
          '前文\n'
          '<!-- segment:start id="seg1" -->\n'
          '<!-- segment:end -->\n'
          '后文';
      final restored = DiarySegmentMarkdown.unwrapSegment(
        text,
        DiarySegmentBlock(id: 'seg1'),
      );
      expect(restored, '前文\n后文');
    });

    test('只取消目标 Segment，其他 Segment 不受影响', () {
      const text =
          '<!-- segment:start id="seg1" title="一" -->\n'
          '甲\n'
          '<!-- segment:end -->\n'
          '<!-- segment:start id="seg2" title="二" -->\n'
          '乙\n'
          '<!-- segment:end -->';
      final restored = DiarySegmentMarkdown.unwrapSegment(
        text,
        DiarySegmentBlock(id: 'seg1', title: '一', body: '甲'),
      );
      final blocks = DiarySegmentMarkdown.splitBlocks(restored!);
      expect(blocks.whereType<DiarySegmentBlock>().single.id, 'seg2');
      expect(restored, contains('一\n甲'));
      expect(restored, contains('乙'));
    });

    test('目标块已不存在时返回 null', () {
      const text = '普通正文';
      expect(
        DiarySegmentMarkdown.unwrapSegment(
          text,
          DiarySegmentBlock(id: '已删除', title: '标题', body: '正文'),
        ),
        isNull,
      );
    });
  });
}

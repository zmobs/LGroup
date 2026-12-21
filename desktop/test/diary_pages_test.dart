import 'package:dobuilder_app_kit/data/diary_pages.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('无页标记的老文件', () {
    test('拆成唯一隐式页，序列化后字节不变', () {
      const raw = '# 12月15日\n第一行\n\n第二行\n';
      final pages = DiaryPages.split(raw);
      expect(pages, hasLength(1));
      expect(pages.single.id, isEmpty);
      expect(pages.single.title, isEmpty);
      expect(pages.single.body, raw);
      expect(DiaryPages.join(pages), raw);
    });

    test('空串也保持为空', () {
      final pages = DiaryPages.split('');
      expect(pages.single.body, isEmpty);
      expect(DiaryPages.join(pages), isEmpty);
    });

    test('孤立 end 标记不产生页', () {
      const raw = '正文\n<!-- page:end -->\n尾行';
      final pages = DiaryPages.split(raw);
      expect(pages, hasLength(1));
      expect(pages.single.body, raw);
      expect(DiaryPages.join(pages), raw);
    });
  });

  group('页标记往返', () {
    test('两页的 id、标题和正文各自保留', () {
      const raw =
          '<!-- page:start id="pg_a1" title="上午" -->\n'
          '上午正文\n'
          '<!-- page:end -->\n'
          '<!-- page:start id="pg_b2" title="下午" -->\n'
          '下午正文\n'
          '<!-- page:end -->';
      final pages = DiaryPages.split(raw);
      expect(pages, hasLength(2));
      expect(pages[0].id, 'pg_a1');
      expect(pages[0].title, '上午');
      expect(pages[0].body, '上午正文');
      expect(pages[1].id, 'pg_b2');
      expect(pages[1].title, '下午');
      expect(pages[1].body, '下午正文');
      expect(DiaryPages.join(pages), raw);
    });

    test('空页不写空行，仍可往返', () {
      const raw = '<!-- page:start id="pg_empty" -->\n<!-- page:end -->';
      final pages = DiaryPages.split(raw);
      expect(pages.single.body, isEmpty);
      expect(DiaryPages.join(pages), raw);
    });

    test('单页但有标题时也写出标记', () {
      const raw =
          '<!-- page:start id="pg_one" title="周记" -->\n正文\n<!-- page:end -->';
      final pages = DiaryPages.split(raw);
      expect(pages, hasLength(1));
      expect(pages.single.title, '周记');
      expect(DiaryPages.join(pages), raw);
    });

    test('未闭合的 start 消费到文件末尾，序列化时补 end', () {
      const raw = '<!-- page:start id="pg_open" title="续" -->\n正文\n尾行';
      final pages = DiaryPages.split(raw);
      expect(pages, hasLength(1));
      expect(pages.single.body, '正文\n尾行');
      expect(DiaryPages.join(pages), '$raw\n<!-- page:end -->');
    });

    test('标题里的引号与换行按属性转义', () {
      const raw =
          '<!-- page:start id="pg_q" title="A \\"B\\"\\nC" -->\n正文\n'
          '<!-- page:end -->';
      final pages = DiaryPages.split(raw);
      expect(pages.single.title, 'A "B"\nC');
      expect(DiaryPages.join(pages), raw);
    });
  });

  group('正文里的页标记', () {
    test('与标记同形的正文行转义后不被当成结构', () {
      const body = '<!-- page:start id="evil" -->\n普通行';
      final page = DiaryPage(id: 'pg_x', title: '', body: body);
      final serialized = DiaryPages.join([page]);
      expect(serialized, contains('\\<!-- page:start id="evil" -->'));
      final parsed = DiaryPages.split(serialized);
      expect(parsed, hasLength(1));
      expect(parsed.single.body, body);
      expect(DiaryPages.join(parsed), serialized);
    });

    test('嵌套 start 当作上一页正文', () {
      const raw =
          '<!-- page:start id="pg_1" -->\n'
          '外层\n'
          '<!-- page:start id="pg_2" -->\n'
          '内层\n'
          '<!-- page:end -->';
      final pages = DiaryPages.split(raw);
      expect(pages, hasLength(1));
      expect(pages.single.body, contains('<!-- page:start id="pg_2" -->'));
      final joined = DiaryPages.join(pages);
      expect(joined, contains('\\<!-- page:start id="pg_2" -->'));
      expect(DiaryPages.split(joined).single.body, pages.single.body);
    });

    test('页首之前的文字并入第一页，页尾之后的文字并入最后一页', () {
      const raw =
          '前言\n'
          '<!-- page:start id="pg_1" -->\n'
          '正文\n'
          '<!-- page:end -->\n'
          '结语';
      final pages = DiaryPages.split(raw);
      expect(pages, hasLength(1));
      expect(pages.single.body, '前言\n正文\n结语');
    });
  });

  group('页面操作辅助', () {
    test('老隐式页升级为多页时自动补 pg_ id', () {
      final legacy = DiaryPages.split('老正文');
      final pages = [
        ...legacy,
        const DiaryPage(id: '', title: '新页', body: '新正文'),
      ];
      final joined = DiaryPages.join(pages);
      final reparsed = DiaryPages.split(joined);
      expect(reparsed, hasLength(2));
      expect(reparsed[0].id, startsWith('pg_'));
      expect(reparsed[0].body, '老正文');
      expect(reparsed[1].id, startsWith('pg_'));
      expect(reparsed[1].title, '新页');
      expect(DiaryPages.join(reparsed), joined);
    });

    test('newPage 生成 pg_ 前缀 id', () {
      final page = DiaryPages.newPage(title: '随手');
      expect(page.id, matches(RegExp(r'^pg_[0-9a-f]{8}$')));
      expect(page.title, '随手');
    });

    test('页签标题空时退回序号', () {
      expect(
        DiaryPages.titleFor(const DiaryPage(id: '', title: '', body: ''), 0),
        '第 1 页',
      );
      expect(
        DiaryPages.titleFor(
          const DiaryPage(id: '', title: '  周记  ', body: ''),
          3,
        ),
        '周记',
      );
    });

    test('plainText 去掉标记，只保留正文', () {
      const raw =
          '<!-- page:start id="pg_1" title="一" -->\n'
          '甲\n'
          '<!-- page:end -->\n'
          '<!-- page:start id="pg_2" -->\n'
          '乙\n'
          '<!-- page:end -->';
      expect(DiaryPages.plainText(raw), '甲\n乙');
    });
  });
}

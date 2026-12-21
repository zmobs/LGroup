import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:dobuilder_app_kit/core/project_grouping.dart';
import 'package:dobuilder_app_kit/data/project_groups_store.dart';
import 'package:dobuilder_app_kit/models/project_record.dart';

ProjectRecord _record(String name, {String group = ''}) {
  return ProjectRecord(
    path: 'D:/projects/$name',
    name: name,
    lastOpenedAt: DateTime(2026, 1, 1),
    group: group,
  );
}

void main() {
  group('groupProjects', () {
    test('按保存顺序输出分组，未分组排最后', () {
      final views = groupProjects(
        [
          _record('a', group: 'Story'),
          _record('b', group: 'Tools'),
          _record('c'),
          _record('d', group: 'Story'),
        ],
        ['Tools', 'Story'],
      );

      expect(views.map((view) => view.displayName), ['Tools', 'Story', '未分组']);
      expect(views[1].records.map((record) => record.name), ['a', 'd']);
      expect(views[2].isUngrouped, isTrue);
    });

    test('顺序表里的空分组保留，方便先建组再移动工程', () {
      final views = groupProjects([_record('a')], ['Empty', 'Later']);
      expect(views.map((view) => view.name), ['Empty', 'Later', '']);
      expect(views[0].count, 0);
    });

    test('记录里出现但顺序表没有的分组按名称补在已排序分组之后', () {
      final views = groupProjects(
        [
          _record('a', group: 'Zeta'),
          _record('b', group: 'Alpha'),
          _record('c', group: 'Known'),
        ],
        ['Known'],
      );
      expect(views.map((view) => view.name), ['Known', 'Alpha', 'Zeta']);
    });

    test('全部未分组时只返回一个未分组视图', () {
      final views = groupProjects([_record('a'), _record('b')], const []);
      expect(views, hasLength(1));
      expect(views.single.isUngrouped, isTrue);
      expect(views.single.count, 2);
    });
  });

  test('referencedGroupNames 去空、去重并排序', () {
    expect(
      referencedGroupNames([
        _record('a', group: 'Beta'),
        _record('b', group: 'Alpha'),
        _record('c', group: 'Beta'),
        _record('d'),
      ]),
      ['Alpha', 'Beta'],
    );
  });

  test('normalizeGroupOrder 去空、去重并保持原顺序', () {
    expect(normalizeGroupOrder([' B ', 'A', '', 'B', '  ', 'C']), [
      'B',
      'A',
      'C',
    ]);
  });

  group('ProjectGroupsStore', () {
    late Directory dataDirectory;

    setUp(() async {
      dataDirectory = await Directory.systemTemp.createTemp(
        'dobuilder_groups_',
      );
    });

    tearDown(() async {
      if (await dataDirectory.exists()) {
        await dataDirectory.delete(recursive: true);
      }
    });

    test('保存后能原样读回顺序', () async {
      final store = ProjectGroupsStore(dataDirectory);
      await store.save(['Story', 'Tools']);
      expect(await store.load(), ['Story', 'Tools']);
    });

    test('没有文件时返回空列表', () async {
      final store = ProjectGroupsStore(dataDirectory);
      expect(await store.load(), isEmpty);
    });
  });
}

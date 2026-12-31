import 'dart:io';

import 'package:lgroup_app_kit/data/diary_meta_database.dart';
import 'package:lgroup_app_kit/data/diary_page_index_repository.dart';
import 'package:lgroup_app_kit/data/diary_pages_migration.dart';
import 'package:lgroup_app_kit/data/diary_repository.dart';
import 'package:lgroup_app_kit/data/diary_tag_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory dataDirectory;
  late Directory diaryDirectory;
  late DiaryMetaDatabase metaDb;
  late DiaryRepository diary;
  late DiaryPagesMigration migration;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp(
      'do_builder_pages_migration_',
    );
    diaryDirectory = Directory(p.join(dataDirectory.path, 'diary'));
    await diaryDirectory.create(recursive: true);
    metaDb = DiaryMetaDatabase(dataDirectory);
    diary = DiaryRepository(diaryDirectory);
    migration = DiaryPagesMigration(
      repository: diary,
      pageIndex: DiaryPageIndexRepository(metaDb),
      tagRepository: DiaryTagRepository(metaDb),
      metaDatabase: metaDb,
    );
  });

  tearDown(() async {
    await metaDb.close();
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  test('旧内联碎片拆成页，旧主题字段不再迁移，并留下快照', () async {
    const dateKey = '2026-11-18';
    final dayDirectory = Directory(p.join(diaryDirectory.path, dateKey));
    await dayDirectory.create(recursive: true);
    await File(p.join(dayDirectory.path, '$dateKey.md')).writeAsString('''
前文

<!-- segment:start id="seg_old" title="降息观察" topic="tp_old" tags="利率,宏观" deltas="变化:3" -->
今天又降了 3bp
<!-- segment:end -->
''');

    final report = await migration.run();
    expect(report.days, 1);
    expect(report.pages, 2);

    final day = await diary.loadDay(dateKey);
    expect(day.pages.map((page) => page.id), everyStartsWith('pg_'));
    expect(day.pages.last.title, '降息观察');
    expect(day.pages.last.tags, ['利率', '宏观']);
    expect(day.pages.first.body, contains('前文'));

    expect(await metaDb.readMeta(DiaryPagesMigration.markerKey), '1');
    expect(
      await Directory(
        p.join(dataDirectory.path, '.migration_snapshots', 'pages_unified_v1'),
      ).exists(),
      isTrue,
    );

    // 标记已写，重跑不再改任何东西。
    final second = await migration.run();
    expect(second.changed, isFalse);
  });
}

Matcher everyStartsWith(String prefix) => _EveryStartsWith(prefix);

class _EveryStartsWith extends Matcher {
  const _EveryStartsWith(this.prefix);

  final String prefix;

  @override
  bool matches(Object? item, Map<dynamic, dynamic> matchState) =>
      item is Iterable &&
      item.every((element) => element is String && element.startsWith(prefix));

  @override
  Description describe(Description description) =>
      description.add('every string starts with "$prefix"');
}

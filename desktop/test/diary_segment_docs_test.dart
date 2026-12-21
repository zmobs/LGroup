import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_page_file.dart';
import 'package:dobuilder_app_kit/data/diary_pages.dart';
import 'package:dobuilder_app_kit/data/diary_repository.dart';
import 'package:dobuilder_app_kit/data/diary_segment_docs.dart';
import 'package:dobuilder_app_kit/widgets/diary_segment_docs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

/// 页（碎片）多文档：主文档 + 同一页目录里的额外文档。
///
/// 守住四件事：
/// - 主文档固定 `content.md`，不能重命名/删除，额外文档不受影响；
/// - 新建文档重名自动编号、路径分隔符与非法字符会被清洗；
/// - 读写走原子写，未落盘的页不能建文档；
/// - 「取消页」前的多文档判定能拿到额外文档。
void main() {
  const dateKey = '2026-01-02';
  const segmentId = 'pg_a1b2c3d4';

  late Directory root;
  late DiaryRepository repository;

  String segmentDirPath() =>
      p.join(root.path, dateKey, DiaryPageFile.pagesDirectoryName, segmentId);

  Future<void> writePage({String body = '主文档正文'}) async {
    final dayDirectory = Directory(p.join(root.path, dateKey));
    await dayDirectory.create(recursive: true);
    final segmentDirectory = Directory(segmentDirPath());
    await segmentDirectory.create(recursive: true);
    await File(p.join(segmentDirectory.path, DiaryPageFile.contentFileName))
        .writeAsString(
          DiaryPageFile.serialize(
            DiaryPage(id: segmentId, title: '资料条目', body: body),
          ),
        );
    await File(
      p.join(dayDirectory.path, '$dateKey.md'),
    ).writeAsString('- [资料条目](${DiaryPageFile.contentPathFor(segmentId)})\n');
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('dobuilder_segment_docs_');
    repository = DiaryRepository(root);
    await writePage();
  });

  tearDown(() async {
    await deleteTempDirectory(root);
  });

  group('文档命名', () {
    test('清洗非法字符与路径分隔符', () {
      expect(DiarySegmentDocNames.sanitize('项目/计划'), '计划.md');
      expect(DiarySegmentDocNames.sanitize(r'a\\b*c'), 'b_c.md');
      expect(DiarySegmentDocNames.sanitize('   '), '新文档.md');
      expect(DiarySegmentDocNames.sanitize('设计.md'), '设计.md');
      expect(DiarySegmentDocNames.sanitize('CON'), '_CON.md');
      expect(DiarySegmentDocNames.sanitize('a' * 100).length <= 63, isTrue);
    });

    test('重名自动编号', () {
      expect(
        DiarySegmentDocNames.uniqueName(<String>['新文档.md'], '新文档.md'),
        '新文档 2.md',
      );
      expect(
        DiarySegmentDocNames.uniqueName(<String>[
          '新文档.md',
          '新文档 2.md',
        ], '新文档.md'),
        '新文档 3.md',
      );
    });

    test('标题取首个 Markdown 标题，否则取文件名', () {
      expect(DiarySegmentDocNames.titleFrom('a.md', '# 会议记录\n正文'), '会议记录');
      expect(DiarySegmentDocNames.titleFrom('a.md', '正文没有标题'), 'a');
      expect(DiarySegmentDocNames.titleFrom('a.md', '#\n正文'), 'a');
    });

    test('合法文件名判定', () {
      expect(DiarySegmentDocNames.isValid('content.md'), isTrue);
      expect(DiarySegmentDocNames.isValid('../evil.md'), isFalse);
      expect(DiarySegmentDocNames.isValid('a/b.md'), isFalse);
      expect(DiarySegmentDocNames.isValid('.hidden.md'), isFalse);
      expect(DiarySegmentDocNames.isValid('note.txt'), isFalse);
      expect(DiarySegmentDocNames.isPrimary('CONTENT.MD'), isTrue);
    });
  });

  group('仓储操作', () {
    test('列出文档：主文档在最前，标题来自页文件头', () async {
      await repository.createSegmentDoc(dateKey, segmentId, name: '会议记录');
      final docs = await repository.segmentDocs(dateKey, segmentId);
      expect(docs, hasLength(2));
      expect(docs.first.isPrimary, isTrue);
      expect(docs.first.fileName, 'content.md');
      expect(docs.first.title, '资料条目');
      expect(docs[1].fileName, '会议记录.md');
      expect(docs[1].title, '会议记录');
    });

    test('新建重名自动编号，内容带一级标题', () async {
      final first = await repository.createSegmentDoc(dateKey, segmentId);
      final second = await repository.createSegmentDoc(dateKey, segmentId);
      expect(first.fileName, '新文档.md');
      expect(second.fileName, '新文档 2.md');
      expect(
        File(p.join(segmentDirPath(), first.fileName)).readAsStringSync(),
        '# 新文档\n',
      );
    });

    test('未落盘的页不能新建文档', () async {
      await expectLater(
        repository.createSegmentDoc(dateKey, 'pg_not_saved'),
        throwsA(isA<DiarySegmentDocException>()),
      );
    });

    test('读写文档走磁盘，未保存的读取抛异常', () async {
      final doc = await repository.createSegmentDoc(dateKey, segmentId);
      await repository.saveSegmentDoc(
        dateKey,
        segmentId,
        doc.fileName,
        '# 改写后的标题\n\n正文',
      );
      expect(
        await repository.readSegmentDoc(dateKey, segmentId, doc.fileName),
        '# 改写后的标题\n\n正文',
      );
      expect(
        () => repository.readSegmentDoc(dateKey, segmentId, '不存在.md'),
        throwsA(isA<DiarySegmentDocException>()),
      );
    });

    test('主文档不能重命名/删除，额外文档可以', () async {
      await expectLater(
        repository.renameSegmentDoc(dateKey, segmentId, 'content.md', '新名字'),
        throwsA(isA<DiarySegmentDocException>()),
      );
      await expectLater(
        repository.deleteSegmentDoc(dateKey, segmentId, 'content.md'),
        throwsA(isA<DiarySegmentDocException>()),
      );

      final doc = await repository.createSegmentDoc(dateKey, segmentId);
      final renamed = await repository.renameSegmentDoc(
        dateKey,
        segmentId,
        doc.fileName,
        '新名字',
      );
      expect(renamed, '新名字.md');
      expect(File(p.join(segmentDirPath(), '新名字.md')).existsSync(), isTrue);
      expect(
        File(p.join(segmentDirPath(), doc.fileName)).existsSync(),
        isFalse,
      );

      await repository.deleteSegmentDoc(dateKey, segmentId, renamed);
      expect(File(p.join(segmentDirPath(), renamed)).existsSync(), isFalse);
    });

    test('重名重命名被拒绝，改成主文档名也被拒绝', () async {
      final a = await repository.createSegmentDoc(
        dateKey,
        segmentId,
        name: 'A',
      );
      await repository.createSegmentDoc(dateKey, segmentId, name: 'B');
      await expectLater(
        repository.renameSegmentDoc(dateKey, segmentId, a.fileName, 'B'),
        throwsA(isA<DiarySegmentDocException>()),
      );
      await expectLater(
        repository.renameSegmentDoc(dateKey, segmentId, a.fileName, 'content'),
        throwsA(isA<DiarySegmentDocException>()),
      );
      expect(File(p.join(segmentDirPath(), a.fileName)).existsSync(), isTrue);
    });

    test('非法文件名读写被拒绝', () async {
      await expectLater(
        repository.readSegmentDoc(dateKey, segmentId, '../secret.md'),
        throwsA(isA<DiarySegmentDocException>()),
      );
    });

    test('多文档判定与全文扫描', () async {
      expect(await repository.segmentHasExtraDocs(dateKey, segmentId), isFalse);
      final doc = await repository.createSegmentDoc(dateKey, segmentId);
      await repository.saveSegmentDoc(
        dateKey,
        segmentId,
        doc.fileName,
        '[PDF](library://item/lib_1)',
      );
      expect(await repository.segmentHasExtraDocs(dateKey, segmentId), isTrue);

      final texts = await repository.segmentDocTexts(dateKey, segmentId);
      expect(texts.keys, containsAll(<String>['content.md', doc.fileName]));
      expect(texts[doc.fileName], contains('library://item/lib_1'));
    });

    test('页目录路径可用于打开文件夹', () async {
      final path = await repository.segmentDirectoryPath(dateKey, segmentId);
      expect(path, isNotNull);
      expect(Directory(path!).existsSync(), isTrue);
      expect(await repository.segmentDirectoryPath(dateKey, 'pg_none'), isNull);
    });

    test('当天统计：额外文档数与资料库引用数', () async {
      final doc = await repository.createSegmentDoc(
        dateKey,
        segmentId,
        name: '附件说明',
      );
      await repository.saveSegmentDoc(
        dateKey,
        segmentId,
        doc.fileName,
        '![封面](library://item/lib_1)\n[PDF](library://item/lib_2)',
      );
      // 主文档里的引用也一起计入。
      final primary = File(
        p.join(segmentDirPath(), DiaryPageFile.contentFileName),
      );
      primary.writeAsStringSync(
        primary.readAsStringSync().replaceFirst(
          '主文档正文',
          '主文档正文\n[资料](library://item/lib_3)',
        ),
      );

      final stats = await repository.segmentDocStats(dateKey, segmentId);
      expect(stats.extraDocs, 1);
      expect(stats.libraryRefs, 3);

      final day = await repository.segmentDocStatsForDate(dateKey);
      expect(day[segmentId]?.extraDocs, 1);
      expect(day[segmentId]?.libraryRefs, 3);
    });

    test('没有额外文档与引用时统计为空', () async {
      final stats = await repository.segmentDocStats(dateKey, segmentId);
      expect(stats.isEmpty, isTrue);
      expect(
        (await repository.segmentDocStatsForDate(dateKey)).isEmpty,
        isTrue,
      );
    });
  });

  group('文档区 UI', () {
    Future<void> pumpPanel(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: DiarySegmentDocs(
                segmentId: segmentId,
                repository: repository,
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (find.text('主文档').evaluate().isNotEmpty) {
          break;
        }
      }
    }

    testWidgets('展示主文档并允许新建文档', (tester) async {
      await pumpPanel(tester);
      expect(find.text('资料文档'), findsOneWidget);
      expect(find.text('仅主文档'), findsOneWidget);
      expect(find.text('主文档'), findsOneWidget);
      expect(find.text('新建文档'), findsOneWidget);
    });

    testWidgets('没有额外文档时提示文档与主文档同目录', (tester) async {
      await pumpPanel(tester);
      expect(find.textContaining('额外文档和主文档放在同一个文件夹里'), findsOneWidget);
    });
  });
}

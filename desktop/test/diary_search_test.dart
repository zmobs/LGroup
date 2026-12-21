import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_repository.dart';
import 'package:dobuilder_app_kit/data/diary_search.dart';
import 'package:do_builder/screens/diary_search_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

/// 日记搜索：当天正文 + 资料条目的额外文档。
///
/// 守住四件事：
/// - 主内容命中给 entry，额外文档命中给 doc 并带文件名与资料 id；
/// - 大小写不敏感、空关键词不扫、条数上限生效；
/// - 弹窗能展示命中并标出文档名。
void main() {
  const dateKey = '2026-02-03';
  const segmentId = 'pg_s1';

  late Directory root;
  late DiaryRepository repository;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('dobuilder_diary_search_');
    repository = DiaryRepository(root);
    final dayDirectory = Directory(p.join(root.path, dateKey));
    final textPage = Directory(p.join(dayDirectory.path, 'pages', 'pg_a'));
    await textPage.create(recursive: true);
    await File(p.join(textPage.path, 'content.md')).writeAsString(
      '<!-- page id="pg_a" title="当天标题" -->\n'
      '正文里提到 预算 关键词\n',
    );
    final segmentDirectory = Directory(
      p.join(dayDirectory.path, 'pages', segmentId),
    );
    await segmentDirectory.create(recursive: true);
    await File(p.join(segmentDirectory.path, 'content.md')).writeAsString(
      '<!-- page id="$segmentId" title="季度预算" -->\n'
      '主文档正文\n',
    );
    await File(p.join(segmentDirectory.path, '会议记录.md'))
        .writeAsString('# 会议记录\n\n讨论预算与 RoadMap 排期\n');
    await File(p.join(dayDirectory.path, '$dateKey.md')).writeAsString(
      '- [当天标题](pages/pg_a/content.md)\n'
      '- [季度预算](pages/$segmentId/content.md)',
    );
  });

  tearDown(() async {
    await deleteTempDirectory(root);
  });

  group('DiarySearchService', () {
    test('正文命中给 entry，额外文档命中给 doc 并带资料信息', () async {
      final hits = await DiarySearchService(repository: repository)
          .search('预算');
      expect(hits, hasLength(2));

      final entry = hits.firstWhere(
        (hit) => hit.kind == DiarySearchHitKind.entry,
      );
      expect(entry.dateKey, dateKey);
      expect(entry.segmentId, isEmpty);
      expect(entry.snippet, contains('预算'));

      final doc = hits.firstWhere((hit) => hit.kind == DiarySearchHitKind.doc);
      expect(doc.segmentId, segmentId);
      expect(doc.title, '季度预算');
      expect(doc.docFileName, '会议记录.md');
      expect(doc.snippet, contains('预算'));
    });

    test('只在额外文档里的关键词也能搜到', () async {
      final hits = await DiarySearchService(repository: repository)
          .search('排期');
      expect(hits, hasLength(1));
      expect(hits.single.kind, DiarySearchHitKind.doc);
      expect(hits.single.docFileName, '会议记录.md');
    });

    test('大小写不敏感，空关键词不扫', () async {
      final service = DiarySearchService(repository: repository);
      expect((await service.search('roadmap')).single.docFileName, '会议记录.md');
      expect(await service.search('   '), isEmpty);
    });

    test('条数上限生效', () async {
      final segmentDirectory = Directory(
        p.join(root.path, dateKey, 'pages', segmentId),
      );
      for (var i = 0; i < 3; i++) {
        await File(p.join(segmentDirectory.path, '文档$i.md'))
            .writeAsString('唯一词 出现在第 $i 份文档');
      }
      final hits = await DiarySearchService(
        repository: repository,
        maxHits: 2,
      ).search('唯一词');
      expect(hits, hasLength(2));
    });

    test('命中结果可序列化成 CLI 需要的字段', () async {
      final hits = await DiarySearchService(repository: repository)
          .search('排期');
      final json = hits.single.toJson();
      expect(json['date'], dateKey);
      expect(json['segment'], segmentId);
      expect(json['doc'], '会议记录.md');
      expect(json['kind'], 'doc');
    });
  });

  group('DiarySearchDialog', () {
    testWidgets('输入关键词后展示命中的资料文档', (tester) async {
      // 弹窗只验证渲染，真实文件扫描已在上面的服务用例覆盖，这里用固定结果。
      final service = _StubSearchService();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DiarySearchDialog(service: service)),
        ),
      );
      await tester.enterText(find.byType(TextField), '排期');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.text('季度预算'), findsOneWidget);
      expect(find.text('会议记录.md'), findsOneWidget);
      expect(find.textContaining('排期'), findsWidgets);
    });
  });
}

/// 固定返回一条资料文档命中的搜索服务，供弹窗渲染测试使用。
class _StubSearchService extends DiarySearchService {
  _StubSearchService()
    : super(repository: DiaryRepository(Directory.systemTemp));

  @override
  Future<List<DiarySearchHit>> search(String keyword) async {
    return const [
      DiarySearchHit(
        dateKey: '2026-02-03',
        segmentId: 'pg_s1',
        title: '季度预算',
        snippet: '讨论预算与 RoadMap 排期',
        kind: DiarySearchHitKind.doc,
        docFileName: '会议记录.md',
      ),
    ];
  }
}

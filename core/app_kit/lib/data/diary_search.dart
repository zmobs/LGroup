import 'dart:io';

import 'diary_pages.dart';
import 'diary_repository.dart';

/// 一条日记搜索结果。
///
/// [DiarySearchHitKind.entry] 是当天正文命中（含主文档与内联碎片）；
/// [DiarySearchHitKind.doc] 是资料条目的额外文档命中，带 [docFileName]，
/// 点开时先跳日期再打开对应资料条目；
/// [DiarySearchHitKind.tag] 是按标签命中的页，[segmentId] 存页 id。
enum DiarySearchHitKind { entry, doc, tag }

class DiarySearchHit {
  const DiarySearchHit({
    required this.dateKey,
    required this.segmentId,
    required this.title,
    required this.snippet,
    required this.kind,
    this.docFileName,
  });

  final String dateKey;

  /// 命中的资料条目 id；当天正文命中时为空串。
  final String segmentId;

  /// 资料条目标题；正文命中时取当天正文首行。
  final String title;

  /// 命中处的短摘要。
  final String snippet;

  final DiarySearchHitKind kind;

  /// 额外文档的文件名；正文命中时为 null。
  final String? docFileName;

  Map<String, Object?> toJson() => <String, Object?>{
    'date': dateKey,
    'title': title,
    'snippet': snippet,
    'kind': kind.name,
    if (segmentId.isNotEmpty) 'segment': segmentId,
    if (docFileName != null) 'doc': docFileName,
  };
}

/// 跨天日记搜索：当天正文 + 资料条目的额外文档。
///
/// 当天正文由 [DiaryRepository.contentFor] 给出（含内联碎片与主文档），
/// 额外文档走 [DiaryRepository.extraDocsForDate]。默认从最近 400 天倒序扫描，
/// 最多返回 50 条；大文档在仓储层已按 1 MB 上限跳过。
class DiarySearchService {
  DiarySearchService({
    required this.repository,
    this.maxScanDays = 400,
    this.maxHits = 50,
    this.maxKeywordChars = 100,
  });

  final DiaryRepository repository;

  /// 最多扫描的天数（从最近日期倒序），避免一次请求遍历整个日记库。
  final int maxScanDays;

  final int maxHits;

  final int maxKeywordChars;

  Future<List<DiarySearchHit>> search(String keyword) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty || trimmed.length > maxKeywordChars) {
      return const <DiarySearchHit>[];
    }
    final lower = trimmed.toLowerCase();
    final dates = (await repository.entryDates()).toList()..sort();
    final newestFirst = dates.reversed.take(maxScanDays);
    final hits = <DiarySearchHit>[];
    for (final dateKey in newestFirst) {
      if (hits.length >= maxHits) {
        break;
      }
      try {
        final content = await repository.contentFor(dateKey);
        final index = content.toLowerCase().indexOf(lower);
        if (index >= 0) {
          hits.add(
            DiarySearchHit(
              dateKey: dateKey,
              segmentId: '',
              title: _titleOf(content),
              snippet: _snippetOf(content, index, trimmed.length),
              kind: DiarySearchHitKind.entry,
            ),
          );
        }
        for (final doc in await repository.extraDocsForDate(dateKey)) {
          if (hits.length >= maxHits) {
            break;
          }
          final docIndex = doc.text.toLowerCase().indexOf(lower);
          if (docIndex < 0) {
            continue;
          }
          hits.add(
            DiarySearchHit(
              dateKey: dateKey,
              segmentId: doc.segmentId,
              title: doc.title,
              docFileName: doc.fileName,
              snippet: _snippetOf(doc.text, docIndex, trimmed.length),
              kind: DiarySearchHitKind.doc,
            ),
          );
        }
      } on FileSystemException {
        // 某天读取失败不影响其余结果。
      }
    }
    return hits;
  }

  /// 标题：优先取靠前的非空页标题，没有标题时退回第一行正文。
  ///
  /// [content] 是 `contentFor` 拼出来的正文，多页时带 `page:start` 标记，
  /// 直接取第一行会把标记当成标题。
  static String _titleOf(String content) {
    final pages = DiaryPages.split(content);
    for (final page in pages) {
      final title = page.title.trim();
      if (title.isNotEmpty) {
        return _clipTitle(title);
      }
    }
    for (final page in pages) {
      for (final line in page.body.split('\n')) {
        final text = line.trim();
        if (text.isEmpty) {
          continue;
        }
        return _clipTitle(text.replaceFirst(RegExp(r'^#{1,6}\s*'), '').trim());
      }
    }
    return '';
  }

  static String _clipTitle(String title) =>
      title.length > 120 ? title.substring(0, 120) : title;

  /// 命中处的短摘要，便于判断要不要打开当天。
  static String _snippetOf(String content, int index, int keywordLength) {
    const radius = 60;
    final start = index > radius ? index - radius : 0;
    final end = (index + keywordLength + radius < content.length)
        ? index + keywordLength + radius
        : content.length;
    final snippet = content.substring(start, end).replaceAll('\n', ' ').trim();
    return snippet.length > 200 ? snippet.substring(0, 200) : snippet;
  }
}

import 'diary_page_index_repository.dart';

/// 一条标签搜索命中结果。
class DiaryTagSearchHit {
  const DiaryTagSearchHit({
    required this.pageId,
    required this.label,
    this.dateKey,
  });

  final String pageId;
  final String label;

  /// 跳回当天日记，再定位到该页。
  final String? dateKey;
}

/// 跨日期标签搜索：命中直接来自页派生索引（`page_tags`）。
///
/// 标签真相在页文件头部，索引只负责"哪些页打过这个标签"；索引缺失或尚未
/// 重建时返回空列表，由标记工作区提示重建，而不是回读全部文件。
class DiaryTagSearchService {
  DiaryTagSearchService({required this.pageIndex});

  final DiaryPageIndexRepository pageIndex;

  Future<List<DiaryTagSearchHit>> search(String tagName) async {
    final hits = await pageIndex.byTag(tagName);
    return [
      for (final page in hits)
        DiaryTagSearchHit(
          pageId: page.pageId,
          label: page.title.trim().isEmpty ? '未命名页' : page.title.trim(),
          dateKey: page.dateKey,
        ),
    ];
  }
}

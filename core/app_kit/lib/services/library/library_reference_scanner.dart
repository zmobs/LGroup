import 'dart:io';

import 'library_reference_index.dart';

/// 扫描日记 Markdown，找出引用某个资料库条目的位置。
///
/// 只在删除资料库条目时调用；页面里的「日记引用」视图走
/// [LibraryReferenceIndexCache]，带文件级 mtime 缓存。
class LibraryReferenceScanner {
  LibraryReferenceScanner._();

  static Future<List<DiaryReferenceLocation>> forItem(
    Directory diaryDirectory,
    String itemId,
  ) async {
    final index = await LibraryReferenceIndexCache().build(diaryDirectory);
    return index.forItem(itemId);
  }
}

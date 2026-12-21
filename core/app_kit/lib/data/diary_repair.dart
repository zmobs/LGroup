import 'dart:io';

import 'package:path/path.dart' as p;

import 'diary_page_file.dart';

/// 一天日记目录的对账结果。
///
/// 页文件化之后有三种可预期的漂移：
/// - **孤儿页**：页目录存在，但日索引里没有引用它的行；
/// - **断链引用**：日索引引用了某个页，但页文件不在；
/// - **标题漂移**：索引行里的标题与页文件里的标题不一致。
class DiaryRepairReport {
  const DiaryRepairReport({
    this.orphanSegments = const [],
    this.missingSegments = const [],
    this.staleTitles = const [],
    this.createdIndex = false,
  });

  /// 没有出现在索引里的页（只报告，不删除）。
  final List<String> orphanSegments;

  /// 索引引用了、但磁盘上不存在的页。
  final List<String> missingSegments;

  /// 索引标题与页标题不一致的页。
  final List<String> staleTitles;

  /// 索引缺失时，是否根据现有页文件重建了索引。
  final bool createdIndex;

  bool get hasIssues =>
      orphanSegments.isNotEmpty ||
      missingSegments.isNotEmpty ||
      staleTitles.isNotEmpty ||
      createdIndex;
}

/// 日索引与页文件之间的对账与修复。
///
/// 只做**安全**修复：补引用标题、索引丢失时按页文件重建；孤儿页只报告不删除，
/// 避免在用户手动改过文件后误删内容。
class DiaryRepair {
  const DiaryRepair({required this.dayDirectory, required this.mainFileName});

  final Directory dayDirectory;

  /// 日索引文件名，例如 `2026-11-11.md`。
  final String mainFileName;

  Future<DiaryRepairReport> run({bool fix = true}) async {
    if (!await dayDirectory.exists()) {
      return const DiaryRepairReport();
    }

    final pages = <String, String>{}; // 页 id -> 标题
    final pagesDirectory = Directory(
      p.join(dayDirectory.path, DiaryPageFile.pagesDirectoryName),
    );
    if (await pagesDirectory.exists()) {
      await for (final entity in pagesDirectory.list(followLinks: false)) {
        if (entity is! Directory) {
          continue;
        }
        final content = File(
          p.join(entity.path, DiaryPageFile.contentFileName),
        );
        if (!await content.exists()) {
          continue;
        }
        final id = p.basename(entity.path);
        final page = DiaryPageFile.parse(
          await content.readAsString(),
          fallbackId: id,
        );
        pages[id] = page.title.trim();
      }
    }

    final main = File(p.join(dayDirectory.path, mainFileName));
    final mainExists = await main.exists();
    final raw = mainExists ? await main.readAsString() : '';

    // 索引丢了但页还在：按现有页文件重建索引，内容不丢。
    if (!mainExists) {
      if (pages.isEmpty) {
        return const DiaryRepairReport();
      }
      final lines = [
        for (final entry in pages.entries)
          DiaryPageFile.referenceLine(entry.value, entry.key),
      ];
      if (fix) {
        await main.writeAsString(lines.join('\n'), flush: true);
      }
      return DiaryRepairReport(createdIndex: true);
    }

    final lines = raw.split('\n');
    final referenced = <String>{};
    final missing = <String>[];
    final stale = <String>[];
    var changed = false;

    for (var i = 0; i < lines.length; i++) {
      final pageId = DiaryPageFile.referencePageId(lines[i]);
      if (pageId == null) {
        continue;
      }
      referenced.add(pageId);
      final title = pages[pageId];
      if (title == null) {
        missing.add(pageId);
        continue;
      }
      final shown = DiaryPageFile.referenceTitle(lines[i]);
      if (shown == null || shown != title) {
        stale.add(pageId);
        if (fix) {
          lines[i] = DiaryPageFile.referenceLine(title, pageId);
          changed = true;
        }
      }
    }

    final orphans = [
      for (final pageId in pages.keys)
        if (!referenced.contains(pageId)) pageId,
    ]..sort();

    if (changed) {
      await main.writeAsString(lines.join('\n'), flush: true);
    }

    return DiaryRepairReport(
      orphanSegments: orphans,
      missingSegments: missing,
      staleTitles: stale,
    );
  }
}

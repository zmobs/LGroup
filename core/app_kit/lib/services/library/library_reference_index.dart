import 'dart:io';

import 'package:path/path.dart' as p;

/// 日记正文里某一条资料库引用的位置。
class DiaryReferenceLocation {
  const DiaryReferenceLocation({
    required this.dateKey,
    required this.relativePath,
    required this.line,
  });

  final String dateKey;
  final String relativePath;
  final int line;
}

/// 日记引用索引：一次扫描 `diary/**/*.md`，得到 `条目 id → 引用位置`。
///
/// 「日记引用」是派生视图，不落库；文件名按 mtime 缓存，重复打开页面只重读改动过的日记。
class LibraryReferenceIndex {
  LibraryReferenceIndex(Map<String, List<DiaryReferenceLocation>> byItem)
    : _byItem = <String, List<DiaryReferenceLocation>>{
        for (final entry in byItem.entries)
          entry.key: List<DiaryReferenceLocation>.unmodifiable(entry.value),
      };

  static final LibraryReferenceIndex empty = LibraryReferenceIndex(
    const <String, List<DiaryReferenceLocation>>{},
  );

  final Map<String, List<DiaryReferenceLocation>> _byItem;

  Set<String> get itemIds => _byItem.keys.toSet();

  int get itemCount => _byItem.length;

  int get referenceCount {
    var total = 0;
    for (final locations in _byItem.values) {
      total += locations.length;
    }
    return total;
  }

  List<DiaryReferenceLocation> forItem(String itemId) =>
      _byItem[itemId] ?? const <DiaryReferenceLocation>[];

  int countFor(String itemId) => forItem(itemId).length;

  /// 最近一次被引用的日期（`yyyy-MM-dd`）；没有引用返回 null。
  String? latestDateKey(String itemId) {
    String? latest;
    for (final location in forItem(itemId)) {
      final key = location.dateKey;
      if (key.isEmpty) {
        continue;
      }
      if (latest == null || key.compareTo(latest) > 0) {
        latest = key;
      }
    }
    return latest;
  }

  DateTime? latestDate(String itemId) {
    final key = latestDateKey(itemId);
    if (key == null) {
      return null;
    }
    return DateTime.tryParse(key);
  }

  /// 有引用的日期集合（`yyyy-MM-dd`），跳过没有日期归属的引用。
  Set<String> get referencedDates {
    final dates = <String>{};
    for (final locations in _byItem.values) {
      for (final location in locations) {
        if (location.dateKey.isNotEmpty) {
          dates.add(location.dateKey);
        }
      }
    }
    return dates;
  }

  /// 按日期聚合被引用的条目 id：`dateKey → 去重后的 itemId 列表`。
  ///
  /// 同一条目在同一日期被多处引用只出现一次；`dateKey` 为空串的引用跳过。
  Map<String, List<String>> itemIdsByDate() {
    final result = <String, List<String>>{};
    for (final entry in _byItem.entries) {
      for (final location in entry.value) {
        if (location.dateKey.isEmpty) {
          continue;
        }
        final ids = result.putIfAbsent(location.dateKey, () => <String>[]);
        if (!ids.contains(entry.key)) {
          ids.add(entry.key);
        }
      }
    }
    return result;
  }
}

/// 带文件级 mtime 缓存的索引构建器；由 `LibraryService` 持有，页面每次激活时刷新。
class LibraryReferenceIndexCache {
  final Map<String, _CachedDiaryFile> _files = <String, _CachedDiaryFile>{};

  static final RegExp _pattern = RegExp(r'library://item/([0-9A-Za-z]+)');
  static final RegExp _datePattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  Future<LibraryReferenceIndex> build(Directory diaryDirectory) async {
    if (!await diaryDirectory.exists()) {
      _files.clear();
      return LibraryReferenceIndex.empty;
    }
    final byItem = <String, List<DiaryReferenceLocation>>{};
    final alive = <String>{};
    await for (final entity in diaryDirectory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File || !entity.path.toLowerCase().endsWith('.md')) {
        continue;
      }
      alive.add(entity.path);
      final stat = await entity.stat();
      final cached = _files[entity.path];
      final mtime = stat.modified.millisecondsSinceEpoch;
      final size = stat.size;
      final entries =
          cached != null && cached.mtime == mtime && cached.size == size
          ? cached.entries
          : await _parse(entity, diaryDirectory);
      _files[entity.path] = _CachedDiaryFile(
        mtime: mtime,
        size: size,
        entries: entries,
      );
      for (final entry in entries) {
        byItem
            .putIfAbsent(entry.itemId, () => <DiaryReferenceLocation>[])
            .add(
              DiaryReferenceLocation(
                dateKey: entry.dateKey,
                relativePath: entry.relativePath,
                line: entry.line,
              ),
            );
      }
    }
    // 删掉的日记不再命中缓存。
    _files.removeWhere((path, _) => !alive.contains(path));
    return LibraryReferenceIndex(byItem);
  }

  Future<List<_ParsedReference>> _parse(
    File file,
    Directory diaryDirectory,
  ) async {
    final relative = p.relative(file.path, from: diaryDirectory.path);
    final segments = p.split(relative);
    final dateIndex = segments.indexWhere(_datePattern.hasMatch);
    final dateKey = dateIndex < 0 ? '' : segments[dateIndex];
    final normalized = relative.replaceAll(r'\', '/');
    final lines = await file.readAsLines();
    final result = <_ParsedReference>[];
    for (var index = 0; index < lines.length; index++) {
      final line = lines[index];
      if (!line.contains('library://item/')) {
        continue;
      }
      final seenOnLine = <String>{};
      for (final match in _pattern.allMatches(line)) {
        final itemId = match.group(1)!;
        if (!seenOnLine.add(itemId)) {
          continue;
        }
        result.add(
          _ParsedReference(
            itemId: itemId,
            dateKey: dateKey,
            relativePath: normalized,
            line: index + 1,
          ),
        );
      }
    }
    return result;
  }
}

class _CachedDiaryFile {
  const _CachedDiaryFile({
    required this.mtime,
    required this.size,
    required this.entries,
  });

  final int mtime;
  final int size;
  final List<_ParsedReference> entries;
}

class _ParsedReference {
  const _ParsedReference({
    required this.itemId,
    required this.dateKey,
    required this.relativePath,
    required this.line,
  });

  final String itemId;
  final String dateKey;
  final String relativePath;
  final int line;
}

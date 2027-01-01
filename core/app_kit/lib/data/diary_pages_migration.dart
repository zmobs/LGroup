import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import 'diary_meta_database.dart';
import 'diary_page_file.dart';
import 'diary_page_index_repository.dart';
import 'diary_pages.dart';
import 'diary_repository.dart';
import 'diary_segment_markdown.dart';
import 'diary_tag_repository.dart';
import 'workspace_database.dart';

/// 旧页 + 旧内联碎片 → 一页一碎的转换结果。
class LegacyPageBundle {
  const LegacyPageBundle({required this.pages});

  final List<DiaryPage> pages;
}

/// 把旧格式正文拆成"一页 = 一个碎片"。
///
/// 一个旧页里可能有纯文本、多个内联碎片；转换后它们各自成为独立页，顺序不变。
/// 旧页标题只给第一个派生页，避免多页重复同名。
class DiaryLegacyPages {
  DiaryLegacyPages._();

  static final Random _random = Random();

  static LegacyPageBundle convert(String content, {required String dateKey}) {
    final legacyPages = DiaryPages.split(content);
    final pages = <DiaryPage>[];
    final usedIds = <String>{};

    for (final legacyPage in legacyPages) {
      final blocks = DiarySegmentMarkdown.splitBlocks(legacyPage.body);
      final hasSegment = blocks.any((block) => block is DiarySegmentBlock);
      if (!hasSegment) {
        final body = legacyPage.body;
        if (body.trim().isEmpty && pages.isNotEmpty) {
          continue;
        }
        pages.add(
          DiaryPage(
            id: _claimId(
              legacyPage.id.isEmpty ? _newId() : legacyPage.id,
              usedIds,
            ),
            title: legacyPage.title,
            body: body,
            status: legacyPage.status,
            tags: [...legacyPage.tags],
            created: legacyPage.created,
          ),
        );
        continue;
      }

      final textLines = <String>[];
      var titleUsed = false;

      void flushText() {
        final text = textLines.join('\n');
        if (text.trim().isNotEmpty) {
          pages.add(
            DiaryPage(
              id: _newId(usedIds),
              title: titleUsed ? '' : legacyPage.title,
              body: text,
              status: titleUsed ? '' : legacyPage.status,
              tags: titleUsed ? const [] : [...legacyPage.tags],
              created: titleUsed ? '' : legacyPage.created,
            ),
          );
          titleUsed = true;
        }
        textLines.clear();
      }

      for (final block in blocks) {
        if (block is DiarySegmentBlock) {
          flushText();
          final body = StringBuffer(block.body);
          for (final log in block.logs) {
            if (log.text.trim().isEmpty) {
              continue;
            }
            if (body.isNotEmpty) {
              body.write('\n\n');
            }
            body.write(log.text);
          }
          pages.add(
            DiaryPage(
              id: _claimId(block.id, usedIds),
              title: titleUsed
                  ? block.title
                  : (block.title.isEmpty ? legacyPage.title : block.title),
              body: body.toString(),
              status: block.status,
              tags: [...block.tags],
              created: block.created,
            ),
          );
          titleUsed = true;
        } else if (block is DiaryTextBlock) {
          textLines.add(block.text);
        }
      }
      flushText();
    }

    if (pages.isEmpty) {
      pages.add(DiaryPage(id: _newId(usedIds), title: '', body: ''));
    }
    return LegacyPageBundle(pages: pages);
  }

  /// 统一成 `pg_` 前缀并去重；旧 `seg_` id 直接换前缀，方便用户对照。
  static String _claimId(String raw, Set<String> used) {
    var id = raw.trim();
    if (id.startsWith('seg_')) {
      id = 'pg_${id.substring(4)}';
    }
    if (id.isEmpty || !id.startsWith('pg_') || used.contains(id)) {
      id = _newId(used);
    }
    used.add(id);
    return id;
  }

  static String _newId([Set<String>? used]) {
    String id;
    do {
      final buffer = StringBuffer('pg_');
      for (var i = 0; i < 8; i++) {
        buffer.write(_random.nextInt(16).toRadixString(16));
      }
      id = buffer.toString();
    } while (used != null && used.contains(id));
    used?.add(id);
    return id;
  }
}

/// 迁移报告：便于在日志和界面里说明"动了多少东西"。
class DiaryPagesMigrationReport {
  const DiaryPagesMigrationReport({
    this.days = 0,
    this.pages = 0,
    this.movedDocs = 0,
  });

  final int days;
  final int pages;
  final int movedDocs;

  bool get changed => days > 0 || pages > 0 || movedDocs > 0;
}

/// 一次性把旧日记拆成"一页 = 一碎片"。
///
/// - 旧页标记、内联碎片、`seg_x.md` / `seg_x/content.md` 全部拆成独立页；
/// - 旧主题数据不再迁移（主题已简化为独立的日记变量）；
/// - 旧碎片目录里的额外文档搬到 `pages/<pg_x>/`，不丢内容；
/// - 标记写 `app_meta.pages_unified_v1`，失败不写、可续跑，重复执行无 diff。
class DiaryPagesMigration {
  const DiaryPagesMigration({
    required this.repository,
    required this.pageIndex,
    required this.tagRepository,
    required this.metaDatabase,
  });

  static const String markerKey = 'pages_unified_v1';

  final DiaryRepository repository;
  final DiaryPageIndexRepository pageIndex;
  final DiaryTagRepository tagRepository;
  final DiaryMetaDatabase metaDatabase;

  Future<DiaryPagesMigrationReport> run() async {
    if (await metaDatabase.readMeta(markerKey) == '1') {
      return const DiaryPagesMigrationReport();
    }
    await _snapshotBeforeMigration();
    final dates = await repository.entryDates();
    var days = 0;
    var pages = 0;
    var movedDocs = 0;
    for (final dateKey in dates) {
      try {
        final expanded = await repository.legacyExpandedContentFor(dateKey);
        if (expanded.trim().isEmpty) {
          continue;
        }
        final bundle = DiaryLegacyPages.convert(expanded, dateKey: dateKey);
        movedDocs += await _moveLegacyDocs(dateKey, bundle.pages);
        await repository.saveDay(
          dateKey,
          DiaryDay(dateKey: dateKey, pages: bundle.pages),
        );
        for (final page in bundle.pages) {
          for (final tag in page.tags) {
            if (tag.trim().isNotEmpty) {
              await tagRepository.ensureTag(tag);
            }
          }
        }
        await pageIndex.replaceDay(dateKey, bundle.pages);
        days++;
        pages += bundle.pages.length;
      } catch (error, stackTrace) {
        AppLogger.instance.error(
          'Diary',
          '页模型迁移失败：$dateKey',
          error: error,
          stackTrace: stackTrace,
        );
        return DiaryPagesMigrationReport(
          days: days,
          pages: pages,
          movedDocs: movedDocs,
        );
      }
    }
    await metaDatabase.writeMeta(markerKey, '1');
    AppLogger.instance.info(
      'Diary',
      '页模型迁移完成：$days 天 / $pages 页 / $movedDocs 份文档',
    );
    return DiaryPagesMigrationReport(
      days: days,
      pages: pages,
      movedDocs: movedDocs,
    );
  }

  /// 把旧碎片目录里的额外文档搬到新页目录；旧目录/平铺文件随后删除。
  Future<int> _moveLegacyDocs(String dateKey, List<DiaryPage> pages) async {
    final dayDirectory = repository.dayDirectoryOf(dateKey);
    if (!await dayDirectory.exists()) {
      return 0;
    }
    final pagesDirectory = Directory(
      p.join(dayDirectory.path, DiaryPageFile.pagesDirectoryName),
    );
    final newIds = {
      for (final page in pages) DiaryPageFile.directoryNameFor(page.id),
    };
    var moved = 0;
    await for (final entity in dayDirectory.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (entity is Directory && name.startsWith('seg_')) {
        final newId = 'pg_${name.substring(4)}';
        if (newIds.contains(newId)) {
          final target = Directory(p.join(pagesDirectory.path, newId));
          await for (final child in entity.list(followLinks: false)) {
            if (child is! File ||
                p.basename(child.path) == DiaryPageFile.contentFileName) {
              continue;
            }
            await target.create(recursive: true);
            final dest = File(p.join(target.path, p.basename(child.path)));
            if (!await dest.exists()) {
              await child.rename(dest.path);
              moved++;
            }
          }
        }
        await _deleteDirectoryQuietly(entity);
      } else if (entity is File &&
          name.startsWith('seg_') &&
          name.toLowerCase().endsWith('.md')) {
        await _deleteQuietly(entity);
      }
    }
    return moved;
  }
}

extension on DiaryPagesMigration {
  /// 迁移前把日记目录与元数据库留一份快照。快照放在数据目录下，不会被
  /// [DiaryRepository.entryDates] 当成日期目录；已存在时不覆盖，失败不阻断迁移。
  Directory get _snapshotRoot {
    final metaDirectory = metaDatabase.directory;
    final base = p.basename(metaDirectory.path) == 'diary'
        ? metaDirectory.parent
        : metaDirectory;
    return Directory(
      p.join(base.path, '.migration_snapshots', 'pages_unified_v1'),
    );
  }

  Future<void> _snapshotBeforeMigration() async {
    final root = _snapshotRoot;
    if (await root.exists()) {
      return;
    }
    try {
      await root.create(recursive: true);
      await _copyDirectory(
        repository.dataDirectory,
        Directory(p.join(root.path, 'diary')),
      );
      final dbFile = WorkspaceDatabase.fileFor(metaDatabase.directory);
      if (await dbFile.exists()) {
        await dbFile.copy(
          p.join(root.path, WorkspaceDatabase.fileName),
        );
      }
      AppLogger.instance.info('Diary', '页模型迁移快照：${root.path}');
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '页模型迁移快照失败，继续迁移',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}

Future<void> _copyDirectory(Directory source, Directory target) async {
  if (!await source.exists()) {
    return;
  }
  await target.create(recursive: true);
  await for (final entity in source.list(followLinks: false)) {
    final name = p.basename(entity.path);
    // 快照目录本身不参与再次快照，避免套娃。
    if (name == '.migration_snapshots') {
      continue;
    }
    if (entity is Directory) {
      await _copyDirectory(entity, Directory(p.join(target.path, name)));
    } else if (entity is File) {
      await entity.copy(p.join(target.path, name));
    }
  }
}

Future<void> _deleteQuietly(File file) async {
  try {
    if (await file.exists()) {
      await file.delete();
    }
  } on FileSystemException {
    // 删不掉就留着，下次迁移会再试。
  }
}

Future<void> _deleteDirectoryQuietly(Directory directory) async {
  try {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  } on FileSystemException {
    // 目录被占用时保留，不影响其它页。
  }
}

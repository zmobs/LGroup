import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../core/atomic_file.dart';
import 'diary_attachment_markdown.dart';
import 'diary_page_file.dart';
import 'diary_repository.dart';
import 'diary_segment_file.dart';

/// 把历史遗留的本地附件迁进资料库，并改写正文里的相对链接。
///
/// 本地附件曾经存在三种位置：
/// - `<日期>/attachments/<file>`（目录布局的新位置）
/// - `<日记根>/attachments/<日期>/<file>`（更早的平铺布局）
/// - `<日期>/<碎片目录>/attachments/<file>`（碎片私有附件）
///
/// 迁移顺序固定为「导入 → 改写正文 → 删本地副本」：导入失败就保留原文件和
/// 原链接，下次打开那一天会重新尝试，所以整个过程可以重复执行。
///
/// 迁移只做一件事意义上的「移动」：`importFile` 必须返回资料库条目 id，并且
/// 只有拿到 id 的文件才会被删除。
class DiaryLocalAttachmentMigration {
  DiaryLocalAttachmentMigration({
    required this.repository,
    required this.importFile,
  });

  final DiaryRepository repository;

  /// 把本地文件导入资料库，返回条目 id；失败返回 null（此时保留原文件）。
  final Future<String?> Function(String path) importFile;

  static final RegExp _dateKeyPattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  /// 迁移一天，返回搬进资料库的文件数。
  Future<int> migrateDate(String dateKey) async {
    if (!_dateKeyPattern.hasMatch(dateKey)) {
      return 0;
    }
    var migrated = await _migrateDayAttachments(dateKey);
    migrated += await _migrateSegmentAttachments(dateKey);
    return migrated;
  }

  /// 迁移所有还能扫到本地附件的日期。
  ///
  /// [skipDateKey] 用于避开用户正在编辑的那一天，避免与编辑器的写入交错。
  /// 有日期失败时 `failed > 0`，调用方不应据此写下"已完成"标记。
  Future<({int migrated, int failed})> migrateAll({String? skipDateKey}) async {
    final dates = await _candidateDates();
    var migrated = 0;
    var failed = 0;
    for (final dateKey in dates) {
      if (dateKey == skipDateKey) {
        continue;
      }
      try {
        migrated += await migrateDate(dateKey);
      } catch (error, stackTrace) {
        failed++;
        AppLogger.instance.error(
          'Diary',
          '迁移本地附件失败：$dateKey',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    return (migrated: migrated, failed: failed);
  }

  /// 可能还有本地附件的日期：日期目录本身，以及旧布局的附件根目录。
  Future<Set<String>> _candidateDates() async {
    final dates = <String>{};
    final root = repository.dataDirectory;
    if (await root.exists()) {
      await for (final entity in root.list(followLinks: false)) {
        if (entity is Directory &&
            _dateKeyPattern.hasMatch(p.basename(entity.path))) {
          dates.add(p.basename(entity.path));
        }
      }
    }
    final legacyRoot = Directory(
      p.join(root.path, DiaryAttachmentMarkdown.attachmentsFolder),
    );
    if (await legacyRoot.exists()) {
      await for (final entity in legacyRoot.list(followLinks: false)) {
        if (entity is Directory &&
            _dateKeyPattern.hasMatch(p.basename(entity.path))) {
          dates.add(p.basename(entity.path));
        }
      }
    }
    return dates;
  }

  /// 迁移当天共享的附件目录（新旧两种布局都认）。
  Future<int> _migrateDayAttachments(String dateKey) async {
    final folders = <Directory>[
      Directory(
        p.join(
          repository.dataDirectory.path,
          dateKey,
          DiaryAttachmentMarkdown.attachmentsFolder,
        ),
      ),
      Directory(
        p.join(
          repository.dataDirectory.path,
          DiaryAttachmentMarkdown.attachmentsFolder,
          dateKey,
        ),
      ),
    ];

    final rewrites = <String, String>{};
    final imported = <File>[];
    for (var index = 0; index < folders.length; index++) {
      final folder = folders[index];
      // 0 = 目录布局（链接相对当天目录），1 = 旧布局（链接里带日期段）。
      final legacyLayout = index == 1;
      if (!await folder.exists()) {
        continue;
      }
      await for (final entity in folder.list(followLinks: false)) {
        if (entity is! File) {
          continue;
        }
        final name = p.basename(entity.path);
        final itemId = await importFile(entity.path);
        if (itemId == null) {
          continue;
        }
        imported.add(entity);
        _registerDayRewrites(
          rewrites,
          dateKey,
          name,
          itemId,
          legacyLayout: legacyLayout,
        );
      }
    }

    if (rewrites.isEmpty) {
      return 0;
    }
    await _rewriteDayContents(dateKey, rewrites);
    for (final file in imported) {
      await _deleteQuietly(file);
    }
    for (final folder in folders) {
      await _pruneDirectory(folder);
    }
    // 旧布局的根目录 `attachments/` 空了也一起清掉。
    await _pruneDirectory(
      Directory(
        p.join(
          repository.dataDirectory.path,
          DiaryAttachmentMarkdown.attachmentsFolder,
        ),
      ),
    );
    return imported.length;
  }

  /// 登记一条链接改写；同一份文件只登记它所在布局的那一种形态，
  /// 避免两种布局存在同名文件时互相覆盖成对方的 id。
  void _registerDayRewrites(
    Map<String, String> rewrites,
    String dateKey,
    String name,
    String itemId, {
    required bool legacyLayout,
  }) {
    final target = DiaryAttachmentMarkdown.libraryTarget(itemId);
    final encoded = _encodeSegment(name);
    final names = encoded == name ? <String>[name] : <String>[name, encoded];
    for (final variant in names) {
      final path = legacyLayout
          ? '${DiaryAttachmentMarkdown.attachmentsFolder}/$dateKey/$variant'
          : '${DiaryAttachmentMarkdown.attachmentsFolder}/$variant';
      rewrites[path] = target;
    }
  }

  /// 把当天所有页正文里的附件链接改写掉。
  ///
  /// 页正文在磁盘上相对页目录（`attachments/<file>`），所以直接改页文件；
  /// 旧布局的主文件与平铺文件也一并处理，避免漏掉尚未迁移的那天。
  Future<void> _rewriteDayContents(
    String dateKey,
    Map<String, String> rewrites,
  ) async {
    final dayDirectory = Directory(
      p.join(repository.dataDirectory.path, dateKey),
    );
    final pagesDirectory = Directory(
      p.join(dayDirectory.path, DiaryPageFile.pagesDirectoryName),
    );
    if (await pagesDirectory.exists()) {
      await for (final entity in pagesDirectory.list(followLinks: false)) {
        if (entity is! Directory) {
          continue;
        }
        await _rewriteFile(
          File(p.join(entity.path, DiaryPageFile.contentFileName)),
          rewrites,
        );
      }
    }
    await _rewriteFile(
      File(p.join(dayDirectory.path, '$dateKey.md')),
      rewrites,
    );
    await _rewriteFile(
      File(p.join(repository.dataDirectory.path, '$dateKey.md')),
      rewrites,
    );
  }

  static Future<void> _rewriteFile(
    File file,
    Map<String, String> rewrites,
  ) async {
    if (!await file.exists()) {
      return;
    }
    final raw = await file.readAsString();
    final updated = DiaryAttachmentMarkdown.applyTargetRewrites(raw, rewrites);
    if (updated != raw) {
      await writeStringAtomically(file, updated);
    }
  }

  /// 迁移碎片私有附件：链接在 `content.md` 里相对碎片目录。
  Future<int> _migrateSegmentAttachments(String dateKey) async {
    final dayDirectory = Directory(
      p.join(repository.dataDirectory.path, dateKey),
    );
    if (!await dayDirectory.exists()) {
      return 0;
    }

    var migrated = 0;
    await for (final entity in dayDirectory.list(followLinks: false)) {
      if (entity is! Directory) {
        continue;
      }
      // 新布局：页私有附件在 `pages/<页 id>/attachments/`；旧布局直接在
      // 碎片目录里，两处都扫一遍，迁移未跑完的那天也能收掉。
      if (p.basename(entity.path) == DiaryPageFile.pagesDirectoryName) {
        await for (final page in entity.list(followLinks: false)) {
          if (page is! Directory) {
            continue;
          }
          migrated += await _migrateOwnerAttachments(page);
        }
        continue;
      }
      migrated += await _migrateOwnerAttachments(entity);
    }
    return migrated;
  }

  /// 迁移一个页目录（或旧碎片目录）里的私有附件，并改写它的主文档。
  Future<int> _migrateOwnerAttachments(Directory owner) async {
    final attachments = Directory(
      p.join(owner.path, DiaryAttachmentMarkdown.attachmentsFolder),
    );
    if (!await attachments.exists()) {
      return 0;
    }

    final rewrites = <String, String>{};
    final imported = <File>[];
    await for (final child in attachments.list(followLinks: false)) {
      if (child is! File) {
        continue;
      }
      final name = p.basename(child.path);
      final itemId = await importFile(child.path);
      if (itemId == null) {
        continue;
      }
      imported.add(child);
      final target = DiaryAttachmentMarkdown.libraryTarget(itemId);
      final encoded = _encodeSegment(name);
      rewrites['${DiaryAttachmentMarkdown.attachmentsFolder}/$name'] = target;
      if (encoded != name) {
        rewrites['${DiaryAttachmentMarkdown.attachmentsFolder}/$encoded'] =
            target;
      }
    }
    if (imported.isEmpty) {
      return 0;
    }

    final contentFile = File(
      p.join(owner.path, DiarySegmentFile.contentFileName),
    );
    if (await contentFile.exists()) {
      final raw = await contentFile.readAsString();
      final updated = DiaryAttachmentMarkdown.applyTargetRewrites(
        raw,
        rewrites,
      );
      if (updated != raw) {
        await writeStringAtomically(contentFile, updated);
      }
    }
    for (final file in imported) {
      await _deleteQuietly(file);
    }
    await _pruneDirectory(attachments);
    return imported.length;
  }

  static String _encodeSegment(String name) {
    return Uri.encodeComponent(name)
        .replaceAll('(', '%28')
        .replaceAll(')', '%29');
  }

  static Future<void> _pruneDirectory(Directory directory) async {
    if (!await directory.exists()) {
      return;
    }
    var empty = true;
    await for (final _ in directory.list(followLinks: false)) {
      empty = false;
      break;
    }
    if (!empty) {
      return;
    }
    try {
      await directory.delete();
    } on FileSystemException {
      // 目录被占用时保留，不影响功能。
    }
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException {
      // 删不掉就留到下次迁移再试：文件已在资料库里，正文也已改写。
    }
  }
}

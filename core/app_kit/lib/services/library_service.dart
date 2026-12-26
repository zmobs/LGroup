import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../data/library_database.dart';
import '../data/library_media_types.dart';
import '../data/library_type_rules.dart';
import '../models/library_bucket.dart';
import '../models/library_group.dart';
import '../models/library_item.dart';
import 'library/library_migration.dart';
import 'library/library_reference_index.dart';
import 'library/library_reference_scanner.dart';

/// 一次导入的汇总。
class LibraryImportResult {
  const LibraryImportResult({
    this.added = 0,
    this.duplicates = 0,
    this.skipped = 0,
    this.failed = 0,
    this.items = const <LibraryItem>[],
    this.errors = const <String>[],
  });

  final int added;
  final int duplicates;
  final int skipped;
  final int failed;

  /// 成功导入或命中去重的条目，供日记立即写引用。
  final List<LibraryItem> items;
  final List<String> errors;

  bool get hasChanges => added > 0 || duplicates > 0;

  String get summaryText {
    final parts = <String>[];
    if (added > 0) {
      parts.add('已加入 $added 个');
    }
    if (duplicates > 0) {
      parts.add('跳过重复 $duplicates 个');
    }
    if (skipped > 0) {
      parts.add('忽略 $skipped 个');
    }
    if (failed > 0) {
      parts.add('失败 $failed 个');
    }
    return parts.isEmpty ? '没有可导入的文件' : parts.join('，');
  }
}

class LibraryException implements Exception {
  const LibraryException(this.message);

  final String message;

  @override
  String toString() => message;
}

class LibraryItemReferencedException extends LibraryException {
  LibraryItemReferencedException(this.locations)
    : super('有 ${locations.length} 处日记引用这个文件，请先移除引用');

  final List<DiaryReferenceLocation> locations;
}

/// 资料库：四个分类桶共用一个物理对象库与一棵文件夹树。
///
/// 桶由后缀规则决定（见 [LibraryTypeRules]），文件夹只做组织、跨桶共享，
/// 日记引用是按需扫描出来的派生视图。
class LibraryService extends ChangeNotifier {
  LibraryService({required this.dataDirectory});

  static const int maxFileBytes = 200 * 1024 * 1024;

  static LibraryService? _shared;
  static int _idSeed = 0;

  static LibraryService sharedFor(Directory dataDirectory) {
    final existing = _shared;
    if (existing != null &&
        p.equals(existing.dataDirectory.path, dataDirectory.path)) {
      return existing;
    }
    if (existing != null) {
      unawaited(existing.close());
    }
    _shared = LibraryService(dataDirectory: dataDirectory);
    return _shared!;
  }

  final Directory dataDirectory;

  late final LibraryDatabase _database = LibraryDatabase(_libraryDirectory);
  final LibraryReferenceIndexCache _referenceCache =
      LibraryReferenceIndexCache();
  LibraryReferenceIndex? _references;
  Future<void>? _initializing;

  Directory get _libraryDirectory =>
      Directory(p.join(dataDirectory.path, 'library'));

  Directory get objectsDirectory =>
      Directory(p.join(_libraryDirectory.path, 'objects'));

  Directory get diaryDirectory =>
      Directory(p.join(dataDirectory.path, 'diary'));

  String get databasePath => p.join(_libraryDirectory.path, 'library.db');

  Future<void> ensureReady() {
    final pending = _initializing;
    if (pending != null) {
      return pending;
    }
    final future = _initialize();
    _initializing = future;
    return future;
  }

  Future<void> _initialize() async {
    try {
      await LibraryMigrator.ensure(dataDirectory);
      await _database.open();
    } catch (error, stackTrace) {
      _initializing = null;
      AppLogger.instance.error(
        'Library',
        '资料库初始化失败',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  Future<void> close() async {
    await _database.close();
    _initializing = null;
  }

  // ---------------------------------------------------------------------------
  // 查询
  // ---------------------------------------------------------------------------

  Future<List<LibraryItem>> allItems() async {
    await ensureReady();
    return _database.allItems();
  }

  Future<List<LibraryItem>> itemsForBucket(LibraryBucket bucket) async {
    final items = await allItems();
    return [
      for (final item in items)
        if (item.bucket == bucket) item,
    ];
  }

  Future<LibraryItem?> itemById(String id) async {
    await ensureReady();
    return _database.itemById(id);
  }

  Future<LibraryItem?> itemForSourcePath(String path) async {
    await ensureReady();
    return _database.itemBySourcePath(p.normalize(p.absolute(path)));
  }

  /// 这个路径对应的文件是否已经在资料库里。
  Future<bool> containsPath(String path) async =>
      await itemForSourcePath(path) != null;

  /// 按当前规则算出的目标分类（不要求文件已入库）。
  Future<LibraryBucket> bucketForPath(String path) async {
    final rules = await typeRules();
    return rules.bucketForFileName(p.basename(path));
  }

  Future<LibraryTypeRules> typeRules() async {
    await ensureReady();
    return _database.typeRules();
  }

  Future<int> countItemsForExtension(String extension) async {
    await ensureReady();
    return _database.countItemsForExtension(
      LibraryTypeRules.normalizeExtension(extension),
    );
  }

  Future<List<LibraryGroup>> folders() async {
    await ensureReady();
    return _database.allGroups();
  }

  Future<LibraryGroup?> folderById(String id) async {
    await ensureReady();
    return _database.groupById(id);
  }

  /// 文件夹自身的 id 加上所有后代 id。
  Future<Set<String>> folderWithDescendants(String folderId) async {
    final result = <String>{folderId};
    final queue = <String>[folderId];
    while (queue.isNotEmpty) {
      final parent = queue.removeAt(0);
      for (final child in await _database.childFolderIds(parent)) {
        if (result.add(child)) {
          queue.add(child);
        }
      }
    }
    return result;
  }

  /// 文件夹内容：自身 + 所有子文件夹，不区分分类桶。
  Future<List<LibraryItem>> itemsForFolder(String folderId) async {
    await ensureReady();
    final folderIds = await folderWithDescendants(folderId);
    final items = await allItems();
    return [
      for (final item in items)
        if (item.folderId != null && folderIds.contains(item.folderId)) item,
    ];
  }

  // ---------------------------------------------------------------------------
  // 导入
  // ---------------------------------------------------------------------------

  Future<LibraryImportResult> importForDiary(Iterable<String> paths) {
    return importPaths(paths, sourceKind: 'diary');
  }

  Future<LibraryImportResult> importPaths(
    Iterable<String> paths, {
    String? folderId,
    String sourceKind = 'file',
  }) async {
    await ensureReady();
    if (folderId != null && await _database.groupById(folderId) == null) {
      throw const LibraryException('目标文件夹不存在');
    }
    final rules = await typeRules();
    final targetFolderId = folderId;

    var added = 0;
    var duplicates = 0;
    var skipped = 0;
    var failed = 0;
    var changed = false;
    final imported = <LibraryItem>[];
    final errors = <String>[];

    Future<void> handleFile(String path, String kind) async {
      try {
        final outcome = await _importFile(
          path,
          rules: rules,
          folderId: targetFolderId,
          sourceKind: kind,
        );
        switch (outcome.status) {
          case _ImportStatus.added:
            added++;
            imported.add(outcome.item!);
            changed = true;
          case _ImportStatus.duplicate:
            duplicates++;
            imported.add(outcome.item!);
            if (outcome.changedFolder) {
              changed = true;
            }
          case _ImportStatus.skipped:
            skipped++;
            if (outcome.message != null) {
              errors.add('${p.basename(path)}：${outcome.message}');
            }
          case _ImportStatus.failed:
            failed++;
            errors.add('${p.basename(path)}：${outcome.message ?? '导入失败'}');
        }
      } catch (error, stackTrace) {
        failed++;
        errors.add('${p.basename(path)}：$error');
        AppLogger.instance.error(
          'Library',
          '导入文件失败：$path',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }

    for (final path in paths) {
      try {
        final type = await FileSystemEntity.type(path, followLinks: false);
        if (type == FileSystemEntityType.directory) {
          await for (final entity in Directory(
            path,
          ).list(recursive: true, followLinks: false)) {
            if (entity is File) {
              await handleFile(entity.path, 'directory');
            }
          }
        } else if (type == FileSystemEntityType.file) {
          await handleFile(path, sourceKind);
        } else {
          skipped++;
        }
      } catch (error, stackTrace) {
        failed++;
        errors.add('$path：$error');
        AppLogger.instance.warn(
          'Library',
          '读取导入路径失败：$path',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }

    final result = LibraryImportResult(
      added: added,
      duplicates: duplicates,
      skipped: skipped,
      failed: failed,
      items: imported,
      errors: errors,
    );
    AppLogger.instance.info('Library', '导入完成：${result.summaryText}');
    if (changed) {
      notifyListeners();
    }
    return result;
  }

  Future<_ImportOutcome> _importFile(
    String path, {
    required LibraryTypeRules rules,
    required String? folderId,
    required String sourceKind,
  }) async {
    final source = File(path);
    if (!await source.exists()) {
      return const _ImportOutcome.failed('文件不存在');
    }
    final stat = await source.stat();
    if (stat.size <= 0) {
      return const _ImportOutcome.skipped('空文件');
    }
    if (stat.size > maxFileBytes) {
      return const _ImportOutcome.skipped('超过 200 MB');
    }

    final normalized = p.normalize(p.absolute(path));
    if (isInsideLibrary(normalized)) {
      return const _ImportOutcome.skipped('文件已经在资料库中');
    }

    final extension = LibraryTypeRules.extensionOfFileName(path);
    final bucket = rules.bucketForExtension(extension);
    final kind = LibraryMediaTypes.kindForPath(path);

    final digest = await sha256.bind(source.openRead()).first;
    final hash = digest.toString();
    final existing = await _database.itemBySha256(hash);
    if (existing != null) {
      var changedFolder = false;
      if (folderId != null && existing.folderId != folderId) {
        await _database.updateItem(existing.copyWith(folderId: folderId));
        changedFolder = true;
      }
      return _ImportOutcome.duplicate(existing, changedFolder: changedFolder);
    }

    final savedExtension = LibraryMediaTypes.extensionForSave(path);
    final relativePath = p.posix.join(
      'objects',
      hash.substring(0, 2),
      hash.substring(2, 4),
      '$hash$savedExtension',
    );
    final target = File(absolutePathForRelative(relativePath));
    await _copyIntoLibrary(source, target, stat.size);

    final now = DateTime.now().millisecondsSinceEpoch;
    final item = LibraryItem(
      id: _newId(),
      bucket: bucket,
      extension: extension,
      mediaKind: kind,
      sha256: hash,
      fileName: p.basename(path),
      relativePath: relativePath,
      mime: LibraryMediaTypes.mimeForPath(path),
      sizeBytes: stat.size,
      takenAt: stat.modified.millisecondsSinceEpoch,
      importedAt: now,
      sourcePath: normalized,
      sourceKind: sourceKind,
      folderId: folderId,
    );
    try {
      await _database.insertItem(item);
    } catch (error, stackTrace) {
      // 并发导入同一内容时唯一索引会冲突，退回复用已有条目。
      final raced = await _database.itemBySha256(hash);
      if (raced == null) {
        rethrow;
      }
      AppLogger.instance.warn(
        'Library',
        '并发导入命中已有条目：$path',
        error: error,
        stackTrace: stackTrace,
      );
      return _ImportOutcome.duplicate(raced);
    }
    return _ImportOutcome.added(item);
  }

  Future<void> _copyIntoLibrary(File source, File target, int size) async {
    await target.parent.create(recursive: true);
    if (await target.exists()) {
      if (await target.length() == size) {
        return;
      }
      throw const LibraryException('资料库目标文件已存在且大小不一致');
    }
    final temp = File(
      p.join(
        objectsDirectory.path,
        '.tmp-${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    try {
      await source.copy(temp.path);
      if (await temp.length() != size) {
        throw const LibraryException('复制后的文件大小不一致');
      }
      await temp.rename(target.path);
    } catch (error) {
      try {
        if (await temp.exists()) {
          await temp.delete();
        }
      } catch (_) {}
      if (error is LibraryException) {
        rethrow;
      }
      throw LibraryException('无法复制文件：$error');
    }
  }

  String absolutePathForRelative(String relativePath) {
    return p.joinAll([_libraryDirectory.path, ...relativePath.split('/')]);
  }

  String absolutePathOf(LibraryItem item) {
    return absolutePathForRelative(item.relativePath);
  }

  bool isInsideLibrary(String path) {
    final normalized = p.normalize(p.absolute(path));
    final root = p.normalize(p.absolute(objectsDirectory.path));
    return p.isWithin(root, normalized) || p.equals(root, normalized);
  }

  // ---------------------------------------------------------------------------
  // 分类规则
  // ---------------------------------------------------------------------------

  /// 改一条后缀的归类，返回一起搬走的条目数。
  Future<int> setTypeRule(String extension, LibraryBucket bucket) async {
    await ensureReady();
    final normalized = LibraryTypeRules.normalizeExtension(extension);
    if (!LibraryTypeRules.isValidExtensionFormat(normalized)) {
      throw const LibraryException('后缀格式不正确');
    }
    if (LibraryTypeRules.isLockedExtension(normalized)) {
      throw const LibraryException('图片和视频的归类是固定的');
    }
    final moved = await _database.applyTypeRule(
      LibraryTypeRule(extension: normalized, bucket: bucket),
    );
    await _bumpRulesRevision();
    notifyListeners();
    return moved;
  }

  /// 恢复内置后缀的默认归类；自定义后缀则删除规则、回落到其他附件。
  Future<int> resetTypeRule(String extension) async {
    final normalized = LibraryTypeRules.normalizeExtension(extension);
    if (!LibraryTypeRules.isBuiltinExtension(normalized)) {
      return deleteTypeRule(normalized);
    }
    return setTypeRule(
      normalized,
      LibraryTypeRules.builtinBucketFor(normalized),
    );
  }

  /// 删除自定义后缀规则，条目回落到其他附件。
  Future<int> deleteTypeRule(String extension) async {
    await ensureReady();
    final normalized = LibraryTypeRules.normalizeExtension(extension);
    if (LibraryTypeRules.isBuiltinExtension(normalized) ||
        LibraryTypeRules.isLockedExtension(normalized)) {
      throw const LibraryException('内置后缀不能删除规则');
    }
    final moved = await _database.removeTypeRule(normalized);
    await _bumpRulesRevision();
    notifyListeners();
    return moved;
  }

  Future<void> _bumpRulesRevision() async {
    final raw = await _database.readMeta('type_rules_revision');
    final current = int.tryParse(raw ?? '') ?? 0;
    await _database.writeMeta('type_rules_revision', '${current + 1}');
  }

  // ---------------------------------------------------------------------------
  // 文件夹
  // ---------------------------------------------------------------------------

  Future<LibraryGroup> createGroup({
    required String name,
    String note = '',
    String? coverItemId,
    String? parentId,
  }) async {
    await ensureReady();
    final trimmed = _validatedGroupName(name);
    if (parentId != null) {
      final parent = await _database.groupById(parentId);
      if (parent == null) {
        throw const LibraryException('父文件夹不存在');
      }
    }
    final siblings = [
      for (final group in await _database.allGroups())
        if (group.parentId == parentId) group,
    ];
    if (siblings.any(
      (group) => group.name.toLowerCase() == trimmed.toLowerCase(),
    )) {
      throw const LibraryException('同一层级已有同名文件夹');
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final group = LibraryGroup(
      id: _newId(),
      name: trimmed,
      note: note.trim(),
      coverItemId: coverItemId,
      sortOrder: siblings.length,
      createdAt: now,
      updatedAt: now,
      parentId: parentId,
    );
    await _database.insertGroup(group);
    notifyListeners();
    return group;
  }

  Future<void> updateGroup(
    LibraryGroup group, {
    String? name,
    String? note,
    String? coverItemId,
    bool clearCover = false,
  }) async {
    final siblings = [
      for (final other in await _database.allGroups())
        if (other.parentId == group.parentId) other,
    ];
    final trimmed = name == null ? group.name : _validatedGroupName(name);
    if (siblings.any(
      (other) =>
          other.id != group.id &&
          other.name.toLowerCase() == trimmed.toLowerCase(),
    )) {
      throw const LibraryException('同一层级已有同名文件夹');
    }
    final updated = group.copyWith(
      name: trimmed,
      note: note?.trim(),
      coverItemId: coverItemId,
      clearCover: clearCover,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await _database.updateGroup(updated);
    notifyListeners();
  }

  Future<void> deleteGroup(LibraryGroup group) async {
    if ((await _database.childFolderIds(group.id)).isNotEmpty) {
      throw const LibraryException('请先删除子文件夹');
    }
    await _database.deleteGroup(group.id);
    notifyListeners();
  }

  /// 更新条目元数据（名称 / 备注 / 收藏）；文件本体与归属桶不变。
  Future<LibraryItem> updateItem(LibraryItem item) async {
    await ensureReady();
    await _database.updateItem(item);
    notifyListeners();
    return item;
  }

  Future<void> moveItemsToFolder(
    String? folderId,
    Iterable<String> itemIds,
  ) async {
    await ensureReady();
    if (folderId != null) {
      final folder = await _database.groupById(folderId);
      if (folder == null) {
        throw const LibraryException('目标文件夹不存在');
      }
    }
    for (final itemId in itemIds) {
      final item = await _database.itemById(itemId);
      if (item == null) {
        continue;
      }
      await _database.updateItem(
        item.copyWith(folderId: folderId, clearFolder: folderId == null),
      );
    }
    notifyListeners();
  }

  String _validatedGroupName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const LibraryException('文件夹名不能为空');
    }
    if (trimmed.length > 40) {
      throw const LibraryException('文件夹名不能超过 40 个字符');
    }
    return trimmed;
  }

  // ---------------------------------------------------------------------------
  // 引用与删除
  // ---------------------------------------------------------------------------

  /// 刷新并返回日记引用索引。
  Future<LibraryReferenceIndex> refreshReferences() async {
    await ensureReady();
    _references = await _referenceCache.build(diaryDirectory);
    return _references!;
  }

  LibraryReferenceIndex? get references => _references;

  Future<List<DiaryReferenceLocation>> referencesFor(String itemId) {
    return LibraryReferenceScanner.forItem(diaryDirectory, itemId);
  }

  Future<void> deleteItem(LibraryItem item) async {
    final references = await referencesFor(item.id);
    if (references.isNotEmpty) {
      throw LibraryItemReferencedException(references);
    }
    final file = File(absolutePathOf(item));
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException catch (error) {
      throw LibraryException('无法删除文件：${error.message}');
    }
    await _database.deleteItem(item.id);
    notifyListeners();
  }

  static String _newId() {
    final random = math.Random.secure();
    final buffer = StringBuffer();
    for (var i = 0; i < 16; i++) {
      buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return '${buffer.toString()}${(_idSeed++).toRadixString(16)}';
  }
}

enum _ImportStatus { added, duplicate, skipped, failed }

class _ImportOutcome {
  const _ImportOutcome._(
    this.status,
    this.item, {
    this.message,
    this.changedFolder = false,
  });

  const _ImportOutcome.added(LibraryItem item)
    : this._(_ImportStatus.added, item);

  const _ImportOutcome.duplicate(LibraryItem item, {bool changedFolder = false})
    : this._(_ImportStatus.duplicate, item, changedFolder: changedFolder);

  const _ImportOutcome.skipped(String message)
    : this._(_ImportStatus.skipped, null, message: message);

  const _ImportOutcome.failed(String message)
    : this._(_ImportStatus.failed, null, message: message);

  final _ImportStatus status;
  final LibraryItem? item;
  final String? message;
  final bool changedFolder;
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../data/library_database.dart';
import '../data/library_media_types.dart';
import '../data/library_type_rules.dart';
import '../data/workspace_database.dart';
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

  /// 插件私有沙盒的根目录：每个插件一个独立子目录，存放它自己的条目文件。
  Directory get pluginsDirectory =>
      Directory(p.join(_libraryDirectory.path, 'plugins'));

  /// 插件 id 到沙盒目录名的稳定映射：只允许安全字符，含特殊字符时追加哈希避免碰撞。
  static String pluginDirectoryName(String pluginId) {
    final trimmed = pluginId.trim();
    if (trimmed.isEmpty) {
      return '';
    }
    final safe = trimmed.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (safe == trimmed && !safe.startsWith('.')) {
      return safe;
    }
    final hash = sha256
        .convert(utf8.encode(trimmed))
        .toString()
        .substring(0, 12);
    return '${safe}_$hash';
  }

  Directory pluginSandboxDirectory(String pluginId) {
    final name = pluginDirectoryName(pluginId);
    return Directory(p.join(pluginsDirectory.path, name));
  }

  /// 确保插件的私有沙盒目录已创建（在用户授权该插件使用资料库后调用）。
  Future<Directory> ensurePluginSandbox(String pluginId) async {
    final name = pluginDirectoryName(pluginId);
    if (name.isEmpty) {
      throw const LibraryException('缺少插件身份，无法创建沙盒目录');
    }
    final sandbox = Directory(p.join(pluginsDirectory.path, name));
    await Directory(p.join(sandbox.path, 'objects')).create(recursive: true);
    return sandbox;
  }

  Directory get diaryDirectory =>
      Directory(p.join(dataDirectory.path, 'diary'));

  String get databasePath => WorkspaceDatabase.fileFor(_libraryDirectory).path;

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
      final database = await _database.open();
      await LibraryMigrator.ensureWorkspaceAlbum(dataDirectory, database);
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

  /// 全部条目；默认只返回共享条目，插件私有条目需要通过
  /// [includePrivate] 显式包含（仅插件调用自己的资料库接口时使用）。
  Future<List<LibraryItem>> allItems({bool includePrivate = false}) async {
    await ensureReady();
    final items = await _database.allItems();
    if (includePrivate) {
      return items;
    }
    return [
      for (final item in items)
        if (item.isShared) item,
    ];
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

  /// 导入文件。
  ///
  /// [sourceKind] 为 `plugin:<pluginId>` 且未显式指定时，默认以该插件私有
  /// （`visibility: private`）导入到其沙盒目录；其他来源默认进入共享资料库。
  Future<LibraryImportResult> importPaths(
    Iterable<String> paths, {
    String? folderId,
    String sourceKind = 'file',
    String? ownerPlugin,
    LibraryItemVisibility? visibility,
  }) async {
    await ensureReady();
    if (folderId != null && await _database.groupById(folderId) == null) {
      throw const LibraryException('目标文件夹不存在');
    }
    final rules = await typeRules();
    final targetFolderId = folderId;
    final inferredOwner = (ownerPlugin ?? '').trim().isNotEmpty
        ? ownerPlugin!.trim()
        : sourceKind.startsWith('plugin:')
        ? sourceKind.substring('plugin:'.length).trim()
        : '';
    final targetVisibility =
        visibility ??
        (inferredOwner.isNotEmpty
            ? LibraryItemVisibility.private
            : LibraryItemVisibility.shared);
    if (targetVisibility == LibraryItemVisibility.private &&
        inferredOwner.isNotEmpty) {
      await ensurePluginSandbox(inferredOwner);
    }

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
          ownerPlugin: targetVisibility == LibraryItemVisibility.private
              ? inferredOwner
              : '',
          visibility: targetVisibility,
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
    required String ownerPlugin,
    required LibraryItemVisibility visibility,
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
    final existing = await _findDuplicate(
      hash,
      ownerPlugin: ownerPlugin,
      visibility: visibility,
    );
    if (existing != null) {
      var changedFolder = false;
      if (folderId != null &&
          existing.isShared &&
          existing.folderId != folderId) {
        await _database.updateItem(existing.copyWith(folderId: folderId));
        changedFolder = true;
      }
      return _ImportOutcome.duplicate(existing, changedFolder: changedFolder);
    }

    final savedExtension = LibraryMediaTypes.extensionForSave(path);
    final relativePath = _relativePathFor(
      hash: hash,
      savedExtension: savedExtension,
      ownerPlugin: ownerPlugin,
      visibility: visibility,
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
      ownerPlugin: ownerPlugin,
      visibility: visibility,
    );
    try {
      await _database.insertItem(item);
    } catch (error, stackTrace) {
      // 并发导入同一内容时唯一索引会冲突，退回复用已有条目。
      final raced = await _findDuplicate(
        hash,
        ownerPlugin: ownerPlugin,
        visibility: visibility,
      );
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

  /// 查找同内容条目：私有导入先看共享资料库是否已有（复用，不改归属），
  /// 再看本插件沙盒；不会命中其他插件的私有条目。
  Future<LibraryItem?> _findDuplicate(
    String hash, {
    required String ownerPlugin,
    required LibraryItemVisibility visibility,
  }) async {
    if (visibility == LibraryItemVisibility.private && ownerPlugin.isNotEmpty) {
      final shared = await _database.itemBySha256(
        hash,
        visibility: LibraryItemVisibility.shared,
      );
      if (shared != null) {
        return shared;
      }
      return _database.itemBySha256(
        hash,
        ownerPlugin: ownerPlugin,
        visibility: LibraryItemVisibility.private,
      );
    }
    return _database.itemBySha256(
      hash,
      visibility: LibraryItemVisibility.shared,
    );
  }

  String _relativePathFor({
    required String hash,
    required String savedExtension,
    required String ownerPlugin,
    required LibraryItemVisibility visibility,
  }) {
    final shard = p.posix.join(
      hash.substring(0, 2),
      hash.substring(2, 4),
      '$hash$savedExtension',
    );
    if (visibility == LibraryItemVisibility.private && ownerPlugin.isNotEmpty) {
      return p.posix.join(
        'plugins',
        pluginDirectoryName(ownerPlugin),
        'objects',
        shard,
      );
    }
    return p.posix.join('objects', shard);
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
        target.parent.path,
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
    for (final directory in <Directory>[objectsDirectory, pluginsDirectory]) {
      final root = p.normalize(p.absolute(directory.path));
      if (p.isWithin(root, normalized) || p.equals(root, normalized)) {
        return true;
      }
    }
    return false;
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

  /// 把插件私有条目分享到资料库：文件从插件沙盒搬到共享对象库，条目变为 shared。
  /// 共享后其他声明了 library.shared 的插件可以只读访问，创建插件仍保留归属。
  Future<LibraryItem> shareItem(LibraryItem item, String pluginId) async {
    await ensureReady();
    if (!item.isPrivate) {
      throw const LibraryException('条目已经是共享状态');
    }
    if (!item.ownedByPlugin(pluginId)) {
      throw const LibraryException('只能分享本插件私有的条目');
    }
    final existing = await _database.itemBySha256(
      item.sha256,
      visibility: LibraryItemVisibility.shared,
    );
    if (existing != null && existing.id != item.id) {
      throw const LibraryException('共享资料库已有相同内容的条目');
    }
    final savedExtension = p.extension(item.relativePath);
    final sharedRelativePath = p.posix.join(
      'objects',
      item.sha256.substring(0, 2),
      item.sha256.substring(2, 4),
      '${item.sha256}$savedExtension',
    );
    await _moveItemFile(
      from: File(absolutePathOf(item)),
      to: File(absolutePathForRelative(sharedRelativePath)),
      sizeBytes: item.sizeBytes,
    );
    final updated = item.copyWith(
      visibility: LibraryItemVisibility.shared,
      relativePath: sharedRelativePath,
    );
    await _database.updateItem(updated);
    notifyListeners();
    return updated;
  }

  /// 把共享条目收回为插件私有：文件从共享对象库搬回插件沙盒目录。
  Future<LibraryItem> unshareItem(LibraryItem item, String pluginId) async {
    await ensureReady();
    if (!item.isShared) {
      throw const LibraryException('条目已经是私有状态');
    }
    if (!item.ownedByPlugin(pluginId)) {
      throw const LibraryException('只能收回由本插件分享的条目');
    }
    final sandboxRelativePath = _relativePathFor(
      hash: item.sha256,
      savedExtension: p.extension(item.relativePath),
      ownerPlugin: pluginId,
      visibility: LibraryItemVisibility.private,
    );
    await ensurePluginSandbox(pluginId);
    await _moveItemFile(
      from: File(absolutePathOf(item)),
      to: File(absolutePathForRelative(sandboxRelativePath)),
      sizeBytes: item.sizeBytes,
    );
    final updated = item.copyWith(
      visibility: LibraryItemVisibility.private,
      relativePath: sandboxRelativePath,
    );
    await _database.updateItem(updated);
    notifyListeners();
    return updated;
  }

  Future<void> _moveItemFile({
    required File from,
    required File to,
    required int sizeBytes,
  }) async {
    if (!await from.exists()) {
      throw const LibraryException('条目文件已不在资料库');
    }
    await to.parent.create(recursive: true);
    if (await to.exists()) {
      if (await to.length() != sizeBytes) {
        throw const LibraryException('目标位置已存在同名且大小不一致的文件');
      }
      await from.delete();
      return;
    }
    try {
      await from.rename(to.path);
    } on FileSystemException {
      await from.copy(to.path);
      await from.delete();
    }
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

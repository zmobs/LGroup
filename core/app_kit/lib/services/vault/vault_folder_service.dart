import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import '../../data/app_paths.dart';
import '../../data/vault_folder_repository.dart';
import '../../models/vault_folder.dart';
import 'agent_doc.dart';
import 'vault_folder_cipher.dart';
import 'vault_folder_sync.dart';
import 'vault_manifest.dart';
import 'vault_workspace_link.dart';

/// 托管文件夹的完整生命周期：导入、按需进入明文阶段、轮询同步、到期/锁定清理。
///
/// 保险箱解锁时只读取 registry 与加密 manifest 的元数据（名称 / slug / 文件数），
/// 不会解密出任何文件或建立工作目录。用户为某个文件夹手动触发「进入明文」后，
/// 才把密文解密到工作目录并建立 `by-name/<slug>` 别名；倒计时（默认 60 分钟）
/// 到期、用户点「立即加密」或锁箱时，强制同步落盘并删除明文目录。
class VaultFolderService extends ChangeNotifier {
  VaultFolderService({
    required this.paths,
    required this.masterPassword,
    this.pollInterval = const Duration(seconds: 2),
    this.keepPreviousVersion = true,
    this.plaintextDuration = const Duration(minutes: 60),
    this.expiryCheckInterval = const Duration(seconds: 1),
    DateTime Function()? now,
  }) : _repository = VaultFolderRepository(paths),
       _now = now ?? DateTime.now;

  final AppPaths paths;
  final String masterPassword;
  final Duration pollInterval;
  final bool keepPreviousVersion;

  /// 手动进入明文阶段后的默认有效期（倒计时）。
  final Duration plaintextDuration;

  /// 检查明文阶段是否到期的周期；按墙上时钟判断，系统睡眠恢复后也能及时收口。
  final Duration expiryCheckInterval;

  final DateTime Function() _now;
  final VaultFolderRepository _repository;

  final List<VaultFolder> _folders = [];
  final Map<String, VaultFolderSync> _mounted = {};
  final Map<String, DateTime> _plaintextUntil = {};
  final Map<String, String> _aliases = {};
  final Map<String, int> _fileCounts = {};
  final Map<String, String> _slugOwners = <String, String>{};
  Timer? _expiryTimer;
  bool _shutdown = false;

  List<VaultFolder> get folders => List<VaultFolder>.unmodifiable(_folders);

  VaultFolder? folderById(String id) {
    for (final folder in _folders) {
      if (folder.id == id) {
        return folder;
      }
    }
    return null;
  }

  bool get isMounted => _mounted.isNotEmpty;

  int fileCountFor(String id) {
    final sync = _mounted[id];
    if (sync != null) {
      return sync.files.length;
    }
    return _fileCounts[id] ?? 0;
  }

  /// 交给 agent / CLI 的稳定路径；没进入明文阶段或没建成别名时为 null。
  String? aliasPathFor(String id) => _aliases[id];

  /// 真实工作目录（别名指向它）。
  String workspacePathFor(String id) => _workspaceDirectory(id).path;

  /// 复制给外部使用时优先用稳定路径。
  String pathFor(String id) => _aliases[id] ?? workspacePathFor(id);

  /// 该文件夹是否处于明文阶段（工作目录与别名存在）。
  bool isMountedFolder(String id) => _mounted.containsKey(id);

  /// 默认明文阶段时长（界面文案用）。
  Duration get defaultPlaintextDuration => plaintextDuration;

  /// 明文阶段到期时间；未进入明文阶段时为 null。
  DateTime? plaintextUntilFor(String id) => _plaintextUntil[id];

  /// 明文阶段剩余时间；未进入明文阶段时为 null，已到期为 0。
  Duration? plaintextRemaining(String id) {
    final until = _plaintextUntil[id];
    if (until == null) {
      return null;
    }
    final remaining = until.difference(_now());
    return remaining.isNegative ? Duration.zero : remaining;
  }

  /// manifest 里全部相对路径，作为工作目录文件清单的真源。
  /// 未挂载时返回空集。
  Set<String> manifestPathsFor(String id) {
    final sync = _mounted[id];
    if (sync == null) {
      return const <String>{};
    }
    return {for (final file in sync.files) file.path};
  }

  /// 按显示名过滤文件夹凭据。
  ///
  /// 只搜名称，不搜目录里的文件名：文件名在密文 manifest 里，解锁期间
  /// 虽然可读，但逐个扫会把「搜保险箱」变成「扫所有托管目录」。
  List<VaultFolder> searchFolders(String query) {
    final keyword = query.trim().toLowerCase();
    if (keyword.isEmpty) {
      return folders;
    }
    return [
      for (final folder in _folders)
        if (folder.name.toLowerCase().contains(keyword)) folder,
    ];
  }

  bool get hasPreviousVersions => _mounted.values.any(
    (sync) => sync.files.any((file) => file.previousObject != null),
  );

  /// 进程崩溃/强杀后工作目录可能残留；解锁前无条件清理。
  static Future<void> cleanupWorkspaces(Directory dataDirectory) async {
    final directory = Directory(p.join(dataDirectory.path, 'vault_workspaces'));
    try {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'VaultFolder',
        '清理工作目录残留失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 解锁时加载文件夹凭据列表与元数据（名称 / slug / 文件数）。
  ///
  /// 只解密各文件夹的加密 manifest 头部，不写任何明文文件、不建别名、
  /// 不启动同步轮询；明文只会在用户手动 [mountFolder] 后出现。
  Future<void> loadFolders() async {
    if (_shutdown) {
      return;
    }
    await cleanupWorkspaces(paths.dataDirectory);
    final loaded = await _repository.load();
    _folders
      ..clear()
      ..addAll(loaded);
    _aliases.clear();
    _plaintextUntil.clear();
    _slugOwners.clear();
    _fileCounts.clear();
    for (var index = 0; index < _folders.length; index++) {
      final folder = _folders[index];
      var name = folder.name;
      var slug = folder.slug;
      var fileCount = 0;
      VaultManifest? manifest;
      try {
        manifest = await _readManifest(folder);
        if (manifest != null) {
          if (manifest.name.isNotEmpty) {
            name = manifest.name;
          }
          if (manifest.slug.isNotEmpty) {
            slug = manifest.slug;
          }
          fileCount = manifest.files.length;
        }
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'VaultFolder',
          '读取文件夹凭据元数据失败：${folder.id}',
          error: error,
          stackTrace: stackTrace,
        );
      }
      if (slug.isEmpty) {
        slug = _allocateSlug(name.isEmpty ? folder.id : name, folder.id);
      } else {
        final owner = _slugOwners[slug.toLowerCase()];
        if (owner != null && owner != folder.id) {
          // 与旧数据补的 slug 撞名：重新分配，保证「slug 就是别名目录名」。
          slug = _allocateSlug(name.isEmpty ? folder.id : name, folder.id);
        } else {
          _slugOwners[slug.toLowerCase()] = folder.id;
        }
      }
      final updated = folder.copyWith(name: name, slug: slug);
      _folders[index] = updated;
      _fileCounts[folder.id] = fileCount;
      if (manifest != null &&
          (manifest.slug != slug || manifest.name != name)) {
        try {
          manifest.slug = slug;
          manifest.name = name;
          await _writeManifest(updated, manifest);
        } catch (error, stackTrace) {
          AppLogger.instance.warn(
            'VaultFolder',
            '回写文件夹凭据元数据失败：${folder.id}',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
    }
    notifyListeners();
  }

  /// 让某个文件夹进入明文阶段：解密工作目录、建立别名并开始倒计时。
  ///
  /// 默认 [plaintextDuration]（60 分钟）；到期自动 [lockFolder]。
  /// 已在明文阶段时直接返回（不重置倒计时）。
  Future<void> mountFolder(String id, {Duration? duration}) async {
    if (_shutdown) {
      return;
    }
    final folder = folderById(id);
    if (folder == null) {
      throw StateError('找不到文件夹凭据：$id');
    }
    if (_mounted.containsKey(id)) {
      return;
    }
    await paths.vaultWorkspacesDirectory.create(recursive: true);
    await _mount(folder);
    final activeDuration = duration ?? plaintextDuration;
    _plaintextUntil[id] = _now().add(
      activeDuration.isNegative ? Duration.zero : activeDuration,
    );
    _startExpiryWatch();
    AppLogger.instance.info(
      'VaultFolder',
      '文件夹凭据进入明文阶段：$id（${activeDuration.inMinutes} 分钟）',
    );
    notifyListeners();
  }

  Future<VaultFolder> importDirectory(String sourcePath, {String? name}) async {
    final source = Directory(p.normalize(p.absolute(sourcePath)));
    if (!await source.exists()) {
      throw const FileSystemException('源目录不存在');
    }
    if (AppPaths.isSameDirectory(source, paths.dataDirectory) ||
        p.isWithin(paths.dataDirectory.path, source.path)) {
      throw const FileSystemException('不能导入数据目录或它的子目录');
    }

    final fallbackName = p.basename(source.path);
    final displayName = name?.trim().isNotEmpty == true
        ? name!.trim()
        : fallbackName;
    // 稳定路径标识在导入时定下：之后改显示名不会动它，agent 手里的路径继续有效。
    final folderId = VaultFolder.newId();
    final slug = _allocateSlug(displayName, folderId);
    final folder = VaultFolder(
      id: folderId,
      salt: VaultFolder.newSalt(),
      createdAt: DateTime.now(),
      name: displayName,
      slug: slug,
    );
    final workspace = _workspaceDirectory(folder.id);
    final folderDirectory = _folderDirectory(folder.id);

    try {
      await workspace.create(recursive: true);
      await AppPaths.copyDirectory(source, workspace);
      final sync = await _createSync(folder);
      await sync.mount();
      await sync.setIdentity(name: displayName, slug: slug);
      await _publishWorkspace(folder.id, displayName, slug);
      await AgentDoc.writeTo(
        workspace,
        displayName,
        aliasPath: _aliases[folder.id],
      );
      await sync.syncNow(force: true);
      sync.start();
      _mounted[folder.id] = sync;
      _folders.add(folder);
      _fileCounts[folder.id] = sync.files.length;
      await _repository.save(_folders);
      AppLogger.instance.info(
        'VaultFolder',
        '已导入托管文件夹 $displayName（${folder.id}），'
            '稳定路径 ${_aliases[folder.id] ?? workspace.path}',
      );
      // 导入完成后立即收口回加密状态：明文只由用户手动触发。
      await lockFolder(folder.id);
      return folder;
    } catch (error) {
      final sync = _mounted.remove(folder.id);
      sync?.dispose();
      await _removeAlias(folder.id);
      await _deleteDirectoryQuietly(workspace);
      await _deleteDirectoryQuietly(folderDirectory);
      rethrow;
    }
  }

  /// 新建空文件夹凭据（不依赖临时源目录）。
  Future<VaultFolder> createFolder(String name) async {
    final displayName = name.trim();
    if (displayName.isEmpty) {
      throw ArgumentError.value(name, 'name', '文件夹凭据名称不能为空');
    }
    final folderId = VaultFolder.newId();
    final slug = _allocateSlug(displayName, folderId);
    final folder = VaultFolder(
      id: folderId,
      salt: VaultFolder.newSalt(),
      createdAt: DateTime.now(),
      name: displayName,
      slug: slug,
    );
    final workspace = _workspaceDirectory(folder.id);
    final folderDirectory = _folderDirectory(folder.id);
    try {
      await workspace.create(recursive: true);
      final sync = await _createSync(folder);
      await sync.mount();
      await sync.setIdentity(name: displayName, slug: slug);
      await _publishWorkspace(folder.id, displayName, slug);
      await AgentDoc.writeTo(
        workspace,
        displayName,
        aliasPath: _aliases[folder.id],
      );
      await sync.syncNow(force: true);
      sync.start();
      _mounted[folder.id] = sync;
      _folders.add(folder);
      _fileCounts[folder.id] = sync.files.length;
      await _repository.save(_folders);
      AppLogger.instance.info(
        'VaultFolder',
        '已新建文件夹凭据 $displayName（${folder.id}）',
      );
      // 新建完成后立即收口回加密状态：明文只由用户手动触发。
      await lockFolder(folder.id);
      return folder;
    } catch (error) {
      final sync = _mounted.remove(folder.id);
      sync?.dispose();
      await _removeAlias(folder.id);
      await _deleteDirectoryQuietly(workspace);
      await _deleteDirectoryQuietly(folderDirectory);
      rethrow;
    }
  }

  List<String> _safeRelativeSegments(String relativePath) {
    final raw = relativePath.trim().replaceAll('\\', '/');
    if (raw.isEmpty ||
        raw.startsWith('/') ||
        RegExp(r'^[A-Za-z]:').hasMatch(raw)) {
      throw ArgumentError.value(relativePath, 'relativePath', '必须是相对文件夹路径');
    }
    final segments = raw
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.isEmpty) {
      throw ArgumentError.value(relativePath, 'relativePath', '路径不能为空');
    }
    for (final segment in segments) {
      if (segment == '.' || segment == '..') {
        throw ArgumentError.value(
          relativePath,
          'relativePath',
          '路径不能包含 . 或 ..',
        );
      }
    }
    if (segments.length == 1 &&
        VaultFolderSync.appManagedFiles.contains(segments.first)) {
      throw ArgumentError.value(relativePath, 'relativePath', '不能覆盖应用管理的说明文件');
    }
    return segments;
  }

  /// 往文件夹凭据写入单个文件：复制进工作目录后立即同步密文。
  Future<void> putFile(
    String folderId,
    String sourcePath, {
    String? relativePath,
    bool overwrite = false,
  }) async {
    final sync = _mounted[folderId];
    if (sync == null) {
      throw StateError('文件夹凭据未挂载：$folderId');
    }
    final source = File(p.normalize(p.absolute(sourcePath)));
    if (!await source.exists()) {
      throw const FileSystemException('源文件不存在');
    }
    final targetRelative = relativePath?.trim().isNotEmpty == true
        ? relativePath!.trim()
        : p.basename(source.path);
    final segments = _safeRelativeSegments(targetRelative);
    final posixRelative = segments.join('/');
    final target = File(
      p.joinAll(<String>[workspacePathFor(folderId), ...segments]),
    );
    if (await target.exists() && !overwrite) {
      throw FileSystemException('目标文件已存在（加 --overwrite 覆盖）', target.path);
    }
    await target.parent.create(recursive: true);
    await source.copy(target.path);
    var synced = false;
    for (var attempt = 0; attempt < 8; attempt++) {
      await sync.syncNow(force: true);
      if (sync.files.any((file) => file.path == posixRelative)) {
        synced = true;
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
    if (!synced) {
      throw StateError('文件写入后同步密文失败：$posixRelative');
    }
    notifyListeners();
  }

  /// 列出文件夹凭据中的文件（来自密文 manifest，不依赖界面扫描）。
  ///
  /// 需要处于明文阶段：未进入时抛 [StateError]，避免把「锁定」误报成「空目录」。
  List<Map<String, Object?>> listFiles(String folderId) {
    final sync = _mounted[folderId];
    if (sync == null) {
      throw StateError('文件夹凭据未进入明文阶段：$folderId');
    }
    return <Map<String, Object?>>[
      for (final file in sync.files)
        <String, Object?>{
          'path': file.path,
          'size': file.size,
          'hasPrevious': file.previousObject != null,
        },
    ];
  }

  /// 读取文件夹凭据内的单个文件字节（解锁挂载期间的明文工作目录）。
  Future<List<int>> readFileBytes(String folderId, String relativePath) async {
    final sync = _mounted[folderId];
    if (sync == null) {
      throw StateError('文件夹凭据未挂载：$folderId');
    }
    final segments = _safeRelativeSegments(relativePath);
    final target = File(
      p.joinAll(<String>[workspacePathFor(folderId), ...segments]),
    );
    if (!await target.exists()) {
      throw FileSystemException('文件夹内不存在该文件', relativePath);
    }
    return target.readAsBytes();
  }

  /// 从文件夹凭据导出文件到本机路径（写前先确保工作目录与 manifest 一致）。
  Future<int> exportFile(
    String folderId,
    String relativePath,
    String outputPath,
  ) async {
    final bytes = await readFileBytes(folderId, relativePath);
    final out = File(p.normalize(p.absolute(outputPath)));
    await out.parent.create(recursive: true);
    await out.writeAsBytes(bytes, flush: true);
    return bytes.length;
  }

  Future<void> removeFolder(String id) async {
    await _removeAlias(id);
    _plaintextUntil.remove(id);
    final sync = _mounted.remove(id);
    if (sync != null) {
      try {
        await sync.lock();
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'VaultFolder',
          '移除前收尾同步失败：$id',
          error: error,
          stackTrace: stackTrace,
        );
      } finally {
        sync.dispose();
      }
    }
    await _deleteDirectoryQuietly(_workspaceDirectory(id));
    await _deleteDirectoryQuietly(_folderDirectory(id));
    _slugOwners.removeWhere((_, owner) => owner == id);
    _fileCounts.remove(id);
    _folders.removeWhere((folder) => folder.id == id);
    _stopExpiryWatchIfIdle();
    await _repository.save(_folders);
    notifyListeners();
  }

  /// 给文件夹凭据改显示名。
  ///
  /// 显示名只是给人看的别名：它不参与加密，也不决定稳定路径。改名后
  /// `by-name/<slug>` 保持不变，已经交给 agent 的路径继续有效。
  Future<void> renameFolder(String id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(name, 'name', '名称不能为空');
    }
    final index = _folders.indexWhere((folder) => folder.id == id);
    if (index < 0) {
      throw StateError('找不到托管文件夹 $id');
    }
    final current = _folders[index];
    if (current.name == trimmed) {
      return;
    }
    final sync = _mounted[id];
    if (sync != null) {
      await sync.setName(trimmed);
      _folders[index] = current.copyWith(name: trimmed);
      // 别名与稳定路径不动，只刷新工作目录里带名称的说明文件。
      await _writeWorkspaceInfo(
        id,
        trimmed,
        current.slug,
        _aliases[id],
        _workspaceDirectory(id),
      );
      await AgentDoc.writeTo(
        _workspaceDirectory(id),
        trimmed,
        aliasPath: _aliases[id],
      );
    } else {
      // 未进入明文阶段也能改名：只改加密 manifest 的元数据，不碰密文对象。
      await _renameManifestMetadata(current, trimmed);
      _folders[index] = current.copyWith(name: trimmed);
    }
    AppLogger.instance.info(
      'VaultFolder',
      '已重命名托管文件夹 $id：${current.name} → $trimmed',
    );
    notifyListeners();
  }

  /// 把所有挂载中的工作目录强制提交一次。
  ///
  /// 备份读的是 `vault_folders/` 里的密文；如果 agent 刚写完、轮询还没提交，
  /// 直接备份会漏掉这些改动，所以 [BackupService] 在扫描前先调这里。
  /// 单个文件夹失败只记日志，不阻断备份。
  Future<void> flushAll() async {
    for (final sync in _mounted.values.toList()) {
      try {
        await sync.syncNow(force: true);
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'VaultFolder',
          '备份前强制同步失败：${sync.folderId}',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    notifyListeners();
  }

  Future<void> openWorkspace(String id) async {
    if (!_mounted.containsKey(id)) {
      throw StateError('文件夹凭据未进入明文阶段：$id');
    }
    final workspace = _workspaceDirectory(id);
    final target = _aliases[id] ?? workspace.path;
    try {
      if (Platform.isWindows) {
        await Process.start('explorer.exe', [
          target,
        ], mode: ProcessStartMode.detached);
      } else if (Platform.isMacOS) {
        await Process.start('open', [target], mode: ProcessStartMode.detached);
      } else {
        await Process.start('xdg-open', [
          target,
        ], mode: ProcessStartMode.detached);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'VaultFolder',
        '打开工作目录失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  List<String> previousPaths(String id) {
    final sync = _mounted[id];
    if (sync == null) {
      return const [];
    }
    return [
      for (final file in sync.files)
        if (file.previousObject != null) file.path,
    ];
  }

  Future<bool> restorePrevious(String id, String relativePath) async {
    final sync = _mounted[id];
    if (sync == null) {
      return false;
    }
    final restored = await sync.restorePrevious(relativePath);
    if (restored) {
      notifyListeners();
    }
    return restored;
  }

  /// 给当前处于明文阶段的文件夹续期：倒计时重置为 [duration]（默认 60 分钟）。
  ///
  /// 未进入明文阶段时抛 [StateError]；返回新的到期时间。
  Future<DateTime> extendPlaintext(String id, {Duration? duration}) async {
    if (_shutdown) {
      throw StateError('保险箱已锁定：$id');
    }
    if (!_mounted.containsKey(id)) {
      throw StateError('文件夹凭据未进入明文阶段：$id');
    }
    final active = duration ?? plaintextDuration;
    final until = _now().add(active.isNegative ? Duration.zero : active);
    _plaintextUntil[id] = until;
    _startExpiryWatch();
    AppLogger.instance.info(
      'VaultFolder',
      '文件夹凭据已续期：$id（${active.inMinutes} 分钟）',
    );
    notifyListeners();
    return until;
  }

  /// 结束某个文件夹的明文阶段：强制同步落盘、删别名与明文工作目录。
  ///
  /// 到期自动收口与用户点「立即加密」走同一条路径；未进入明文阶段时是空操作。
  Future<void> lockFolder(String id) async {
    _plaintextUntil.remove(id);
    final sync = _mounted.remove(id);
    if (sync != null) {
      try {
        await sync.lock();
        _fileCounts[id] = sync.files.length;
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'VaultFolder',
          '锁定托管文件夹失败：$id',
          error: error,
          stackTrace: stackTrace,
        );
      } finally {
        sync.dispose();
      }
      await _removeAlias(id);
      await _deleteDirectoryQuietly(_workspaceDirectory(id));
      AppLogger.instance.info('VaultFolder', '文件夹凭据已回到加密状态：$id');
    }
    _stopExpiryWatchIfIdle();
    notifyListeners();
  }

  Future<void> shutdown() async {
    if (_shutdown) {
      return;
    }
    _shutdown = true;
    _expiryTimer?.cancel();
    _expiryTimer = null;
    _plaintextUntil.clear();
    for (final sync in _mounted.values.toList()) {
      try {
        await sync.lock();
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'VaultFolder',
          '锁定托管文件夹失败：${sync.folderId}',
          error: error,
          stackTrace: stackTrace,
        );
      } finally {
        sync.dispose();
      }
    }
    _mounted.clear();
    _aliases.clear();
    await cleanupWorkspaces(paths.dataDirectory);
  }

  @override
  void dispose() {
    if (!_shutdown) {
      _shutdown = true;
      _expiryTimer?.cancel();
      _expiryTimer = null;
      for (final sync in _mounted.values) {
        sync.dispose();
      }
      _mounted.clear();
    }
    super.dispose();
  }

  Future<VaultFolderSync> _createSync(VaultFolder folder) async {
    return VaultFolderSync(
      folderId: folder.id,
      cipher: VaultFolderCipher(
        masterPassword,
        folderId: folder.id,
        salt: folder.salt,
      ),
      folderDirectory: _folderDirectory(folder.id),
      workspaceDirectory: _workspaceDirectory(folder.id),
      pollInterval: pollInterval,
      keepPreviousVersion: keepPreviousVersion,
    );
  }

  Future<void> _mount(VaultFolder folder) async {
    final sync = await _createSync(folder);
    await sync.mount();
    final name = sync.manifest.name.isNotEmpty
        ? sync.manifest.name
        : folder.name;
    var slug = sync.manifest.slug;
    final owner = _slugOwners[slug.toLowerCase()];
    if (slug.isEmpty || (owner != null && owner != folder.id)) {
      // 旧版本没有 slug，或与别的文件夹撞名：重新分配并写回密文，
      // 保证「slug 就是别名目录名」这条不变式。
      slug = _allocateSlug(name.isEmpty ? folder.id : name, folder.id);
      await sync.setSlug(slug);
    } else {
      _slugOwners[slug.toLowerCase()] = folder.id;
    }
    final index = _folders.indexWhere((item) => item.id == folder.id);
    if (index >= 0) {
      _folders[index] = _folders[index].copyWith(name: name, slug: slug);
    }
    await _publishWorkspace(folder.id, name, slug);
    await AgentDoc.writeTo(
      _workspaceDirectory(folder.id),
      name,
      aliasPath: _aliases[folder.id],
    );
    sync.start();
    _mounted[folder.id] = sync;
  }

  Directory _folderDirectory(String id) =>
      Directory(p.join(paths.vaultFoldersDirectory.path, id));

  Directory _workspaceDirectory(String id) =>
      Directory(p.join(paths.vaultWorkspacesDirectory.path, id));

  Directory get _byNameDirectory => Directory(
    p.join(
      paths.vaultWorkspacesDirectory.path,
      VaultWorkspaceLink.byNameDirectoryName,
    ),
  );

  /// 建立稳定别名并写下 `workspace.json`。
  ///
  /// 别名只是给人和 agent 用的入口，失败不阻断挂载（退化成按 id 的路径）。
  Future<void> _publishWorkspace(String id, String name, String slug) async {
    final workspace = _workspaceDirectory(id);
    await workspace.create(recursive: true);
    final alias = _aliases[id] ?? await _createAlias(id, slug, workspace);
    if (alias != null) {
      _aliases[id] = alias;
    }
    await _writeWorkspaceInfo(id, name, slug, alias, workspace);
  }

  /// 分配一个未被其他文件夹占用的稳定路径标识。
  ///
  /// 标识只在导入时定一次，之后改名不会重新分配，agent 手里的路径始终有效。
  String _allocateSlug(String name, String ownerId) {
    final base = VaultWorkspaceLink.sanitize(name);
    var candidate = base;
    var index = 1;
    while (true) {
      final key = candidate.toLowerCase();
      final owner = _slugOwners[key];
      if (owner == null || owner == ownerId) {
        _slugOwners[key] = ownerId;
        return candidate;
      }
      index++;
      candidate = '$base-$index';
    }
  }

  Future<VaultManifest?> _readManifest(VaultFolder folder) async {
    final manifestFile = File(
      p.join(
        _folderDirectory(folder.id).path,
        VaultFolderSync.manifestFileName,
      ),
    );
    if (!await manifestFile.exists()) {
      return null;
    }
    final cipher = VaultFolderCipher(
      masterPassword,
      folderId: folder.id,
      salt: folder.salt,
    );
    try {
      final clear = await cipher.decrypt(await manifestFile.readAsBytes());
      final decoded = jsonDecode(utf8.decode(clear));
      if (decoded is Map<String, dynamic>) {
        return VaultManifest.fromJson(decoded);
      }
      return VaultManifest();
    } finally {
      cipher.dispose();
    }
  }

  Future<void> _writeManifest(
    VaultFolder folder,
    VaultManifest manifest,
  ) async {
    final manifestFile = File(
      p.join(
        _folderDirectory(folder.id).path,
        VaultFolderSync.manifestFileName,
      ),
    );
    final cipher = VaultFolderCipher(
      masterPassword,
      folderId: folder.id,
      salt: folder.salt,
    );
    try {
      await writeBytesAtomically(
        manifestFile,
        await cipher.encrypt(utf8.encode(jsonEncode(manifest.toJson()))),
      );
    } finally {
      cipher.dispose();
    }
  }

  /// 未进入明文阶段时改显示名：只重写加密 manifest 里的 name 字段。
  Future<void> _renameManifestMetadata(VaultFolder folder, String name) async {
    final manifest = await _readManifest(folder) ?? VaultManifest();
    manifest.name = name;
    if (manifest.slug.isEmpty) {
      manifest.slug = folder.slug;
    }
    await _writeManifest(folder, manifest);
  }

  void _startExpiryWatch() {
    if (_expiryTimer != null || _shutdown) {
      return;
    }
    _expiryTimer = Timer.periodic(expiryCheckInterval, (_) => _checkExpiries());
  }

  void _stopExpiryWatchIfIdle() {
    if (_plaintextUntil.isEmpty) {
      _expiryTimer?.cancel();
      _expiryTimer = null;
    }
  }

  void _checkExpiries() {
    if (_shutdown || _plaintextUntil.isEmpty) {
      return;
    }
    final now = _now();
    final expired = <String>[
      for (final entry in _plaintextUntil.entries)
        if (!entry.value.isAfter(now)) entry.key,
    ];
    for (final id in expired) {
      _plaintextUntil.remove(id);
      AppLogger.instance.info('VaultFolder', '明文阶段到期，自动加密：$id');
      unawaited(lockFolder(id));
    }
  }

  Future<String?> _createAlias(
    String id,
    String slug,
    Directory workspace,
  ) async {
    final base = VaultWorkspaceLink.sanitize(slug);
    for (var index = 0; index < 20; index++) {
      final candidate = index == 0 ? base : '$base-${index + 1}';
      final alias = await VaultWorkspaceLink.create(
        byNameDirectory: _byNameDirectory,
        target: workspace,
        aliasName: candidate,
      );
      if (alias != null) {
        return alias;
      }
    }
    AppLogger.instance.warn('VaultFolder', '无法建立稳定路径，退回按 id 的工作目录：$slug（$id）');
    return null;
  }

  Future<void> _removeAlias(String id) async {
    final alias = _aliases.remove(id);
    if (alias == null) {
      return;
    }
    await VaultWorkspaceLink.remove(alias);
  }

  Future<void> _writeWorkspaceInfo(
    String id,
    String name,
    String slug,
    String? alias,
    Directory workspace,
  ) async {
    final payload = <String, Object?>{
      'folderId': id,
      'name': name,
      'slug': slug,
      'workspacePath': workspace.path,
      'aliasPath': alias,
      'encryptedStore': _folderDirectory(id).path,
      'syncStateFile': p.join(
        workspace.path,
        VaultFolderSync.appManagedDirectory,
        VaultFolderSync.stateFileName,
      ),
      'pollIntervalSeconds': pollInterval.inSeconds,
      'mountedAt': DateTime.now().toIso8601String(),
      'hint':
          '这是保险箱解锁后的明文工作视图。写入后轮询 syncStateFile：'
          'pending 为空且 version 变大，说明内容已加密落盘；'
          '锁定或退出后本目录会被删除。',
    };
    try {
      await writeStringAtomically(
        File(
          p.join(
            workspace.path,
            VaultFolderSync.appManagedDirectory,
            'workspace.json',
          ),
        ),
        const JsonEncoder.withIndent('  ').convert(payload),
      );
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'VaultFolder',
        '写入工作目录信息失败：$id',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _deleteDirectoryQuietly(Directory directory) async {
    try {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'VaultFolder',
        '删除目录失败：${directory.path}',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}

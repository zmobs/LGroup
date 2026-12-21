import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import 'vault_folder_cipher.dart';
import 'vault_folder_coordinator.dart';
import 'vault_manifest.dart';

class _ObservedFile {
  const _ObservedFile({required this.size, required this.modified});

  final int size;
  final DateTime modified;

  bool sameAs(_ObservedFile other) =>
      size == other.size && modified == other.modified;
}

class _Baseline {
  _Baseline(this.size, this.modified);

  final int size;
  final DateTime modified;

  bool matches(_ObservedFile file) =>
      size == file.size && modified == file.modified;
}

/// 在明文工作目录与加密对象之间做轮询同步。
///
/// 工作目录解锁期间是唯一真相；外部软件可以正常读写、新增、删除文件，
/// 包括覆盖或轮换 SSH 私钥。写入采用「先写新对象，再原子提交 manifest，
/// 最后清理旧对象」的顺序，避免中途崩溃留下不可恢复的状态。
class VaultFolderSync {
  VaultFolderSync({
    required this.folderId,
    required this.cipher,
    required this.folderDirectory,
    required this.workspaceDirectory,
    this.pollInterval = const Duration(seconds: 2),
    this.keepPreviousVersion = true,
  });

  static const String manifestFileName = 'manifest.dbfm';
  static const String objectsDirectoryName = 'objects';
  static const Set<String> appManagedFiles = {'AGENTS.md', 'SKILL.md'};
  static const String appManagedDirectory = '.dobuilder';

  /// 给外部 agent 读的同步水位，放在不参与同步的 `.dobuilder/` 下。
  static const String stateFileName = 'state.json';

  final String folderId;
  final VaultFolderCipher cipher;
  final Directory folderDirectory;
  final Directory workspaceDirectory;
  final Duration pollInterval;
  final bool keepPreviousVersion;

  final VaultManifest _manifest = VaultManifest();
  final Map<String, _ObservedFile> _pending = {};
  final Map<String, _ObservedFile> _pendingDeletes = {};
  final Map<String, _Baseline> _baseline = {};

  Timer? _timer;
  bool _mounted = false;
  bool _disposed = false;
  bool _scanning = false;

  /// 上次写入 `.dobuilder/state.json` 的内容特征，避免每次轮询都写盘。
  String? _stateSignature;

  File get manifestFile => File(p.join(folderDirectory.path, manifestFileName));

  Directory get objectsDirectory =>
      Directory(p.join(folderDirectory.path, objectsDirectoryName));

  File get stateFile =>
      File(p.join(workspaceDirectory.path, appManagedDirectory, stateFileName));

  VaultManifest get manifest => _manifest;

  List<VaultFileRecord> get files =>
      _manifest.files.values.toList()..sort((a, b) => a.path.compareTo(b.path));

  Future<void> mount() async {
    await folderDirectory.create(recursive: true);
    await objectsDirectory.create(recursive: true);
    await workspaceDirectory.create(recursive: true);

    _manifest.files.clear();
    final file = manifestFile;
    if (await file.exists()) {
      try {
        final clear = await cipher.decrypt(await file.readAsBytes());
        final decoded = jsonDecode(utf8.decode(clear));
        if (decoded is Map<String, dynamic>) {
          final loaded = VaultManifest.fromJson(decoded);
          _manifest
            ..version = loaded.version
            ..name = loaded.name
            ..slug = loaded.slug
            ..files.addAll(loaded.files);
        }
      } catch (error, stackTrace) {
        AppLogger.instance.error(
          'VaultFolder',
          '解密 manifest 失败：$folderId',
          error: error,
          stackTrace: stackTrace,
        );
        rethrow;
      }
    }

    for (final record in _manifest.files.values) {
      final target = _workspaceFile(record.path);
      final object = _objectFile(record.object);
      if (target == null || !await object.exists()) {
        AppLogger.instance.warn('VaultFolder', '跳过缺失对象 ${record.path}');
        continue;
      }
      try {
        final clear = await cipher.decrypt(await object.readAsBytes());
        await writeBytesAtomically(target, clear);
        final stat = await target.stat();
        _baseline[record.path] = _Baseline(stat.size, stat.modified);
      } catch (error, stackTrace) {
        AppLogger.instance.error(
          'VaultFolder',
          '解密文件失败 ${record.path}',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }

    _mounted = true;
    await _writeState(force: true);
  }

  void start() {
    if (_disposed || _timer != null) {
      return;
    }
    _timer = Timer.periodic(pollInterval, (_) => unawaited(syncNow()));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> syncNow({bool force = false}) {
    if (!_mounted || _disposed) {
      return Future<void>.value();
    }
    return VaultFolderCoordinator.instance.run(() async {
      try {
        await _syncOnce(force: force);
      } finally {
        // 无论本轮是否提交，都把「版本 / 待定文件」水位写给 agent。
        await _writeState();
      }
    });
  }

  Future<void> _syncOnce({required bool force}) async {
    if (_scanning || !_mounted || _disposed) {
      return;
    }
    _scanning = true;
    try {
      final observed = <String, _ObservedFile>{};
      if (await workspaceDirectory.exists()) {
        await for (final entity in workspaceDirectory.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is! File) {
            continue;
          }
          final relative = _relative(entity.path);
          if (relative == null || _isAppManaged(relative)) {
            continue;
          }
          final stat = await entity.stat();
          observed[relative] = _ObservedFile(
            size: stat.size,
            modified: stat.modified,
          );
        }
      }

      final changed = <String, _ObservedFile>{};
      for (final entry in observed.entries) {
        final path = entry.key;
        final file = entry.value;
        final baseline = _baseline[path];
        if (baseline != null && baseline.matches(file)) {
          _pending.remove(path);
          continue;
        }
        final pending = _pending[path];
        if (force || (pending != null && pending.sameAs(file))) {
          changed[path] = file;
        } else {
          _pending[path] = file;
        }
      }
      for (final path in observed.keys) {
        _pendingDeletes.remove(path);
      }

      final deletes = <String>[];
      for (final path in _manifest.files.keys) {
        if (observed.containsKey(path)) {
          continue;
        }
        final previous = _pendingDeletes[path];
        if (force || previous != null) {
          deletes.add(path);
        } else {
          final baseline = _baseline[path];
          _pendingDeletes[path] = _ObservedFile(
            size: baseline?.size ?? 0,
            modified: baseline?.modified ?? DateTime.now(),
          );
        }
      }

      if (changed.isEmpty && deletes.isEmpty) {
        return;
      }

      final version = _manifest.version + 1;
      final pendingObjects = <String, _ObservedFile>{};
      final records = <String, VaultFileRecord>{};
      final objectsToDelete = <String>{};

      for (final entry in changed.entries) {
        final path = entry.key;
        final file = entry.value;
        final target = _workspaceFile(path);
        if (target == null) {
          continue;
        }
        final clear = await target.readAsBytes();
        final hash = crypto.sha256.convert(clear).toString();
        final existing = _manifest.files[path];
        if (existing != null && existing.hash == hash) {
          _baseline[path] = _Baseline(file.size, file.modified);
          _pending.remove(path);
          continue;
        }
        final objectName =
            '${crypto.sha256.convert(utf8.encode(path))}.$version.dbl';
        final encrypted = await cipher.encrypt(clear);
        await objectsDirectory.create(recursive: true);
        await writeBytesAtomically(_objectFile(objectName), encrypted);
        if (existing != null) {
          if (!keepPreviousVersion) {
            objectsToDelete.add(existing.object);
          }
          final older = existing.previousObject;
          if (older != null) {
            objectsToDelete.add(older);
          }
        }
        records[path] = VaultFileRecord(
          path: path,
          object: objectName,
          previousObject: keepPreviousVersion ? existing?.object : null,
          size: file.size,
          hash: hash,
        );
        pendingObjects[path] = file;
      }

      for (final path in deletes) {
        final existing = _manifest.files[path];
        if (existing != null) {
          objectsToDelete.add(existing.object);
          final previous = existing.previousObject;
          if (previous != null) {
            objectsToDelete.add(previous);
          }
        }
      }

      if (records.isEmpty && deletes.isEmpty) {
        return;
      }

      for (final entry in records.entries) {
        _manifest.files[entry.key] = entry.value;
      }
      for (final path in deletes) {
        _manifest.files.remove(path);
      }
      _manifest.version = version;

      await _writeManifest();

      for (final entry in pendingObjects.entries) {
        _baseline[entry.key] = _Baseline(
          entry.value.size,
          entry.value.modified,
        );
        _pending.remove(entry.key);
      }
      for (final path in deletes) {
        _baseline.remove(path);
        _pending.remove(path);
        _pendingDeletes.remove(path);
      }

      for (final object in objectsToDelete) {
        if (object.isEmpty) {
          continue;
        }
        try {
          final file = _objectFile(object);
          if (await file.exists()) {
            await file.delete();
          }
        } catch (_) {
          // 清理失败不影响本次提交，下次提交会再次尝试。
        }
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'VaultFolder',
        '同步失败：$folderId',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      _scanning = false;
    }
  }

  /// 改显示名。它只是给人看的别名，不影响 `by-name` 稳定路径。
  Future<void> setName(String name) async {
    _manifest.name = name;
    await VaultFolderCoordinator.instance.run(_writeManifest);
    await _writeState(force: true);
  }

  /// 改稳定路径标识。只在导入与旧数据迁移时用，日常不该调用。
  Future<void> setSlug(String slug) async {
    _manifest.slug = slug;
    await VaultFolderCoordinator.instance.run(_writeManifest);
    await _writeState(force: true);
  }

  /// 一次写入显示名与稳定路径标识，导入时用。
  Future<void> setIdentity({required String name, required String slug}) async {
    _manifest.name = name;
    _manifest.slug = slug;
    await VaultFolderCoordinator.instance.run(_writeManifest);
    await _writeState(force: true);
  }

  Future<void> _writeManifest() async {
    await writeBytesAtomically(
      manifestFile,
      await cipher.encrypt(utf8.encode(jsonEncode(_manifest.toJson()))),
    );
  }

  /// 把同步水位写到 `.dobuilder/state.json`。
  ///
  /// agent 不需要理解轮询间隔：写入文件后读这个文件，看到 `pending` 为空、
  /// `version` 变大，就说明内容已经加密落盘。内容没变化时跳过写盘，
  /// 避免每 2 秒产生一次文件修改。
  Future<void> _writeState({bool force = false}) async {
    final pending = <String>{..._pending.keys, ..._pendingDeletes.keys}.toList()
      ..sort();
    final signature =
        '${_manifest.version}|${_manifest.files.length}|'
        '${_manifest.name}|${_manifest.slug}|${pending.join('\u0000')}';
    if (!force && signature == _stateSignature) {
      return;
    }
    final payload = <String, Object?>{
      'folderId': folderId,
      'name': _manifest.name,
      'slug': _manifest.slug,
      'version': _manifest.version,
      'fileCount': _manifest.files.length,
      'pending': pending,
      'workspacePath': workspaceDirectory.path,
      'stateFile': stateFile.path,
      'syncedAt': DateTime.now().toIso8601String(),
      'hint': pending.isEmpty
          ? '工作总结：上次同步已完成，内容已加密落盘。'
          : '以下文件还在等待连续两次扫描稳定，尚未落盘：${pending.join(', ')}',
    };
    try {
      await writeStringAtomically(
        stateFile,
        const JsonEncoder.withIndent('  ').convert(payload),
      );
      _stateSignature = signature;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'VaultFolder',
        '写入同步状态失败：$folderId',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 把某个文件的上一版写回工作目录；下一次同步会把它提交为最新版。
  Future<bool> restorePrevious(String path) async {
    final record = _manifest.files[path];
    final previous = record?.previousObject;
    if (record == null || previous == null) {
      return false;
    }
    final object = _objectFile(previous);
    if (!await object.exists()) {
      return false;
    }
    final target = _workspaceFile(path);
    if (target == null) {
      return false;
    }
    final clear = await cipher.decrypt(await object.readAsBytes());
    await writeBytesAtomically(target, clear);
    await syncNow(force: true);
    return true;
  }

  Future<void> lock() async {
    stop();
    await syncNow(force: true);
    _mounted = false;
    cipher.dispose();
  }

  void dispose() {
    _disposed = true;
    stop();
    _mounted = false;
    cipher.dispose();
  }

  File _objectFile(String name) => File(p.join(objectsDirectory.path, name));

  File? _workspaceFile(String relative) {
    final segments = _safeSegments(relative);
    if (segments == null) {
      return null;
    }
    final root = p.normalize(workspaceDirectory.path);
    final target = p.normalize(p.joinAll([root, ...segments]));
    if (!p.isWithin(root, target)) {
      return null;
    }
    return File(target);
  }

  String? _relative(String path) {
    final root = p.normalize(workspaceDirectory.path);
    final normalized = p.normalize(path);
    if (!p.isWithin(root, normalized)) {
      return null;
    }
    return p.split(p.relative(normalized, from: root)).join('/');
  }

  bool _isAppManaged(String relative) {
    final segments = relative.split('/');
    if (segments.any((segment) => segment == appManagedDirectory)) {
      return true;
    }
    return segments.length == 1 && appManagedFiles.contains(segments.first);
  }

  List<String>? _safeSegments(String relative) {
    if (relative.isEmpty) {
      return null;
    }
    final segments = relative.split('/');
    for (final segment in segments) {
      if (segment.isEmpty || segment == '.' || segment == '..') {
        return null;
      }
    }
    return segments;
  }
}

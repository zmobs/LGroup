import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

enum CleanerTargetKind { folderContents, matchingFiles, recycleBin }

class CleanerCategory {
  const CleanerCategory({
    required this.id,
    required this.name,
    required this.description,
    required this.kind,
    required this.paths,
    this.filePrefixes = const [],
    this.requiresAdmin = false,
  });

  final String id;
  final String name;
  final String description;
  final CleanerTargetKind kind;
  final List<String> paths;
  final List<String> filePrefixes;
  final bool requiresAdmin;
}

class _Counter {
  int bytes = 0;
  int fileCount = 0;
  int denied = 0;
}

class _Outcome {
  const _Outcome({this.removed = 0, this.failed = 0});

  final int removed;
  final int failed;
}

class _RecycleInfo {
  const _RecycleInfo({
    required this.bytes,
    required this.fileCount,
    required this.available,
  });

  final int bytes;
  final int fileCount;
  final bool available;
}

List<CleanerCategory> buildCleanerCategories({
  Map<String, String>? environment,
}) {
  final env = environment ?? Platform.environment;
  final systemRoot = env['SystemRoot'] ?? r'C:\Windows';
  final localAppData = env['LOCALAPPDATA'] ?? '';
  final temp = env['TEMP'] ?? '';

  final categories = <CleanerCategory>[
    CleanerCategory(
      id: 'temp',
      name: '临时文件',
      description: '应用与系统运行时产生的临时文件',
      kind: CleanerTargetKind.folderContents,
      paths: [
        if (temp.isNotEmpty) temp,
        if (p.join(systemRoot, 'Temp') != temp) p.join(systemRoot, 'Temp'),
      ],
    ),
    CleanerCategory(
      id: 'update',
      name: 'Windows 更新缓存',
      description: '系统更新下载后遗留的安装包与缓存',
      kind: CleanerTargetKind.folderContents,
      paths: [p.join(systemRoot, 'SoftwareDistribution', 'Download')],
      requiresAdmin: true,
    ),
    const CleanerCategory(
      id: 'recycle',
      name: '回收站',
      description: '已删除但尚未永久清除的文件',
      kind: CleanerTargetKind.recycleBin,
      paths: [],
    ),
    CleanerCategory(
      id: 'thumbnails',
      name: '缩略图缓存',
      description: '资源管理器生成的图片与图标缩略图缓存',
      kind: CleanerTargetKind.matchingFiles,
      paths: [
        if (localAppData.isNotEmpty)
          p.join(localAppData, 'Microsoft', 'Windows', 'Explorer'),
      ],
      filePrefixes: const ['thumbcache_', 'iconcache_'],
    ),
    CleanerCategory(
      id: 'inetcache',
      name: 'Internet 临时文件',
      description: '系统组件与浏览器留下的网页缓存',
      kind: CleanerTargetKind.folderContents,
      paths: [
        if (localAppData.isNotEmpty)
          p.join(localAppData, 'Microsoft', 'Windows', 'INetCache'),
      ],
    ),
    CleanerCategory(
      id: 'crashdumps',
      name: '崩溃转储文件',
      description: '程序崩溃时生成的诊断转储文件',
      kind: CleanerTargetKind.folderContents,
      paths: [if (localAppData.isNotEmpty) p.join(localAppData, 'CrashDumps')],
    ),
    CleanerCategory(
      id: 'prefetch',
      name: '预读取文件',
      description: '帮助系统加速启动的预读取缓存',
      kind: CleanerTargetKind.folderContents,
      paths: [p.join(systemRoot, 'Prefetch')],
      requiresAdmin: true,
    ),
  ];

  return categories
      .where(
        (category) =>
            category.kind == CleanerTargetKind.recycleBin ||
            category.paths.any((path) => path.isNotEmpty),
      )
      .toList();
}

class CleanerService {
  CleanerService._();

  static List<Map<String, Object?>> scanAll({
    Map<String, String>? environment,
  }) {
    final results = <Map<String, Object?>>[];
    for (final category in buildCleanerCategories(environment: environment)) {
      try {
        results.add(_scanCategory(category));
      } catch (error, stackTrace) {
        results.add(_scanFailure(category.id, error, stackTrace));
      }
    }
    return results;
  }

  /// 扫描单个清理项；声明式插件按项上报进度时用。
  ///
  /// 未知 id 返回固定结构的空结果，不抛异常，避免插件页面整页失败。
  static Map<String, Object?> scanCategory(
    String id, {
    Map<String, String>? environment,
  }) {
    for (final category in buildCleanerCategories(environment: environment)) {
      if (category.id != id) {
        continue;
      }
      try {
        return _scanCategory(category);
      } catch (error, stackTrace) {
        return _scanFailure(category.id, error, stackTrace);
      }
    }
    return <String, Object?>{
      'id': id,
      'bytes': 0,
      'fileCount': 0,
      'denied': 0,
      'exists': false,
      'error': '未知清理项：$id',
    };
  }

  static List<Map<String, Object?>> cleanSelected(
    List<String> ids, {
    Map<String, String>? environment,
  }) {
    final categories = buildCleanerCategories(environment: environment)
        .where((category) => ids.contains(category.id))
        .toList();
    final results = <Map<String, Object?>>[];

    for (final category in categories) {
      try {
        final before = _scanCategory(category);
        var failed = 0;

        switch (category.kind) {
          case CleanerTargetKind.folderContents:
            for (final path in category.paths) {
              failed += _emptyDirectory(path).failed;
            }
          case CleanerTargetKind.matchingFiles:
            for (final path in category.paths) {
              failed += _deleteMatchingFiles(
                path,
                category.filePrefixes,
              ).failed;
            }
          case CleanerTargetKind.recycleBin:
            failed += _clearRecycleBin().failed;
        }

        final after = _scanCategory(category);
        final beforeBytes = before['bytes'] as int;
        final afterBytes = after['bytes'] as int;
        final beforeFiles = before['fileCount'] as int;
        final afterFiles = after['fileCount'] as int;

        results.add({
          'id': category.id,
          'freedBytes': math.max(0, beforeBytes - afterBytes),
          'freedFiles': math.max(0, beforeFiles - afterFiles),
          'failed': failed,
          'remainingBytes': afterBytes,
        });
      } catch (error, stackTrace) {
        results.add({
          'id': category.id,
          'freedBytes': 0,
          'freedFiles': 0,
          'failed': 1,
          'remainingBytes': 0,
          'error': '$error',
          'stack': '$stackTrace',
        });
      }
    }

    return results;
  }

  static Map<String, Object?> _scanFailure(
    String id,
    Object error,
    StackTrace stackTrace,
  ) {
    return <String, Object?>{
      'id': id,
      'bytes': 0,
      'fileCount': 0,
      'denied': 0,
      'exists': false,
      'error': '$error',
      'stack': '$stackTrace',
    };
  }

  static Map<String, Object?> _scanCategory(CleanerCategory category) {
    var bytes = 0;
    var fileCount = 0;
    var denied = 0;
    var exists = false;

    switch (category.kind) {
      case CleanerTargetKind.folderContents:
        for (final path in category.paths) {
          final directory = Directory(path);
          if (!directory.existsSync()) {
            continue;
          }
          exists = true;
          final counter = _Counter();
          _measureDirectory(directory, counter);
          bytes += counter.bytes;
          fileCount += counter.fileCount;
          denied += counter.denied;
        }
      case CleanerTargetKind.matchingFiles:
        for (final path in category.paths) {
          final directory = Directory(path);
          if (!directory.existsSync()) {
            continue;
          }
          exists = true;
          final counter = _Counter();
          _measureMatchingFiles(directory, category.filePrefixes, counter);
          bytes += counter.bytes;
          fileCount += counter.fileCount;
          denied += counter.denied;
        }
      case CleanerTargetKind.recycleBin:
        final info = _scanRecycleBin();
        bytes = info.bytes;
        fileCount = info.fileCount;
        exists = info.available;
        if (!info.available) {
          denied = 1;
        }
    }

    return {
      'id': category.id,
      'bytes': bytes,
      'fileCount': fileCount,
      'denied': denied,
      'exists': exists,
    };
  }

  /// 判断条目是否为符号链接/junction。
  ///
  /// 清理 TEMP 时必须跳过链接目标，否则递归删除可能顺着 junction 删掉
  /// 用户其他目录里的内容。
  static bool _isLink(FileSystemEntity entity) =>
      entity is Link ||
      FileSystemEntity.typeSync(entity.path, followLinks: false) ==
          FileSystemEntityType.link;

  static void _measureDirectory(Directory directory, _Counter counter) {
    List<FileSystemEntity> entities;
    try {
      entities = directory.listSync(followLinks: false);
    } catch (_) {
      counter.denied++;
      return;
    }

    for (final entity in entities) {
      if (_isLink(entity)) {
        // 链接目标不属于 TEMP，既不统计也不递归进入。
        continue;
      }
      if (entity is Directory) {
        _measureDirectory(entity, counter);
      } else if (entity is File) {
        try {
          counter.bytes += entity.statSync().size;
          counter.fileCount++;
        } catch (_) {
          counter.denied++;
        }
      }
    }
  }

  static void _measureMatchingFiles(
    Directory directory,
    List<String> prefixes,
    _Counter counter,
  ) {
    List<FileSystemEntity> entities;
    try {
      entities = directory.listSync(followLinks: false);
    } catch (_) {
      counter.denied++;
      return;
    }

    for (final entity in entities) {
      if (entity is! File) {
        continue;
      }
      final name = p.basename(entity.path).toLowerCase();
      if (!prefixes.any(name.startsWith)) {
        continue;
      }
      try {
        counter.bytes += entity.statSync().size;
        counter.fileCount++;
      } catch (_) {
        counter.denied++;
      }
    }
  }

  static _Outcome _emptyDirectory(String path) {
    final directory = Directory(path);
    if (!directory.existsSync()) {
      return const _Outcome();
    }

    List<FileSystemEntity> entities;
    try {
      entities = directory.listSync(followLinks: false);
    } catch (_) {
      return const _Outcome(failed: 1);
    }

    var removed = 0;
    var failed = 0;
    for (final entity in entities) {
      try {
        if (_isLink(entity)) {
          // 只删除链接本身，绝不 recursive 删除链接目标。
          Link(entity.path).deleteSync();
        } else if (entity is Directory) {
          entity.deleteSync(recursive: true);
        } else {
          entity.deleteSync();
        }
        removed++;
      } catch (_) {
        failed++;
      }
    }
    return _Outcome(removed: removed, failed: failed);
  }

  static _Outcome _deleteMatchingFiles(String path, List<String> prefixes) {
    final directory = Directory(path);
    if (!directory.existsSync()) {
      return const _Outcome();
    }

    List<FileSystemEntity> entities;
    try {
      entities = directory.listSync(followLinks: false);
    } catch (_) {
      return const _Outcome(failed: 1);
    }

    var removed = 0;
    var failed = 0;
    for (final entity in entities) {
      if (entity is! File) {
        continue;
      }
      final name = p.basename(entity.path).toLowerCase();
      if (!prefixes.any(name.startsWith)) {
        continue;
      }
      try {
        entity.deleteSync();
        removed++;
      } catch (_) {
        failed++;
      }
    }
    return _Outcome(removed: removed, failed: failed);
  }

  static _RecycleInfo _scanRecycleBin() {
    const script = r'''
$ErrorActionPreference = 'SilentlyContinue'
$total = 0
$count = 0
$ok = $true
try {
  Get-ChildItem -LiteralPath 'C:\$Recycle.Bin' -Force -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { $total += $_.Length; $count++ }
} catch {
  $ok = $false
}
Write-Output ("RESULT|" + $total + "|" + $count + "|" + $ok)
''';

    try {
      final result = Process.runSync('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        script,
      ], runInShell: false);
      final line = (result.stdout as String)
          .split(RegExp(r'\r?\n'))
          .map((value) => value.trim())
          .firstWhere((value) => value.startsWith('RESULT|'), orElse: () => '');
      if (line.isEmpty) {
        return const _RecycleInfo(bytes: 0, fileCount: 0, available: false);
      }
      final parts = line.split('|');
      return _RecycleInfo(
        bytes: int.tryParse(parts[1]) ?? 0,
        fileCount: int.tryParse(parts[2]) ?? 0,
        available: (parts[3].toLowerCase() == 'true'),
      );
    } catch (_) {
      return const _RecycleInfo(bytes: 0, fileCount: 0, available: false);
    }
  }

  static _Outcome _clearRecycleBin() {
    const script = r'''
$ErrorActionPreference = 'SilentlyContinue'
Clear-RecycleBin -DriveLetter C -Force -ErrorAction SilentlyContinue
exit 0
''';
    try {
      Process.runSync('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        script,
      ], runInShell: false);
      return const _Outcome(removed: 1);
    } catch (_) {
      return const _Outcome(failed: 1);
    }
  }
}

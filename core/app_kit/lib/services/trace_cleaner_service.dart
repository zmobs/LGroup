import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:path/path.dart' as p;

import '../core/process_tree.dart';

class _Target {
  const _Target({
    required this.path,
    required this.label,
    required this.group,
    required this.level,
    this.note,
  });

  final String path;
  final String label;
  final String group;
  final PluginCleanupLevel level;
  final String? note;
}

class _Counter {
  int bytes = 0;
  int fileCount = 0;
  int denied = 0;
}

class TraceCleanerService {
  TraceCleanerService._();

  /// 按插件声明的清理规则扫描目标路径。
  ///
  /// 规则来自调用方插件自己的 `cleanup.json`；这里不应该内置任何具体应用的
  /// 路径。用户自定义目录会先经过 [isSafeCustomPath] 过滤。
  static Map<String, Object?> scan(
    PluginCleanupSpec spec, {
    Map<String, String>? environment,
    List<String> customPaths = const [],
  }) {
    final env = environment ?? Platform.environment;

    List<_Target> targets;
    try {
      targets = _targetsFor(spec, env, customPaths: customPaths);
    } catch (_) {
      targets = const [];
    }

    final locations = <Map<String, Object?>>[];
    for (final target in targets) {
      try {
        locations.add(_scanTarget(target));
      } catch (_) {
        locations.add({
          'path': target.path,
          'label': target.label,
          'group': target.group,
          'level': target.level.name,
          'note': target.note,
          'exists': false,
          'isDirectory': false,
          'bytes': 0,
          'fileCount': 0,
          'denied': 1,
        });
      }
    }

    return {'running': _isRunning(spec.processNames), 'locations': locations};
  }

  static Map<String, Object?> clean(
    PluginCleanupSpec spec,
    List<String> paths, {
    Map<String, String>? environment,
    List<String> customPaths = const [],
  }) {
    final env = environment ?? Platform.environment;
    Set<String> allowed;
    try {
      allowed = _targetsFor(
        spec,
        env,
        customPaths: customPaths,
      ).map((target) => _key(target.path)).toSet();
    } catch (_) {
      allowed = const {};
    }

    var freedBytes = 0;
    var removed = 0;
    var failed = 0;
    var skipped = 0;

    for (final path in paths) {
      if (!allowed.contains(_key(path))) {
        skipped++;
        continue;
      }

      final FileSystemEntityType type;
      try {
        type = FileSystemEntity.typeSync(path, followLinks: false);
      } catch (_) {
        failed++;
        continue;
      }
      if (type == FileSystemEntityType.notFound) {
        continue;
      }

      final counter = _Counter();
      if (type == FileSystemEntityType.directory) {
        _measureDirectory(Directory(path), counter);
      } else if (type == FileSystemEntityType.file) {
        try {
          counter.bytes = File(path).lengthSync();
        } catch (_) {
          counter.denied++;
        }
      }

      try {
        if (type == FileSystemEntityType.directory) {
          Directory(path).deleteSync(recursive: true);
        } else {
          File(path).deleteSync();
        }
        removed++;
        freedBytes += counter.bytes;
      } catch (_) {
        failed++;
      }
    }

    return {
      'freedBytes': freedBytes,
      'removed': removed,
      'failed': failed,
      'skipped': skipped,
    };
  }

  static String _key(String path) => p.normalize(path).toLowerCase();

  static List<_Target> _targetsFor(
    PluginCleanupSpec spec,
    Map<String, String> env, {
    List<String> customPaths = const [],
  }) {
    final targets = <_Target>[];
    final variables = _cleanupVariables(env);
    for (final target in spec.targets) {
      final resolved = _resolveTargetPath(target.path, variables);
      if (resolved == null) {
        continue;
      }
      final normalized = p.normalize(p.absolute(resolved));
      if (!isSafeCustomPath(normalized, environment: env)) {
        continue;
      }
      final prefix = target.childrenPrefix;
      if (prefix != null) {
        final directory = Directory(normalized);
        if (!directory.existsSync()) {
          continue;
        }
        try {
          for (final entity in directory.listSync(followLinks: false)) {
            if (entity is! Directory) {
              continue;
            }
            final name = p.basename(entity.path).toLowerCase();
            if (!name.startsWith(prefix.toLowerCase())) {
              continue;
            }
            targets.add(
              _Target(
                path: entity.path,
                label: target.label,
                group: target.group,
                level: target.level,
                note: target.note.isEmpty ? null : target.note,
              ),
            );
          }
        } catch (_) {
          // 子目录枚举失败时只跳过这一批，不阻塞其他目标。
        }
        continue;
      }
      targets.add(
        _Target(
          path: normalized,
          label: target.label,
          group: target.group,
          level: target.level,
          note: target.note.isEmpty ? null : target.note,
        ),
      );
    }
    _addCustomTargets(targets, customPaths, env);
    return _dedupeTargets(targets);
  }

  static Map<String, String> _cleanupVariables(Map<String, String> env) {
    final home = (env['USERPROFILE'] ?? env['HOME'] ?? '').trim();
    final appData = (env['APPDATA'] ?? '').trim();
    final localAppData = (env['LOCALAPPDATA'] ?? '').trim();
    final temp = (env['TEMP'] ?? env['TMP'] ?? '').trim();
    return <String, String>{
      'HOME': home,
      'USERPROFILE': home,
      'APPDATA': appData,
      'LOCALAPPDATA': localAppData,
      'TEMP': temp,
      'DESKTOP': home.isEmpty ? '' : p.join(home, 'Desktop'),
      'START_MENU': appData.isEmpty
          ? ''
          : p.join(appData, 'Microsoft', 'Windows', 'Start Menu', 'Programs'),
      'NPM_ROOT': appData.isEmpty ? '' : p.join(appData, 'npm', 'node_modules'),
      'NPM_BIN': appData.isEmpty ? '' : p.join(appData, 'npm'),
      'LOCAL_BIN': home.isEmpty ? '' : p.join(home, '.local', 'bin'),
    };
  }

  static String? _resolveTargetPath(
    String template,
    Map<String, String> variables,
  ) {
    final parts = <String>[];
    for (final segment in template.trim().split('/')) {
      if (segment.startsWith('\$')) {
        final value = variables[segment.substring(1)]?.trim() ?? '';
        if (value.isEmpty) {
          return null;
        }
        parts.add(value);
        continue;
      }
      if (segment.isEmpty || segment.contains('\$')) {
        return null;
      }
      parts.add(segment);
    }
    if (parts.isEmpty) {
      return null;
    }
    return p.normalize(p.joinAll(parts));
  }

  static List<_Target> _dedupeTargets(List<_Target> targets) {
    final seen = <String>{};
    return targets
        .where((target) => seen.add(_key(target.path)))
        .toList(growable: false);
  }

  static void _addCustomTargets(
    List<_Target> targets,
    List<String> customPaths,
    Map<String, String> env,
  ) {
    for (final path in customPaths) {
      final trimmed = path.trim();
      if (!isSafeCustomPath(trimmed, environment: env)) {
        continue;
      }
      targets.add(
        _Target(
          path: p.normalize(p.absolute(trimmed)),
          label: '自定义数据目录',
          group: '自定义目录',
          level: PluginCleanupLevel.data,
          note: '用户添加，会在扫描与一键清除时一并处理',
        ),
      );
    }
  }

  /// 判断自定义目录是否适合被清理工具删除。
  ///
  /// 允许添加用户目录内部或其它数据盘的自定义目录，但拒绝磁盘根目录、
  /// 用户目录/系统目录本身及其上级目录，避免误删系统数据。
  static bool isSafeCustomPath(
    String path, {
    Map<String, String>? environment,
  }) {
    final env = environment ?? Platform.environment;
    final trimmed = path.trim();
    if (trimmed.isEmpty || !p.isAbsolute(trimmed)) {
      return false;
    }

    final normalized = p.normalize(trimmed);
    final root = p.rootPrefix(normalized);
    if (root.isEmpty || p.equals(normalized, root)) {
      return false;
    }

    bool isAncestorOf(String parent, String child) {
      final prefix = parent.endsWith(p.separator)
          ? parent
          : '$parent${p.separator}';
      return child.toLowerCase().startsWith(prefix.toLowerCase());
    }

    const guardedKeys = <String>[
      'USERPROFILE',
      'HOME',
      'APPDATA',
      'LOCALAPPDATA',
      'TEMP',
      'TMP',
      'ProgramFiles',
      'ProgramFiles(x86)',
      'ProgramW6432',
      'SystemRoot',
      'windir',
    ];
    for (final key in guardedKeys) {
      final value = env[key]?.trim();
      if (value == null || value.isEmpty) {
        continue;
      }
      final guardedPath = p.normalize(p.absolute(value));
      if (normalized.toLowerCase() == guardedPath.toLowerCase() ||
          isAncestorOf(normalized, guardedPath)) {
        return false;
      }
    }
    return true;
  }

  static Map<String, Object?> _scanTarget(_Target target) {
    final type = FileSystemEntity.typeSync(target.path, followLinks: false);
    final exists = type != FileSystemEntityType.notFound;
    var bytes = 0;
    var fileCount = 0;
    var denied = 0;

    if (type == FileSystemEntityType.directory) {
      final counter = _Counter();
      _measureDirectory(Directory(target.path), counter);
      bytes = counter.bytes;
      fileCount = counter.fileCount;
      denied = counter.denied;
    } else if (type == FileSystemEntityType.file) {
      try {
        bytes = File(target.path).lengthSync();
        fileCount = 1;
      } catch (_) {
        denied = 1;
      }
    }

    return {
      'path': target.path,
      'label': target.label,
      'group': target.group,
      'level': target.level.name,
      'note': target.note,
      'exists': exists,
      'isDirectory': type == FileSystemEntityType.directory,
      'bytes': bytes,
      'fileCount': fileCount,
      'denied': denied,
    };
  }

  static void _measureDirectory(Directory directory, _Counter counter) {
    List<FileSystemEntity> entities;
    try {
      entities = directory.listSync(followLinks: false);
    } catch (_) {
      counter.denied++;
      return;
    }

    for (final entity in entities) {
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

  /// 强制结束规则声明的目标应用进程。
  ///
  /// 只结束进程名与 `spec.processNames` 完全匹配的进程，
  /// 不会结束当前程序自身，也不会递归结束其它无关进程。
  static Map<String, Object?> killProcesses(PluginCleanupSpec spec) {
    final processIds = _matchingProcessIds(spec.processNames);
    var killed = 0;
    var failed = 0;

    for (final processId in processIds) {
      if (processId == pid) {
        continue;
      }
      try {
        final result = Process.runSync('taskkill.exe', [
          '/F',
          '/PID',
          '$processId',
        ], runInShell: false);
        if (result.exitCode == 0) {
          killed++;
        } else {
          failed++;
        }
      } catch (_) {
        failed++;
      }
    }

    return {
      'killed': killed,
      'failed': failed,
      'running': _isRunning(spec.processNames),
    };
  }

  /// 执行用户提供的重装命令。
  ///
  /// 命令按行拆分，每行通过 `cmd.exe /d /s /c` 依次执行；空行和以 `#`
  /// 开头的行会被忽略。任何一行失败都会立即停止，并把已执行的结果返回，
  /// 方便在界面上展示完整输出用于排查问题。
  static Future<Map<String, Object?>> runReinstallCommand(
    String command, {
    Map<String, String>? environment,
    Duration timeout = const Duration(minutes: 15),
  }) async {
    final commands = command
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty && !line.startsWith('#'))
        .toList(growable: false);

    if (commands.isEmpty) {
      return {
        'success': false,
        'commands': const <String>[],
        'results': const <Map<String, Object?>>[],
        'error': '重装命令为空',
      };
    }

    final results = <Map<String, Object?>>[];
    for (final item in commands) {
      final result = await _runShellCommand(
        item,
        environment: environment,
        timeout: timeout,
      );
      results.add({'command': item, ...result});
      if (result['success'] != true) {
        return {
          'success': false,
          'commands': commands,
          'results': results,
          'error': result['error'],
        };
      }
    }

    return {'success': true, 'commands': commands, 'results': results};
  }

  static Future<Map<String, Object?>> _runShellCommand(
    String command, {
    Map<String, String>? environment,
    required Duration timeout,
  }) async {
    final env = environment ?? Platform.environment;

    // 将命令写入临时批处理文件再执行，避免 cmd.exe 对含空格/引号路径的
    // 参数解析错误（Dart 在 Process.start 中会自动给含空格的参数加引号，
    // 与命令内自带的引号叠加后会导致路径被当作目录名）。
    final tempBase = env['TEMP'] ?? env['TMP'] ?? Directory.systemTemp.path;
    final batPath = p.join(
      tempBase,
      'do_builder_reinstall_${pid}_${DateTime.now().microsecondsSinceEpoch}.cmd',
    );
    final batFile = File(batPath);
    try {
      await batFile.writeAsString(
        '@echo off\r\n$command\r\n',
        encoding: systemEncoding,
      );
    } catch (error) {
      return {
        'success': false,
        'exitCode': -1,
        'timedOut': false,
        'stdout': '',
        'stderr': '',
        'error': '无法写入临时命令文件：$error',
      };
    }

    final Process process;
    try {
      process = await Process.start(
        'cmd.exe',
        ['/d', '/c', batPath],
        environment: env,
        runInShell: false,
      );
    } catch (error) {
      try {
        batFile.deleteSync();
      } catch (_) {}
      return {
        'success': false,
        'exitCode': -1,
        'timedOut': false,
        'stdout': '',
        'stderr': '',
        'error': '无法启动命令：$error',
      };
    }

    final stdoutBytes = <int>[];
    final stderrBytes = <int>[];
    final stdoutSub = process.stdout.listen(stdoutBytes.addAll);
    final stderrSub = process.stderr.listen(stderrBytes.addAll);
    final stdoutDone = stdoutSub.asFuture<void>();
    final stderrDone = stderrSub.asFuture<void>();

    var timedOut = false;
    var exitCode = -1;
    try {
      exitCode = await process.exitCode.timeout(timeout);
    } on TimeoutException {
      timedOut = true;
      // 只杀 cmd.exe 不会结束用户命令派生的子进程，输出管道仍会挂着。
      unawaited(killProcessTree(process));
      try {
        exitCode = await process.exitCode.timeout(const Duration(seconds: 5));
      } on TimeoutException {
        exitCode = -1;
      }
    }
    try {
      batFile.deleteSync();
    } catch (_) {}

    // 无论进程是否正常退出，都不允许等待子进程持有的输出管道无限阻塞。
    await stdoutDone
        .catchError((Object _) {})
        .timeout(const Duration(seconds: 3), onTimeout: () {});
    await stderrDone
        .catchError((Object _) {})
        .timeout(const Duration(seconds: 3), onTimeout: () {});
    await stdoutSub.cancel().timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );
    await stderrSub.cancel().timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );

    try {
      batFile.deleteSync();
    } catch (_) {}

    final success = !timedOut && exitCode == 0;
    return {
      'success': success,
      'exitCode': exitCode,
      'timedOut': timedOut,
      'stdout': _truncateOutput(_decodeOutput(stdoutBytes)),
      'stderr': _truncateOutput(_decodeOutput(stderrBytes)),
      'error': timedOut
          ? '命令执行超过 ${timeout.inMinutes} 分钟，已终止'
          : success
          ? null
          : '命令退出码 $exitCode',
    };
  }

  static String _decodeOutput(List<int> bytes) {
    if (bytes.isEmpty) {
      return '';
    }
    try {
      return systemEncoding.decode(bytes);
    } catch (_) {
      return utf8.decode(bytes, allowMalformed: true);
    }
  }

  static String _truncateOutput(String text, {int maxChars = 20000}) {
    if (text.length <= maxChars) {
      return text;
    }
    return '…（输出过长，仅保留末尾部分）\n'
        '${text.substring(text.length - maxChars)}';
  }

  static final RegExp _tasklistField = RegExp(r'"([^"]*)"');

  /// 从 tasklist 的 CSV 输出中解析出匹配进程名的 PID。
  static List<int> parseTasklistProcessIds(
    String output,
    List<String> processNames,
  ) {
    final names = processNames.map((name) => name.toLowerCase()).toSet();
    final ids = <int>{};
    for (final line in const LineSplitter().convert(output)) {
      if (line.trim().isEmpty) {
        continue;
      }
      final fields = _tasklistField
          .allMatches(line)
          .map((match) => match.group(1)?.trim() ?? '')
          .toList(growable: false);
      if (fields.length < 2 || !names.contains(fields[0].toLowerCase())) {
        continue;
      }
      final processId = int.tryParse(fields[1]);
      if (processId != null) {
        ids.add(processId);
      }
    }
    return ids.toList(growable: false);
  }

  static List<int> _matchingProcessIds(List<String> processNames) {
    try {
      final result = Process.runSync('tasklist.exe', [
        '/FO',
        'CSV',
        '/NH',
      ], runInShell: false);
      return parseTasklistProcessIds(result.stdout.toString(), processNames);
    } catch (_) {
      return const [];
    }
  }

  static bool _isRunning(List<String> processNames) {
    return _matchingProcessIds(processNames).isNotEmpty;
  }
}

int traceBytesOf(List<Map<String, Object?>> locations, Set<String> selected) {
  return locations
      .where((location) => selected.contains(location['path']))
      .fold<int>(0, (sum, location) => sum + (location['bytes'] as int? ?? 0));
}

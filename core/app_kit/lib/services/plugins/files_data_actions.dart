import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

const String kFilesPermission = 'files';

/// 把相对应用数据目录的路径归一化成绝对路径；越出数据目录或非法输入返回 null。
String? _resolveDataPath(Directory dataDirectory, String raw) {
  final root = p.normalize(p.absolute(dataDirectory.path));
  final trimmed = raw.trim();
  if (trimmed.contains('\u0000')) {
    return null;
  }
  final normalizedInput = trimmed.replaceAll('\\', '/');
  if (normalizedInput.startsWith('/') ||
      p.isAbsolute(normalizedInput) ||
      RegExp(r'^[A-Za-z]:').hasMatch(normalizedInput)) {
    return null;
  }
  final target = p.normalize(p.absolute(p.join(root, normalizedInput)));
  if (!p.equals(target, root) && !p.isWithin(root, target)) {
    return null;
  }
  return target;
}

String _relativeToData(Directory dataDirectory, String absolute) {
  final root = p.normalize(p.absolute(dataDirectory.path));
  final relative = p.relative(absolute, from: root);
  if (relative == '.') {
    return '';
  }
  return p.posix.joinAll(p.split(relative));
}

abstract class _FilesDataHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  const _FilesDataHandler();

  @override
  Set<String> get requiredPermissions => const <String>{kFilesPermission};

  @override
  String get id;

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  );
}

/// 把相对数据目录的路径解析成绝对路径，供官方插件访问升级保留的旧数据目录。
final class FilesDataResolveHandler extends _FilesDataHandler {
  const FilesDataResolveHandler();

  @override
  String get id => 'files.data.resolve';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final raw = params['relativePath'];
    if (raw is! String || raw.trim().isEmpty) {
      return const PluginActionResult.failure(
        '缺少 relativePath',
        code: 'bad_params',
      );
    }
    final target = _resolveDataPath(context.dataDirectory, raw);
    if (target == null) {
      return const PluginActionResult.failure(
        '路径必须位于应用数据目录内',
        code: 'bad_params',
      );
    }
    final type = await FileSystemEntity.type(target, followLinks: false);
    final exists = type != FileSystemEntityType.notFound;
    return PluginActionResult(
      state: <String, Object?>{
        'path': target,
        'exists': exists,
        'isDirectory': type == FileSystemEntityType.directory,
      },
    );
  }
}

/// 列出数据目录内某个目录（可选递归）的子项。
final class FilesDataListHandler extends _FilesDataHandler
    implements PluginActionTimeoutAware {
  const FilesDataListHandler();

  @override
  String get id => 'files.data.list';

  @override
  Duration get timeout => const Duration(seconds: 60);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final raw = params['relativePath'];
    final relativePath = raw is String ? raw.trim() : '';
    final recursive = params['recursive'] == true;
    final target = _resolveDataPath(context.dataDirectory, relativePath);
    if (target == null) {
      return const PluginActionResult.failure(
        '路径必须位于应用数据目录内',
        code: 'bad_params',
      );
    }
    final directory = Directory(target);
    if (!await directory.exists()) {
      return PluginActionResult(
        state: <String, Object?>{
          'entries': const <Object?>[],
          'count': 0,
          'exists': false,
        },
      );
    }
    final entries = <Map<String, Object?>>[];
    try {
      await for (final entity in directory.list(
        recursive: recursive,
        followLinks: false,
      )) {
        final isDirectory = entity is Directory;
        var sizeBytes = 0;
        if (entity is File) {
          try {
            sizeBytes = await entity.length();
          } catch (_) {
            sizeBytes = 0;
          }
        }
        entries.add(<String, Object?>{
          'name': p.basename(entity.path),
          'relativePath': _relativeToData(context.dataDirectory, entity.path),
          'isDirectory': isDirectory,
          'sizeBytes': sizeBytes,
        });
      }
    } catch (error) {
      return PluginActionResult.failure('读取目录失败：$error');
    }
    entries.sort(
      (a, b) => '${a['relativePath']}'.compareTo('${b['relativePath']}'),
    );
    return PluginActionResult(
      state: <String, Object?>{
        'entries': entries,
        'count': entries.length,
        'exists': true,
      },
    );
  }
}

/// 在数据目录内重命名/移动文件或目录。
final class FilesDataRenameHandler extends _FilesDataHandler
    implements PluginActionTimeoutAware {
  const FilesDataRenameHandler();

  @override
  String get id => 'files.data.rename';

  @override
  Duration get timeout => const Duration(seconds: 60);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final rawFrom = params['relativePath'];
    final rawTo = params['newRelativePath'];
    if (rawFrom is! String ||
        rawFrom.trim().isEmpty ||
        rawTo is! String ||
        rawTo.trim().isEmpty) {
      return const PluginActionResult.failure(
        '缺少 relativePath 或 newRelativePath',
        code: 'bad_params',
      );
    }
    final from = _resolveDataPath(context.dataDirectory, rawFrom);
    final to = _resolveDataPath(context.dataDirectory, rawTo);
    if (from == null || to == null) {
      return const PluginActionResult.failure(
        '路径必须位于应用数据目录内',
        code: 'bad_params',
      );
    }
    if (p.equals(from, to)) {
      return const PluginActionResult.failure('源路径与目标路径相同', code: 'bad_params');
    }
    final type = await FileSystemEntity.type(from, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      return const PluginActionResult.failure('源路径不存在', code: 'not_found');
    }
    if (await FileSystemEntity.type(to, followLinks: false) !=
        FileSystemEntityType.notFound) {
      return const PluginActionResult.failure('目标路径已存在', code: 'exists');
    }
    try {
      final parent = Directory(p.dirname(to));
      if (!await parent.exists()) {
        await parent.create(recursive: true);
      }
      if (type == FileSystemEntityType.directory) {
        await Directory(from).rename(to);
      } else {
        await File(from).rename(to);
      }
    } catch (error) {
      return PluginActionResult.failure('重命名失败：$error');
    }
    return PluginActionResult(
      state: <String, Object?>{
        'renamed': true,
        'fromRelativePath': _relativeToData(context.dataDirectory, from),
        'toRelativePath': _relativeToData(context.dataDirectory, to),
      },
    );
  }
}

List<PluginActionHandler> filesDataActionHandlers() =>
    const <PluginActionHandler>[
      FilesDataResolveHandler(),
      FilesDataListHandler(),
      FilesDataRenameHandler(),
    ];

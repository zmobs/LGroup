import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:path/path.dart' as p;

import '../../data/library_type_rules.dart';
import '../../models/library_bucket.dart';
import '../../models/library_group.dart';
import '../../models/library_item.dart';
import '../library/library_cover_cache.dart';
import '../lyrics_parser.dart';
import '../library_service.dart';
import '../ncm_decoder.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

const String kLibraryPermission = 'library';
const String kLibrarySharedPermission = 'library.shared';
const String kLibraryUriPrefix = 'library://item/';

/// 资料库分组全部宿主动作。
List<PluginActionHandler> libraryActionHandlers() =>
    const <PluginActionHandler>[
      LibraryStatusHandler(),
      LibraryItemsListHandler(),
      LibraryItemGetHandler(),
      LibraryItemImportHandler(),
      LibraryItemResolveHandler(),
      LibraryItemUpdateHandler(),
      LibraryItemDeleteHandler(),
      LibraryItemShareHandler(),
      LibraryItemUnshareHandler(),
      LibraryFoldersListHandler(),
      LibraryItemMetadataHandler(),
    ];

/// 插件导入的资料库条目来源标记；用于按插件隔离读写范围。
String libraryPluginSourceKind(String pluginId) => 'plugin:${pluginId.trim()}';

final class _LibraryActionException implements Exception {
  const _LibraryActionException(this.code, this.message);

  final String code;
  final String message;
}

abstract class _LibraryActionHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  const _LibraryActionHandler();

  @override
  Set<String> get requiredPermissions => const <String>{kLibraryPermission};

  @override
  String get id;

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final pluginId = context.pluginId.trim();
    if (pluginId.isEmpty) {
      return const PluginActionResult.failure('缺少调用插件身份', code: 'forbidden');
    }
    try {
      await libraryServiceForContext(context).ensurePluginSandbox(pluginId);
      return await run(context, params, pluginId);
    } on _LibraryActionException catch (error) {
      return PluginActionResult.failure(error.message, code: error.code);
    } on LibraryItemReferencedException catch (error) {
      return PluginActionResult.failure(error.message, code: 'item_referenced');
    } on LibraryException catch (error) {
      return PluginActionResult.failure(error.message, code: 'library_error');
    } catch (error) {
      return PluginActionResult.failure('资料库操作失败：$error');
    }
  }

  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  );
}

LibraryService libraryServiceForContext(PluginInvocationContext context) =>
    LibraryService.sharedFor(context.dataDirectory);

bool _ownedBy(LibraryItem item, String pluginId) =>
    item.ownedByPlugin(pluginId);

/// 其他插件的私有沙盒条目对调用插件完全不可见（视为不存在）。
bool _ownedByOtherPlugin(LibraryItem item, String pluginId) =>
    item.isPrivate && !_ownedBy(item, pluginId);

/// 读取用户共享条目（含文件夹树、按路径解析）必须显式声明 library.shared；
/// 只声明 library 时仅能访问当前插件自己沙盒内的条目。
void _requireSharedLibrary(PluginInvocationContext context) {
  if (!context.hasPermission(kLibrarySharedPermission)) {
    throw const _LibraryActionException(
      'permission_missing',
      '读取用户共享资料库需要声明 library.shared 权限',
    );
  }
}

/// 校验单条条目对调用插件可见：其他插件私有条目一律视为不存在；
/// 其他来源的共享条目需要 library.shared。
void _requireItemVisible(
  PluginInvocationContext context,
  LibraryItem? item,
  String pluginId,
) {
  if (item == null || _ownedByOtherPlugin(item, pluginId)) {
    throw const _LibraryActionException('not_found', '条目不存在');
  }
  if (!_ownedBy(item, pluginId)) {
    _requireSharedLibrary(context);
  }
}

String? _itemIdFromParams(Map<String, Object?> params) {
  final rawId = params['id'];
  if (rawId is String && rawId.trim().isNotEmpty) {
    return rawId.trim();
  }
  final rawUri = params['uri'];
  if (rawUri is String) {
    final uri = rawUri.trim();
    if (uri.startsWith(kLibraryUriPrefix)) {
      final id = uri.substring(kLibraryUriPrefix.length).trim();
      if (id.isNotEmpty) {
        return id;
      }
    }
  }
  return null;
}

String _requireItemId(Map<String, Object?> params) {
  final id = _itemIdFromParams(params);
  if (id == null) {
    throw const _LibraryActionException(
      'bad_params',
      '缺少合法的条目 id 或 library://item/<id> 地址',
    );
  }
  return id;
}

int _intParam(
  Map<String, Object?> params,
  String key, {
  required int fallback,
  int? min,
  int? max,
}) {
  final raw = params[key];
  if (raw == null) {
    return fallback;
  }
  final value = raw is int
      ? raw
      : raw is num
      ? raw.toInt()
      : int.tryParse('$raw'.trim());
  if (value == null) {
    throw _LibraryActionException('bad_params', '参数 $key 必须是整数');
  }
  if ((min != null && value < min) || (max != null && value > max)) {
    throw _LibraryActionException('bad_params', '参数 $key 超出允许范围');
  }
  return value;
}

List<String> _requirePaths(Map<String, Object?> params) {
  final raw = params['paths'];
  if (raw is! List || raw.isEmpty) {
    throw const _LibraryActionException('bad_params', 'paths 必须是非空路径数组');
  }
  if (raw.length > 100) {
    throw const _LibraryActionException('bad_params', '单次最多导入 100 个路径');
  }
  final paths = <String>[];
  for (final entry in raw) {
    if (entry is! String || entry.trim().isEmpty) {
      throw const _LibraryActionException('bad_params', 'paths 的每一项必须是非空字符串');
    }
    paths.add(entry.trim());
  }
  return paths;
}

String _parseScope(Map<String, Object?> params) {
  final raw = params['scope'];
  if (raw == null) {
    return 'own';
  }
  if (raw is! String) {
    throw const _LibraryActionException('bad_params', 'scope 必须是字符串');
  }
  final scope = raw.trim();
  if (scope != 'own' && scope != 'shared' && scope != 'all') {
    throw const _LibraryActionException(
      'bad_params',
      'scope 只支持 own / shared / all',
    );
  }
  return scope;
}

bool _visibleInScope(LibraryItem item, String pluginId, String scope) {
  final own = _ownedBy(item, pluginId);
  final shared = item.isShared;
  return switch (scope) {
    'own' => own,
    'shared' => shared,
    'all' => own || shared,
    _ => false,
  };
}

Map<String, Object?> libraryItemToJson(
  LibraryItem item, {
  required bool owned,
}) {
  return <String, Object?>{
    'id': item.id,
    'uri': '$kLibraryUriPrefix${item.id}',
    'bucket': item.bucket.databaseValue,
    'extension': item.extension,
    'mediaKind': item.mediaKind.databaseValue,
    'fileName': item.fileName,
    'mime': item.mime,
    'sizeBytes': item.sizeBytes,
    'width': item.width,
    'height': item.height,
    'durationMs': item.durationMs,
    'takenAt': item.takenAt,
    'importedAt': item.importedAt,
    'note': item.note,
    'favorite': item.favorite,
    'folderId': item.folderId,
    'owned': owned,
    'visibility': item.visibility.databaseValue,
  };
}

Map<String, Object?> _groupToJson(LibraryGroup group) {
  return <String, Object?>{
    'id': group.id,
    'name': group.name,
    'note': group.note,
    'coverItemId': group.coverItemId,
    'sortOrder': group.sortOrder,
    'parentId': group.parentId,
    'createdAt': group.createdAt,
    'updatedAt': group.updatedAt,
  };
}

final class LibraryStatusHandler extends _LibraryActionHandler {
  const LibraryStatusHandler();

  @override
  String get id => 'library.status';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    final service = libraryServiceForContext(context);
    final items = await service.allItems(includePrivate: true);
    final buckets = <String, int>{
      for (final bucket in LibraryBucket.values) bucket.databaseValue: 0,
    };
    var ownCount = 0;
    for (final item in items) {
      if (!_ownedBy(item, pluginId)) {
        continue;
      }
      ownCount++;
      buckets[item.bucket.databaseValue] =
          (buckets[item.bucket.databaseValue] ?? 0) + 1;
    }
    return PluginActionResult(
      state: <String, Object?>{
        'itemCount': ownCount,
        'totalItemCount': context.hasPermission(kLibrarySharedPermission)
            ? items.length
            : ownCount,
        'buckets': buckets,
      },
    );
  }
}

final class LibraryItemsListHandler extends _LibraryActionHandler
    implements PluginActionTimeoutAware {
  const LibraryItemsListHandler();

  @override
  String get id => 'library.items.list';

  @override
  Duration get timeout => const Duration(seconds: 60);

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    LibraryBucket? bucket;
    final rawBucket = params['bucket'];
    if (rawBucket != null && '$rawBucket'.trim().isNotEmpty) {
      bucket = LibraryBucket.tryParse('$rawBucket'.trim());
      if (bucket == null) {
        throw const _LibraryActionException('bad_params', '未知的资料库分类');
      }
    }
    LibraryMediaKind? mediaKind;
    final rawMediaKind = params['mediaKind'];
    if (rawMediaKind != null && '$rawMediaKind'.trim().isNotEmpty) {
      mediaKind = LibraryMediaKind.tryParse('$rawMediaKind'.trim());
      if (mediaKind == null) {
        throw const _LibraryActionException('bad_params', '未知的媒体类型');
      }
    }
    String extension = '';
    final rawExtension = params['extension'];
    if (rawExtension != null) {
      if (rawExtension is! String) {
        throw const _LibraryActionException('bad_params', 'extension 必须是字符串');
      }
      extension = LibraryTypeRules.normalizeExtension(rawExtension);
    }
    String query = '';
    final rawQuery = params['query'];
    if (rawQuery != null) {
      if (rawQuery is! String) {
        throw const _LibraryActionException('bad_params', 'query 必须是字符串');
      }
      query = rawQuery.trim().toLowerCase();
    }
    bool? favorite;
    if (params.containsKey('favorite') && params['favorite'] != null) {
      if (params['favorite'] is! bool) {
        throw const _LibraryActionException('bad_params', 'favorite 必须是布尔值');
      }
      favorite = params['favorite'] as bool;
    }
    final scope = _parseScope(params);
    if (scope != 'own') {
      _requireSharedLibrary(context);
    }
    final limit = _intParam(params, 'limit', fallback: 100, min: 1, max: 200);
    final offset = _intParam(params, 'offset', fallback: 0, min: 0);

    final service = libraryServiceForContext(context);
    final items = await service.allItems(includePrivate: true);
    final filtered =
        <LibraryItem>[
          for (final item in items)
            if (_visibleInScope(item, pluginId, scope) &&
                (bucket == null || item.bucket == bucket) &&
                (mediaKind == null || item.mediaKind == mediaKind) &&
                (extension.isEmpty || item.extension == extension) &&
                (favorite == null || item.favorite == favorite) &&
                (query.isEmpty ||
                    item.fileName.toLowerCase().contains(query) ||
                    item.note.toLowerCase().contains(query)))
              item,
        ]..sort((a, b) {
          final byTime = b.importedAt.compareTo(a.importedAt);
          if (byTime != 0) {
            return byTime;
          }
          return a.fileName.compareTo(b.fileName);
        });
    final start = offset >= filtered.length ? filtered.length : offset;
    final end = start + limit >= filtered.length
        ? filtered.length
        : start + limit;
    final page = filtered.sublist(start, end);
    return PluginActionResult(
      state: <String, Object?>{
        'items': <Object?>[
          for (final item in page)
            libraryItemToJson(item, owned: _ownedBy(item, pluginId)),
        ],
        'total': filtered.length,
        'count': page.length,
        'offset': start,
        'hasMore': end < filtered.length,
      },
    );
  }
}

final class LibraryItemGetHandler extends _LibraryActionHandler {
  const LibraryItemGetHandler();

  @override
  String get id => 'library.item.get';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    final id = _requireItemId(params);
    final service = libraryServiceForContext(context);
    final item = await service.itemById(id);
    _requireItemVisible(context, item, pluginId);
    final visibleItem = item!;
    return PluginActionResult(
      state: <String, Object?>{
        'item': libraryItemToJson(
          visibleItem,
          owned: _ownedBy(visibleItem, pluginId),
        ),
      },
    );
  }
}

final class LibraryItemImportHandler extends _LibraryActionHandler
    implements PluginActionTimeoutAware {
  const LibraryItemImportHandler();

  @override
  String get id => 'library.item.import';

  @override
  Set<String> get requiredPermissions => const <String>{
    kLibraryPermission,
    'files',
  };

  @override
  Duration get timeout => const Duration(seconds: 600);

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    final paths = _requirePaths(params);
    final service = libraryServiceForContext(context);
    final prepared = await _prepareImportPaths(paths);
    try {
      final result = await service.importPaths(
        prepared.paths,
        sourceKind: libraryPluginSourceKind(pluginId),
        ownerPlugin: pluginId,
        visibility: LibraryItemVisibility.private,
      );
      final canReadShared = context.hasPermission(kLibrarySharedPermission);
      return PluginActionResult(
        state: <String, Object?>{
          'added': result.added,
          'duplicates': result.duplicates,
          'skipped': result.skipped,
          'failed': result.failed,
          'hasChanges': result.hasChanges,
          'summary': result.summaryText,
          'items': <Object?>[
            for (final item in result.items)
              if (canReadShared || _ownedBy(item, pluginId))
                libraryItemToJson(item, owned: _ownedBy(item, pluginId)),
          ],
          'errors': <Object?>[...result.errors],
        },
      );
    } finally {
      for (final directory in prepared.tempDirectories) {
        try {
          if (await directory.exists()) {
            await directory.delete(recursive: true);
          }
        } catch (_) {}
      }
    }
  }

  /// `.ncm` 是加密容器，不能直接入库：先解密到临时 mp3/flac，再交给资料库按音频入库。
  Future<_PreparedImportPaths> _prepareImportPaths(List<String> paths) async {
    final resolved = <String>[];
    final tempDirectories = <Directory>[];
    try {
      for (final path in paths) {
        if (p.extension(path).toLowerCase() != '.ncm') {
          resolved.add(path);
          continue;
        }
        final source = File(path);
        if (!await source.exists()) {
          resolved.add(path);
          continue;
        }
        final NcmDecodeResult decoded;
        try {
          final bytes = await source.readAsBytes();
          decoded = await Isolate.run(() => NcmDecoder.decode(bytes));
        } catch (error) {
          throw LibraryException('无法解密 ${p.basename(path)}：$error');
        }
        final tempDirectory = await Directory.systemTemp.createTemp(
          'lgroup_library_ncm_',
        );
        tempDirectories.add(tempDirectory);
        final target = File(
          p.join(
            tempDirectory.path,
            '${p.basenameWithoutExtension(path)}.${decoded.format}',
          ),
        );
        await target.writeAsBytes(decoded.audio, flush: true);
        resolved.add(target.path);
      }
      return _PreparedImportPaths(resolved, tempDirectories);
    } catch (error) {
      for (final directory in tempDirectories) {
        try {
          if (await directory.exists()) {
            await directory.delete(recursive: true);
          }
        } catch (_) {}
      }
      rethrow;
    }
  }
}

final class _PreparedImportPaths {
  const _PreparedImportPaths(this.paths, this.tempDirectories);

  final List<String> paths;
  final List<Directory> tempDirectories;
}

/// 按本地文件路径批量查找已导入的资料库条目；不暴露本地路径。
final class LibraryItemResolveHandler extends _LibraryActionHandler
    implements PluginActionTimeoutAware {
  const LibraryItemResolveHandler();

  @override
  String get id => 'library.item.resolve';

  @override
  Duration get timeout => const Duration(seconds: 60);

  @override
  Set<String> get requiredPermissions => const <String>{
    kLibraryPermission,
    'files',
  };

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    final raw = params['paths'];
    if (raw is! List || raw.isEmpty) {
      throw const _LibraryActionException('bad_params', 'paths 必须是非空路径数组');
    }
    if (raw.length > 500) {
      throw const _LibraryActionException('bad_params', '单次最多解析 500 个路径');
    }
    final service = libraryServiceForContext(context);
    final entries = <Map<String, Object?>>[];
    for (final entry in raw) {
      if (entry is! String || entry.trim().isEmpty) {
        throw const _LibraryActionException('bad_params', 'paths 的每一项必须是非空字符串');
      }
      final path = entry.trim();
      final item = await service.itemForSourcePath(path);
      if (item != null &&
          !_ownedByOtherPlugin(item, pluginId) &&
          !_ownedBy(item, pluginId)) {
        _requireSharedLibrary(context);
      }
      final visible = item != null && !_ownedByOtherPlugin(item, pluginId)
          ? item
          : null;
      entries.add(<String, Object?>{
        'path': path,
        'item': visible == null
            ? null
            : libraryItemToJson(visible, owned: _ownedBy(visible, pluginId)),
      });
    }
    return PluginActionResult(
      state: <String, Object?>{'entries': entries, 'count': entries.length},
    );
  }
}

final class LibraryItemUpdateHandler extends _LibraryActionHandler {
  const LibraryItemUpdateHandler();

  @override
  String get id => 'library.item.update';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    final id = _requireItemId(params);
    final service = libraryServiceForContext(context);
    final item = await service.itemById(id);
    if (item == null || _ownedByOtherPlugin(item, pluginId)) {
      throw const _LibraryActionException('not_found', '条目不存在');
    }
    if (!_ownedBy(item, pluginId)) {
      throw const _LibraryActionException('forbidden', '只能修改本插件导入的资料库条目');
    }

    String? fileName;
    if (params.containsKey('fileName')) {
      final raw = params['fileName'];
      if (raw is! String) {
        throw const _LibraryActionException('bad_params', 'fileName 必须是字符串');
      }
      final trimmed = raw.trim();
      if (trimmed.isEmpty || trimmed.length > 200) {
        throw const _LibraryActionException(
          'bad_params',
          'fileName 长度需在 1~200 个字符之间',
        );
      }
      if (trimmed.contains('/') || trimmed.contains(r'\')) {
        throw const _LibraryActionException('bad_params', 'fileName 不能包含路径分隔符');
      }
      fileName = trimmed;
    }
    String? note;
    if (params.containsKey('note')) {
      final raw = params['note'];
      if (raw is! String) {
        throw const _LibraryActionException('bad_params', 'note 必须是字符串');
      }
      if (raw.length > 2000) {
        throw const _LibraryActionException('bad_params', 'note 不能超过 2000 个字符');
      }
      note = raw.trim();
    }
    bool? favorite;
    if (params.containsKey('favorite')) {
      final raw = params['favorite'];
      if (raw is! bool) {
        throw const _LibraryActionException('bad_params', 'favorite 必须是布尔值');
      }
      favorite = raw;
    }
    if (fileName == null && note == null && favorite == null) {
      throw const _LibraryActionException(
        'bad_params',
        '至少提供 fileName / note / favorite 之一',
      );
    }

    final updated = await service.updateItem(
      item.copyWith(fileName: fileName, note: note, favorite: favorite),
    );
    return PluginActionResult(
      state: <String, Object?>{'item': libraryItemToJson(updated, owned: true)},
    );
  }
}

final class LibraryItemDeleteHandler extends _LibraryActionHandler {
  const LibraryItemDeleteHandler();

  @override
  String get id => 'library.item.delete';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    final id = _requireItemId(params);
    if (params['confirm'] != true) {
      throw const _LibraryActionException(
        'confirmation_required',
        '删除资料库条目需要显式传入 confirm: true',
      );
    }
    final service = libraryServiceForContext(context);
    final item = await service.itemById(id);
    if (item == null || _ownedByOtherPlugin(item, pluginId)) {
      throw const _LibraryActionException('not_found', '条目不存在');
    }
    if (!_ownedBy(item, pluginId)) {
      throw const _LibraryActionException('forbidden', '只能删除本插件导入的资料库条目');
    }
    await service.deleteItem(item);
    return PluginActionResult(
      state: <String, Object?>{'deleted': true, 'id': item.id},
    );
  }
}

final class LibraryItemShareHandler extends _LibraryActionHandler {
  const LibraryItemShareHandler();

  @override
  String get id => 'library.item.share';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    final id = _requireItemId(params);
    final service = libraryServiceForContext(context);
    final item = await service.itemById(id);
    _requireItemVisible(context, item, pluginId);
    final visible = item!;
    if (!_ownedBy(visible, pluginId)) {
      throw const _LibraryActionException('forbidden', '只能分享本插件私有的条目');
    }
    if (!visible.isPrivate) {
      throw const _LibraryActionException('bad_state', '条目已经在共享资料库中');
    }
    final updated = await service.shareItem(visible, pluginId);
    return PluginActionResult(
      state: <String, Object?>{
        'item': libraryItemToJson(updated, owned: true),
      },
    );
  }
}

final class LibraryItemUnshareHandler extends _LibraryActionHandler {
  const LibraryItemUnshareHandler();

  @override
  String get id => 'library.item.unshare';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    final id = _requireItemId(params);
    final service = libraryServiceForContext(context);
    final item = await service.itemById(id);
    _requireItemVisible(context, item, pluginId);
    final visible = item!;
    if (!_ownedBy(visible, pluginId)) {
      throw const _LibraryActionException('forbidden', '只能收回由本插件分享的条目');
    }
    if (visible.isPrivate) {
      throw const _LibraryActionException('bad_state', '条目已经是私有状态');
    }
    final updated = await service.unshareItem(visible, pluginId);
    return PluginActionResult(
      state: <String, Object?>{
        'item': libraryItemToJson(updated, owned: true),
      },
    );
  }
}

final class LibraryFoldersListHandler extends _LibraryActionHandler {
  const LibraryFoldersListHandler();

  @override
  String get id => 'library.folders.list';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    _requireSharedLibrary(context);
    final service = libraryServiceForContext(context);
    final folders = await service.folders();
    return PluginActionResult(
      state: <String, Object?>{
        'folders': <Object?>[
          for (final folder in folders) _groupToJson(folder),
        ],
        'count': folders.length,
      },
    );
  }
}

List<Map<String, Object?>> _lyricLinesFromText(String text) {
  final parsed = parseLrc(text);
  if (parsed.isNotEmpty) {
    return <Map<String, Object?>>[
      for (final line in parsed)
        <String, Object?>{
          'timeMs': line.timestamp.inMilliseconds,
          'text': line.text,
        },
    ];
  }
  final lines = <Map<String, Object?>>[];
  for (final raw in const LineSplitter().convert(text)) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      continue;
    }
    lines.add(<String, Object?>{'timeMs': 0, 'text': trimmed});
  }
  return lines;
}

/// 读取资料库音频的标签与歌词：音频标签来自对象文件，歌词优先内嵌，
/// 其次读取原文件同目录的同名 `.lrc` 侧车文件。
final class LibraryItemMetadataHandler extends _LibraryActionHandler
    implements PluginActionTimeoutAware {
  const LibraryItemMetadataHandler();

  @override
  String get id => 'library.item.metadata';

  @override
  Duration get timeout => const Duration(seconds: 30);

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    final id = _requireItemId(params);
    final service = libraryServiceForContext(context);
    final item = await service.itemById(id);
    _requireItemVisible(context, item, pluginId);
    final visibleItem = item!;
    if (visibleItem.mediaKind != LibraryMediaKind.audio) {
      throw _LibraryActionException(
        'bad_params',
        '条目「${visibleItem.fileName}」不是音频',
      );
    }
    final objectPath = service.absolutePathOf(visibleItem);
    if (!await File(objectPath).exists()) {
      throw const _LibraryActionException('file_missing', '音频文件已不在资料库');
    }

    AudioMetadata? metadata;
    try {
      metadata = readMetadata(File(objectPath), getImage: true);
    } catch (_) {
      metadata = null;
    }
    var coverUri = '';
    final pictures = metadata?.pictures ?? const <Picture>[];
    if (pictures.isNotEmpty) {
      Picture? cover;
      for (final picture in pictures) {
        if (picture.bytes.isNotEmpty) {
          cover = picture;
          if (picture.pictureType == PictureType.coverFront) {
            break;
          }
        }
      }
      final bytes = cover?.bytes;
      if (bytes != null &&
          bytes.isNotEmpty &&
          bytes.length <= LibraryCoverCache.maxBytes &&
          LibraryCoverCache.instance.put(
            context.dataDirectory,
            visibleItem.id,
            bytes,
          )) {
        coverUri = LibraryCoverCache.instance.uriFor(visibleItem.id);
      }
    }

    var lyricLines = <Map<String, Object?>>[];
    var lyricSource = '';
    final embeddedLyrics = metadata?.lyrics?.trim() ?? '';
    if (embeddedLyrics.isNotEmpty) {
      lyricLines = _lyricLinesFromText(embeddedLyrics);
      if (lyricLines.isNotEmpty) {
        lyricSource = 'embedded';
      }
    }
    if (lyricLines.isEmpty) {
      final sourceFile = visibleItem.sourcePath.trim();
      if (sourceFile.isNotEmpty && await File(sourceFile).exists()) {
        final sidecar = await loadLyricsForPath(sourceFile);
        if (sidecar != null && sidecar.isNotEmpty) {
          lyricLines = <Map<String, Object?>>[
            for (final line in sidecar)
              <String, Object?>{
                'timeMs': line.timestamp.inMilliseconds,
                'text': line.text,
              },
          ];
          lyricSource = 'sidecar';
        }
      }
    }

    final title = (metadata?.title ?? '').trim();
    final artist = (metadata?.artist ?? '').trim();
    final album = (metadata?.album ?? '').trim();
    return PluginActionResult(
      state: <String, Object?>{
        'metadata': <String, Object?>{
          'title': title.isEmpty
              ? p.basenameWithoutExtension(visibleItem.fileName)
              : title,
          'artist': artist,
          'album': album,
          'albumArtist': (metadata?.albumArtist ?? '').trim(),
          'durationMs':
              metadata?.duration?.inMilliseconds ?? visibleItem.durationMs,
          'bitrate': metadata?.bitrate ?? 0,
          'sampleRate': metadata?.sampleRate ?? 0,
        },
        'lyrics': lyricLines,
        'lyricSource': lyricSource,
        'coverUri': coverUri,
      },
    );
  }
}

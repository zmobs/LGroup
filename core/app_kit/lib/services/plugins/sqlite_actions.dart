import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../core/app_logger.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

/// 一次打开中的 SQLite 会话；插件只拿得到 [PluginSessionHandle.id]。
final class SqliteSession {
  const SqliteSession({required this.database, required this.path});

  final Database database;
  final String path;
}

/// SQLite 插件能力：库连接留在宿主，插件通过 `sqlite.*` 动作按会话 id 操作。
///
/// 所有写操作都只接受结构化参数（表、列、rowid、values），表名和列名先与
/// `sqlite_master` / `PRAGMA table_info` 对齐；原始 SQL 只在显式 `sqlite.exec`
/// 里执行，并由页面二次确认。
abstract class SqliteActionHandler
    implements
        PluginActionHandler,
        PluginActionTimeoutAware,
        PluginActionPermissionAware {
  const SqliteActionHandler();

  @override
  Set<String> get requiredPermissions => const <String>{'files'};

  @override
  Duration get timeout => const Duration(minutes: 2);

  SqliteSession? _session(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) {
    final id = params['id'];
    if (id is! String || id.trim().isEmpty) {
      return null;
    }
    return context.sessionValue<SqliteSession>(id.trim(), kind: 'sqlite');
  }
}

/// 打开用户选中的 SQLite 文件，建立插件会话。
final class SqliteOpenHandler extends SqliteActionHandler {
  const SqliteOpenHandler();

  @override
  String get id => 'sqlite.open';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final rawPath = params['path'];
    final path = rawPath is String ? rawPath.trim() : '';
    if (path.isEmpty) {
      return const PluginActionResult.failure(
        '缺少数据库路径，请先用文件选择器选择 .db / .sqlite 文件',
        code: 'bad_params',
      );
    }
    final file = File(path);
    if (!await file.exists()) {
      return const PluginActionResult.failure(
        '数据库文件不存在',
        code: 'file_not_found',
      );
    }
    if (!await _hasSqliteHeader(file)) {
      return const PluginActionResult.failure(
        '这不是有效的 SQLite 数据库文件',
        code: 'not_sqlite',
      );
    }
    try {
      final sessions = context.sessions;
      if (sessions != null) {
        for (final handle in sessions.handles.toList(growable: false)) {
          if (handle.pluginId == context.pluginId && handle.kind == 'sqlite') {
            await context.closeSession(handle.id);
          }
        }
      }
      final database = await databaseFactory.openDatabase(path);
      final session = SqliteSession(database: database, path: path);
      final handle = context.openSession(
        kind: 'sqlite',
        value: session,
        onDispose: () => database.close(),
      );
      final tables = await _tableList(database);
      return PluginActionResult(
        state: <String, Object?>{
          'open': true,
          'sessionId': handle.id,
          'dbPath': path,
          'tables': tables,
          'tableCount': tables.length,
          'page': 0,
          'total': 0,
          'pageCount': 0,
          'sqlRows': const <Object?>[],
          'sqlColumns': const <Object?>[],
          'sqlAffected': 0,
        },
        form: <String, Object?>{
          'sql': '',
          'row': <String, Object?>{},
          'addOpen': false,
          'editOpen': false,
        },
        toast: '已打开 ${file.uri.pathSegments.last}',
      );
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'SqlitePlugin',
        '打开数据库失败 $path',
        error: error,
        stackTrace: stackTrace,
      );
      return PluginActionResult.failure(
        '打开数据库失败：$error',
        code: 'sqlite_failed',
      );
    }
  }
}

/// 关闭当前插件的数据库会话。
final class SqliteCloseHandler extends SqliteActionHandler {
  const SqliteCloseHandler();

  @override
  String get id => 'sqlite.close';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final id = params['id'];
    if (id is! String || !await context.closeSession(id.trim())) {
      return const PluginActionResult.failure(
        '数据库会话不存在或已关闭',
        code: 'session_required',
      );
    }
    return const PluginActionResult(
      state: <String, Object?>{
        'open': false,
        'sessionId': '',
        'dbPath': '',
        'tables': <Object?>[],
        'tableCount': 0,
        'rows': <Object?>[],
        'columns': <Object?>[],
        'page': 0,
        'total': 0,
        'pageCount': 0,
      },
      toast: '数据库已关闭',
    );
  }
}

/// 重新读取表清单与每张表的行数。
final class SqliteTablesHandler extends SqliteActionHandler {
  const SqliteTablesHandler();

  @override
  String get id => 'sqlite.tables';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final session = _session(context, params);
    if (session == null) {
      return _sessionMissing();
    }
    try {
      final tables = await _tableList(session.database);
      return PluginActionResult(
        state: <String, Object?>{'tables': tables, 'tableCount': tables.length},
      );
    } catch (error, stackTrace) {
      return _sqliteFailure('读取表清单失败', error, stackTrace);
    }
  }
}

/// 读取一张表的一页数据与列定义。
final class SqliteTableHandler extends SqliteActionHandler {
  const SqliteTableHandler();

  @override
  String get id => 'sqlite.table';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final session = _session(context, params);
    if (session == null) {
      return _sessionMissing();
    }
    final table = params['table'];
    if (table is! String || table.trim().isEmpty) {
      return const PluginActionResult.failure('缺少表名', code: 'bad_params');
    }
    final page = _intParam(params['page']) ?? 0;
    try {
      final state = await _tableState(session.database, table.trim(), page);
      return PluginActionResult(state: state);
    } catch (error, stackTrace) {
      return _sqliteFailure('读取表数据失败', error, stackTrace);
    }
  }
}

/// 翻到上一页 / 下一页；页面只传方向和当前页，不自己算页号。
final class SqlitePageHandler extends SqliteActionHandler {
  const SqlitePageHandler();

  @override
  String get id => 'sqlite.page';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final session = _session(context, params);
    if (session == null) {
      return _sessionMissing();
    }
    final table = params['table'];
    if (table is! String || table.trim().isEmpty) {
      return const PluginActionResult.failure('缺少表名', code: 'bad_params');
    }
    final page = _intParam(params['page']) ?? 0;
    final delta = params['direction'] == 'prev' ? -1 : 1;
    try {
      final state = await _tableState(
        session.database,
        table.trim(),
        page + delta,
      );
      return PluginActionResult(state: state);
    } catch (error, stackTrace) {
      return _sqliteFailure('翻页失败', error, stackTrace);
    }
  }
}

/// 取一行原始值，供编辑弹窗初始化 `form.row`。
final class SqliteRowLoadHandler extends SqliteActionHandler {
  const SqliteRowLoadHandler();

  @override
  String get id => 'sqlite.row.load';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final session = _session(context, params);
    if (session == null) {
      return _sessionMissing();
    }
    final table = params['table'];
    final rowid = _intParam(params['rowid']);
    if (table is! String || table.trim().isEmpty || rowid == null) {
      return const PluginActionResult.failure('行参数不合法', code: 'bad_params');
    }
    try {
      final rows = await session.database.rawQuery(
        'SELECT rowid AS _rowid_, * FROM ${_q(table.trim())} '
        'WHERE rowid = ? LIMIT 1',
        <Object?>[rowid],
      );
      if (rows.isEmpty) {
        return const PluginActionResult.failure('这一行已不存在', code: 'row_missing');
      }
      return PluginActionResult(
        state: <String, Object?>{'editTable': table.trim()},
        form: <String, Object?>{
          'editOpen': true,
          'editRowid': rowid,
          'row': _jsonRow(rows.first),
        },
      );
    } catch (error, stackTrace) {
      return _sqliteFailure('读取行数据失败', error, stackTrace);
    }
  }
}

/// 生成一行空值，供新增弹窗初始化 `form.row`。
final class SqliteRowBlankHandler extends SqliteActionHandler {
  const SqliteRowBlankHandler();

  @override
  String get id => 'sqlite.row.blank';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final session = _session(context, params);
    if (session == null) {
      return _sessionMissing();
    }
    final table = params['table'];
    if (table is! String || table.trim().isEmpty) {
      return const PluginActionResult.failure('缺少表名', code: 'bad_params');
    }
    try {
      final columns = await _columns(session.database, table.trim());
      return PluginActionResult(
        state: <String, Object?>{'addTable': table.trim()},
        form: <String, Object?>{
          'addOpen': true,
          'row': <String, Object?>{
            for (final column in columns)
              if (column['key'] is String) column['key'] as String: null,
          },
        },
      );
    } catch (error, stackTrace) {
      return _sqliteFailure('读取表结构失败', error, stackTrace);
    }
  }
}

/// 新增一行；values 的键必须属于该表。
final class SqliteRowInsertHandler extends SqliteActionHandler {
  const SqliteRowInsertHandler();

  @override
  String get id => 'sqlite.row.insert';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final session = _session(context, params);
    if (session == null) {
      return _sessionMissing();
    }
    final table = params['table'];
    final values = await _values(session, table, params['values']);
    if (table is! String || table.trim().isEmpty || values == null) {
      return const PluginActionResult.failure('新增参数不合法', code: 'bad_params');
    }
    try {
      await session.database.insert(table.trim(), values);
      final state = await _tableState(
        session.database,
        table.trim(),
        _intParam(params['page']) ?? 0,
      );
      return PluginActionResult(
        state: state,
        form: const <String, Object?>{'addOpen': false},
        toast: '已新增一行',
      );
    } catch (error, stackTrace) {
      return _sqliteFailure('新增记录失败', error, stackTrace);
    }
  }
}

/// 按 rowid 更新一行。
final class SqliteRowUpdateHandler extends SqliteActionHandler {
  const SqliteRowUpdateHandler();

  @override
  String get id => 'sqlite.row.update';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final session = _session(context, params);
    if (session == null) {
      return _sessionMissing();
    }
    final table = params['table'];
    final rowid = _intParam(params['rowid']);
    final values = await _values(session, table, params['values']);
    if (table is! String ||
        table.trim().isEmpty ||
        rowid == null ||
        values == null ||
        values.isEmpty) {
      return const PluginActionResult.failure('更新参数不合法', code: 'bad_params');
    }
    try {
      final affected = await session.database.update(
        table.trim(),
        values,
        where: 'rowid = ?',
        whereArgs: <Object?>[rowid],
      );
      if (affected == 0) {
        return const PluginActionResult.failure('这一行已不存在', code: 'row_missing');
      }
      final state = await _tableState(
        session.database,
        table.trim(),
        _intParam(params['page']) ?? 0,
      );
      return PluginActionResult(
        state: state,
        form: const <String, Object?>{'editOpen': false},
        toast: '已保存这一行',
      );
    } catch (error, stackTrace) {
      return _sqliteFailure('更新记录失败', error, stackTrace);
    }
  }
}

/// 按 rowid 删除一行。
final class SqliteRowDeleteHandler extends SqliteActionHandler {
  const SqliteRowDeleteHandler();

  @override
  String get id => 'sqlite.row.delete';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final session = _session(context, params);
    if (session == null) {
      return _sessionMissing();
    }
    final table = params['table'];
    final rowid = _intParam(params['rowid']);
    if (table is! String || table.trim().isEmpty || rowid == null) {
      return const PluginActionResult.failure('删除参数不合法', code: 'bad_params');
    }
    try {
      final affected = await session.database.delete(
        table.trim(),
        where: 'rowid = ?',
        whereArgs: <Object?>[rowid],
      );
      if (affected == 0) {
        return const PluginActionResult.failure('这一行已不存在', code: 'row_missing');
      }
      final state = await _tableState(
        session.database,
        table.trim(),
        _intParam(params['page']) ?? 0,
      );
      return PluginActionResult(state: state, toast: '已删除 1 行');
    } catch (error, stackTrace) {
      return _sqliteFailure('删除记录失败', error, stackTrace);
    }
  }
}

/// 执行用户输入的 SQL：查询返回结果集，写语句返回影响行数。
final class SqliteExecHandler extends SqliteActionHandler {
  const SqliteExecHandler();

  @override
  String get id => 'sqlite.exec';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final session = _session(context, params);
    if (session == null) {
      return _sessionMissing();
    }
    final raw = params['sql'];
    final sql = raw is String ? raw.trim() : '';
    if (sql.isEmpty) {
      return const PluginActionResult.failure('SQL 不能为空', code: 'bad_params');
    }
    if (sql.length > 100 * 1024) {
      return const PluginActionResult.failure(
        'SQL 过长（上限 100 KiB）',
        code: 'bad_params',
      );
    }
    final isQuery = RegExp(
      r'^\s*(select|with|pragma|explain|values)\b',
      caseSensitive: false,
    ).hasMatch(sql);
    try {
      if (isQuery) {
        final rows = await session.database.rawQuery(sql);
        final columns = rows.isEmpty
            ? const <Map<String, Object?>>[]
            : <Map<String, Object?>>[
                for (final key in rows.first.keys)
                  <String, Object?>{'key': key, 'label': key},
              ];
        return PluginActionResult(
          state: <String, Object?>{
            'sqlKind': 'query',
            'sqlColumns': columns,
            'sqlRows': <Map<String, Object?>>[
              for (final row in rows) _jsonRow(row),
            ],
            'sqlAffected': 0,
            'sqlResultLabel': '返回 ${rows.length} 行',
          },
          toast: '查询完成，返回 ${rows.length} 行',
        );
      }
      final affected = await session.database.rawUpdate(sql);
      return PluginActionResult(
        state: <String, Object?>{
          'sqlKind': 'write',
          'sqlColumns': const <Object?>[],
          'sqlRows': const <Object?>[],
          'sqlAffected': affected,
          'sqlResultLabel': '影响 $affected 行',
        },
        toast: '执行完成，影响 $affected 行',
      );
    } catch (error, stackTrace) {
      return _sqliteFailure('SQL 执行失败', error, stackTrace);
    }
  }
}

PluginActionResult _sessionMissing() {
  return const PluginActionResult.failure(
    '数据库会话已关闭，请重新打开数据库',
    code: 'session_required',
  );
}

PluginActionResult _sqliteFailure(
  String message,
  Object error,
  StackTrace stackTrace,
) {
  AppLogger.instance.error(
    'SqlitePlugin',
    message,
    error: error,
    stackTrace: stackTrace,
  );
  return PluginActionResult(message: '$message：$error', code: 'sqlite_failed');
}

Future<bool> _hasSqliteHeader(File file) async {
  final handle = await file.open();
  try {
    final bytes = await handle.read(16);
    return bytes.length == 16 &&
        String.fromCharCodes(bytes) == 'SQLite format 3\u0000';
  } finally {
    await handle.close();
  }
}

Future<List<Map<String, Object?>>> _tableList(Database db) async {
  final rows = await db.rawQuery(
    "SELECT name FROM sqlite_master "
    "WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
  );
  final result = <Map<String, Object?>>[];
  for (final row in rows) {
    final name = row['name'];
    if (name is! String || name.isEmpty) {
      continue;
    }
    var count = 0;
    try {
      final countRows = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM ${_q(name)}',
      );
      count = countRows.isEmpty ? 0 : (countRows.first['c'] as int? ?? 0);
    } catch (_) {
      count = -1;
    }
    result.add(<String, Object?>{
      'name': name,
      'count': count,
      'countLabel': count < 0 ? '—' : '$count',
    });
  }
  return result;
}

Future<Map<String, Object?>> _tableState(
  Database db,
  String table,
  int page, {
  int pageSize = 50,
}) async {
  final tables = await _tableNames(db);
  if (!tables.contains(table)) {
    throw StateError('表不存在：$table');
  }
  final columns = await _columns(db, table);
  final countRows = await db.rawQuery('SELECT COUNT(*) AS c FROM ${_q(table)}');
  final total = countRows.isEmpty ? 0 : (countRows.first['c'] as int? ?? 0);
  final pageCount = math.max(1, (total + pageSize - 1) ~/ pageSize);
  final safePage = page.clamp(0, pageCount - 1);
  final offset = safePage * pageSize;

  var hasRowid = true;
  List<Map<String, Object?>> rows;
  try {
    rows = await db.rawQuery(
      'SELECT rowid AS _rowid_, * FROM ${_q(table)} '
      'ORDER BY rowid LIMIT ? OFFSET ?',
      <Object?>[pageSize, offset],
    );
  } catch (_) {
    hasRowid = false;
    rows = await db.rawQuery(
      'SELECT * FROM ${_q(table)} LIMIT ? OFFSET ?',
      <Object?>[pageSize, offset],
    );
  }

  return <String, Object?>{
    'table': table,
    'columns': columns,
    'rows': <Map<String, Object?>>[for (final row in rows) _jsonRow(row)],
    'page': safePage,
    'pageSize': pageSize,
    'total': total,
    'pageCount': pageCount,
    'hasPrev': safePage > 0,
    'hasNext': safePage + 1 < pageCount,
    'hasRowid': hasRowid,
  };
}

Future<Set<String>> _tableNames(Database db) async {
  final rows = await db.rawQuery(
    "SELECT name FROM sqlite_master WHERE type = 'table' "
    "AND name NOT LIKE 'sqlite_%'",
  );
  return <String>{
    for (final row in rows)
      if (row['name'] is String && (row['name'] as String).isNotEmpty)
        row['name'] as String,
  };
}

Future<List<Map<String, Object?>>> _columns(Database db, String table) async {
  final rows = await db.rawQuery('PRAGMA table_info(${_q(table)})');
  return <Map<String, Object?>>[
    for (final row in rows)
      if (row['name'] is String)
        <String, Object?>{
          'key': row['name'],
          'label': row['name'],
          'type': 'text',
          'description':
              row['type'] is String && (row['type'] as String).isNotEmpty
              ? '${row['type']}${row['pk'] == 1 ? ' · 主键' : ''}'
              : null,
        },
  ];
}

Future<Map<String, Object?>?> _values(
  SqliteSession session,
  Object? table,
  Object? rawValues,
) async {
  if (table is! String || table.trim().isEmpty || rawValues is! Map) {
    return null;
  }
  final columns = await _columns(session.database, table.trim());
  final allowed = <String>{
    for (final column in columns)
      if (column['key'] is String) column['key'] as String,
  };
  final values = <String, Object?>{};
  for (final entry in rawValues.entries) {
    final key = entry.key;
    if (key is String && allowed.contains(key)) {
      values[key] = entry.value;
    }
  }
  return values;
}

int? _intParam(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value.trim());
  }
  return null;
}

Map<String, Object?> _jsonRow(Map<String, Object?> row) {
  return <String, Object?>{
    for (final entry in row.entries) entry.key: _jsonValue(entry.value),
  };
}

Object? _jsonValue(Object? value) {
  if (value == null || value is String || value is num || value is bool) {
    return value;
  }
  if (value is Uint8List) {
    return '<BLOB ${value.length} bytes>';
  }
  if (value is List<int>) {
    return '<BLOB ${value.length} bytes>';
  }
  return '$value';
}

String _q(String identifier) => '"${identifier.replaceAll('"', '""')}"';

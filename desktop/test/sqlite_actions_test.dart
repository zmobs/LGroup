import 'dart:io';

import 'package:dobuilder_app_kit/services/plugins/plugin_session.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:dobuilder_app_kit/services/plugins/sqlite_actions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Directory> _makeDatabase() async {
  final root = await Directory.systemTemp.createTemp(
    'dobuilder_sqlite_plugin_',
  );
  final database = await databaseFactory.openDatabase('${root.path}/demo.db');
  await database.execute(
    'CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, age INTEGER)',
  );
  await database.insert('users', <String, Object?>{'name': 'Alice', 'age': 20});
  await database.insert('users', <String, Object?>{'name': 'Bob', 'age': 30});
  await database.close();
  return root;
}

PluginInvocationContext _context(PluginSessionStore sessions, Directory root) {
  return PluginInvocationContext(
    pluginId: 'com.dobuilder.sqlite_editor',
    dataDirectory: root,
    permissions: const <String>{'files'},
    sessions: sessions,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('SQLite 宿主动作', () {
    test('打开、浏览、增删改与 SQL 执行', () async {
      final root = await _makeDatabase();
      final sessions = PluginSessionStore();
      final context = _context(sessions, root);
      final path = '${root.path}/demo.db';
      try {
        final opened = await SqliteOpenHandler().invoke(
          context,
          <String, Object?>{'path': path},
        );
        expect(opened.ok, isTrue, reason: opened.message);
        final sessionId = opened.state['sessionId'] as String;
        expect(opened.state['open'], isTrue);
        final tables = opened.state['tables'] as List<Object?>;
        expect((tables.single as Map<String, Object?>)['name'], 'users');

        final table = await SqliteTableHandler().invoke(
          context,
          <String, Object?>{'id': sessionId, 'table': 'users', 'page': 0},
        );
        expect(table.ok, isTrue, reason: table.message);
        expect(table.state['total'], 2);
        expect(table.state['hasRowid'], isTrue);
        final columns = table.state['columns'] as List<Object?>;
        expect(
          <Object?>[
            for (final c in columns) (c as Map<String, Object?>)['key'],
          ],
          <Object?>['id', 'name', 'age'],
        );
        final rows = table.state['rows'] as List<Object?>;
        final alice = rows.first as Map<String, Object?>;
        expect(alice['name'], 'Alice');
        final aliceRowid = alice['_rowid_'];

        final loaded = await SqliteRowLoadHandler().invoke(
          context,
          <String, Object?>{
            'id': sessionId,
            'table': 'users',
            'rowid': aliceRowid,
          },
        );
        expect(loaded.ok, isTrue, reason: loaded.message);
        expect((loaded.form['row'] as Map<String, Object?>)['name'], 'Alice');

        final updated = await SqliteRowUpdateHandler().invoke(
          context,
          <String, Object?>{
            'id': sessionId,
            'table': 'users',
            'rowid': aliceRowid,
            'values': <String, Object?>{'name': 'Alicia', 'age': 21},
            'page': 0,
          },
        );
        expect(updated.ok, isTrue, reason: updated.message);
        expect(
          (updated.state['rows'] as List<Object?>)
              .cast<Map<String, Object?>>()
              .any((row) => row['name'] == 'Alicia'),
          isTrue,
        );

        final inserted = await SqliteRowInsertHandler().invoke(
          context,
          <String, Object?>{
            'id': sessionId,
            'table': 'users',
            'values': <String, Object?>{'name': 'Cara', 'age': 40},
            'page': 0,
          },
        );
        expect(inserted.ok, isTrue, reason: inserted.message);
        expect(inserted.state['total'], 3);

        final deleted = await SqliteRowDeleteHandler().invoke(
          context,
          <String, Object?>{
            'id': sessionId,
            'table': 'users',
            'rowid': aliceRowid,
            'page': 0,
          },
        );
        expect(deleted.ok, isTrue, reason: deleted.message);
        expect(deleted.state['total'], 2);

        final query = await SqliteExecHandler().invoke(
          context,
          <String, Object?>{
            'id': sessionId,
            'sql': 'SELECT name FROM users ORDER BY name',
          },
        );
        expect(query.ok, isTrue, reason: query.message);
        expect(query.state['sqlKind'], 'query');
        expect((query.state['sqlRows'] as List<Object?>), hasLength(2));

        final write = await SqliteExecHandler().invoke(
          context,
          <String, Object?>{
            'id': sessionId,
            'sql': "UPDATE users SET age = 50 WHERE name = 'Bob'",
          },
        );
        expect(write.ok, isTrue, reason: write.message);
        expect(write.state['sqlKind'], 'write');
        expect(write.state['sqlAffected'], 1);

        final closed = await SqliteCloseHandler().invoke(
          context,
          <String, Object?>{'id': sessionId},
        );
        expect(closed.ok, isTrue);
        final afterClose = await SqliteTablesHandler().invoke(
          context,
          <String, Object?>{'id': sessionId},
        );
        expect(afterClose.ok, isFalse);
        expect(afterClose.code, 'session_required');
      } finally {
        await sessions.dispose();
        await root.delete(recursive: true);
      }
    });

    test('拒绝非 SQLite 文件与非官方插件', () async {
      final root = await Directory.systemTemp.createTemp(
        'dobuilder_sqlite_invalid_',
      );
      final sessions = PluginSessionStore();
      final context = _context(sessions, root);
      try {
        final file = File('${root.path}/not.db');
        await file.writeAsString('not a database');
        final result = await SqliteOpenHandler().invoke(
          context,
          <String, Object?>{'path': file.path},
        );
        expect(result.ok, isFalse);
        expect(result.code, 'not_sqlite');

        final registry = PluginUiActionRegistry(
          handlers: <PluginActionHandler>[const SqliteOpenHandler()],
        );
        final dispatcher = registry.dispatcherFor(
          pluginId: 'com.example.sqlite',
          dataDirectory: root,
        );
        final forbidden = await dispatcher.dispatch(
          'sqlite.open',
          <String, Object?>{'path': '/tmp/x.db'},
        );
        expect(forbidden.ok, isFalse);
        expect(forbidden.code, 'forbidden');
      } finally {
        await sessions.dispose();
        await root.delete(recursive: true);
      }
    });
  });
}

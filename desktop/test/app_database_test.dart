import 'dart:io';

import 'package:lgroup_app_kit/data/app_database.dart';
import 'package:lgroup_app_kit/data/app_paths.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const String _password = 'correct-password';

Future<Directory> _tempDirectory() {
  return Directory.systemTemp.createTemp('do_builder_data_');
}

Future<void> _deleteDirectory(Directory directory) async {
  if (await directory.exists()) {
    await directory.delete(recursive: true);
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test(
    'creates an encrypted database inside the local data directory',
    () async {
      final directory = await _tempDirectory();
      final paths = AppPaths(dataDirectory: directory, migrateLegacy: false);
      final db = await AppDatabase.open(paths, password: _password);
      addTearDown(() async {
        await db.close();
        await _deleteDirectory(directory);
      });

      final databaseFile = File(p.join(directory.path, 'do_builder.db'));
      expect(await databaseFile.exists(), isTrue);
      expect(paths.diaryDirectory.path, p.join(directory.path, 'diary'));

      final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name = 'password_entries'",
      );
      expect(tables, isNotEmpty);

      final columns = await db.rawQuery('PRAGMA table_info(password_entries)');
      expect(
        columns.any((row) => row['name'] == 'auth_json'),
        isFalse,
        reason: '授权配置已下线，新库不应存在 auth_json 列',
      );
      for (final name in const ['phone', 'email', 'website']) {
        expect(
          columns.any((row) => row['name'] == name),
          isTrue,
          reason: '联系方式列 $name 必须存在',
        );
      }

      await db.insert('password_entries', {
        'title': 'GitHub',
        'username': 'me@example.com',
        'password': 'secret',
        'notes': '',
        'created_at': 1,
        'updated_at': 1,
      });

      final header = String.fromCharCodes(
        await databaseFile.openRead(0, 16).first,
      );
      expect(header, isNot('SQLite format 3\u0000'));
    },
  );

  test('rejects a wrong password', () async {
    final directory = await _tempDirectory();
    final paths = AppPaths(dataDirectory: directory, migrateLegacy: false);

    final db = await AppDatabase.open(paths, password: _password);
    await db.close();

    addTearDown(() => _deleteDirectory(directory));

    await expectLater(
      AppDatabase.open(paths, password: 'wrong-password'),
      throwsA(anything),
    );
  });

  test('rejects a database newer than the app schema', () async {
    final directory = await _tempDirectory();
    final paths = AppPaths(dataDirectory: directory, migrateLegacy: false);

    final db = await AppDatabase.open(paths, password: _password);
    await db.execute('PRAGMA user_version = ${AppDatabase.schemaVersion + 1}');
    await db.close();
    addTearDown(() => _deleteDirectory(directory));

    await expectLater(
      AppDatabase.open(paths, password: _password),
      throwsA(isA<DatabaseVersionException>()),
    );
  });

  test('migrates a legacy plaintext database', () async {
    final directory = await _tempDirectory();
    final paths = AppPaths(dataDirectory: directory, migrateLegacy: false);
    final databaseFile = paths.databaseFile;
    await databaseFile.parent.create(recursive: true);

    final plaintext = await databaseFactory.openDatabase(databaseFile.path);
    await AppDatabase.createSchema(plaintext);
    await plaintext.insert('password_entries', {
      'title': 'Old entry',
      'username': 'user',
      'password': 'pass',
      'notes': 'legacy',
      'created_at': 1,
      'updated_at': 1,
    });
    await plaintext.close();

    expect(await AppDatabase.inspectFile(paths), DatabaseFileState.plaintext);

    final db = await AppDatabase.open(
      paths,
      password: _password,
      migratePlaintext: true,
    );
    addTearDown(() async {
      await db.close();
      await _deleteDirectory(directory);
    });

    final rows = await db.query('password_entries');
    expect(rows, hasLength(1));
    expect(rows.first['title'], 'Old entry');

    final header = String.fromCharCodes(
      await databaseFile.openRead(0, 16).first,
    );
    expect(header, isNot('SQLite format 3\u0000'));
    expect(await File('${databaseFile.path}.plaintext').exists(), isFalse);

    expect(await AppDatabase.inspectFile(paths), DatabaseFileState.encrypted);
  });

  test('drops the legacy auth_json column on upgrade', () async {
    final directory = await _tempDirectory();
    final paths = AppPaths(dataDirectory: directory, migrateLegacy: false);
    final databaseFile = paths.databaseFile;
    await databaseFile.parent.create(recursive: true);

    // 造一个仍带 auth_json 列、且存有历史值的旧库（授权配置下线前的版本）。
    final plaintext = await databaseFactory.openDatabase(databaseFile.path);
    await plaintext.execute('''
      CREATE TABLE IF NOT EXISTS password_entries (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL,
        username TEXT NOT NULL DEFAULT '',
        password TEXT NOT NULL DEFAULT '',
        notes TEXT NOT NULL DEFAULT '',
        auth_json TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    await plaintext.insert('password_entries', {
      'title': 'Legacy entry',
      'username': 'user',
      'password': 'pass',
      'notes': 'legacy',
      'auth_json': '{"provider":"cloudflare","fields":{}}',
      'created_at': 1,
      'updated_at': 1,
    });
    await plaintext.execute('PRAGMA user_version = 3');
    await plaintext.close();

    final db = await AppDatabase.open(
      paths,
      password: _password,
      migratePlaintext: true,
    );
    addTearDown(() async {
      await db.close();
      await _deleteDirectory(directory);
    });

    final columns = await db.rawQuery('PRAGMA table_info(password_entries)');
    expect(
      columns.any((row) => row['name'] == 'auth_json'),
      isFalse,
      reason: '旧库升级后必须删除 auth_json 列',
    );

    // 删列只针对 auth_json，其它列与既有数据应原样保留。
    final rows = await db.query('password_entries');
    expect(rows, hasLength(1));
    expect(rows.first['title'], 'Legacy entry');
    expect(rows.first['notes'], 'legacy');
  });

  test('splits legacy username values into email and phone', () async {
    final directory = await _tempDirectory();
    final paths = AppPaths(dataDirectory: directory, migrateLegacy: false);
    final databaseFile = paths.databaseFile;
    await databaseFile.parent.create(recursive: true);

    // 造一个只有 username 一列的旧库（版本 3）。
    final plaintext = await databaseFactory.openDatabase(databaseFile.path);
    await plaintext.execute('''
      CREATE TABLE IF NOT EXISTS password_entries (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL,
        username TEXT NOT NULL DEFAULT '',
        password TEXT NOT NULL DEFAULT '',
        notes TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    Future<void> insert(String title, String username) =>
        plaintext.insert('password_entries', {
          'title': title,
          'username': username,
          'password': 'pass',
          'notes': '',
          'created_at': 1,
          'updated_at': 1,
        });
    await insert('Mail', 'me@example.com');
    await insert('Phone', '13800138000');
    await insert('Account', 'zhangsan');
    await plaintext.execute('PRAGMA user_version = 3');
    await plaintext.close();

    final db = await AppDatabase.open(
      paths,
      password: _password,
      migratePlaintext: true,
    );
    addTearDown(() async {
      await db.close();
      await _deleteDirectory(directory);
    });

    final rows = await db.query('password_entries', orderBy: 'id');
    expect(rows, hasLength(3));

    expect(rows[0]['email'], 'me@example.com');
    expect(rows[0]['username'], '');
    expect(rows[0]['phone'], '');

    expect(rows[1]['phone'], '13800138000');
    expect(rows[1]['username'], '');
    expect(rows[1]['email'], '');

    expect(rows[2]['username'], 'zhangsan');
    expect(rows[2]['email'], '');
    expect(rows[2]['phone'], '');
  });

  test(
    'v11 drops legacy vault_site_keys and creates plugin store tables',
    () async {
      final directory = await _tempDirectory();
      final paths = AppPaths(dataDirectory: directory, migrateLegacy: false);
      final databaseFile = paths.databaseFile;
      await databaseFile.parent.create(recursive: true);

      // 造一个 v10 旧库：只有旧的 vault_site_keys 表。
      final plaintext = await databaseFactory.openDatabase(databaseFile.path);
      await plaintext.execute('''
      CREATE TABLE IF NOT EXISTS vault_site_keys (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL DEFAULT '',
        origin TEXT NOT NULL DEFAULT '',
        kind TEXT NOT NULL DEFAULT 'web',
        public_key TEXT NOT NULL DEFAULT '',
        private_key TEXT NOT NULL DEFAULT '',
        require_confirm INTEGER NOT NULL DEFAULT 1,
        created_at INTEGER NOT NULL
      )
    ''');
      await plaintext.insert('vault_site_keys', {
        'id': 'legacy-site',
        'name': 'Legacy',
        'origin': 'http://127.0.0.1:8080',
        'public_key': 'pk',
        'private_key': 'sk',
        'require_confirm': 1,
        'created_at': 1,
      });
      await plaintext.execute('PRAGMA user_version = 10');
      await plaintext.close();

      final db = await AppDatabase.open(
        paths,
        password: _password,
        migratePlaintext: true,
      );
      addTearDown(() async {
        await db.close();
        await _deleteDirectory(directory);
      });

      final siteColumns = await db.rawQuery(
        'PRAGMA table_info(vault_site_keys)',
      );
      expect(siteColumns, isEmpty, reason: '旧站点身份表必须随 v11 删除');

      final storeColumns = await db.rawQuery(
        'PRAGMA table_info(vault_plugin_store)',
      );
      expect(
        storeColumns.map((row) => row['name']),
        containsAll(<String>['plugin_id', 'key', 'value', 'created_at']),
      );

      final keyColumns = await db.rawQuery(
        'PRAGMA table_info(vault_plugin_keys)',
      );
      expect(
        keyColumns.map((row) => row['name']),
        containsAll(<String>[
          'id',
          'plugin_id',
          'label',
          'target',
          'target_kind',
          'public_key',
          'private_key',
          'require_confirm',
        ]),
      );
    },
  );
}

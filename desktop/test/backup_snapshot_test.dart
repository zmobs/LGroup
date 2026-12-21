import 'dart:io';

import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:dobuilder_app_kit/services/backup/backup_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('backup_snapshot_');
  });

  tearDown(() async {
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  test('sqlString escapes single quotes', () {
    expect(sqlString("a'b"), "'a''b'");
  });

  test('readDatabaseBytes rejects a missing database file', () async {
    expect(
      () => readDatabaseBytes(
        dataDirectory: temp,
        database: null,
        masterPassword: 'pw',
      ),
      throwsA(isA<BackupException>()),
    );
  });

  test(
    'readDatabaseBytes falls back to a raw read without a connection',
    () async {
      final bytes = [1, 2, 3, 4];
      await File(p.join(temp.path, backupDatabaseKey)).writeAsBytes(bytes);
      final result = await readDatabaseBytes(
        dataDirectory: temp,
        database: null,
        masterPassword: 'pw',
      );
      expect(result, bytes);
    },
  );

  test('readSqliteSnapshot returns a readable database copy', () async {
    final path = p.join(temp.path, 'music.db');
    final db = await openDatabase(path);
    await db.execute('CREATE TABLE tracks (id INTEGER PRIMARY KEY, name TEXT)');
    await db.insert('tracks', {'name': 'song'});
    await db.close();

    final snapshot = await readSqliteSnapshot(path);
    final copyPath = p.join(temp.path, 'copy.db');
    await File(copyPath).writeAsBytes(snapshot);
    final copy = await openDatabase(copyPath, singleInstance: false);
    final rows = await copy.query('tracks');
    await copy.close();
    expect(rows.single['name'], 'song');
  });

  test(
    'readSqliteSnapshot falls back to raw bytes for invalid files',
    () async {
      final path = p.join(temp.path, 'broken.db');
      await File(path).writeAsString('not a database');
      final snapshot = await readSqliteSnapshot(path);
      expect(snapshot, 'not a database'.codeUnits);
    },
  );
}

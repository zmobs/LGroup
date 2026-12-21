import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dobuilder_app_kit/data/backup_store.dart';
import 'package:dobuilder_app_kit/services/backup/backup_cipher.dart';
import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:dobuilder_app_kit/services/backup/backup_provider_config.dart';
import 'package:dobuilder_app_kit/services/backup/backup_service.dart';
import 'package:dobuilder_app_kit/services/backup/backup_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_backup_provider.dart';

const String _masterPassword = 'master-password';

Future<Directory> _prepareDataDirectory() async {
  final directory = await Directory.systemTemp.createTemp('do_builder_backup_');
  final attachments = Directory(
    p.join(directory.path, 'diary', 'attachments', '2026-10-29'),
  );
  await attachments.create(recursive: true);
  await File(p.join(directory.path, 'diary', '2026-10-29.md'))
      .writeAsString('# 今天\n\n备份测试');
  await File(p.join(attachments.path, 'note.txt')).writeAsString('附件内容');
  await File(p.join(directory.path, 'do_builder.db'))
      .writeAsBytes([1, 2, 3, 4, 5]);
  return directory;
}

Future<BackupService> _createService(
  Directory directory,
  FakeBackupProvider provider, {
  Database? database,
}) async {
  final store = BackupStore(directory);
  await store.saveConfig(
    BackupConfig(
      baiduEnabled: true,
      appKey: 'app-key',
      appSecret: 'app-secret',
      appName: 'TestApp',
      accessToken: 'access-token',
      refreshToken: 'refresh-token',
      expiresAt: DateTime.now().add(const Duration(days: 1)),
    ),
  );

  final service = BackupService(
    dataDirectory: directory,
    masterPassword: _masterPassword,
    database: database,
    store: store,
    providerFactory: (_) => provider,
  );
  addTearDown(service.dispose);
  await service.initialize();
  return service;
}

/// 可以模拟云端删除、移动失败的假云盘。
class _FailingProvider extends FakeBackupProvider {
  bool failMoves = false;
  bool failUploads = false;

  @override
  Future<String> uploadBytes({
    required Uint8List bytes,
    required String remotePath,
  }) async {
    if (failUploads) {
      throw const BackupException('云端拒绝上传');
    }
    return super.uploadBytes(bytes: bytes, remotePath: remotePath);
  }

  @override
  Future<void> movePath({required String from, required String to}) async {
    if (failMoves) {
      throw const BackupException('云端拒绝移动');
    }
    await super.movePath(from: from, to: to);
  }
}

Future<Map<String, Object?>> _readState(Directory directory) async {
  final file = File(p.join(directory.path, BackupStore.stateFileName));
  return (jsonDecode(await file.readAsString()) as Map).cast<String, Object?>();
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test('音乐曲库按文件级增量备份，未变化的文件不会重复上传', () async {
    final directory = await _prepareDataDirectory();
    addTearDown(() => directory.delete(recursive: true));

    final music = Directory(p.join(directory.path, 'music_data'));
    await music.create(recursive: true);
    final audio = File(p.join(music.path, '夜曲.mp3'));
    await audio.writeAsBytes([1, 2, 3, 4]);
    await File(p.join(music.path, 'music.db')).writeAsBytes([9, 8, 7]);

    final provider = FakeBackupProvider();
    final service = await _createService(directory, provider);

    expect(await service.syncNow(), isTrue, reason: service.snapshot.error);
    expect(
      provider.files.containsKey('${provider.root}/music_data/夜曲.mp3.dbb'),
      isTrue,
    );
    expect(
      provider.files.containsKey('${provider.root}/music_data/music.db.dbb'),
      isTrue,
    );
    expect(service.summary.musicCount, 1);
    expect(service.backedUpEntry('music_data/夜曲.mp3'), isNotNull);

    final firstUploads = provider.uploadCount;
    expect(await service.syncNow(), isTrue);
    expect(provider.uploadCount, firstUploads);

    await audio.writeAsBytes([1, 2, 3, 4, 5]);
    await audio.setLastModified(
      DateTime.now().add(const Duration(seconds: 10)),
    );
    expect(await service.syncNow(), isTrue);
    expect(provider.uploadCount, firstUploads + 1);
  });

  test('日记元数据快照不会让待备份数一直显示 1', () async {
    final directory = await _prepareDataDirectory();
    addTearDown(() => directory.delete(recursive: true));

    // 造出主文件远大于 VACUUM 快照的数据库：删掉大部分记录留下空闲页。
    final metadataPath = p.join(
      directory.path,
      'diary',
      'diary_annotations.db',
    );
    final db = await openDatabase(metadataPath, singleInstance: false);
    await db.execute(
      'CREATE TABLE tags (id INTEGER PRIMARY KEY, payload TEXT)',
    );
    final batch = db.batch();
    for (var i = 0; i < 300; i++) {
      batch.insert('tags', {'payload': 'x' * 1024});
    }
    await batch.commit(noResult: true);
    await db.delete('tags', where: 'id > 10');
    await db.close();

    final liveSize = await File(metadataPath).length();
    expect((await readSqliteSnapshot(metadataPath)).length, lessThan(liveSize));

    final provider = FakeBackupProvider();
    final service = await _createService(directory, provider);
    expect(await service.syncNow(), isTrue, reason: service.snapshot.error);

    // 快照比主文件小，但状态必须记主文件的 size，否则每次刷新都误报待备份。
    expect(service.pendingCount, 0);
    expect(service.backedUpEntry('diary/diary_annotations.db')?.size, liveSize);
  });

  test('网址收藏作为加密文件备份，未变化时不重复上传', () async {
    final directory = await _prepareDataDirectory();
    addTearDown(() => directory.delete(recursive: true));

    final bookmarks = File(p.join(directory.path, 'web_bookmarks.json'));
    await bookmarks.writeAsString('{"bookmarks":[]}');

    final provider = FakeBackupProvider();
    final service = await _createService(directory, provider);

    expect(await service.syncNow(), isTrue, reason: service.snapshot.error);
    final remotePath = '${provider.root}/web_bookmarks.json.dbb';
    expect(provider.files.containsKey(remotePath), isTrue);
    expect(service.summary.hasWebBookmarks, isTrue);
    expect(service.backedUpEntry('web_bookmarks.json'), isNotNull);

    final cipher = BackupCipher(_masterPassword);
    final clear = await cipher.decryptFile(provider.files[remotePath]!);
    expect(utf8.decode(clear), '{"bookmarks":[]}');

    final firstUploads = provider.uploadCount;
    expect(await service.syncNow(), isTrue);
    expect(provider.uploadCount, firstUploads);
  });

  test('uploads a consistent snapshot of the open database', () async {
    final directory = await _prepareDataDirectory();
    addTearDown(() => directory.delete(recursive: true));

    final databasePath = p.join(directory.path, 'do_builder.db');
    await File(databasePath).delete();
    final database = await databaseFactory.openDatabase(
      databasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onConfigure: (db) async {
          await db.execute("PRAGMA key = '$_masterPassword'");
          await db.execute('PRAGMA journal_mode = WAL');
          await db.execute('PRAGMA wal_autocheckpoint = 0');
        },
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT)',
          );
        },
      ),
    );
    addTearDown(() async {
      if (database.isOpen) {
        await database.close();
      }
    });
    await database.insert('notes', {'body': 'checkpointed'});
    await database.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    await database.insert('notes', {'body': 'wal-only'});

    final provider = FakeBackupProvider();
    final service = await _createService(
      directory,
      provider,
      database: database,
    );
    expect(await service.syncNow(), isTrue, reason: service.snapshot.error);

    final uploaded = provider.files['${provider.root}/db/do_builder.db']!;
    final snapshotDirectory = await Directory.systemTemp.createTemp(
      'do_builder_snapshot_check_',
    );
    addTearDown(() => snapshotDirectory.delete(recursive: true));
    final snapshotPath = p.join(snapshotDirectory.path, 'snapshot.db');
    await File(snapshotPath).writeAsBytes(uploaded);

    final snapshot = await databaseFactory.openDatabase(
      snapshotPath,
      options: OpenDatabaseOptions(
        onConfigure: (db) async {
          await db.execute("PRAGMA key = '$_masterPassword'");
        },
      ),
    );
    addTearDown(() async {
      if (snapshot.isOpen) {
        await snapshot.close();
      }
    });

    final rows = await snapshot.query('notes', orderBy: 'id');
    expect(rows.map((row) => row['body']), ['checkpointed', 'wal-only']);
  });

  test(
    'mirrors diaries, attachments and the database, then skips them',
    () async {
      final directory = await _prepareDataDirectory();
      addTearDown(() => directory.delete(recursive: true));

      final provider = FakeBackupProvider();
      final service = await _createService(directory, provider);

      expect(await service.syncNow(), isTrue);

      final root = provider.root;
      expect(provider.files.keys, hasLength(3));
      expect(
        provider.files.containsKey('$root/diary/2026-10-29.md.dbb'),
        isTrue,
      );
      expect(
        provider.files.containsKey(
          '$root/diary/attachments/2026-10-29/note.txt.dbb',
        ),
        isTrue,
      );
      expect(provider.files['$root/db/do_builder.db'], [1, 2, 3, 4, 5]);

      final state = await _readState(directory);
      final salt = base64Decode(state['salt'] as String);
      final diary = provider.files['$root/diary/2026-10-29.md.dbb']!;
      expect(BackupCipher.isEncryptedFile(diary), isTrue);
      final clear = await BackupCipher(
        _masterPassword,
        iterations: 120000,
      ).decryptFile(diary);
      expect(utf8.decode(clear), '# 今天\n\n备份测试');
      expect(salt, hasLength(BackupCipher.saltLength));

      expect(
        ((state['destinations'] as Map)['baidu'] as Map)['files'],
        hasLength(3),
      );
      expect(service.pendingCount, 0);
      expect(service.summary.diaryCount, 1);
      expect(service.summary.attachmentCount, 1);
      expect(service.summary.hasDatabase, isTrue);

      final diaryItems = service.items
          .where((item) => item.kind == BackupItemKind.diary)
          .toList();
      expect(diaryItems, hasLength(1));
      expect(diaryItems.single.key, 'diary/2026-10-29.md');
      expect(diaryItems.single.dateKey, '2026-10-29');

      final uploadsAfterFirstSync = provider.uploadCount;
      expect(await service.syncNow(), isTrue);
      expect(provider.uploadCount, uploadsAfterFirstSync);
      expect(service.snapshot.message, '备份位置已是最新状态');
      expect(service.pendingCount, 0);
    },
  );

  test('reports pending files after local changes', () async {
    final directory = await _prepareDataDirectory();
    addTearDown(() => directory.delete(recursive: true));

    final provider = FakeBackupProvider();
    final service = await _createService(directory, provider);
    expect(await service.syncNow(), isTrue);
    expect(service.pendingCount, 0);

    await File(p.join(directory.path, 'diary', '2026-10-29.md'))
        .writeAsString('# 今天\n\n又写了一小段');
    await service.refreshPending();
    expect(service.pendingCount, 1);

    final newDiary = Directory(p.join(directory.path, 'diary'))
        .listSync()
        .whereType<File>()
        .first;
    await newDiary.delete();
    await service.refreshPending();
    expect(service.pendingCount, 1);
  });

  test('moves a deleted diary into the cloud trash and restores it', () async {
    final directory = await _prepareDataDirectory();
    addTearDown(() => directory.delete(recursive: true));

    final provider = FakeBackupProvider();
    final service = await _createService(directory, provider);
    expect(await service.syncNow(), isTrue);

    await File(p.join(directory.path, 'diary', '2026-10-29.md')).delete();
    expect(await service.syncNow(), isTrue);

    final entries = await service.loadTrash();
    expect(entries, hasLength(1));
    final entry = entries.single;
    expect(entry.relativePath, 'diary/2026-10-29.md.dbb');
    expect(provider.files.containsKey(entry.remotePath), isTrue);
    expect(
      provider.files.containsKey('${provider.root}/diary/2026-10-29.md.dbb'),
      isFalse,
    );

    final message = await service.restoreTrashEntry(entry);
    expect(message, contains('2026-10-29.md'));

    final restored = File(p.join(directory.path, 'diary', '2026-10-29.md'));
    expect(await restored.exists(), isTrue);
    expect(await restored.readAsString(), '# 今天\n\n备份测试');
    expect(
      provider.files.containsKey('${provider.root}/diary/2026-10-29.md.dbb'),
      isTrue,
    );
    expect(await service.loadTrash(), isEmpty);
  });

  test(
    'rejects a trash entry that tries to escape the data directory',
    () async {
      final directory = await _prepareDataDirectory();
      addTearDown(() => directory.delete(recursive: true));

      final provider = FakeBackupProvider();
      final service = await _createService(directory, provider);

      final remotePath = '${provider.trashRoot}/batch/../../escape.md.dbb';
      provider.files[remotePath] = await BackupCipher(_masterPassword)
          .encryptForDate(
            Uint8List.fromList(utf8.encode('恶意内容')),
            dateKey: '2026-10-29',
            installSalt: BackupCipher.generateSalt(),
          );
      final entry = BackupTrashEntry(
        remotePath: remotePath,
        relativePath: '../../escape.md.dbb',
        name: 'escape.md',
        size: provider.files[remotePath]!.length,
        deletedAt: DateTime.now(),
        batch: 'batch',
        isDatabase: false,
        destinationId: BackupService.baiduDestinationId,
        destinationName: '百度网盘',
      );

      await expectLater(
        service.restoreTrashEntry(entry),
        throwsA(isA<BackupException>()),
      );
      expect(
        File(p.join(directory.parent.path, 'escape.md')).existsSync(),
        isFalse,
      );
      expect(File(p.join(directory.path, 'escape.md')).existsSync(), isFalse);
    },
  );

  test('keeps only two database copies in the trash', () async {
    final directory = await _prepareDataDirectory();
    addTearDown(() => directory.delete(recursive: true));

    final provider = FakeBackupProvider();
    final service = await _createService(directory, provider);
    expect(await service.syncNow(), isTrue);

    for (var version = 0; version < 4; version++) {
      await File(p.join(directory.path, 'do_builder.db')).writeAsBytes(
        List<int>.generate(16 + version, (index) => version + index),
      );
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(await service.syncNow(), isTrue);
    }

    final entries = await service.loadTrash();
    final databases = entries.where((entry) => entry.isDatabase).toList();
    expect(databases, hasLength(BackupService.trashDatabaseLimit));
    expect(entries, hasLength(BackupService.trashDatabaseLimit));
    expect(
      provider.files.containsKey('${provider.root}/db/do_builder.db'),
      isTrue,
    );
  });

  test('treats a diary layout migration as a rename, not a deletion', () async {
    final directory = await _prepareDataDirectory();
    addTearDown(() => directory.delete(recursive: true));

    final provider = FakeBackupProvider();
    final service = await _createService(directory, provider);
    expect(await service.syncNow(), isTrue, reason: service.snapshot.error);
    expect(await service.loadTrash(), isEmpty);

    // 模拟日记布局迁移：平铺正文搬进日期目录并被改写，附件也换了目录。
    final day = Directory(p.join(directory.path, 'diary', '2026-10-29'));
    final attachments = Directory(p.join(day.path, 'attachments'));
    await attachments.create(recursive: true);
    await File(p.join(directory.path, 'diary', '2026-10-29.md'))
        .rename(p.join(day.path, '2026-10-29.md'));
    await File(p.join(day.path, '2026-10-29.md'))
        .writeAsString('# 今天\n\n迁移后改写的正文');
    await File(
      p.join(directory.path, 'diary', 'attachments', '2026-10-29', 'note.txt'),
    ).rename(p.join(attachments.path, 'note.txt'));

    expect(await service.syncNow(), isTrue, reason: service.snapshot.error);

    // 旧路径的旧备份被清掉，新路径重新上传，回收站不应被整批旧文件塞满。
    final root = provider.root;
    expect(
      provider.files.containsKey('$root/diary/2026-10-29.md.dbb'),
      isFalse,
    );
    expect(
      provider.files.containsKey(
        '$root/diary/attachments/2026-10-29/note.txt.dbb',
      ),
      isFalse,
    );
    expect(
      provider.files.containsKey('$root/diary/2026-10-29/2026-10-29.md.dbb'),
      isTrue,
    );
    expect(
      provider.files.containsKey(
        '$root/diary/2026-10-29/attachments/note.txt.dbb',
      ),
      isTrue,
    );
    expect(await service.loadTrash(), isEmpty);
    expect(service.pendingCount, 0);
  });

  test(
    'keeps the newest trash copies and removes empty batch folders',
    () async {
      final directory = await _prepareDataDirectory();
      addTearDown(() => directory.delete(recursive: true));

      final provider = FakeBackupProvider();
      final service = await _createService(directory, provider);

      const stamps = [
        '20260101T000000000Z',
        '20260102T000000000Z',
        '20260103T000000000Z',
        '20260104T000000000Z',
      ];
      for (final stamp in stamps) {
        provider.files['${provider.trashRoot}/$stamp/db/do_builder.db'] =
            Uint8List.fromList([1]);
      }
      final emptyBatchPath = '${provider.trashRoot}/20260105T000000000Z';
      provider.directories.add(emptyBatchPath);

      expect(await service.syncNow(), isTrue, reason: service.snapshot.error);

      for (final stamp in stamps.take(2)) {
        expect(
          provider.files.containsKey(
            '${provider.trashRoot}/$stamp/db/do_builder.db',
          ),
          isFalse,
          reason: '旧批次 $stamp 的密码库副本应被清理',
        );
      }
      for (final stamp in stamps.skip(2)) {
        expect(
          provider.files.containsKey(
            '${provider.trashRoot}/$stamp/db/do_builder.db',
          ),
          isTrue,
          reason: '最新批次 $stamp 的密码库副本应保留',
        );
      }
      expect(provider.directories.contains(emptyBatchPath), isFalse);
    },
  );

  test('fails without uploading when the old diary cannot be moved', () async {
    final directory = await _prepareDataDirectory();
    addTearDown(() => directory.delete(recursive: true));

    final provider = _FailingProvider();
    final service = await _createService(directory, provider);
    expect(await service.syncNow(), isTrue);
    final uploadsBefore = provider.uploadCount;
    final oldContent =
        provider.files['${provider.root}/diary/2026-10-29.md.dbb'];

    await File(p.join(directory.path, 'diary', '2026-10-29.md'))
        .writeAsString('# 今天\n\n改过的内容');
    provider.failMoves = true;

    expect(await service.syncNow(), isFalse);
    expect(service.snapshot.error, contains('移动旧文件到回收站失败'));
    // 移动失败时不能继续上传，否则云端仍是旧文件、还会报“同名文件”。
    expect(provider.uploadCount, uploadsBefore);
    expect(
      provider.files['${provider.root}/diary/2026-10-29.md.dbb'],
      oldContent,
    );
  });

  test('上传失败时把旧版从回收站移回原位，不留下上传临时文件', () async {
    final directory = await _prepareDataDirectory();
    addTearDown(() => directory.delete(recursive: true));

    final provider = _FailingProvider();
    final service = await _createService(directory, provider);
    expect(await service.syncNow(), isTrue);
    final remotePath = '${provider.root}/diary/2026-10-29.md.dbb';
    final oldContent = provider.files[remotePath];

    await File(p.join(directory.path, 'diary', '2026-10-29.md'))
        .writeAsString('# 今天\n\n改过的内容');
    provider.failUploads = true;

    expect(await service.syncNow(), isFalse);
    expect(provider.files[remotePath], oldContent);
    expect(
      provider.files.keys.where((path) => path.contains('.uploading-')),
      isEmpty,
    );
  });

  test('fails without uploading when the old file cannot be moved', () async {
    final directory = await _prepareDataDirectory();
    addTearDown(() => directory.delete(recursive: true));

    final provider = _FailingProvider();
    final service = await _createService(directory, provider);
    expect(await service.syncNow(), isTrue);
    final uploadsBefore = provider.uploadCount;

    await File(p.join(directory.path, 'do_builder.db'))
        .writeAsBytes([9, 9, 9, 9, 9, 9]);
    provider.failMoves = true;

    expect(await service.syncNow(), isFalse);
    expect(service.snapshot.error, contains('移动旧文件到回收站失败'));
    expect(provider.uploadCount, uploadsBefore);
  });

  test('云端同名孤儿文件会被清理后再上传，修复状态与网盘不一致', () async {
    final directory = await _prepareDataDirectory();
    addTearDown(() => directory.delete(recursive: true));

    final provider = FakeBackupProvider()..strictNoOverwrite = true;
    final service = await _createService(directory, provider);
    final root = provider.root;

    // 本地状态为空，但云端已有同名旧文件：换设备、首次连已有网盘，
    // 或上次备份在「上传成功→写状态」之间中断留下的孤儿。
    provider.files['$root/diary/2026-10-29.md.dbb'] = Uint8List.fromList([
      0,
      0,
      0,
    ]);
    provider.files['$root/db/do_builder.db'] = Uint8List.fromList([7, 7, 7]);

    // 修复前：previous 为空时跳过清理，precreate rtype=0 报「云端已存在同名
    // 文件」，syncNow 直接失败。
    expect(await service.syncNow(), isTrue, reason: service.snapshot.error);

    // 普通日记：孤儿被删后重新上传，内容已替换。
    expect(provider.files['$root/diary/2026-10-29.md.dbb'], isNot([0, 0, 0]));
    // 数据库：旧版进回收站，新快照落到原路径。
    expect(provider.files['$root/db/do_builder.db'], [1, 2, 3, 4, 5]);
    expect(await service.loadTrash(), isNotEmpty);
  });

  test('uses credentials from the bundled provider config', () async {
    final directory = await Directory.systemTemp.createTemp('do_builder_cfg_');
    addTearDown(() => directory.delete(recursive: true));

    final service = BackupService(
      dataDirectory: directory,
      masterPassword: _masterPassword,
      builtInConfig: const BackupProviderConfig(
        type: 'baidu',
        appKey: 'built-in-key',
        appSecret: 'built-in-secret',
        appName: 'BuiltInApp',
      ),
      providerFactory: (_) => FakeBackupProvider(),
    );
    addTearDown(service.dispose);
    await service.initialize();

    expect(service.hasBuiltInProvider, isTrue);
    expect(service.config.hasBaiduCredentials, isTrue);
    expect(service.config.appKey, 'built-in-key');
    expect(service.config.appName, 'BuiltInApp');

    await expectLater(
      service.saveSettings(
        appKey: 'manual-key',
        appSecret: 'manual-secret',
        appName: 'ManualApp',
      ),
      throwsA(isA<BackupException>()),
    );
  });

  test('writes to Baidu and a local directory in the same sync', () async {
    final directory = await _prepareDataDirectory();
    addTearDown(() => directory.delete(recursive: true));
    final localRoot = await Directory.systemTemp.createTemp(
      'do_builder_local_',
    );
    addTearDown(() => localRoot.delete(recursive: true));

    final provider = FakeBackupProvider();
    final service = await _createService(directory, provider);
    final target = await service.addLocalTarget(localRoot.path);

    expect(service.config.hasEnabledDestination, isTrue);
    expect(service.destinations.where((item) => item.enabled), hasLength(2));
    expect(await service.syncNow(), isTrue);

    expect(provider.files, isNotEmpty);
    final localDiary = File(
      p.join(localRoot.path, 'diary', '2026-10-29.md.dbb'),
    );
    final localDatabase = File(p.join(localRoot.path, 'db', 'do_builder.db'));
    expect(await localDiary.exists(), isTrue);
    expect(await localDatabase.exists(), isTrue);
    expect(
      BackupCipher.isEncryptedFile(await localDiary.readAsBytes()),
      isTrue,
    );

    final localState = await _readState(directory);
    final destinations = localState['destinations'] as Map;
    expect((destinations['baidu'] as Map)['files'], hasLength(3));
    expect((destinations[target.id] as Map)['files'], hasLength(3));

    await service.refreshPending();
    expect(service.pendingCount, 0);
    for (final destination in service.destinations) {
      expect(destination.phase, BackupPhase.success);
    }
  });

  test('backs up to a local directory without Baidu', () async {
    final directory = await _prepareDataDirectory();
    addTearDown(() => directory.delete(recursive: true));
    final localRoot = await Directory.systemTemp.createTemp(
      'do_builder_local_',
    );
    addTearDown(() => localRoot.delete(recursive: true));

    final service = BackupService(
      dataDirectory: directory,
      masterPassword: _masterPassword,
      store: BackupStore(directory),
      providerFactory: (_) => FakeBackupProvider(),
    );
    addTearDown(service.dispose);
    await service.initialize();

    expect(service.config.baiduEnabled, isFalse);
    expect(service.isConnected, isFalse);

    await service.addLocalTarget(localRoot.path);
    expect(service.isConnected, isTrue);
    expect(await service.syncNow(), isTrue);

    expect(
      await File(p.join(localRoot.path, 'diary', '2026-10-29.md.dbb')).exists(),
      isTrue,
    );
    expect(service.snapshot.phase, BackupPhase.success);

    final entries = await service.loadTrash();
    expect(entries, isEmpty);
    expect(service.trashEntries, isEmpty);
  });

  test(
    'reports an unavailable local directory without blocking Baidu',
    () async {
      final directory = await _prepareDataDirectory();
      addTearDown(() => directory.delete(recursive: true));
      final localRoot = await Directory.systemTemp.createTemp(
        'do_builder_local_unavailable_',
      );
      addTearDown(() => localRoot.delete(recursive: true));

      final provider = FakeBackupProvider();
      final service = await _createService(directory, provider);
      final target = Directory(p.join(localRoot.path, 'backup'));
      await service.addLocalTarget(target.path);
      // 移除目录后在同一路径放一个同名文件，模拟移动硬盘未连接或路径不可写。
      await target.delete(recursive: true);
      await File(target.path).writeAsString('x');

      expect(await service.syncNow(), isFalse);
      expect(provider.uploadCount, greaterThan(0));

      final local = service.destinations.firstWhere(
        (item) => item.kind == BackupDestinationKind.local,
      );
      expect(local.error, contains('本地备份目录不可用'));
      final baidu = service.destinations.firstWhere(
        (item) => item.kind == BackupDestinationKind.baidu,
      );
      expect(baidu.phase, BackupPhase.success);
      expect(baidu.error, isNull);
    },
  );

  test('disabling one destination leaves the other working', () async {
    final directory = await _prepareDataDirectory();
    addTearDown(() => directory.delete(recursive: true));
    final localRoot = await Directory.systemTemp.createTemp(
      'do_builder_local_',
    );
    addTearDown(() => localRoot.delete(recursive: true));

    final provider = FakeBackupProvider();
    final service = await _createService(directory, provider);
    await service.addLocalTarget(localRoot.path);
    expect(await service.syncNow(), isTrue);
    final cloudUploads = provider.uploadCount;

    await service.setBaiduEnabled(false);
    await File(p.join(directory.path, 'diary', '2026-10-29.md'))
        .writeAsString('# 今天\n\n只写入本地目录');

    expect(await service.syncNow(), isTrue);
    expect(provider.uploadCount, cloudUploads);

    final localDiary = await File(
      p.join(localRoot.path, 'diary', '2026-10-29.md.dbb'),
    ).readAsBytes();
    final clear = await BackupCipher(
      _masterPassword,
      iterations: 120000,
    ).decryptFile(localDiary);
    expect(utf8.decode(clear), '# 今天\n\n只写入本地目录');

    final baidu = service.destinations.firstWhere(
      (item) => item.kind == BackupDestinationKind.baidu,
    );
    expect(baidu.enabled, isFalse);
    expect(service.config.hasEnabledDestination, isTrue);
  });

  test('rejects a local backup directory inside the data directory', () async {
    final directory = await _prepareDataDirectory();
    addTearDown(() => directory.delete(recursive: true));

    final service = await _createService(directory, FakeBackupProvider());

    await expectLater(
      service.addLocalTarget(p.join(directory.path, 'backup')),
      throwsA(isA<BackupException>()),
    );
    await expectLater(
      service.addLocalTarget(directory.path),
      throwsA(isA<BackupException>()),
    );
  });

  test('migrates legacy single-destination state to Baidu', () {
    final state = BackupState.fromJson({
      'lastSyncAt': 1761613323000,
      'salt': 'c2FsdA==',
      'files': {
        'diary/2026-10-29.md': {
          'hash': 'abc',
          'remote': '/apps/DoBuilder/DoBuilder/diary/2026-10-29.md.dbb',
          'size': 12,
          'modified': 1761613323000,
          'uploadedAt': 1761613323000,
        },
      },
    });

    final baidu = state.destination('baidu');
    expect(baidu.files, hasLength(1));
    expect(baidu.lastSyncAt, isNotNull);
    expect(state.destinations, hasLength(1));
  });

  test('migrates a legacy single local directory config', () {
    final config = BackupConfig.fromJson({
      'provider': 'local',
      'localPath': 'D:/DoBuilderBackup',
      'lastSyncAt': 1761613323000,
    });

    expect(config.baiduEnabled, isFalse);
    expect(config.localTargets, hasLength(1));
    expect(config.localTargets.single.path, 'D:/DoBuilderBackup');
    expect(config.localTargets.single.enabled, isTrue);
    expect(config.hasEnabledDestination, isTrue);
  });
}

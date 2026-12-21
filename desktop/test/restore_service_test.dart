import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dobuilder_app_kit/data/app_database.dart';
import 'package:dobuilder_app_kit/services/backup/backup_cipher.dart';
import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:dobuilder_app_kit/services/backup/backup_provider_config.dart';
import 'package:dobuilder_app_kit/services/backup/baidu_oauth.dart';
import 'package:dobuilder_app_kit/services/backup/restore_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_backup_provider.dart';

http.Response _jsonResponse(Map<String, Object?> body) {
  return http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

Future<Uint8List> _createDatabaseFile(
  Directory directory, {
  String password = 'master-password',
}) async {
  final path = p.join(directory.path, 'do_builder.db');
  final database = await databaseFactory.openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: 1,
      onConfigure: (db) async {
        await db.execute("PRAGMA key = '$password'");
      },
      onCreate: (db, _) => AppDatabase.createSchema(db),
    ),
  );
  await database.close();
  return File(path).readAsBytes();
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test('applyTo writes decrypted diaries and the database into the target', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'do_builder_restore_',
    );
    addTearDown(() => workspace.delete(recursive: true));

    final cloud = await Directory.systemTemp.createTemp('do_builder_cloud_');
    addTearDown(() => cloud.delete(recursive: true));
    final databaseBytes = await _createDatabaseFile(cloud);

    final salt = BackupCipher.generateSalt();
    final cipher = BackupCipher('master-password', iterations: 1000);
    final diaryBytes = await cipher.encryptForDate(
      utf8.encode('# 恢复测试'),
      dateKey: '2026-10-29',
      installSalt: salt,
    );
    final attachmentBytes = await cipher.encryptForDate(
      utf8.encode('图片二进制'),
      dateKey: '2026-10-29',
      installSalt: salt,
    );
    final metadataBytes = await cipher.encryptForDate(
      utf8.encode('日记元数据'),
      dateKey: 'metadata',
      installSalt: salt,
    );

    final provider = FakeBackupProvider();
    provider.files['${provider.root}/db/do_builder.db'] = databaseBytes;
    provider.files['${provider.root}/diary/2026-10-29.md.dbb'] = diaryBytes;
    provider.files['${provider.root}/diary/attachments/2026-10-29/pic.png.dbb'] =
        attachmentBytes;
    provider.files['${provider.root}/diary/diary_annotations.db.dbb'] =
        metadataBytes;

    final databaseFile = (await provider.listFiles('${provider.root}/db'))
        .single;
    final diaryFiles = await provider.listTree(provider.diaryRoot);

    final session = RestoreSession(
      config: const BackupConfig(
        baiduEnabled: true,
        appKey: 'app-key',
        appSecret: 'app-secret',
        appName: 'TestApp',
        accessToken: 'access-token',
        refreshToken: 'refresh-token',
      ),
      destinationId: 'baidu',
      databaseFile: databaseFile,
      diaryFiles: diaryFiles,
      provider: provider,
      cipher: cipher,
    );

    expect(session.diaryCount, 1);
    expect(session.attachmentCount, 1);
    expect(session.totalBytes, greaterThan(0));

    final target = Directory(p.join(workspace.path, 'data'));
    await session.applyTo(target, masterPassword: 'master-password');

    final diary = File(p.join(target.path, 'diary', '2026-10-29.md'));
    expect(await diary.readAsString(), '# 恢复测试');
    final attachment = File(
      p.join(target.path, 'diary', 'attachments', '2026-10-29', 'pic.png'),
    );
    expect(await attachment.readAsString(), '图片二进制');
    final metadata = File(p.join(target.path, 'diary', 'diary_annotations.db'));
    expect(await metadata.readAsString(), '日记元数据');
    expect(File(p.join(target.path, 'do_builder.db')).existsSync(), isTrue);

    final state = jsonDecode(
      await File(p.join(target.path, 'backup_state.json')).readAsString(),
    ) as Map<String, Object?>;
    final destination = (state['destinations'] as Map)['baidu'] as Map;
    expect((destination['files'] as Map).keys, hasLength(4));
    final config = jsonDecode(
      await File(p.join(target.path, 'backup_config.json')).readAsString(),
    ) as Map<String, Object?>;
    expect((config['baidu'] as Map)['lastSyncAt'], isNotNull);
    expect((config['baidu'] as Map)['enabled'], isTrue);
  });

  test('applyTo writes decrypted library objects and library.db', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'do_builder_restore_library_',
    );
    addTearDown(() => workspace.delete(recursive: true));
    final cloud = await Directory.systemTemp.createTemp(
      'do_builder_cloud_library_',
    );
    addTearDown(() => cloud.delete(recursive: true));
    final databaseBytes = await _createDatabaseFile(cloud);
    final salt = BackupCipher.generateSalt();
    final cipher = BackupCipher('master-password', iterations: 1000);
    final mediaBytes = await cipher.encryptForDate(
      utf8.encode('library-bytes'),
      dateKey: 'library',
      installSalt: salt,
    );
    final libraryDbBytes = await cipher.encryptForDate(
      utf8.encode('library-db'),
      dateKey: 'library',
      installSalt: salt,
    );

    final provider = FakeBackupProvider();
    provider.files['${provider.root}/db/do_builder.db'] = databaseBytes;
    provider.files['${provider.root}/library/objects/ab/cd/abc.jpg.dbb'] =
        mediaBytes;
    provider.files['${provider.root}/library/library.db.dbb'] = libraryDbBytes;
    final databaseFile = (await provider.listFiles('${provider.root}/db'))
        .single;
    final libraryFiles = await provider.listTree('${provider.root}/library');

    final session = RestoreSession(
      config: const BackupConfig(
        baiduEnabled: true,
        appKey: 'app-key',
        appSecret: 'app-secret',
        appName: 'TestApp',
        accessToken: 'access-token',
        refreshToken: 'refresh-token',
      ),
      destinationId: 'baidu',
      databaseFile: databaseFile,
      diaryFiles: const [],
      libraryFiles: libraryFiles,
      provider: provider,
      cipher: cipher,
    );

    expect(session.libraryCount, 1);
    final target = Directory(p.join(workspace.path, 'data'));
    await session.applyTo(target, masterPassword: 'master-password');

    expect(
      await File(
        p.join(target.path, 'library', 'objects', 'ab', 'cd', 'abc.jpg'),
      ).readAsString(),
      'library-bytes',
    );
    expect(
      await File(p.join(target.path, 'library', 'library.db')).readAsString(),
      'library-db',
    );
  });

  test('applyTo writes decrypted web bookmarks into the target', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'do_builder_restore_bm_',
    );
    addTearDown(() => workspace.delete(recursive: true));

    final cloud = await Directory.systemTemp.createTemp('do_builder_cloud_bm_');
    addTearDown(() => cloud.delete(recursive: true));
    final databaseBytes = await _createDatabaseFile(cloud);

    final salt = BackupCipher.generateSalt();
    final cipher = BackupCipher('master-password', iterations: 1000);
    final bookmarksJson =
        '{"bookmarks":[{"id":"b1","title":"示例","url":"https://example.com"}]}';
    final bookmarksBytes = await cipher.encryptForDate(
      utf8.encode(bookmarksJson),
      dateKey: 'web_bookmarks',
      installSalt: salt,
    );

    final provider = FakeBackupProvider();
    provider.files['${provider.root}/db/do_builder.db'] = databaseBytes;
    provider.files['${provider.root}/web_bookmarks.json.dbb'] = bookmarksBytes;

    final databaseFile = (await provider.listFiles('${provider.root}/db'))
        .single;
    final bookmarksFile = (await provider.listFiles(provider.root)).singleWhere(
      (file) => !file.isDirectory && file.name == 'web_bookmarks.json.dbb',
    );

    final session = RestoreSession(
      config: const BackupConfig(
        baiduEnabled: true,
        appKey: 'app-key',
        appSecret: 'app-secret',
        appName: 'TestApp',
        accessToken: 'access-token',
        refreshToken: 'refresh-token',
      ),
      destinationId: 'baidu',
      databaseFile: databaseFile,
      diaryFiles: const [],
      webBookmarksFile: bookmarksFile,
      provider: provider,
      cipher: cipher,
    );

    final target = Directory(p.join(workspace.path, 'data'));
    await session.applyTo(target, masterPassword: 'master-password');

    final restored = await File(p.join(target.path, 'web_bookmarks.json'))
        .readAsString();
    expect(restored, bookmarksJson);

    final state = jsonDecode(
      await File(p.join(target.path, 'backup_state.json')).readAsString(),
    ) as Map<String, Object?>;
    final destination = (state['destinations'] as Map)['baidu'] as Map;
    expect(
      (destination['files'] as Map).containsKey('web_bookmarks.json'),
      isTrue,
    );
  });

  test('replaces stale target files and removes database sidecars', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'do_builder_restore_',
    );
    addTearDown(() => workspace.delete(recursive: true));

    final cloud = await Directory.systemTemp.createTemp('do_builder_cloud_');
    addTearDown(() => cloud.delete(recursive: true));
    final databaseBytes = await _createDatabaseFile(cloud);

    final cipher = BackupCipher('master-password', iterations: 1000);
    final provider = FakeBackupProvider();
    provider.files['${provider.root}/db/do_builder.db'] = databaseBytes;
    provider.files['${provider.root}/diary/2026-10-29.md.dbb'] = await cipher
        .encryptForDate(
          Uint8List.fromList(utf8.encode('# 恢复测试')),
          dateKey: '2026-10-29',
          installSalt: BackupCipher.generateSalt(),
        );

    final session = RestoreSession(
      config: const BackupConfig(),
      destinationId: 'baidu',
      databaseFile: (await provider.listFiles('${provider.root}/db')).single,
      diaryFiles: await provider.listTree(provider.diaryRoot),
      provider: provider,
      cipher: cipher,
    );

    final target = Directory(p.join(workspace.path, 'data'));
    await target.create(recursive: true);
    await File(p.join(target.path, 'do_builder.db-wal')).writeAsString('stale');
    await File(p.join(target.path, 'stale.txt')).writeAsString('stale');

    await session.applyTo(target, masterPassword: 'master-password');

    expect(
      File(p.join(target.path, 'do_builder.db-wal')).existsSync(),
      isFalse,
    );
    expect(File(p.join(target.path, 'stale.txt')).existsSync(), isFalse);
    expect(
      await File(p.join(target.path, 'diary', '2026-10-29.md')).readAsString(),
      '# 恢复测试',
    );
    final leftovers = await workspace
        .list()
        .where((entity) => p.basename(entity.path).contains('.'))
        .toList();
    expect(
      leftovers.where(
        (entity) =>
            p.basename(entity.path).contains('.restore-') ||
            p.basename(entity.path).contains('.before-restore-'),
      ),
      isEmpty,
    );
  });

  test('keeps existing target data when the restore fails', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'do_builder_restore_',
    );
    addTearDown(() => workspace.delete(recursive: true));

    final cloud = await Directory.systemTemp.createTemp('do_builder_cloud_');
    addTearDown(() => cloud.delete(recursive: true));
    final databaseBytes = await _createDatabaseFile(cloud);

    final cipher = BackupCipher('master-password', iterations: 1000);
    final provider = FakeBackupProvider();
    provider.files['${provider.root}/db/do_builder.db'] = databaseBytes;
    provider.files['${provider.root}/diary/../../escape.md.dbb'] = await cipher
        .encryptForDate(
          Uint8List.fromList(utf8.encode('恶意内容')),
          dateKey: '2026-10-29',
          installSalt: BackupCipher.generateSalt(),
        );

    final session = RestoreSession(
      config: const BackupConfig(),
      destinationId: 'baidu',
      databaseFile: (await provider.listFiles('${provider.root}/db')).single,
      diaryFiles: await provider.listTree(provider.diaryRoot),
      provider: provider,
      cipher: cipher,
    );

    final target = Directory(p.join(workspace.path, 'data'));
    await target.create(recursive: true);
    final sentinel = File(p.join(target.path, 'keep.txt'));
    await sentinel.writeAsString('keep');

    await expectLater(
      session.applyTo(target, masterPassword: 'master-password'),
      throwsA(isA<BackupException>()),
    );
    expect(await sentinel.readAsString(), 'keep');
    final leftovers = await workspace.list().toList();
    expect(
      leftovers.where(
        (entity) => p.basename(entity.path).contains('.restore-'),
      ),
      isEmpty,
    );
  });

  test('stops before writing when a diary cannot be decrypted', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'do_builder_restore_',
    );
    addTearDown(() => workspace.delete(recursive: true));

    final cloud = await Directory.systemTemp.createTemp('do_builder_cloud_');
    addTearDown(() => cloud.delete(recursive: true));
    final databaseBytes = await _createDatabaseFile(
      cloud,
      password: 'wrong-password',
    );

    final provider = FakeBackupProvider();
    provider.files['${provider.root}/db/do_builder.db'] = Uint8List.fromList(
      databaseBytes,
    );
    provider.files['${provider.root}/diary/2026-10-29.md.dbb'] =
        await BackupCipher('right-password', iterations: 1000).encryptForDate(
          Uint8List.fromList(utf8.encode('# 恢复测试')),
          dateKey: '2026-10-29',
          installSalt: BackupCipher.generateSalt(),
        );

    final databaseFile = (await provider.listFiles('${provider.root}/db'))
        .single;
    final diaryFiles = await provider.listTree(provider.diaryRoot);

    final session = RestoreSession(
      config: const BackupConfig(),
      destinationId: 'baidu',
      databaseFile: databaseFile,
      diaryFiles: diaryFiles,
      provider: provider,
      cipher: BackupCipher('wrong-password', iterations: 1000),
    );

    final target = Directory(p.join(workspace.path, 'data'));
    await expectLater(
      session.applyTo(target, masterPassword: 'wrong-password'),
      throwsA(anything),
    );
    expect(target.existsSync(), isFalse);
  });

  test(
    'rejects a master password that cannot actually open the backup database',
    () async {
      final workspace = await Directory.systemTemp.createTemp(
        'do_builder_restore_',
      );
      addTearDown(() => workspace.delete(recursive: true));

      final cloud = await Directory.systemTemp.createTemp('do_builder_cloud_');
      addTearDown(() => cloud.delete(recursive: true));
      // 数据库用 right-password 加密，但恢复时给的是 master-password。
      final databaseBytes = await _createDatabaseFile(
        cloud,
        password: 'right-password',
      );

      final provider = FakeBackupProvider();
      provider.files['${provider.root}/db/do_builder.db'] = Uint8List.fromList(
        databaseBytes,
      );
      // 日记正文可以正常解密，确保失败只来自数据库口令校验。
      provider.files['${provider.root}/diary/2026-10-29.md.dbb'] =
          await BackupCipher(
            'master-password',
            iterations: 1000,
          ).encryptForDate(
            Uint8List.fromList(utf8.encode('# 恢复测试')),
            dateKey: '2026-10-29',
            installSalt: BackupCipher.generateSalt(),
          );

      final databaseFile = (await provider.listFiles('${provider.root}/db'))
          .single;
      final diaryFiles = await provider.listTree(provider.diaryRoot);

      final session = RestoreSession(
        config: const BackupConfig(),
        destinationId: 'baidu',
        databaseFile: databaseFile,
        diaryFiles: diaryFiles,
        provider: provider,
        cipher: BackupCipher('master-password', iterations: 1000),
      );

      final target = Directory(p.join(workspace.path, 'data'));
      await expectLater(
        session.applyTo(target, masterPassword: 'master-password'),
        throwsA(anything),
      );
      expect(target.existsSync(), isFalse);
    },
  );

  test('rejects backups that try to escape the restore directory', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'do_builder_restore_',
    );
    addTearDown(() => workspace.delete(recursive: true));

    final cloud = await Directory.systemTemp.createTemp('do_builder_cloud_');
    addTearDown(() => cloud.delete(recursive: true));
    final databaseBytes = await _createDatabaseFile(cloud);

    final cipher = BackupCipher('master-password', iterations: 1000);
    final provider = FakeBackupProvider();
    provider.files['${provider.root}/db/do_builder.db'] = databaseBytes;
    provider.files['${provider.root}/diary/../../escape.md.dbb'] = await cipher
        .encryptForDate(
          utf8.encode('恶意内容'),
          dateKey: '2026-10-29',
          installSalt: BackupCipher.generateSalt(),
        );

    final databaseFile = (await provider.listFiles('${provider.root}/db'))
        .single;
    final diaryFiles = await provider.listTree(provider.diaryRoot);

    final session = RestoreSession(
      config: const BackupConfig(),
      destinationId: 'baidu',
      databaseFile: databaseFile,
      diaryFiles: diaryFiles,
      provider: provider,
      cipher: cipher,
    );

    final target = Directory(p.join(workspace.path, 'data'));
    await expectLater(
      session.applyTo(target, masterPassword: 'master-password'),
      throwsA(isA<BackupException>()),
    );
    expect(File(p.join(workspace.path, 'escape.md')).existsSync(), isFalse);
    expect(target.existsSync(), isFalse);
  });

  test('finds the database and diary tree through the Baidu client', () async {
    final cloud = await Directory.systemTemp.createTemp('do_builder_cloud_');
    addTearDown(() => cloud.delete(recursive: true));
    final databaseBytes = await _createDatabaseFile(cloud);

    final client = MockClient((request) async {
      final host = request.url.host;
      final path = request.url.path;

      if (host == 'openapi.baidu.com' && path == '/oauth/2.0/token') {
        return _jsonResponse({
          'access_token': 'access-token',
          'refresh_token': 'refresh-token',
          'expires_in': 3600,
        });
      }
      if (path == '/rest/2.0/xpan/nas') {
        return _jsonResponse({'netdisk_name': 'tester'});
      }
      if (path == '/rest/2.0/xpan/file') {
        expect(request.url.queryParameters['method'], 'list');
        final dir = request.url.queryParameters['dir'];
        if (dir == '/apps/DoBuilder/DoBuilder/db') {
          return _jsonResponse({
            'errno': 0,
            'list': [
              {
                'fs_id': 42,
                'server_filename': 'do_builder.db',
                'path': '/apps/DoBuilder/DoBuilder/db/do_builder.db',
                'size': databaseBytes.length,
                'mtime': 1761613323,
                'isdir': 0,
              },
            ],
          });
        }
        if (dir == '/apps/DoBuilder/DoBuilder/diary') {
          return _jsonResponse({
            'errno': 0,
            'list': [
              {
                'fs_id': 43,
                'server_filename': '2026-10-29.md.dbb',
                'path': '/apps/DoBuilder/DoBuilder/diary/2026-10-29.md.dbb',
                'size': 128,
                'mtime': 1761613323,
                'isdir': 0,
              },
            ],
          });
        }
        return _jsonResponse({'errno': 0, 'list': []});
      }
      return http.Response('not found', 404);
    });

    final service = BackupRestoreService(
      providerConfig: const BackupProviderConfig(
        type: 'baidu',
        appKey: 'app-key',
        appSecret: 'app-secret',
        appName: 'DoBuilder',
      ),
      httpClient: client,
      oauth: BaiduOAuth(client: client, browserLauncher: (uri) async => true),
    );
    addTearDown(service.dispose);

    final session = await service.restoreLatest(
      masterPassword: 'master-password',
      requestCode: (uri) async => 'authorization-code',
    );

    expect(session.databaseFile.id, 42);
    expect(session.config.isBaiduConnected, isTrue);
    expect(session.config.userName, 'tester');
    expect(session.diaryCount, 1);
    expect(session.attachmentCount, 0);
  });

  test('restores the latest backup from a local directory', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'do_builder_local_restore_',
    );
    addTearDown(() => workspace.delete(recursive: true));

    final backupRoot = Directory(p.join(workspace.path, 'backup'));
    final databaseDirectory = Directory(p.join(backupRoot.path, 'db'));
    await databaseDirectory.create(recursive: true);
    await _createDatabaseFile(databaseDirectory);
    final cipher = BackupCipher('master-password');
    final encrypted = await cipher.encryptForDate(
      utf8.encode('# 本地恢复'),
      dateKey: '2026-10-29',
      installSalt: BackupCipher.generateSalt(),
    );
    await File(p.join(backupRoot.path, 'diary', '2026-10-29.md.dbb'))
        .create(recursive: true);
    await File(p.join(backupRoot.path, 'diary', '2026-10-29.md.dbb'))
        .writeAsBytes(encrypted, flush: true);

    final service = BackupRestoreService.localDirectory(backupRoot.path);
    addTearDown(service.dispose);

    final session = await service.restoreLatestFromLocal(
      masterPassword: 'master-password',
    );

    expect(session.destinationId, startsWith('local-restore-'));
    expect(session.diaryCount, 1);
    expect(session.attachmentCount, 0);
    expect(session.config.localTargets, hasLength(1));
    expect(session.config.localTargets.single.path, isNotEmpty);

    final target = Directory(p.join(workspace.path, 'data'));
    await session.applyTo(target, masterPassword: 'master-password');

    final restored = File(p.join(target.path, 'diary', '2026-10-29.md'));
    expect(await restored.readAsString(), '# 本地恢复');
    expect(File(p.join(target.path, 'do_builder.db')).existsSync(), isTrue);

    final config = jsonDecode(
      await File(p.join(target.path, 'backup_config.json')).readAsString(),
    ) as Map<String, Object?>;
    final targets = config['localTargets'] as List;
    expect(targets, hasLength(1));
    expect((targets.single as Map)['enabled'], isTrue);
    expect((targets.single as Map)['lastSyncAt'], isNotNull);
  });

  test('恢复统计识别新的日期目录布局', () async {
    final provider = FakeBackupProvider();
    final bytes = Uint8List.fromList([1]);
    provider.files['${provider.root}/db/do_builder.db'] = bytes;
    provider.files['${provider.root}/diary/2026-10-29/2026-10-29.md.dbb'] =
        bytes;
    provider.files['${provider.root}/diary/2026-10-29/seg_1a2b3c4d.md.dbb'] =
        bytes;
    provider.files['${provider.root}/diary/2026-10-29/attachments/pic.png.dbb'] =
        bytes;
    provider.files['${provider.root}/diary/attachments/2026-10-28/pic.png.dbb'] =
        bytes;

    final databaseFile = (await provider.listFiles('${provider.root}/db'))
        .single;
    final session = RestoreSession(
      config: const BackupConfig(
        baiduEnabled: true,
        appKey: 'app-key',
        appSecret: 'app-secret',
        appName: 'TestApp',
        accessToken: 'access-token',
        refreshToken: 'refresh-token',
      ),
      destinationId: 'baidu',
      databaseFile: databaseFile,
      diaryFiles: await provider.listTree(provider.diaryRoot),
      provider: provider,
      cipher: BackupCipher('master-password', iterations: 1000),
    );

    // 只有主文件算"一篇日记"，Segment 文件不重复计数。
    expect(session.diaryCount, 1);
    // 新旧两种附件路径都要算进去。
    expect(session.attachmentCount, 2);
  });

  test('applyTo 把音乐音频与曲库数据库写回 music_data', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'do_builder_restore_music_',
    );
    addTearDown(() => workspace.delete(recursive: true));

    final cloud = await Directory.systemTemp.createTemp(
      'do_builder_music_cloud_',
    );
    addTearDown(() => cloud.delete(recursive: true));
    final databaseBytes = await _createDatabaseFile(cloud);

    final salt = BackupCipher.generateSalt();
    final cipher = BackupCipher('master-password', iterations: 1000);
    final audioBytes = await cipher.encryptForDate(
      utf8.encode('fake-audio'),
      dateKey: 'music',
      installSalt: salt,
    );
    final musicDbBytes = await cipher.encryptForDate(
      utf8.encode('fake-music-db'),
      dateKey: 'music',
      installSalt: salt,
    );

    final provider = FakeBackupProvider();
    provider.files['${provider.root}/db/do_builder.db'] = databaseBytes;
    provider.files['${provider.root}/music_data/a.mp3.dbb'] = audioBytes;
    provider.files['${provider.root}/music_data/music.db.dbb'] = musicDbBytes;

    final databaseFile = (await provider.listFiles('${provider.root}/db'))
        .single;
    final session = RestoreSession(
      config: const BackupConfig(
        baiduEnabled: true,
        appKey: 'app-key',
        appSecret: 'app-secret',
        appName: 'TestApp',
        accessToken: 'access-token',
        refreshToken: 'refresh-token',
      ),
      destinationId: 'baidu',
      databaseFile: databaseFile,
      diaryFiles: const [],
      musicFiles: await provider.listTree('${provider.root}/music_data'),
      provider: provider,
      cipher: cipher,
    );

    expect(session.musicCount, 1);
    final target = Directory(p.join(workspace.path, 'data'));
    await session.applyTo(target, masterPassword: 'master-password');

    expect(
      await File(p.join(target.path, 'music_data', 'a.mp3')).readAsString(),
      'fake-audio',
    );
    expect(
      await File(p.join(target.path, 'music_data', 'music.db')).readAsString(),
      'fake-music-db',
    );
  });

  test('applyTo 原样恢复保险箱密文并拒绝伪造的密文格式', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'do_builder_restore_vault_',
    );
    addTearDown(() => workspace.delete(recursive: true));

    final cloud = await Directory.systemTemp.createTemp(
      'do_builder_cloud_vault_',
    );
    addTearDown(() => cloud.delete(recursive: true));
    final databaseBytes = await _createDatabaseFile(cloud);

    final provider = FakeBackupProvider();
    provider.files['${provider.root}/db/do_builder.db'] = databaseBytes;
    provider.files['${provider.root}/vault_folders/registry.json'] = utf8
        .encode('{"folders":[]}');
    final manifest = Uint8List.fromList([
      0x44,
      0x42,
      0x56,
      0x46,
      0x31,
      1,
      2,
      3,
    ]);
    final object = Uint8List.fromList([0x44, 0x42, 0x56, 0x46, 0x31, 9, 9]);
    provider.files['${provider.root}/vault_folders/f1/manifest.dbfm'] =
        manifest;
    provider.files['${provider.root}/vault_folders/f1/objects/abc.v1.dbl'] =
        object;

    Future<RestoreSession> session() async => RestoreSession(
      config: const BackupConfig(
        baiduEnabled: true,
        appKey: 'app-key',
        appSecret: 'app-secret',
        appName: 'TestApp',
        accessToken: 'access-token',
        refreshToken: 'refresh-token',
      ),
      destinationId: 'baidu',
      databaseFile: (await provider.listFiles('${provider.root}/db')).single,
      diaryFiles: const [],
      vaultFiles: await provider.listTree('${provider.root}/vault_folders'),
      provider: provider,
      cipher: BackupCipher('master-password', iterations: 1000),
    );

    final target = Directory(p.join(workspace.path, 'data'));
    final restored = await session();
    expect(restored.vaultFolderCount, 3);
    await restored.applyTo(target, masterPassword: 'master-password');

    expect(
      await File(p.join(target.path, 'vault_folders', 'registry.json'))
          .readAsBytes(),
      utf8.encode('{"folders":[]}'),
    );
    expect(
      await File(p.join(target.path, 'vault_folders', 'f1', 'manifest.dbfm'))
          .readAsBytes(),
      manifest,
    );
    expect(
      await File(
        p.join(target.path, 'vault_folders', 'f1', 'objects', 'abc.v1.dbl'),
      ).readAsBytes(),
      object,
    );

    provider.files['${provider.root}/vault_folders/f1/manifest.dbfm'] =
        Uint8List.fromList([0, 1, 2]);
    await expectLater(
      (await session()).applyTo(
        Directory(p.join(workspace.path, 'bad')),
        masterPassword: 'master-password',
      ),
      throwsA(isA<BackupException>()),
    );
  });

  test('资料条目的额外文档随备份恢复，并计入日记文件数', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'do_builder_restore_segment_docs_',
    );
    addTearDown(() => workspace.delete(recursive: true));
    final cloud = await Directory.systemTemp.createTemp(
      'do_builder_cloud_segment_docs_',
    );
    addTearDown(() => cloud.delete(recursive: true));
    final databaseBytes = await _createDatabaseFile(cloud);

    const dateKey = '2026-10-29';
    final salt = BackupCipher.generateSalt();
    final cipher = BackupCipher('master-password', iterations: 1000);
    final mainBytes = await cipher.encryptForDate(
      utf8.encode('# 当天主文件'),
      dateKey: dateKey,
      installSalt: salt,
    );
    final primaryBytes = await cipher.encryptForDate(
      utf8.encode(
        '<!-- segment:start id="seg_a1b2" title="资料" -->\n'
        '主文档正文\n'
        '<!-- segment:end -->',
      ),
      dateKey: dateKey,
      installSalt: salt,
    );
    final extraBytes = await cipher.encryptForDate(
      utf8.encode('# 会议记录\n'),
      dateKey: dateKey,
      installSalt: salt,
    );

    final provider = FakeBackupProvider();
    provider.files['${provider.root}/db/do_builder.db'] = databaseBytes;
    provider.files['${provider.root}/diary/$dateKey/$dateKey.md.dbb'] =
        mainBytes;
    provider.files['${provider.root}/diary/$dateKey/seg_a1b2/content.md.dbb'] =
        primaryBytes;
    provider.files['${provider.root}/diary/$dateKey/seg_a1b2/会议记录.md.dbb'] =
        extraBytes;

    final databaseFile = (await provider.listFiles('${provider.root}/db'))
        .single;
    final diaryFiles = await provider.listTree(provider.diaryRoot);

    final session = RestoreSession(
      config: const BackupConfig(
        baiduEnabled: true,
        appKey: 'app-key',
        appSecret: 'app-secret',
        appName: 'TestApp',
        accessToken: 'access-token',
        refreshToken: 'refresh-token',
      ),
      destinationId: 'baidu',
      databaseFile: databaseFile,
      diaryFiles: diaryFiles,
      provider: provider,
      cipher: cipher,
    );

    // 篇数按天算：主文件 1 篇；资料条目的主文档/额外文档是当天内容的一部分。
    expect(session.diaryCount, 1);
    expect(session.attachmentCount, 0);

    final target = Directory(p.join(workspace.path, 'data'));
    await session.applyTo(target, masterPassword: 'master-password');

    expect(
      await File(p.join(target.path, 'diary', dateKey, 'seg_a1b2', '会议记录.md'))
          .readAsString(),
      '# 会议记录\n',
    );
    expect(
      await File(
        p.join(target.path, 'diary', dateKey, 'seg_a1b2', 'content.md'),
      ).readAsString(),
      contains('主文档正文'),
    );
  });
}

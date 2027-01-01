import 'dart:io';

import 'package:lgroup_app_kit/data/app_database.dart';
import 'package:lgroup_app_kit/data/password_repository.dart';
import 'package:lgroup_app_kit/models/library_bucket.dart';
import 'package:lgroup_app_kit/models/library_item.dart';
import 'package:lgroup_app_kit/models/password_entry.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:lgroup_app_kit/services/satellite/satellite_data_write_service.dart';
import 'package:lgroup_app_kit/services/vault/vault_credential_scope.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:test/test.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory dataDir;
  late Directory outsideDir;
  late Database db;
  late PasswordRepository repository;
  late List<List<String>> importedPaths;
  late List<String> importedSources;
  late List<SatelliteWriteConfirmation> confirmations;
  bool allowConfirm;
  bool enabled;
  late DateTime now;
  late SatelliteDataWriteService Function() makeService;

  Future<List<PasswordEntry>> insertedEntries() => repository.list();

  setUp(() async {
    dataDir = await Directory.systemTemp.createTemp('lgroup_svc_data_');
    outsideDir = await Directory.systemTemp.createTemp('lgroup_svc_out_');
    // 受保护目录先存在，便于路径校验与符号链接测试。
    for (final name in <String>[
      'vault_folders',
      'vault_workspaces',
      'library',
      'chat',
    ]) {
      await Directory(p.join(dataDir.path, name)).create(recursive: true);
    }
    await File(p.join(dataDir.path, 'do_builder.db')).writeAsString('db');
    db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    await AppDatabase.createSchema(db);
    repository = PasswordRepository(db);
    VaultCredentialScope.instance.attach(repository, database: db);
    importedPaths = <List<String>>[];
    importedSources = <String>[];
    confirmations = <SatelliteWriteConfirmation>[];
    allowConfirm = true;
    enabled = true;
    now = DateTime.utc(2026, 12, 27, 10);
    makeService = () => SatelliteDataWriteService(
      dataDirectory: dataDir,
      libraryServiceProvider: () => throw UnimplementedError('使用注入的 importer'),
      enabledCheck: (_) => enabled,
      clock: () => now,
      confirmer: (confirmation) async {
        confirmations.add(confirmation);
        return allowConfirm;
      },
      libraryImporter: (paths, {required String sourceKind}) async {
        importedPaths.add(List<String>.from(paths));
        importedSources.add(sourceKind);
        return LibraryImportResult(
          added: paths.length,
          items: <LibraryItem>[
            for (final path in paths)
              LibraryItem(
                id: 'item_${paths.indexOf(path)}',
                bucket: LibraryBucket.document,
                extension: 'txt',
                mediaKind: LibraryMediaKind.document,
                sha256: 'hash',
                fileName: p.basename(path),
                relativePath: 'document/${p.basename(path)}',
                sizeBytes: 12,
                importedAt: now.millisecondsSinceEpoch,
              ),
          ],
        );
      },
    );
  });

  tearDown(() async {
    VaultCredentialScope.instance.detach();
    await db.close();
    if (await dataDir.exists()) await dataDir.delete(recursive: true);
    if (await outsideDir.exists()) await outsideDir.delete(recursive: true);
  });

  test('能力白名单与开关：不支持或已关闭一律拒绝', () async {
    final service = makeService();
    expect(
      (await service.execute(capabilityId: 'system.power')).code,
      'invalid_arguments',
    );
    enabled = false;
    expect(
      (await service.execute(capabilityId: kVaultEntryCreateCapability)).code,
      'capability_disabled',
    );
    expect(confirmations, isEmpty);
  });

  test('保险箱写入：校验、确认文案不含秘密、拒绝与幂等', () async {
    final service = makeService();
    expect(
      (await service.execute(capabilityId: kVaultEntryCreateCapability)).code,
      'invalid_arguments',
    );
    expect(
      (await service.execute(
        capabilityId: kVaultEntryCreateCapability,
        args: <String, dynamic>{
          'title': '邮箱',
          'options': <Object?>[
            <String, Object?>{'key': 'otp', 'value': 'x', 'cliReadable': true},
          ],
        },
      )).code,
      'invalid_arguments',
    );

    allowConfirm = false;
    final denied = await service.execute(
      capabilityId: kVaultEntryCreateCapability,
      args: <String, dynamic>{
        'title': '邮箱',
        'username': 'me@example.com',
        'password': 'top-secret',
        'options': <Object?>[
          <String, Object?>{'key': 'pin', 'value': '1234', 'secret': true},
        ],
      },
      requesterTerminalId: 'term_sat',
      requesterName: 'MacBook',
      requestId: 'req_1',
    );
    expect(denied.code, 'denied');
    expect(await insertedEntries(), isEmpty);
    expect(confirmations.single.target, '邮箱 · 账号：me@example.com');
    expect(confirmations.single.target.contains('top-secret'), isFalse);
    expect(confirmations.single.target.contains('1234'), isFalse);

    allowConfirm = true;
    final args = <String, dynamic>{
      'title': '邮箱',
      'username': 'me@example.com',
      'password': 'top-secret',
      'options': <Object?>[
        <String, Object?>{'key': 'pin', 'value': '1234', 'secret': true},
      ],
    };
    final ok = await service.execute(
      capabilityId: kVaultEntryCreateCapability,
      args: args,
      requesterTerminalId: 'term_sat',
      requestId: 'req_2',
    );
    expect(ok.ok, true);
    expect(ok.data['entryId'], 1);
    expect(ok.toJsonText().contains('top-secret'), isFalse);
    expect(ok.toJsonText().contains('1234'), isFalse);
    final inserted = await insertedEntries();
    expect(inserted.single.ownerPlugin, 'satellite:term_sat');
    expect(inserted.single.options.single.secret, isTrue);

    // 同一 requestId 幂等：不会二次插入，也不会二次确认。
    final confirmCount = confirmations.length;
    final again = await service.execute(
      capabilityId: kVaultEntryCreateCapability,
      args: args,
      requesterTerminalId: 'term_sat',
      requestId: 'req_2',
    );
    expect(again.data['entryId'], 1);
    expect(await insertedEntries(), hasLength(1));
    expect(confirmations, hasLength(confirmCount));

    // 10 分钟后缓存过期。
    now = now.add(const Duration(minutes: 11));
    await service.execute(
      capabilityId: kVaultEntryCreateCapability,
      args: args,
      requesterTerminalId: 'term_sat',
      requestId: 'req_2',
    );
    expect(await insertedEntries(), hasLength(2));
  });

  test('资料库导入路径守卫：拒绝受保护路径与逃逸链接', () async {
    final service = makeService();
    final goodFile = File(p.join(outsideDir.path, 'note.txt'))
      ..writeAsStringSync('hello');
    final dbFile = File(p.join(dataDir.path, 'do_builder.db'));
    final vaultFile = File(p.join(dataDir.path, 'vault_folders', 'secret.txt'))
      ..writeAsStringSync('secret');
    final libraryFile = File(p.join(dataDir.path, 'library', 'item.txt'))
      ..writeAsStringSync('item');
    final link = Link(p.join(outsideDir.path, 'escape.txt'));
    link.createSync(vaultFile.path);

    for (final bad in <String>[
      'relative/note.txt',
      dbFile.path,
      vaultFile.path,
      libraryFile.path,
      link.path,
    ]) {
      final result = await service.execute(
        capabilityId: kLibraryImportCapability,
        args: <String, dynamic>{
          'paths': <String>[bad],
        },
        requesterTerminalId: 'term_sat',
        requestId: 'bad_$bad',
      );
      expect(result.code, 'path_not_allowed', reason: bad);
    }
    expect(importedPaths, isEmpty);

    final ok = await service.execute(
      capabilityId: kLibraryImportCapability,
      args: <String, dynamic>{
        'paths': <String>[goodFile.path],
      },
      requesterTerminalId: 'term_sat',
      requesterName: 'MacBook',
      requestId: 'good_1',
    );
    expect(ok.ok, true);
    expect(ok.data['added'], 1);
    expect(importedSources, <String>['satellite']);
    expect(confirmations.single.target, 'note.txt');
    expect(confirmations.single.target.contains(outsideDir.path), isFalse);
    // 返回的是公开字段，不含本地绝对路径。
    expect(ok.toJsonText().contains(outsideDir.path), isFalse);
  });

  test('分片上传临时文件导入：校验文件名、大小与幂等', () async {
    final service = makeService();
    final tempDir = await Directory.systemTemp.createTemp('lgroup_upload_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final tempFile = File(p.join(tempDir.path, 'upload.bin'))
      ..writeAsStringSync('hello world');

    expect(
      (await service.importUploadedFile(
        tempFile: File(p.join(tempDir.path, 'missing.bin')),
        fileName: 'a.txt',
      )).code,
      'invalid_arguments',
    );

    final ok = await service.importUploadedFile(
      tempFile: tempFile,
      fileName: '../report.pdf',
      requesterTerminalId: 'term_sat',
      requesterName: 'MacBook',
      requestId: 'upload_1',
    );
    expect(ok.ok, true);
    expect(confirmations.single.target, 'report.pdf（11 B）');
    expect(importedPaths.single.single.endsWith('report.pdf'), isTrue);
    final cached = await service.importUploadedFile(
      tempFile: tempFile,
      fileName: 'report.pdf',
      requesterTerminalId: 'term_sat',
      requestId: 'upload_1',
    );
    expect(cached.data['added'], ok.data['added']);
    expect(importedPaths, hasLength(1));
  });
}

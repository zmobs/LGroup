import 'dart:io';
import 'dart:typed_data';

import 'package:lgroup_app_kit/data/app_database.dart';
import 'package:lgroup_app_kit/data/password_repository.dart';
import 'package:lgroup_app_kit/models/password_entry.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:lgroup_app_kit/services/satellite/satellite_data_write_relay.dart';
import 'package:lgroup_app_kit/services/satellite/satellite_data_write_service.dart';
import 'package:lgroup_app_kit/services/satellite/terminal_write_key_store.dart';
import 'package:lgroup_app_kit/services/vault/vault_credential_scope.dart';
import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:test/test.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory dataDir;
  late Database db;
  late PasswordRepository repository;
  late List<List<String>> importedPaths;
  late String publicKey;

  Future<List<PasswordEntry>> insertedEntries() => repository.list();

  setUp(() async {
    dataDir = await Directory.systemTemp.createTemp('lgroup_relay_');
    importedPaths = <List<String>>[];
    db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    await AppDatabase.createSchema(db);
    repository = PasswordRepository(db);
    VaultCredentialScope.instance.attach(repository, database: db);
    final keyStore = TerminalWriteKeyStore(dataDir);
    publicKey = (await keyStore.loadOrCreate()).publicKey;
  });

  tearDown(() async {
    VaultCredentialScope.instance.detach();
    await db.close();
    if (await dataDir.exists()) await dataDir.delete(recursive: true);
  });

  SatelliteDataWriteRelay makeRelay() {
    final service = SatelliteDataWriteService(
      dataDirectory: dataDir,
      libraryServiceProvider: () => throw UnimplementedError('使用注入的 importer'),
      confirmer: (_) async => true,
      libraryImporter: (paths, {required String sourceKind}) async {
        importedPaths.add(List<String>.from(paths));
        return const LibraryImportResult(added: 1);
      },
    );
    return SatelliteDataWriteRelay(
      dataDirectory: dataDir,
      service: service,
      keyStore: TerminalWriteKeyStore(dataDir),
    );
  }

  test('密钥存储：生成、复用与重置', () async {
    final store = TerminalWriteKeyStore(dataDir);
    final first = await store.loadOrCreate();
    expect(first.publicKey, hasLength(43));
    expect(first.privateKey, hasLength(43));
    expect(
      (await TerminalWriteKeyStore(dataDir).loadOrCreate()).publicKey,
      first.publicKey,
    );
    final reset = await store.reset();
    expect(reset.publicKey, isNot(first.publicKey));
  });

  test('data.write：解密信封后交给写服务，错误信封与 library.import 被拒', () async {
    final relay = makeRelay();
    final envelope = await sealTerminalJson(<String, Object?>{
      'title': '云端凭据',
      'password': 'secret',
    }, ownerPublicKey: publicKey);

    final ok = await relay.handleFrame(<String, dynamic>{
      'type': DataWriteFrame.write,
      'requestId': 'req_cloud_1',
      'capabilityId': 'data.vault.entry.create',
      'requesterTerminalId': 'term_sat',
      'requesterName': 'MacBook',
      'envelope': envelope,
    });
    expect(ok['ok'], true);
    expect(ok['entryId'], 1);
    expect((await insertedEntries()).single.title, '云端凭据');
    expect(ok.containsKey('secret'), isFalse);

    final bad = await relay.handleFrame(<String, dynamic>{
      'type': DataWriteFrame.write,
      'capabilityId': 'data.vault.entry.create',
      'envelope': 'v1.invalid.envelope.data',
    });
    expect(bad['code'], 'invalid_arguments');

    final directImport = await relay.handleFrame(<String, dynamic>{
      'type': DataWriteFrame.write,
      'capabilityId': 'data.library.import',
      'envelope': envelope,
    });
    expect(directImport['code'], 'invalid_arguments');
  });

  test('分片上传：begin/chunk/finish 解密后导入临时文件，顺序错乱丢弃', () async {
    final relay = makeRelay();
    final content = Uint8List.fromList(List<int>.generate(500, (i) => i % 256));
    final requestId = 'upload_cloud_1';
    final begin = await relay.handleFrame(<String, dynamic>{
      'type': DataWriteFrame.uploadBegin,
      'requestId': requestId,
      'envelope': await sealTerminalJson(<String, Object?>{
        'fileName': 'photo.png',
        'sizeBytes': content.length,
        'chunkCount': 1,
      }, ownerPublicKey: publicKey),
    });
    expect(begin['ok'], true);

    final badOrder = await relay.handleFrame(<String, dynamic>{
      'type': DataWriteFrame.uploadChunk,
      'requestId': requestId,
      'index': 1,
      'envelope': await sealTerminalPayload(content, ownerPublicKey: publicKey),
    });
    expect(badOrder['code'], 'invalid_arguments');

    final again = await relay.handleFrame(<String, dynamic>{
      'type': DataWriteFrame.uploadBegin,
      'requestId': requestId,
      'envelope': await sealTerminalJson(<String, Object?>{
        'fileName': 'photo.png',
        'sizeBytes': content.length,
        'chunkCount': 1,
      }, ownerPublicKey: publicKey),
    });
    expect(again['ok'], true);
    final chunk = await relay.handleFrame(<String, dynamic>{
      'type': DataWriteFrame.uploadChunk,
      'requestId': requestId,
      'index': 0,
      'envelope': await sealTerminalPayload(content, ownerPublicKey: publicKey),
    });
    expect(chunk['ok'], true);
    final finish = await relay.handleFrame(<String, dynamic>{
      'type': DataWriteFrame.uploadFinish,
      'requestId': requestId,
      'requesterTerminalId': 'term_sat',
    });
    expect(finish['ok'], true);
    expect(importedPaths.single.single.endsWith('photo.png'), isTrue);
    expect(p.isAbsolute(importedPaths.single.single), isTrue);
  });
}

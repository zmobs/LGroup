import 'dart:io';

import 'package:dobuilder_app_kit/data/backup_store.dart';
import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:dobuilder_app_kit/services/backup/backup_scanner.dart';
import 'package:dobuilder_app_kit/services/backup/backup_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/fake_backup_provider.dart';

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp(
      'do_builder_vault_bk_',
    );
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  test('只扫描 vault_folders 密文，绝不扫描 vault_workspaces 明文', () async {
    final folder = Directory(
      p.join(dataDirectory.path, 'vault_folders', 'vf_1', 'objects'),
    );
    await folder.create(recursive: true);
    await File(p.join(dataDirectory.path, 'vault_folders', 'registry.json'))
        .writeAsString('{"version":1,"folders":[]}');
    await File(
      p.join(dataDirectory.path, 'vault_folders', 'vf_1', 'manifest.dbfm'),
    ).writeAsBytes([0x44, 0x42, 0x56, 0x46, 0x31, 1, 2, 3]);
    await File(p.join(folder.path, 'abc.1.dbl'))
        .writeAsBytes([0x44, 0x42, 0x56, 0x46, 0x31, 4, 5, 6]);

    final workspace = Directory(
      p.join(dataDirectory.path, 'vault_workspaces', 'vf_1'),
    );
    await workspace.create(recursive: true);
    await File(p.join(workspace.path, 'id_ed25519')).writeAsString('SECRET');

    final scan = await scanBackupItems(dataDirectory: dataDirectory);
    final vaultItems = scan.items
        .where((item) => item.kind == BackupItemKind.vaultFolder)
        .toList();

    expect(vaultItems, hasLength(3));
    expect(
      vaultItems.map((item) => item.remoteRelative),
      containsAll([
        'vault_folders/registry.json',
        'vault_folders/vf_1/manifest.dbfm',
        'vault_folders/vf_1/objects/abc.1.dbl',
      ]),
    );
    expect(vaultItems.every((item) => item.isPreEncrypted), isTrue);
    expect(
      vaultItems.any((item) => item.localPath.contains('vault_workspaces')),
      isFalse,
    );
    expect(scan.summary.vaultFolderCount, 3);
    expect(scan.summary.vaultFolderBytes, greaterThan(0));
  });

  test('密文原样上传到每个启用的仓库，不二次加密', () async {
    final registry = File(
      p.join(dataDirectory.path, 'vault_folders', 'registry.json'),
    );
    await registry.parent.create(recursive: true);
    final raw = [0x44, 0x42, 0x56, 0x46, 0x31, 7, 7, 7];
    await registry.writeAsBytes(raw);

    final localTarget = await Directory.systemTemp.createTemp(
      'do_builder_vault_local_',
    );
    addTearDown(() => localTarget.delete(recursive: true));

    final store = BackupStore(dataDirectory);
    await store.saveConfig(
      BackupConfig(
        baiduEnabled: true,
        appKey: 'app-key',
        appSecret: 'app-secret',
        appName: 'TestApp',
        accessToken: 'access-token',
        refreshToken: 'refresh-token',
        expiresAt: DateTime.now().add(const Duration(days: 1)),
        localTargets: [LocalBackupTarget(id: 'local', path: localTarget.path)],
      ),
    );

    final provider = FakeBackupProvider();
    final service = BackupService(
      dataDirectory: dataDirectory,
      masterPassword: 'master-password',
      store: store,
      providerFactory: (_) => provider,
    );
    addTearDown(service.dispose);
    await service.initialize();

    expect(await service.syncNow(), isTrue, reason: service.snapshot.error);

    final remote = '${provider.root}/vault_folders/registry.json';
    expect(provider.files[remote], equals(raw));
    final local = File(
      p.join(localTarget.path, 'vault_folders', 'registry.json'),
    );
    expect(await local.readAsBytes(), equals(raw));
    expect(service.summary.vaultFolderCount, 1);

    final uploads = provider.uploadCount;
    expect(await service.syncNow(), isTrue);
    expect(provider.uploadCount, uploads);
  });

  test('备份扫描前先刷盘：钩子里新写的密文也会被上传', () async {
    final localTarget = await Directory.systemTemp.createTemp(
      'do_builder_vault_flush_',
    );
    addTearDown(() => localTarget.delete(recursive: true));

    final store = BackupStore(dataDirectory);
    await store.saveConfig(
      BackupConfig(
        baiduEnabled: true,
        appKey: 'app-key',
        appSecret: 'app-secret',
        appName: 'TestApp',
        accessToken: 'access-token',
        refreshToken: 'refresh-token',
        expiresAt: DateTime.now().add(const Duration(days: 1)),
        localTargets: [LocalBackupTarget(id: 'local', path: localTarget.path)],
      ),
    );

    var flushed = 0;
    final provider = FakeBackupProvider();
    final service = BackupService(
      dataDirectory: dataDirectory,
      masterPassword: 'master-password',
      store: store,
      providerFactory: (_) => provider,
      beforeSync: () async {
        flushed++;
        final late = File(
          p.join(dataDirectory.path, 'vault_folders', 'late.dbl'),
        );
        await late.parent.create(recursive: true);
        await late.writeAsBytes([0x44, 0x42, 0x56, 0x46, 0x31, 9]);
      },
    );
    addTearDown(service.dispose);
    await service.initialize();

    expect(await service.syncNow(), isTrue, reason: service.snapshot.error);
    expect(flushed, 1);
    expect(
      provider.files['${provider.root}/vault_folders/late.dbl'],
      isNotNull,
    );
    expect(
      await File(p.join(localTarget.path, 'vault_folders', 'late.dbl'))
          .exists(),
      isTrue,
    );
  });
}

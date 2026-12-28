import 'dart:io';
import 'dart:typed_data';

import 'package:lgroup_app_kit/data/backup_store.dart';
import 'package:lgroup_app_kit/models/backup_models.dart';
import 'package:lgroup_app_kit/services/backup/backup_provider.dart';
import 'package:lgroup_app_kit/services/backup/backup_service.dart';
import 'package:lgroup_app_kit/services/backup/restore_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/fake_backup_provider.dart';

/// 模拟一个第三方对象存储供应商（例如腾讯 COS）。
class _CosDriver extends BackupProviderDriver {
  _CosDriver(this.provider);

  final FakeBackupProvider provider;

  static const BackupProviderDescriptor _descriptor = BackupProviderDescriptor(
    kind: 'tencent_cos',
    displayName: '腾讯云 COS',
    description: '对象存储',
    multipleInstances: true,
    fields: [
      BackupProviderField(key: 'bucket', label: 'Bucket'),
      BackupProviderField(key: 'secretKey', label: 'SecretKey', secret: true),
    ],
  );

  @override
  BackupProviderDescriptor get descriptor => _descriptor;

  @override
  bool isConfigured(BackupDestinationConfig destination) =>
      destination.field('bucket').trim().isNotEmpty &&
      destination.field('secretKey').trim().isNotEmpty;

  @override
  bool isConnected(BackupDestinationConfig destination) =>
      isConfigured(destination);

  @override
  BackupProvider create(BackupProviderContext context) => provider;
}

void main() {
  test('第三方备份供应商只需实现驱动即可接入同步流水线', () async {
    final directory = await Directory.systemTemp.createTemp('backup_custom_');
    addTearDown(() => directory.delete(recursive: true));
    await File(p.join(directory.path, 'diary', '2026-10-29.md'))
        .create(recursive: true);
    await File(p.join(directory.path, 'diary', '2026-10-29.md'))
        .writeAsString('# 自定义供应商');
    await File(p.join(directory.path, 'do_builder.db')).writeAsBytes([1, 2, 3]);

    final provider = FakeBackupProvider();
    final service = BackupService(
      dataDirectory: directory,
      masterPassword: 'master-password',
      store: BackupStore(directory),
    );
    addTearDown(service.dispose);
    await service.initialize();
    service.registerProvider(_CosDriver(provider));

    expect(
      service.providerDescriptors.map((item) => item.kind),
      contains('tencent_cos'),
    );

    final destination = await service.addDestination(
      kind: 'tencent_cos',
      config: {'bucket': 'demo-bucket'},
      secrets: {'secretKey': 'secret'},
    );
    expect(destination.kind.id, 'tencent_cos');
    expect(await service.syncNow(), isTrue, reason: service.snapshot.error);
    expect(provider.files, isNotEmpty);

    final snapshot = service.destinations.firstWhere(
      (item) => item.id == destination.id,
    );
    expect(snapshot.kind.id, 'tencent_cos');
    expect(snapshot.phase, BackupPhase.success);
  });

  test('通用 destinations 配置可持久化并兼容旧格式', () async {
    final directory = await Directory.systemTemp.createTemp('backup_cfg_v3_');
    addTearDown(() => directory.delete(recursive: true));
    final store = BackupStore(directory);
    await store.saveConfig(
      BackupConfig(
        destinations: [
          const BackupDestinationConfig(
            id: 'cos-1',
            kind: BackupDestinationKind('tencent_cos'),
            enabled: true,
            config: {'bucket': 'b'},
            secrets: {'secretKey': 's'},
          ),
        ],
      ),
    );
    final reloaded = await store.loadConfig();
    expect(reloaded.destinationById('cos-1')?.field('secretKey'), 's');
    expect(reloaded.baiduEnabled, isFalse);
  });

  test('恢复流程同样通过供应商注册表接入第三方备份源', () async {
    final provider = FakeBackupProvider();
    provider.files['${provider.root}/db/do_builder.db'] = Uint8List.fromList([
      1,
      2,
      3,
    ]);
    provider.files['${provider.root}/diary/2026-10-29.md.dbb'] =
        Uint8List.fromList([4, 5, 6]);

    final registry = BackupProviderRegistry([_CosDriver(provider)]);
    final destination = const BackupDestinationConfig(
      id: 'cos-restore',
      kind: BackupDestinationKind('tencent_cos'),
      enabled: true,
      config: {'bucket': 'demo-bucket'},
      secrets: {'secretKey': 'secret'},
    );
    final service = BackupRestoreService.forDestination(
      destination: destination,
      config: BackupConfig(destinations: [destination]),
      registry: registry,
    );
    addTearDown(service.dispose);

    final session = await service.restorePreset(masterPassword: 'password');

    expect(session.destinationId, 'cos-restore');
    expect(session.diaryCount, 1);
    expect(session.databaseFile.path, '${provider.root}/db/do_builder.db');
    expect(session.config.destinationById('cos-restore'), isNotNull);
  });
}

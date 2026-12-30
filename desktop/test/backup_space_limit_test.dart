import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/models/backup_models.dart';
import 'package:lgroup_app_kit/services/backup/backup_service.dart';
import 'package:path/path.dart' as p;

void main() {
  Future<Directory> tempDir(String prefix) =>
      Directory.systemTemp.createTemp(prefix);

  test(
    'adds a destination disabled and rejects duplicate single-instance kind',
    () async {
      final dataDir = await tempDir('do_builder_backup_add_data_');
      final localDir = await tempDir('do_builder_backup_add_local_');
      final service = BackupService(
        dataDirectory: dataDir,
        masterPassword: 'test-password',
      );
      addTearDown(() async {
        service.dispose();
        for (final dir in [dataDir, localDir]) {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        }
      });
      await service.initialize();

      final local = await service.addDestination(
        kind: 'local',
        config: {'path': localDir.path},
        enabled: false,
      );
      expect(local.enabled, isFalse);
      expect(service.destinations.single.enabled, isFalse);

      final baidu = await service.addDestination(
        kind: 'baidu',
        config: {'appKey': 'key', 'appName': 'TestApp'},
        secrets: {'appSecret': 'secret'},
        enabled: false,
      );
      expect(baidu.id, BackupConfig.baiduDestinationId);
      expect(baidu.enabled, isFalse);

      await expectLater(
        service.addDestination(
          kind: 'baidu',
          config: {'appKey': 'key', 'appName': 'TestApp'},
          secrets: {'appSecret': 'secret'},
        ),
        throwsA(isA<BackupException>()),
      );
    },
  );

  test(
    'global space limit takes minimum capacity across enabled repositories',
    () async {
      final dataDir = await tempDir('do_builder_backup_limit_data_');
      final firstDir = await tempDir('do_builder_backup_limit_a_');
      final secondDir = await tempDir('do_builder_backup_limit_b_');
      final service = BackupService(
        dataDirectory: dataDir,
        masterPassword: 'test-password',
      );
      addTearDown(() async {
        service.dispose();
        for (final dir in [dataDir, firstDir, secondDir]) {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        }
      });
      await service.initialize();

      final first = await service.addDestination(
        kind: 'local',
        config: {
          'path': firstDir.path,
          'capacityLimitBytes': 100 * 1024 * 1024,
        },
        enabled: false,
      );
      final second = await service.addDestination(
        kind: 'local',
        config: {
          'path': secondDir.path,
          'capacityLimitBytes': 50 * 1024 * 1024,
        },
        enabled: false,
      );
      await service.setDestinationEnabled(first.id, true);
      await service.setDestinationEnabled(second.id, true);
      await service.refreshCapacities();

      expect(service.capacityBytesFor(first.id), 100 * 1024 * 1024);
      expect(service.capacityBytesFor(second.id), 50 * 1024 * 1024);
      expect(service.backupSpaceLimit?.totalBytes, 50 * 1024 * 1024);
      expect(service.backupSpaceLimit?.destinationId, second.id);
    },
  );

  test(
    'sync is blocked when backup content exceeds the global space limit',
    () async {
      final dataDir = await tempDir('do_builder_backup_block_data_');
      final localDir = await tempDir('do_builder_backup_block_local_');
      await File(p.join(dataDir.path, 'diary', '2026-10-29.md'))
          .create(recursive: true);
      await File(p.join(dataDir.path, 'diary', '2026-10-29.md'))
          .writeAsString('# 超过上限的日记内容');
      final service = BackupService(
        dataDirectory: dataDir,
        masterPassword: 'test-password',
      );
      addTearDown(() async {
        service.dispose();
        for (final dir in [dataDir, localDir]) {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        }
      });
      await service.initialize();

      final local = await service.addDestination(
        kind: 'local',
        config: {'path': localDir.path, 'capacityLimitBytes': 3},
        enabled: false,
      );
      await service.setDestinationEnabled(local.id, true);
      await service.refreshPending();
      await service.refreshCapacities();

      expect(service.backupSpaceLimit?.totalBytes, 3);
      expect(await service.syncNow(), isFalse);
      expect(service.snapshot.error, contains('备份空间上限'));
    },
  );
}

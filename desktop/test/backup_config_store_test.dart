import 'dart:io';

import 'package:dobuilder_app_kit/data/backup_store.dart';
import 'package:dobuilder_app_kit/services/backup/backup_config_store.dart';
import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('backup_config_store_');
  });

  tearDown(() async {
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  test('loads defaults when no files exist', () async {
    final store = BackupConfigStore.forDataDirectory(temp);
    await store.load();
    expect(store.config.baiduEnabled, isFalse);
    expect(store.config.localTargets, isEmpty);
    expect(store.state.destinations, isEmpty);
  });

  test('round-trips config and state', () async {
    final store = BackupConfigStore.forDataDirectory(temp);
    store.config = const BackupConfig(
      baiduEnabled: true,
      appKey: 'key',
      appSecret: 'secret',
      appName: 'app',
      accessToken: 'access',
      refreshToken: 'refresh',
      localTargets: [LocalBackupTarget(id: 'local-1', path: r'D:\backup')],
    );
    store.state.destination('local-1').lastSyncAt = DateTime.utc(2026, 1, 2);
    await store.saveConfig();
    await store.saveState();

    final reloaded = BackupConfigStore.forDataDirectory(temp);
    await reloaded.load();
    expect(reloaded.config.baiduEnabled, isTrue);
    expect(reloaded.config.appKey, 'key');
    expect(reloaded.config.appSecret, 'secret');
    expect(reloaded.config.localTargets.single.path, r'D:\backup');
    expect(
      reloaded.state.destinations['local-1']?.lastSyncAt?.toUtc(),
      DateTime.utc(2026, 1, 2),
    );
  });

  test('falls back to defaults for corrupted files', () async {
    await File(p.join(temp.path, BackupStore.configFileName))
        .writeAsString('{not json');
    await File(p.join(temp.path, BackupStore.stateFileName))
        .writeAsString('[1,2,3]');

    final store = BackupConfigStore.forDataDirectory(temp);
    await store.load();
    expect(store.config.appKey, isEmpty);
    expect(store.state.destinations, isEmpty);
  });

  test('clearState removes the persisted state file', () async {
    final store = BackupConfigStore.forDataDirectory(temp);
    store.state.salt = 'salt';
    await store.saveState();
    final stateFile = File(p.join(temp.path, BackupStore.stateFileName));
    expect(await stateFile.exists(), isTrue);

    await store.clearState();
    expect(await stateFile.exists(), isFalse);
    expect(await store.load().then((_) => store.state.salt), isNull);
  });
}

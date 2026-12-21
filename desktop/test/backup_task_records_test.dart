import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dobuilder_app_kit/data/backup_store.dart';
import 'package:dobuilder_app_kit/models/task_record.dart';
import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:dobuilder_app_kit/services/backup/backup_service.dart';
import 'package:dobuilder_app_kit/modules/task/records/task_center_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/fake_backup_provider.dart';

class _GateProvider extends FakeBackupProvider {
  Completer<void>? gate;
  Completer<void>? started;

  @override
  Future<String> uploadBytes({
    required Uint8List bytes,
    required String remotePath,
  }) async {
    if (started != null && !started!.isCompleted) {
      started!.complete();
    }
    final current = gate;
    if (current != null) {
      await current.future;
    }
    return super.uploadBytes(bytes: bytes, remotePath: remotePath);
  }
}

class _FailProvider extends FakeBackupProvider {
  @override
  Future<String> uploadBytes({
    required Uint8List bytes,
    required String remotePath,
  }) async {
    throw const BackupException('云端拒绝上传');
  }
}

class _Env {
  _Env(this.service, this.tasks);

  final BackupService service;
  final TaskCenterService tasks;
}

Future<_Env> _create(FakeBackupProvider provider) async {
  final directory = await Directory.systemTemp.createTemp(
    'do_builder_backup_task_',
  );
  final taskDirectory = await Directory.systemTemp.createTemp(
    'do_builder_backup_tasks_',
  );
  await File(p.join(directory.path, 'diary', '2026-11-27.md'))
      .create(recursive: true);
  await File(p.join(directory.path, 'diary', '2026-11-27.md'))
      .writeAsString('备份进度测试');
  await File(p.join(directory.path, 'do_builder.db'))
      .writeAsBytes([1, 2, 3, 4, 5]);

  final store = BackupStore(directory);
  await store.saveConfig(
    const BackupConfig(
      baiduEnabled: true,
      appKey: 'app-key',
      appSecret: 'app-secret',
      appName: 'TestApp',
      accessToken: 'access-token',
      refreshToken: 'refresh-token',
    ),
  );
  final tasks = TaskCenterService(storageDirectory: taskDirectory);
  final service = BackupService(
    dataDirectory: directory,
    masterPassword: 'master-password',
    store: store,
    providerFactory: (_) => provider,
    taskCenter: tasks,
  );
  addTearDown(() async {
    service.dispose();
    await tasks.idle;
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
    if (await taskDirectory.exists()) {
      await taskDirectory.delete(recursive: true);
    }
  });

  await service.initialize();
  return _Env(service, tasks);
}

void main() {
  test(
    'one sync writes one successful task record with final progress',
    () async {
      final env = await _create(FakeBackupProvider());

      expect(await env.service.syncNow(), isTrue);
      await env.tasks.idle;

      expect(env.tasks.records, hasLength(1));
      final record = env.tasks.records.single;
      expect(record.source, TaskRecordSource.backup);
      expect(record.sourceText, '备份');
      expect(record.status, TaskStatus.succeeded);
      expect(record.progressTotal, greaterThan(0));
      expect(record.progressCompleted, record.progressTotal);
      expect(record.detail, contains('百度网盘'));
      expect(record.detail, contains('已备份'));
    },
  );

  test(
    'a failed destination leaves a failed record with the error detail',
    () async {
      final env = await _create(_FailProvider());

      expect(await env.service.syncNow(), isFalse);
      await env.tasks.idle;

      final record = env.tasks.records.single;
      expect(record.status, TaskStatus.failed);
      expect(record.detail, contains('云端拒绝上传'));
      expect(record.finishedAt, isNotNull);
      expect(record.progressCompleted, lessThan(record.progressTotal!));
    },
  );

  test('running task shows live progress while a sync is in flight', () async {
    final provider = _GateProvider()
      ..started = Completer<void>()
      ..gate = Completer<void>();
    final env = await _create(provider);

    final sync = env.service.syncNow();
    await provider.started!.future.timeout(const Duration(seconds: 10));

    final running = env.tasks.records.single;
    expect(running.isRunning, isTrue);
    expect(running.progressTotal, 2);
    expect(running.progressCompleted, 0);
    expect(running.progressFraction, 0.0);
    expect(running.detail, contains('百度网盘'));

    provider.gate!.complete();
    expect(await sync, isTrue);

    final finished = env.tasks.records.single;
    expect(finished.isRunning, isFalse);
    expect(finished.progressCompleted, 2);
    expect(finished.progressFraction, 1.0);
  });
}

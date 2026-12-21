import 'dart:async';
import 'dart:io';

import 'package:dobuilder_app_kit/data/backup_store.dart';
import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:dobuilder_app_kit/services/backup/backup_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/fake_backup_provider.dart';

class _QuotaProvider extends FakeBackupProvider {
  _QuotaProvider(this.quota);

  BaiduDriveQuota? quota;
  Object? failure;
  Future<void>? gate;

  @override
  Future<BaiduDriveQuota?> fetchQuota() async {
    final current = gate;
    if (current != null) {
      await current;
    }
    if (failure != null) {
      throw failure!;
    }
    return quota;
  }
}

class _Env {
  _Env(this.service, this.directory);

  final BackupService service;
  final Directory directory;
}

Future<_Env> _create(
  FakeBackupProvider provider, {
  bool connected = true,
}) async {
  final directory = await Directory.systemTemp.createTemp(
    'do_builder_backup_quota_',
  );
  await File(p.join(directory.path, 'do_builder.db')).writeAsBytes([1, 2, 3]);
  final store = BackupStore(directory);
  await store.saveConfig(
    BackupConfig(
      baiduEnabled: true,
      appKey: 'app-key',
      appSecret: 'app-secret',
      appName: 'TestApp',
      accessToken: connected ? 'access-token' : null,
      refreshToken: connected ? 'refresh-token' : null,
    ),
  );
  final service = BackupService(
    dataDirectory: directory,
    masterPassword: 'master-password',
    store: store,
    providerFactory: (_) => provider,
  );
  addTearDown(() async {
    service.dispose();
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });
  await service.initialize();
  return _Env(service, directory);
}

void main() {
  test('caches quota and shares concurrent requests', () async {
    final gate = Completer<void>();
    final provider = _QuotaProvider(
      const BaiduDriveQuota(total: 1000, used: 250, free: 750),
    )..gate = gate.future;
    final env = await _create(provider);

    final first = env.service.refreshQuota();
    final second = env.service.refreshQuota();
    expect(identical(first, second), isTrue);
    expect(env.service.quotaLoading, isTrue);

    gate.complete();
    final quota = await first;

    expect(quota, isNotNull);
    expect(env.service.quota, same(quota));
    expect(env.service.quotaError, isNull);
    expect(env.service.quotaLoading, isFalse);
    expect(env.service.quota!.usedFraction, 0.25);
  });

  test('keeps the error message when quota lookup fails', () async {
    final env = await _create(
      _QuotaProvider(null)..failure = const BackupException('额度接口不可用'),
    );

    expect(await env.service.refreshQuota(), isNull);
    expect(env.service.quota, isNull);
    expect(env.service.quotaError, contains('额度接口不可用'));
    expect(env.service.quotaLoading, isFalse);
  });

  test('reports providers that cannot answer quota', () async {
    final env = await _create(FakeBackupProvider());

    expect(await env.service.refreshQuota(), isNull);
    expect(env.service.quotaError, contains('不支持容量查询'));
  });

  test('does not query quota before the drive is connected', () async {
    final env = await _create(FakeBackupProvider(), connected: false);

    expect(await env.service.refreshQuota(), isNull);
    expect(env.service.quotaError, '请先连接百度网盘');
  });

  test('clears cached quota on disconnect', () async {
    final env = await _create(
      _QuotaProvider(const BaiduDriveQuota(total: 100, used: 10, free: 90)),
    );
    expect(await env.service.refreshQuota(), isNotNull);

    await env.service.disconnect();

    expect(env.service.quota, isNull);
    expect(env.service.quotaError, isNull);
  });
}

import 'dart:typed_data';

import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:dobuilder_app_kit/services/backup/backup_provider.dart';
import 'package:dobuilder_app_kit/services/backup/backup_trash.dart';
import 'package:flutter_test/flutter_test.dart';

RemoteBackupFile _file(
  String path, {
  bool isDirectory = false,
  DateTime? modifiedAt,
  int size = 1,
}) {
  final name = path.split('/').last;
  return RemoteBackupFile(
    name: name,
    path: path,
    size: size,
    modifiedAt: modifiedAt ?? DateTime.utc(2026, 1, 1),
    isDirectory: isDirectory,
  );
}

class _FakeProvider implements BackupProvider {
  final Map<String, List<RemoteBackupFile>> listings = {};
  final Map<String, List<RemoteBackupFile>> trees = {};
  final List<String> deleted = [];
  final List<String> moved = [];
  Object? moveError;
  Object? deleteError;
  Object? listError;

  @override
  String get remoteRoot => '/root';

  @override
  String get diaryRoot => '/root/diary';

  @override
  String get trashRoot => '/root/trash';

  @override
  Future<void> ensureFolders() async {}

  @override
  Future<void> ensureDirectory(String path) async {}

  @override
  Future<String> uploadBytes({
    required Uint8List bytes,
    required String remotePath,
  }) async => remotePath;

  @override
  Future<List<RemoteBackupFile>> listFiles(String directoryPath) async {
    final error = listError;
    if (error != null) {
      throw error;
    }
    return listings[directoryPath] ?? const [];
  }

  @override
  Future<List<RemoteBackupFile>> listTree(String directoryPath) async =>
      trees[directoryPath] ?? const [];

  @override
  Future<Uint8List> downloadBackup(RemoteBackupFile file) async => Uint8List(0);

  @override
  Future<void> movePath({required String from, required String to}) async {
    final error = moveError;
    if (error != null) {
      throw error;
    }
    moved.add('$from -> $to');
  }

  @override
  Future<void> deletePaths(List<String> paths) async {
    final error = deleteError;
    if (error != null) {
      throw error;
    }
    deleted.addAll(paths);
  }

  @override
  Future<BaiduDriveQuota?> fetchQuota() async => null;
}

BackupTrashManager _manager(_FakeProvider provider) {
  return BackupTrashManager(
    client: provider,
    destinationId: 'dest-1',
    destinationName: '测试位置',
    databaseRemotePath: 'do_builder.db',
  );
}

void main() {
  test(
    'collect ignores non-directory batches and files outside the prefix',
    () async {
      final provider = _FakeProvider();
      provider.listings['/root/trash'] = [
        _file('/root/trash/20260102T000000000Z', isDirectory: true),
        _file('/root/trash/20260101T000000000Z', isDirectory: true),
        _file('/root/trash/readme.txt'),
      ];
      provider.trees['/root/trash/20260102T000000000Z'] = [
        _file('/root/trash/20260102T000000000Z/do_builder.db', size: 100),
      ];
      provider.trees['/root/trash/20260101T000000000Z'] = [
        _file('/root/trash/20260101T000000000Z/diary/2026-01-01.md'),
        _file('/root/trash/other/file.md'),
      ];

      final entries = await _manager(provider).collect();

      expect(entries, hasLength(2));
      expect(entries.first.batch, '20260102T000000000Z');
      expect(entries.first.isDatabase, isTrue);
      expect(entries.first.name, 'do_builder.db');
      expect(entries.first.destinationId, 'dest-1');
      expect(entries.last.relativePath, 'diary/2026-01-01.md');
      expect(entries.last.name, '2026-01-01.md');
    },
  );

  test(
    'enforceRetention keeps newest files and removes empty batches',
    () async {
      final provider = _FakeProvider();
      provider.listings['/root/trash'] = [
        _file('/root/trash/20260101T000000000Z', isDirectory: true),
        _file('/root/trash/20260102T000000000Z', isDirectory: true),
      ];
      provider.trees['/root/trash/20260101T000000000Z'] = [
        _file('/root/trash/20260101T000000000Z/a.md'),
        _file('/root/trash/20260101T000000000Z/do_builder.db'),
      ];
      provider.trees['/root/trash/20260102T000000000Z'] = [
        _file('/root/trash/20260102T000000000Z/b.md'),
        _file('/root/trash/20260102T000000000Z/do_builder.db'),
      ];

      await _manager(provider).enforceRetention(fileLimit: 1, databaseLimit: 1);

      expect(
        provider.deleted,
        contains('/root/trash/20260101T000000000Z/a.md'),
      );
      expect(
        provider.deleted,
        contains('/root/trash/20260101T000000000Z/do_builder.db'),
      );
      expect(
        provider.deleted,
        isNot(contains('/root/trash/20260102T000000000Z/b.md')),
      );
      expect(provider.deleted, contains('/root/trash/20260101T000000000Z'));
    },
  );

  test('moveToTrash moves into the batch folder', () async {
    final provider = _FakeProvider();
    await _manager(provider).moveToTrash(
      source: '/root/diary/a.md',
      relative: 'diary/a.md',
      batch: 'batch-1',
    );
    expect(provider.moved, [
      '/root/diary/a.md -> /root/trash/batch-1/diary/a.md',
    ]);
  });

  test('moveToTrash tolerates a source that no longer exists', () async {
    final provider = _FakeProvider()..moveError = StateError('missing');
    provider.listings['/root/diary'] = const [];
    await _manager(provider).moveToTrash(
      source: '/root/diary/a.md',
      relative: 'diary/a.md',
      batch: 'batch-1',
    );
  });

  test('moveToTrash surfaces failures when the source still exists', () async {
    final provider = _FakeProvider()..moveError = StateError('denied');
    provider.listings['/root/diary'] = [_file('/root/diary/a.md')];
    expect(
      () => _manager(provider).moveToTrash(
        source: '/root/diary/a.md',
        relative: 'diary/a.md',
        batch: 'batch-1',
      ),
      throwsA(isA<BackupException>()),
    );
  });

  test('deleteRemote can tolerate a missing path only when asked', () async {
    final provider = _FakeProvider()..deleteError = StateError('missing');
    provider.listings['/root/diary'] = const [];
    await _manager(provider)
        .deleteRemote('/root/diary/a.md', tolerateMissing: true);
    expect(
      () => _manager(provider).deleteRemote('/root/diary/a.md'),
      throwsA(isA<BackupException>()),
    );
  });

  test('remoteExists treats lookup failures as present', () async {
    final provider = _FakeProvider();
    provider.listings['/root/diary'] = [_file('/root/diary/a.md')];
    expect(await _manager(provider).remoteExists('/root/diary/a.md'), isTrue);
    expect(await _manager(provider).remoteExists('/root/diary/b.md'), isFalse);

    final failing = _FakeProvider()..listError = StateError('offline');
    expect(await _manager(failing).remoteExists('/root/diary/a.md'), isTrue);
  });
}

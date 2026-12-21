import 'dart:io';
import 'dart:typed_data';

import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:dobuilder_app_kit/services/backup/backup_support.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

BackupFileEntry _entry({
  required String key,
  required String hash,
  int size = 10,
}) {
  return BackupFileEntry(
    key: key,
    hash: hash,
    remotePath: key,
    size: size,
    modifiedMs: 1,
    uploadedAt: DateTime.utc(2026, 1, 1),
  );
}

BackupItem _item({
  required String key,
  required String localPath,
  int size = 10,
  BackupItemKind kind = BackupItemKind.diary,
}) {
  return BackupItem(
    key: key,
    localPath: localPath,
    remoteRelative: key,
    size: size,
    modifiedAt: DateTime.utc(2026, 1, 1),
    kind: kind,
  );
}

void main() {
  group('stamp', () {
    test('round-trips local time with millisecond precision', () {
      final time = DateTime(2026, 11, 27, 10, 20, 30, 456);
      final parsed = parseBackupStamp(backupStamp(time));
      expect(parsed, isNotNull);
      expect(parsed!.toUtc(), time.toUtc());
    });

    test('rejects malformed values', () {
      expect(parseBackupStamp('20261127T102030Z'), isNull);
      expect(parseBackupStamp('not-a-stamp'), isNull);
    });
  });

  group('path helpers', () {
    test('relativeTo only accepts children of the root', () {
      expect(relativeTo('/root/a/b.txt', '/root'), 'a/b.txt');
      expect(relativeTo('/other/a.txt', '/root'), isNull);
      expect(relativeTo('/root', '/root'), isNull);
    });

    test('posixDirname handles root and nested paths', () {
      expect(posixDirname('/a/b/c.txt'), '/a/b');
      expect(posixDirname('/c.txt'), '/');
      expect(posixDirname('c.txt'), '/');
    });

    test('displayName and credential normalization', () {
      expect(displayName('a/b/c.txt'), 'c.txt');
      expect(displayName('c.txt'), 'c.txt');
      expect(normalizeCredential(' a b\tc\n'), 'abc');
    });
  });

  test('describeBackupError prefers BackupException messages', () {
    expect(describeBackupError(const BackupException('磁盘已满')), '磁盘已满');
    expect(describeBackupError(StateError('boom')), contains('boom'));
  });

  group('logicalIdentity', () {
    test('matches same date and file name across layouts', () {
      expect(
        logicalIdentity('diary/2026-10-29.md'),
        logicalIdentity('diary/2026-10-29/2026-10-29.md'),
      );
      expect(
        logicalIdentity('diary/attachments/2026-10-29/note.txt'),
        logicalIdentity('diary/2026-10-29/attachments/note.txt'),
      );
    });

    test('keeps different files apart', () {
      expect(
        logicalIdentity('diary/2026-10-29.md'),
        isNot(logicalIdentity('diary/2026-10-30.md')),
      );
    });
  });

  group('relocatedKeys', () {
    test('matches renamed files by content hash first', () {
      final files = {'diary/old.md': _entry(key: 'diary/old.md', hash: 'h1')};
      final relocated = relocatedKeys(
        files: files,
        missingKeys: ['diary/old.md'],
        newItems: [_item(key: 'diary/new.md', localPath: 'unused')],
        contentHashes: {'diary/new.md': 'h1'},
      );
      expect(relocated, {'diary/old.md'});
    });

    test('falls back to logical identity when content changed', () {
      final files = {
        'diary/2026-10-29/2026-10-29.md': _entry(
          key: 'diary/2026-10-29/2026-10-29.md',
          hash: 'old',
        ),
      };
      final relocated = relocatedKeys(
        files: files,
        missingKeys: ['diary/2026-10-29/2026-10-29.md'],
        newItems: [_item(key: 'diary/2026-10-29.md', localPath: 'unused')],
        contentHashes: {'diary/2026-10-29.md': 'new'},
      );
      expect(relocated, {'diary/2026-10-29/2026-10-29.md'});
    });

    test('ignores new keys already tracked in state', () {
      final files = {
        'a.md': _entry(key: 'a.md', hash: 'h1'),
        'b.md': _entry(key: 'b.md', hash: 'h2'),
      };
      final relocated = relocatedKeys(
        files: files,
        missingKeys: ['a.md'],
        newItems: [_item(key: 'b.md', localPath: 'unused')],
        contentHashes: {'b.md': 'h1'},
      );
      expect(relocated, isEmpty);
    });

    test('each new key can only absorb one missing key', () {
      final files = {
        'old1.md': _entry(key: 'old1.md', hash: 'same'),
        'old2.md': _entry(key: 'old2.md', hash: 'same'),
      };
      final relocated = relocatedKeys(
        files: files,
        missingKeys: ['old1.md', 'old2.md'],
        newItems: [_item(key: 'new.md', localPath: 'unused')],
        contentHashes: {'new.md': 'same'},
      );
      expect(relocated, hasLength(1));
    });
  });

  group('contentHashes', () {
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('backup_support_');
    });

    tearDown(() async {
      if (await temp.exists()) {
        await temp.delete(recursive: true);
      }
    });

    test('hashes only readable items with relevant sizes', () async {
      final file = File(p.join(temp.path, 'a.txt'));
      await file.writeAsString('hello');
      final hashes = await contentHashes(
        [
          _item(key: 'a.txt', localPath: file.path, size: 5),
          _item(key: 'skip.txt', localPath: file.path, size: 99),
          _item(
            key: 'db',
            localPath: file.path,
            size: 5,
            kind: BackupItemKind.database,
          ),
          _item(
            key: 'meta',
            localPath: file.path,
            size: 5,
            kind: BackupItemKind.metadata,
          ),
        ],
        {5},
      );
      expect(hashes.keys, ['a.txt']);
      expect(hashes['a.txt'], sha256Hex(Uint8List.fromList('hello'.codeUnits)));
    });

    test(
      'skips missing files and returns early without relevant sizes',
      () async {
        expect(await contentHashes([], {1}), isEmpty);
        final hashes = await contentHashes(
          [_item(key: 'missing', localPath: p.join(temp.path, 'missing.txt'))],
          {10},
        );
        expect(hashes, isEmpty);
      },
    );
  });
}

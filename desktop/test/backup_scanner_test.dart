import 'dart:io';

import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:dobuilder_app_kit/services/backup/backup_scanner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('do_builder_scan_');
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  test('把日记元数据库纳入扫描，但不算进日记/附件统计', () async {
    final diary = Directory(p.join(dataDirectory.path, 'diary'));
    final attachments = Directory(
      p.join(diary.path, 'attachments', '2026-01-01'),
    );
    await attachments.create(recursive: true);
    await File(p.join(diary.path, '2026-01-01.md')).writeAsString('# 今天');
    await File(p.join(attachments.path, 'a.png')).writeAsBytes([1, 2, 3]);
    await File(p.join(diary.path, 'diary_annotations.db'))
        .writeAsBytes([4, 5, 6, 7]);
    await File(p.join(dataDirectory.path, 'do_builder.db')).writeAsBytes([8]);

    final scan = await scanBackupItems(dataDirectory: dataDirectory);
    final metadata = scan.byKey['diary/diary_annotations.db'];

    expect(metadata, isNotNull);
    expect(metadata!.kind, BackupItemKind.metadata);
    expect(metadata.remoteRelative, 'diary/diary_annotations.db.dbb');
    expect(metadata.dateKey, 'metadata');
    expect(scan.items, hasLength(4));
    expect(scan.summary.diaryCount, 1);
    expect(scan.summary.attachmentCount, 1);
    expect(scan.summary.hasDatabase, isTrue);
  });

  test('音乐曲库的音频与 music.db 纳入扫描，缓存与 WAL 文件跳过', () async {
    final music = Directory(p.join(dataDirectory.path, 'music_data'));
    await music.create(recursive: true);
    await File(p.join(music.path, '夜曲.mp3')).writeAsBytes([1, 2, 3]);
    await File(p.join(music.path, 'music.db')).writeAsBytes([4, 5, 6]);
    await File(p.join(music.path, 'music.db-wal')).writeAsBytes([7]);
    await File(p.join(music.path, 'cover.jpg')).writeAsBytes([8]);

    final scan = await scanBackupItems(dataDirectory: dataDirectory);

    final audio = scan.byKey['music_data/夜曲.mp3'];
    expect(audio, isNotNull);
    expect(audio!.kind, BackupItemKind.musicAudio);
    expect(audio.remoteRelative, 'music_data/夜曲.mp3.dbb');
    expect(audio.dateKey, 'music');
    expect(
      scan.byKey['music_data/music.db']!.kind,
      BackupItemKind.musicDatabase,
    );
    expect(scan.byKey['music_data/music.db-wal'], isNull);
    expect(scan.byKey['music_data/cover.jpg'], isNull);
    expect(scan.summary.musicCount, 1);
    expect(scan.summary.musicBytes, 6);
  });

  test('相册媒体与 album.db 纳入扫描，共用固定加密键', () async {
    final originals = Directory(
      p.join(dataDirectory.path, 'album', 'originals', '2026', '12'),
    );
    await originals.create(recursive: true);
    await File(p.join(originals.path, 'abc.jpg')).writeAsBytes([1, 2, 3]);
    await File(p.join(dataDirectory.path, 'album', 'album.db'))
        .writeAsBytes([4, 5]);

    final scan = await scanBackupItems(dataDirectory: dataDirectory);

    final media = scan.byKey['album/originals/2026/12/abc.jpg'];
    expect(media, isNotNull);
    expect(media!.kind, BackupItemKind.albumMedia);
    expect(media.remoteRelative, 'album/originals/2026/12/abc.jpg.dbb');
    expect(media.dateKey, 'album');

    final database = scan.byKey['album/album.db'];
    expect(database, isNotNull);
    expect(database!.kind, BackupItemKind.albumDatabase);
    expect(database.remoteRelative, 'album/album.db.dbb');
    expect(database.dateKey, 'album');
    expect(database.needsSqliteSnapshot, isTrue);

    expect(scan.summary.albumCount, 1);
    expect(scan.summary.albumBytes, 5);
  });

  test('资料库对象与 library.db 纳入扫描，旧相册目录被跳过', () async {
    final objects = Directory(
      p.join(dataDirectory.path, 'library', 'objects', 'ab', 'cd'),
    );
    await objects.create(recursive: true);
    await File(p.join(objects.path, 'abc.jpg')).writeAsBytes([1, 2, 3]);
    await File(p.join(dataDirectory.path, 'library', 'library.db'))
        .writeAsBytes([4, 5]);
    final old = Directory(
      p.join(dataDirectory.path, 'album', 'originals', '2026', '12'),
    );
    await old.create(recursive: true);
    await File(p.join(old.path, 'old.jpg')).writeAsBytes([6]);

    final scan = await scanBackupItems(dataDirectory: dataDirectory);

    final media = scan.byKey['library/objects/ab/cd/abc.jpg'];
    expect(media, isNotNull);
    expect(media!.kind, BackupItemKind.libraryFile);
    expect(media.remoteRelative, 'library/objects/ab/cd/abc.jpg.dbb');
    expect(media.dateKey, 'library');

    final database = scan.byKey['library/library.db'];
    expect(database, isNotNull);
    expect(database!.kind, BackupItemKind.libraryDatabase);
    expect(database.needsSqliteSnapshot, isTrue);
    expect(scan.byKey['album/originals/2026/12/old.jpg'], isNull);
    expect(scan.summary.libraryCount, 1);
    expect(scan.summary.libraryBytes, 5);
  });

  test('网址收藏文件作为独立备份项，用固定键加密', () async {
    final content = '{"bookmarks":[]}';
    await File(p.join(dataDirectory.path, 'web_bookmarks.json'))
        .writeAsString(content);

    final scan = await scanBackupItems(dataDirectory: dataDirectory);
    final item = scan.byKey['web_bookmarks.json'];

    expect(item, isNotNull);
    expect(item!.kind, BackupItemKind.webBookmarks);
    expect(item.remoteRelative, 'web_bookmarks.json.dbb');
    expect(item.dateKey, 'web_bookmarks');
    expect(scan.summary.hasWebBookmarks, isTrue);
    expect(scan.summary.webBookmarksBytes, content.length);
    expect(scan.items, hasLength(1));
  });

  test('应用安装包与 apps/config.json 纳入扫描，共用固定加密键', () async {
    final installerDir = Directory(
      p.join(dataDirectory.path, 'apps', 'installers', 'rustdesk', 'win_64'),
    );
    await installerDir.create(recursive: true);
    await File(p.join(installerDir.path, 'rustdesk.exe'))
        .writeAsBytes([1, 2, 3, 4]);
    const configContent = '{"rustdesk":{}}';
    await File(p.join(dataDirectory.path, 'apps', 'config.json'))
        .writeAsString(configContent);

    final scan = await scanBackupItems(dataDirectory: dataDirectory);

    final installer =
        scan.byKey['apps/installers/rustdesk/win_64/rustdesk.exe'];
    expect(installer, isNotNull);
    expect(installer!.kind, BackupItemKind.appInstaller);
    expect(
      installer.remoteRelative,
      'apps/installers/rustdesk/win_64/rustdesk.exe.dbb',
    );
    expect(installer.dateKey, 'app_installers');

    final config = scan.byKey['apps/config.json'];
    expect(config, isNotNull);
    expect(config!.kind, BackupItemKind.appInstaller);
    expect(config.remoteRelative, 'apps/config.json.dbb');
    expect(scan.summary.installerCount, 2);
    expect(scan.summary.installerBytes, 4 + configContent.length);
  });

  test('新布局：日期目录下的主文件、Segment 与附件都按当天备份', () async {
    final day = Directory(p.join(dataDirectory.path, 'diary', '2026-01-02'));
    final attachments = Directory(p.join(day.path, 'attachments'));
    await attachments.create(recursive: true);
    await File(p.join(day.path, '2026-01-02.md')).writeAsString('# 今天');
    await File(p.join(day.path, 'seg_1a2b3c4d.md')).writeAsString('片段');
    await File(p.join(attachments.path, 'a.png')).writeAsBytes([1, 2, 3]);

    final scan = await scanBackupItems(dataDirectory: dataDirectory);

    expect(
      scan.byKey['diary/2026-01-02/2026-01-02.md']!.kind,
      BackupItemKind.diary,
    );
    expect(
      scan.byKey['diary/2026-01-02/seg_1a2b3c4d.md']!.kind,
      BackupItemKind.diary,
    );
    expect(
      scan.byKey['diary/2026-01-02/attachments/a.png']!.kind,
      BackupItemKind.attachment,
    );
    // 同一天的所有文件共用当天的加密密钥。
    expect(
      scan.byKey['diary/2026-01-02/attachments/a.png']!.dateKey,
      '2026-01-02',
    );
    expect(scan.summary.diaryCount, 2);
    expect(scan.summary.attachmentCount, 1);
  });
}

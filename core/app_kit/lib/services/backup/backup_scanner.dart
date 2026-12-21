import 'dart:io';

import 'package:path/path.dart' as p;

import '../../data/app_paths.dart';
import '../../models/backup_models.dart';

/// 音乐文件没有自然日期，统一用一个固定键派生加密密钥（与元数据的
/// `metadata` 同理），密文头部自带该键，恢复时不需要额外状态。
const String musicDateKey = 'music';

/// 网址收藏同样没有自然日期，用固定键派生加密密钥。
const String webBookmarksDateKey = 'web_bookmarks';

/// 相册媒体与元数据库都没有自然日期，统一用固定键派生加密密钥。
const String albumDateKey = 'album';

/// 资料库文件与 library.db 同样没有自然日期，统一用固定键派生加密密钥。
const String libraryDateKey = 'library';

/// 应用安装包与 `apps/config.json` 同样没有自然日期，用固定键派生密钥。
const String appInstallerDateKey = 'app_installers';

/// 与 MusicLibraryService.supportedExtensions 保持一致；只备份曲库真正
/// 能播放的音频，跳过 music.db 的 WAL/SHM sidecar 与封面等缓存文件。
const Set<String> _musicAudioExtensions = {
  'mp3',
  'flac',
  'wav',
  'ogg',
  'oga',
  'm4a',
  'aac',
  'opus',
};

const String _musicDatabaseName = 'music.db';

class BackupScanResult {
  const BackupScanResult({required this.items, required this.summary});

  final List<BackupItem> items;
  final BackupSummary summary;

  Map<String, BackupItem> get byKey => {
    for (final item in items) item.key: item,
  };
}

/// 扫描数据目录，列出需要同步的文件。
///
/// 只读取文件元信息，不读取内容，可以频繁调用。
Future<BackupScanResult> scanBackupItems({
  required Directory dataDirectory,
}) async {
  final items = <BackupItem>[];
  var diaryCount = 0;
  var diaryBytes = 0;
  var attachmentCount = 0;
  var attachmentBytes = 0;
  var metadataCount = 0;
  var metadataBytes = 0;
  var musicCount = 0;
  var musicBytes = 0;
  var albumCount = 0;
  var albumBytes = 0;
  var libraryCount = 0;
  var libraryBytes = 0;

  final diaryDirectory = Directory(p.join(dataDirectory.path, 'diary'));
  if (await diaryDirectory.exists()) {
    await for (final entity in diaryDirectory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) {
        continue;
      }
      final relative = _posixRelative(entity.path, dataDirectory.path);
      final classified = _classify(relative);
      if (classified == null) {
        continue;
      }

      final stat = await entity.stat();
      items.add(
        BackupItem(
          key: relative,
          localPath: entity.path,
          remoteRelative: '$relative.dbb',
          size: stat.size,
          modifiedAt: stat.modified,
          kind: classified.kind,
          dateKey: classified.dateKey,
        ),
      );

      if (classified.kind == BackupItemKind.diary) {
        diaryCount++;
        diaryBytes += stat.size;
      } else {
        attachmentCount++;
        attachmentBytes += stat.size;
      }
    }
  }

  // 日记元数据（标签、话题、提醒）与正文同样重要。它以数据库
  // 文件形式放在 diary/ 下，扩展名不是 .md，因此不会被上面的日记扫描命中，
  // 这里单独列出并按普通备份文件加密上传；统计仍只展示日记与附件，避免
  // 把内部数据库算成用户附件。
  final metadataFile = File(
    p.join(dataDirectory.path, 'diary', 'diary_annotations.db'),
  );
  if (await metadataFile.exists()) {
    final stat = await metadataFile.stat();
    metadataCount = 1;
    metadataBytes = stat.size;
    items.add(
      BackupItem(
        key: 'diary/diary_annotations.db',
        localPath: metadataFile.path,
        remoteRelative: 'diary/diary_annotations.db.dbb',
        size: stat.size,
        modifiedAt: stat.modified,
        kind: BackupItemKind.metadata,
        dateKey: 'metadata',
      ),
    );
  }

  // 提醒中心内核的存储：提醒迁出 SQLite 后落在这里，和元数据库一样是
  // 内部数据，按普通备份文件加密上传；收件箱、锁文件等临时物不进备份。
  // 未登录在 `<data>/reminders/`，登录后在 `<data>/modules/<accountId>/reminders/`，
  // 两种情况都扫，避免登录后备份漏掉提醒。
  final reminderFiles = <File>[
    File(p.join(dataDirectory.path, 'reminders', 'reminders.json')),
  ];
  final modulesDirectory = Directory(p.join(dataDirectory.path, 'modules'));
  if (await modulesDirectory.exists()) {
    await for (final entity in modulesDirectory.list(followLinks: false)) {
      if (entity is Directory) {
        reminderFiles.add(
          File(p.join(entity.path, 'reminders', 'reminders.json')),
        );
      }
    }
  }
  for (final remindersFile in reminderFiles) {
    if (!await remindersFile.exists()) {
      continue;
    }
    final relative = _posixRelative(remindersFile.path, dataDirectory.path);
    final stat = await remindersFile.stat();
    items.add(
      BackupItem(
        key: relative,
        localPath: remindersFile.path,
        remoteRelative: '$relative.dbb',
        size: stat.size,
        modifiedAt: stat.modified,
        kind: BackupItemKind.metadata,
        dateKey: 'metadata',
      ),
    );
  }

  // 音乐曲库是独立目录：音频文件是用户数据，music.db 存曲目、歌单、
  // 标签与播放状态。两者都纳入文件级增量扫描（按 size + mtime 判断是否变化），
  // 因此同一首歌第二次备份不会重复上传。
  final musicDirectory = Directory(p.join(dataDirectory.path, 'music_data'));
  if (await musicDirectory.exists()) {
    await for (final entity in musicDirectory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) {
        continue;
      }
      final name = p.basename(entity.path).toLowerCase();
      final extension = p.extension(name);
      final isMusicDatabase = name == _musicDatabaseName;
      final isAudio =
          !isMusicDatabase &&
          extension.isNotEmpty &&
          _musicAudioExtensions.contains(extension.substring(1));
      if (!isMusicDatabase && !isAudio) {
        continue;
      }

      final relative = _posixRelative(entity.path, dataDirectory.path);
      final stat = await entity.stat();
      items.add(
        BackupItem(
          key: relative,
          localPath: entity.path,
          remoteRelative: '$relative.dbb',
          size: stat.size,
          modifiedAt: stat.modified,
          kind: isMusicDatabase
              ? BackupItemKind.musicDatabase
              : BackupItemKind.musicAudio,
          dateKey: musicDateKey,
        ),
      );
      if (isAudio) {
        musicCount++;
      }
      musicBytes += stat.size;
    }
  }

  // 资料库：library.db 存在时只扫 library/，旧 album/ 已迁移或不再使用。
  // 否则继续按旧相册布局扫描，保证迁移完成前备份不空窗。
  final libraryDatabaseFile = File(
    p.join(dataDirectory.path, 'library', 'library.db'),
  );
  if (await libraryDatabaseFile.exists()) {
    final libraryObjects = Directory(
      p.join(dataDirectory.path, 'library', 'objects'),
    );
    if (await libraryObjects.exists()) {
      await for (final entity in libraryObjects.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) {
          continue;
        }
        final relative = _posixRelative(entity.path, dataDirectory.path);
        if (relative.contains('/.tmp/') || relative.contains('/.tmp-')) {
          continue;
        }
        final stat = await entity.stat();
        items.add(
          BackupItem(
            key: relative,
            localPath: entity.path,
            remoteRelative: '$relative.dbb',
            size: stat.size,
            modifiedAt: stat.modified,
            kind: BackupItemKind.libraryFile,
            dateKey: libraryDateKey,
          ),
        );
        libraryCount++;
        libraryBytes += stat.size;
      }
    }
    final stat = await libraryDatabaseFile.stat();
    items.add(
      BackupItem(
        key: 'library/library.db',
        localPath: libraryDatabaseFile.path,
        remoteRelative: 'library/library.db.dbb',
        size: stat.size,
        modifiedAt: stat.modified,
        kind: BackupItemKind.libraryDatabase,
        dateKey: libraryDateKey,
      ),
    );
    libraryBytes += stat.size;
  } else {
    // 旧相册：原图在 album/originals/ 下按年月存放，元数据在 album/album.db。
    final albumOriginals = Directory(
      p.join(dataDirectory.path, 'album', 'originals'),
    );
    if (await albumOriginals.exists()) {
      await for (final entity in albumOriginals.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) {
          continue;
        }
        final relative = _posixRelative(entity.path, dataDirectory.path);
        final stat = await entity.stat();
        items.add(
          BackupItem(
            key: relative,
            localPath: entity.path,
            remoteRelative: '$relative.dbb',
            size: stat.size,
            modifiedAt: stat.modified,
            kind: BackupItemKind.albumMedia,
            dateKey: albumDateKey,
          ),
        );
        albumCount++;
        albumBytes += stat.size;
      }
    }

    final albumDatabaseFile = File(
      p.join(dataDirectory.path, 'album', 'album.db'),
    );
    if (await albumDatabaseFile.exists()) {
      final stat = await albumDatabaseFile.stat();
      items.add(
        BackupItem(
          key: 'album/album.db',
          localPath: albumDatabaseFile.path,
          remoteRelative: 'album/album.db.dbb',
          size: stat.size,
          modifiedAt: stat.modified,
          kind: BackupItemKind.albumDatabase,
          dateKey: albumDateKey,
        ),
      );
      albumBytes += stat.size;
    }
  }

  // 网址收藏是数据目录里的独立 JSON 文件，按普通备份文件加密上传，
  // 恢复时随整个数据目录一起写回。
  var hasWebBookmarks = false;
  var webBookmarksBytes = 0;
  final webBookmarksFile = AppPaths(dataDirectory: dataDirectory)
      .webBookmarksFile;
  if (await webBookmarksFile.exists()) {
    final stat = await webBookmarksFile.stat();
    hasWebBookmarks = true;
    webBookmarksBytes = stat.size;
    items.add(
      BackupItem(
        key: AppPaths.webBookmarksFileName,
        localPath: webBookmarksFile.path,
        remoteRelative: '${AppPaths.webBookmarksFileName}.dbb',
        size: stat.size,
        modifiedAt: stat.modified,
        kind: BackupItemKind.webBookmarks,
        dateKey: webBookmarksDateKey,
      ),
    );
  }

  var hasDatabase = false;
  var databaseBytes = 0;
  final databaseFile = File(p.join(dataDirectory.path, 'do_builder.db'));
  if (await databaseFile.exists()) {
    final stat = await databaseFile.stat();
    hasDatabase = true;
    databaseBytes = stat.size;
    items.add(
      BackupItem(
        key: 'do_builder.db',
        localPath: databaseFile.path,
        remoteRelative: 'db/do_builder.db',
        size: stat.size,
        modifiedAt: stat.modified,
        kind: BackupItemKind.database,
      ),
    );
  }

  // 托管文件夹只备份密文存储；明文工作目录（vault_workspaces）绝不扫描。
  var vaultFolderCount = 0;
  var vaultFolderBytes = 0;
  final vaultFoldersDirectory = AppPaths(dataDirectory: dataDirectory)
      .vaultFoldersDirectory;
  if (await vaultFoldersDirectory.exists()) {
    await for (final entity in vaultFoldersDirectory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) {
        continue;
      }
      final relative = _posixRelative(entity.path, dataDirectory.path);
      if (!relative.startsWith('vault_folders/')) {
        continue;
      }
      final stat = await entity.stat();
      items.add(
        BackupItem(
          key: relative,
          localPath: entity.path,
          remoteRelative: relative,
          size: stat.size,
          modifiedAt: stat.modified,
          kind: BackupItemKind.vaultFolder,
        ),
      );
      vaultFolderCount++;
      vaultFolderBytes += stat.size;
    }
  }

  // 应用模块：安装包归档在 apps/installers/ 下，平台与静默参数配置在
  // apps/config.json。两者都加密上传，恢复时按相同相对路径写回，换设备后
  // 应用页能直接认出安装包属于哪个应用、哪个平台。
  var installerCount = 0;
  var installerBytes = 0;
  final appsDirectory = Directory(p.join(dataDirectory.path, 'apps'));
  if (await appsDirectory.exists()) {
    await for (final entity in appsDirectory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) {
        continue;
      }
      final relative = _posixRelative(entity.path, dataDirectory.path);
      final isConfig = relative == 'apps/config.json';
      if (!isConfig && !relative.startsWith('apps/installers/')) {
        continue;
      }
      final stat = await entity.stat();
      items.add(
        BackupItem(
          key: relative,
          localPath: entity.path,
          remoteRelative: '$relative.dbb',
          size: stat.size,
          modifiedAt: stat.modified,
          kind: BackupItemKind.appInstaller,
          dateKey: appInstallerDateKey,
        ),
      );
      installerCount++;
      installerBytes += stat.size;
    }
  }

  items.sort((a, b) => a.key.compareTo(b.key));
  return BackupScanResult(
    items: items,
    summary: BackupSummary(
      diaryCount: diaryCount,
      diaryBytes: diaryBytes,
      attachmentCount: attachmentCount,
      attachmentBytes: attachmentBytes,
      metadataCount: metadataCount,
      metadataBytes: metadataBytes,
      musicCount: musicCount,
      musicBytes: musicBytes,
      albumCount: albumCount,
      albumBytes: albumBytes,
      libraryCount: libraryCount,
      libraryBytes: libraryBytes,
      hasWebBookmarks: hasWebBookmarks,
      webBookmarksBytes: webBookmarksBytes,
      vaultFolderCount: vaultFolderCount,
      vaultFolderBytes: vaultFolderBytes,
      installerCount: installerCount,
      installerBytes: installerBytes,
      hasDatabase: hasDatabase,
      databaseBytes: databaseBytes,
    ),
  );
}

final RegExp _dateKeyPattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

/// 判断 `diary/` 下的一个相对路径属于哪一天、算日记正文还是附件。
///
/// 兼容两种布局：
/// - 旧：`diary/<date>.md`、`diary/attachments/<date>/<file>`
/// - 新：`diary/<date>/<date>.md`、`diary/<date>/attachments/<file>`
///
/// 新布局里日期目录下的任意 Markdown 都算日记正文（将来 Segment 独立成
/// `<date>/seg_xxx.md` 时同样按当天的密钥加密备份）。返回 null 表示这条路径
/// 不属于日记，交由后续的元数据/数据库分支处理。
({String dateKey, BackupItemKind kind})? _classify(String relative) {
  final segments = p.posix.split(relative);
  if (segments.length < 2 || segments.first != 'diary') {
    return null;
  }
  final name = p.posix.basename(relative).toLowerCase();
  final isMarkdown = name.endsWith('.md');

  // 旧布局：diary/<date>.md
  if (segments.length == 2) {
    if (!isMarkdown) {
      return null;
    }
    final dateKey = name.substring(0, name.length - 3);
    if (!_dateKeyPattern.hasMatch(dateKey)) {
      return null;
    }
    return (dateKey: dateKey, kind: BackupItemKind.diary);
  }

  // 旧布局附件：diary/attachments/<date>/...
  if (segments[1] == 'attachments') {
    if (segments.length < 4) {
      return null;
    }
    final dateKey = segments[2];
    if (!_dateKeyPattern.hasMatch(dateKey)) {
      return null;
    }
    return (dateKey: dateKey, kind: BackupItemKind.attachment);
  }

  // 新布局：diary/<date>/...
  final dateKey = segments[1];
  if (!_dateKeyPattern.hasMatch(dateKey) || segments.length < 3) {
    return null;
  }
  if (segments[2] == 'attachments') {
    return (dateKey: dateKey, kind: BackupItemKind.attachment);
  }
  return (
    dateKey: dateKey,
    kind: isMarkdown ? BackupItemKind.diary : BackupItemKind.attachment,
  );
}

String _posixRelative(String path, String root) {
  return p.split(p.relative(path, from: root)).join('/');
}

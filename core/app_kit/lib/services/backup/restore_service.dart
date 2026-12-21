import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../data/app_database.dart';
import '../../data/app_paths.dart';
import '../../data/backup_store.dart';
import '../../models/vault_basis.dart';
import 'backup_cipher.dart';
import '../../models/backup_models.dart';
import 'backup_paths.dart';
import 'backup_provider.dart';
import 'backup_provider_config.dart';
import 'backup_service.dart';
import 'baidu_drive_client.dart';
import 'baidu_oauth.dart';
import 'local_directory_provider.dart';
import '../vault/vault_folder_cipher.dart';

class RestoreSession {
  RestoreSession({
    required this.config,
    required this.destinationId,
    required this.databaseFile,
    required this.diaryFiles,
    required this.provider,
    required this.cipher,
    this.musicFiles = const [],
    this.albumFiles = const [],
    this.libraryFiles = const [],
    this.vaultFiles = const [],
    this.installerFiles = const [],
    this.webBookmarksFile,
  });

  final BackupConfig config;
  final String destinationId;
  final RemoteBackupFile databaseFile;
  final List<RemoteBackupFile> diaryFiles;
  final List<RemoteBackupFile> musicFiles;

  /// 相册媒体与元数据库，云端同样以 .dbb 保存（旧备份兼容）。
  final List<RemoteBackupFile> albumFiles;

  /// 资料库对象与 library.db，云端同样以 .dbb 保存。
  final List<RemoteBackupFile> libraryFiles;

  /// 托管文件夹的密文文件（registry / manifest / objects），原样写回。
  final List<RemoteBackupFile> vaultFiles;

  /// 应用安装包归档与 `apps/config.json`，云端以 .dbb 加密保存。
  final List<RemoteBackupFile> installerFiles;

  /// 老备份没有网址收藏文件，缺失时按没有书签处理即可。
  final RemoteBackupFile? webBookmarksFile;
  final BackupProvider provider;
  final BackupCipher cipher;

  /// 主日记文件：旧 `diary/<date>.md` 与新 `diary/<date>/<date>.md`。
  static final RegExp _dateFilePattern = RegExp(
    r'^diary/(?:\d{4}-\d{2}-\d{2}/\d{4}-\d{2}-\d{2}|\d{4}-\d{2}-\d{2})\.md\.dbb$',
  );

  /// 附件：旧 `diary/attachments/<date>/…`、新 `diary/<date>/attachments/…`，
  /// 以及碎片私有附件 `diary/<date>/<碎片目录>/attachments/…`。
  static final RegExp _attachmentPattern = RegExp(
    r'^diary/(?:attachments/\d{4}-\d{2}-\d{2}/'
    r'|\d{4}-\d{2}-\d{2}/attachments/'
    r'|\d{4}-\d{2}-\d{2}/[^/]+/attachments/)',
  );

  /// 日记篇数：按天算，资料条目的主文档/额外文档是当天内容的一部分，
  /// 不重复计成多篇。
  int get diaryCount => diaryFiles
      .where((file) => _dateFilePattern.hasMatch(_relative(file.path) ?? ''))
      .length;

  int get attachmentCount => diaryFiles.where((file) {
    final relative = _relative(file.path);
    return relative != null &&
        _attachmentPattern.hasMatch(relative) &&
        relative.endsWith('.dbb');
  }).length;

  /// 音乐文件数：曲库数据库 music.db 不算一首歌。
  int get musicCount => musicFiles.where((file) {
    final relative = _relative(file.path);
    return relative != null &&
        relative.startsWith('music_data/') &&
        relative.endsWith('.dbb') &&
        !relative.endsWith('music.db.dbb');
  }).length;

  int get vaultFolderCount => vaultFiles.length;

  /// 软件安装包数：`apps/config.json` 是配置，不算一个安装包。
  int get installerCount => installerFiles.where((file) {
    final relative = _relative(file.path);
    return relative != null &&
        relative.startsWith('apps/installers/') &&
        relative.endsWith('.dbb');
  }).length;

  /// 相册媒体数：album.db 不算一张照片。
  int get albumCount => albumFiles.where((file) {
    final relative = _relative(file.path);
    return relative != null &&
        relative.startsWith('album/originals/') &&
        relative.endsWith('.dbb');
  }).length;

  /// 资料库文件数：library.db 不算一个文件。
  int get libraryCount => libraryFiles.where((file) {
    final relative = _relative(file.path);
    return relative != null &&
        relative.startsWith('library/objects/') &&
        relative.endsWith('.dbb');
  }).length;

  int get totalBytes =>
      databaseFile.size +
      diaryFiles.fold<int>(0, (sum, file) => sum + file.size) +
      musicFiles.fold<int>(0, (sum, file) => sum + file.size) +
      albumFiles.fold<int>(0, (sum, file) => sum + file.size) +
      libraryFiles.fold<int>(0, (sum, file) => sum + file.size) +
      vaultFiles.fold<int>(0, (sum, file) => sum + file.size) +
      installerFiles.fold<int>(0, (sum, file) => sum + file.size) +
      (webBookmarksFile?.size ?? 0);

  /// 把云端绝对路径转换为相对 DoBuilder 目录的路径。
  ///
  /// 不能直接查找 `/DoBuilder/`，因为应用名本身也可能叫 DoBuilder，
  /// 那样会从应用名的第一段开始截断。
  String? _relative(String remotePath) {
    final prefix = '${provider.remoteRoot}/';
    if (!remotePath.startsWith(prefix)) {
      return null;
    }
    return remotePath.substring(prefix.length);
  }

  /// 把云端数据还原到 [dataDirectory]。
  ///
  /// 数据先写入数据目录同级的暂存目录，确认主密码可以打开密码库后再整体
  /// 替换过去。这样主密码错误或下载失败时不会破坏原目录；替换成功也不会
  /// 留下旧数据库的 `-wal`、`-shm` 等 sidecar 文件。
  Future<void> applyTo(
    Directory dataDirectory, {
    required String masterPassword,
  }) async {
    final parent = dataDirectory.parent;
    await parent.create(recursive: true);
    final name = p.basename(p.normalize(dataDirectory.path));
    if (name.isEmpty || name == p.separator) {
      throw const BackupException('恢复目录路径无效');
    }
    final staging = Directory(
      p.join(
        parent.path,
        '$name.restore-${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    if (await staging.exists()) {
      await staging.delete(recursive: true);
    }
    try {
      await _buildRestoreData(staging, masterPassword: masterPassword);
      await _replaceWithStaging(staging, dataDirectory);
    } finally {
      // 恢复会话结束后立即丢弃派生密钥，不让它常驻进程内存。
      cipher.clearCache();
      if (await staging.exists()) {
        try {
          await staging.delete(recursive: true);
        } catch (_) {
          // 清理暂存目录失败不影响已经完成的恢复。
        }
      }
    }
  }

  Future<void> _buildRestoreData(
    Directory temp, {
    required String masterPassword,
  }) async {
    await temp.create(recursive: true);
    final tempPaths = AppPaths(dataDirectory: temp, migrateLegacy: false);

    final databaseBytes = await provider.downloadBackup(databaseFile);
    await File(tempPaths.databaseFile.path)
        .writeAsBytes(databaseBytes, flush: true);

    final database = await AppDatabase.open(
      tempPaths,
      password: masterPassword,
    );
    try {
      // PRAGMA key 本身不会校验口令，必须真正读一次数据库页。
      // 否则错误密码也会通过这里，随后把不可用的库写回数据目录。
      await database.rawQuery('SELECT count(*) FROM sqlite_master');
    } finally {
      await database.close();
    }

    final state = BackupState();
    final now = DateTime.now();
    final destinationState = state.destination(destinationId);
    for (final remote in diaryFiles) {
      final relative = _relative(remote.path);
      if (relative == null || !relative.endsWith('.dbb')) {
        continue;
      }
      final encrypted = await provider.downloadBackup(remote);
      final clear = BackupCipher.isEncryptedFile(encrypted)
          ? await cipher.decryptFile(encrypted)
          : encrypted;
      final localKey = relative.substring(0, relative.length - 4);
      final target = safeLocalBackupFile(temp, localKey);
      if (target == null) {
        throw const BackupException('备份中包含非法文件路径');
      }
      await target.parent.create(recursive: true);
      await target.writeAsBytes(clear, flush: true);

      destinationState.files[localKey] = BackupFileEntry(
        key: localKey,
        hash: crypto.sha256.convert(clear).toString(),
        remotePath: remote.path,
        size: clear.length,
        modifiedMs: (await target.stat()).modified.millisecondsSinceEpoch,
        uploadedAt: now,
      );
    }

    // 音乐曲库：音频与 music.db 在云端同样以 .dbb 加密保存，
    // 去掉后缀后写回 music_data/，下次备份即可沿用这些记录做文件级增量。
    for (final remote in musicFiles) {
      final relative = _relative(remote.path);
      if (relative == null ||
          !relative.startsWith('music_data/') ||
          !relative.endsWith('.dbb')) {
        continue;
      }
      final encrypted = await provider.downloadBackup(remote);
      final clear = BackupCipher.isEncryptedFile(encrypted)
          ? await cipher.decryptFile(encrypted)
          : encrypted;
      final localKey = relative.substring(0, relative.length - 4);
      final target = safeLocalBackupFile(temp, localKey);
      if (target == null) {
        throw const BackupException('备份中包含非法音乐文件路径');
      }
      await target.parent.create(recursive: true);
      await target.writeAsBytes(clear, flush: true);

      destinationState.files[localKey] = BackupFileEntry(
        key: localKey,
        hash: crypto.sha256.convert(clear).toString(),
        remotePath: remote.path,
        size: clear.length,
        modifiedMs: (await target.stat()).modified.millisecondsSinceEpoch,
        uploadedAt: now,
      );
    }

    // 相册：媒体与 album.db 都按固定键加密，去掉 .dbb 后缀写回 album/。
    // album.db 与媒体流一致处理，恢复后相册可直接浏览。
    for (final remote in albumFiles) {
      final relative = _relative(remote.path);
      if (relative == null ||
          !relative.startsWith('album/') ||
          !relative.endsWith('.dbb')) {
        continue;
      }
      final encrypted = await provider.downloadBackup(remote);
      final clear = BackupCipher.isEncryptedFile(encrypted)
          ? await cipher.decryptFile(encrypted)
          : encrypted;
      final localKey = relative.substring(0, relative.length - 4);
      final target = safeLocalBackupFile(temp, localKey);
      if (target == null) {
        throw const BackupException('备份中包含非法相册文件路径');
      }
      await target.parent.create(recursive: true);
      await target.writeAsBytes(clear, flush: true);

      destinationState.files[localKey] = BackupFileEntry(
        key: localKey,
        hash: crypto.sha256.convert(clear).toString(),
        remotePath: remote.path,
        size: clear.length,
        modifiedMs: (await target.stat()).modified.millisecondsSinceEpoch,
        uploadedAt: now,
      );
    }

    // 资料库：objects 与 library.db 都按固定键加密，写回 library/。
    for (final remote in libraryFiles) {
      final relative = _relative(remote.path);
      if (relative == null ||
          !relative.startsWith('library/') ||
          !relative.endsWith('.dbb')) {
        continue;
      }
      final encrypted = await provider.downloadBackup(remote);
      final clear = BackupCipher.isEncryptedFile(encrypted)
          ? await cipher.decryptFile(encrypted)
          : encrypted;
      final localKey = relative.substring(0, relative.length - 4);
      final target = safeLocalBackupFile(temp, localKey);
      if (target == null) {
        throw const BackupException('备份中包含非法资料库文件路径');
      }
      await target.parent.create(recursive: true);
      await target.writeAsBytes(clear, flush: true);

      destinationState.files[localKey] = BackupFileEntry(
        key: localKey,
        hash: crypto.sha256.convert(clear).toString(),
        remotePath: remote.path,
        size: clear.length,
        modifiedMs: (await target.stat()).modified.millisecondsSinceEpoch,
        uploadedAt: now,
      );
    }

    // 文件夹凭据：密文文件已经是 DBVF1 格式，原样写回 vault_folders/，
    // 下次解锁时再由 VaultFolderService 解密重建工作目录。
    final basisTitle = vaultBasisDescriptor(VaultBasisKind.folder).title;
    for (final remote in vaultFiles) {
      final relative = _relative(remote.path);
      if (relative == null || !relative.startsWith('vault_folders/')) {
        continue;
      }
      final encrypted = await provider.downloadBackup(remote);
      final name = p.posix.basename(relative);
      if ((name.endsWith('.dbfm') || name.endsWith('.dbl')) &&
          !VaultFolderCipher.isEncryptedFile(encrypted)) {
        throw BackupException('备份中的$basisTitle密文格式无效');
      }
      if (name == 'registry.json') {
        try {
          jsonDecode(utf8.decode(encrypted));
        } catch (_) {
          throw BackupException('备份中的$basisTitle registry 格式无效');
        }
      }
      final target = safeLocalBackupFile(temp, relative);
      if (target == null) {
        throw BackupException('备份中包含非法$basisTitle路径');
      }
      await target.parent.create(recursive: true);
      await target.writeAsBytes(encrypted, flush: true);

      destinationState.files[relative] = BackupFileEntry(
        key: relative,
        hash: crypto.sha256.convert(encrypted).toString(),
        remotePath: remote.path,
        size: encrypted.length,
        modifiedMs: (await target.stat()).modified.millisecondsSinceEpoch,
        uploadedAt: now,
      );
    }

    // 应用模块：安装包归档与 apps/config.json 都按固定键加密，去掉 .dbb
    // 后写回 apps/。配置里的安装包路径是相对数据目录的，恢复后直接生效。
    for (final remote in installerFiles) {
      final relative = _relative(remote.path);
      if (relative == null ||
          !relative.startsWith('apps/') ||
          !relative.endsWith('.dbb')) {
        continue;
      }
      final encrypted = await provider.downloadBackup(remote);
      final clear = BackupCipher.isEncryptedFile(encrypted)
          ? await cipher.decryptFile(encrypted)
          : encrypted;
      final localKey = relative.substring(0, relative.length - 4);
      final target = safeLocalBackupFile(temp, localKey);
      if (target == null) {
        throw const BackupException('备份中包含非法应用文件路径');
      }
      await target.parent.create(recursive: true);
      await target.writeAsBytes(clear, flush: true);

      destinationState.files[localKey] = BackupFileEntry(
        key: localKey,
        hash: crypto.sha256.convert(clear).toString(),
        remotePath: remote.path,
        size: clear.length,
        modifiedMs: (await target.stat()).modified.millisecondsSinceEpoch,
        uploadedAt: now,
      );
    }

    // 网址收藏：备份根目录里的 web_bookmarks.json.dbb，解密后写回数据目录，
    // 下次启动时 BookmarkService 会直接从新位置读取。
    final remoteBookmarks = webBookmarksFile;
    if (remoteBookmarks != null) {
      final encrypted = await provider.downloadBackup(remoteBookmarks);
      final clear = BackupCipher.isEncryptedFile(encrypted)
          ? await cipher.decryptFile(encrypted)
          : encrypted;
      final target = safeLocalBackupFile(temp, AppPaths.webBookmarksFileName);
      if (target == null) {
        throw const BackupException('备份中包含非法网址收藏文件路径');
      }
      await target.writeAsBytes(clear, flush: true);
      destinationState.files[AppPaths.webBookmarksFileName] = BackupFileEntry(
        key: AppPaths.webBookmarksFileName,
        hash: crypto.sha256.convert(clear).toString(),
        remotePath: remoteBookmarks.path,
        size: clear.length,
        modifiedMs: (await target.stat()).modified.millisecondsSinceEpoch,
        uploadedAt: now,
      );
    }

    destinationState.files[BackupService.databaseKey] = BackupFileEntry(
      key: BackupService.databaseKey,
      hash: crypto.sha256.convert(databaseBytes).toString(),
      remotePath: databaseFile.path,
      size: databaseBytes.length,
      modifiedMs:
          (await tempPaths.databaseFile.stat()).modified.millisecondsSinceEpoch,
      uploadedAt: now,
    );
    destinationState.lastSyncAt = now;

    final store = BackupStore(temp);
    final updatedConfig = destinationId == BackupService.baiduDestinationId
        ? config.copyWith(baiduEnabled: true, lastSyncAt: now, lastError: null)
        : config.copyWith(
            localTargets: [
              for (final target in config.localTargets)
                if (target.id == destinationId)
                  target.copyWith(lastSyncAt: now, lastError: null)
                else
                  target,
            ],
          );
    await store.saveConfig(updatedConfig);
    await store.saveState(state);
  }

  static Future<void> _replaceWithStaging(
    Directory staging,
    Directory target,
  ) async {
    if (!await target.exists()) {
      await staging.rename(target.path);
      return;
    }

    final previous = Directory(
      '${target.path}.before-restore-${DateTime.now().microsecondsSinceEpoch}',
    );
    await target.rename(previous.path);
    try {
      await staging.rename(target.path);
    } catch (_) {
      try {
        await previous.rename(target.path);
      } catch (_) {
        // 回滚失败时保留旧目录，避免数据丢失。
      }
      rethrow;
    }
    try {
      await previous.delete(recursive: true);
    } catch (_) {
      // 旧目录删除失败时保留副本，恢复本身已经成功。
    }
  }

  void dispose() {
    // 会话不持有需要显式关闭的资源。
  }
}

class BackupRestoreService {
  factory BackupRestoreService({
    required BackupProviderConfig providerConfig,
    http.Client? httpClient,
    BaiduOAuth? oauth,
  }) {
    final client = httpClient ?? http.Client();
    return BackupRestoreService._(
      providerConfig,
      client,
      oauth ?? BaiduOAuth(client: client),
      httpClient == null,
    );
  }

  factory BackupRestoreService.localDirectory(String directoryPath) {
    return BackupRestoreService._local(directoryPath);
  }

  BackupRestoreService._(
    this._providerConfig,
    this._client,
    this._oauth,
    this._ownsClient,
  ) : _localPath = null;

  BackupRestoreService._local(String directoryPath)
    : _providerConfig = null,
      _client = null,
      _oauth = null,
      _ownsClient = false,
      _localPath = directoryPath;

  final BackupProviderConfig? _providerConfig;
  final http.Client? _client;
  final BaiduOAuth? _oauth;
  final bool _ownsClient;
  final String? _localPath;

  Future<RestoreSession> restoreLatest({
    required String masterPassword,
    required AuthorizationCodePrompt requestCode,
  }) async {
    final providerConfig = _providerConfig;
    final oauth = _oauth;
    final client = _client;
    if (providerConfig == null || oauth == null || client == null) {
      throw const BackupException('百度网盘授权信息缺失');
    }

    var config = BackupConfig(
      baiduEnabled: true,
      appKey: providerConfig.appKey,
      appSecret: providerConfig.appSecret,
      appName: providerConfig.appName,
    );

    final tokens = await oauth.authorize(config, requestCode: requestCode);
    if (tokens == null) {
      throw const BackupException('已取消授权');
    }
    config = config.copyWith(
      accessToken: tokens.accessToken,
      refreshToken: tokens.refreshToken,
      expiresAt: tokens.expiresAt,
    );

    final provider = BaiduDriveClient(
      config: config,
      oauth: oauth,
      onConfigChanged: (updated) async {
        config = updated;
      },
      client: client,
    );

    try {
      final userName = await provider.fetchUserName();
      if (userName != null && userName.isNotEmpty) {
        config = config.copyWith(userName: userName);
      }
    } catch (_) {
      // 用户名仅用于展示，不影响恢复。
    }

    return _buildSession(
      provider: provider,
      config: config,
      destinationId: BackupService.baiduDestinationId,
      databaseMissingMessage: '云端还没有密码库备份',
      masterPassword: masterPassword,
    );
  }

  /// 从用户选择的本地备份目录恢复。
  Future<RestoreSession> restoreLatestFromLocal({
    required String masterPassword,
  }) async {
    final path = _localPath;
    if (path == null || path.trim().isEmpty) {
      throw const BackupException('请选择本地备份目录');
    }
    final provider = LocalDirectoryBackupProvider(path);
    final destinationId =
        'local-restore-${DateTime.now().microsecondsSinceEpoch}';
    final config = BackupConfig(
      localTargets: [
        LocalBackupTarget(id: destinationId, path: provider.remoteRoot),
      ],
    );

    return _buildSession(
      provider: provider,
      config: config,
      destinationId: destinationId,
      databaseMissingMessage: '该目录中还没有密码库备份',
      masterPassword: masterPassword,
    );
  }

  Future<RestoreSession> _buildSession({
    required BackupProvider provider,
    required BackupConfig config,
    required String destinationId,
    required String databaseMissingMessage,
    required String masterPassword,
  }) async {
    final databaseFile = await _findDatabase(provider);
    if (databaseFile == null) {
      throw BackupException(databaseMissingMessage);
    }

    final diaryFiles = await provider.listTree(provider.diaryRoot);
    // 老备份可能没有 music_data/、album/、library/、vault_folders/、apps/。
    // provider 对“目录不存在”返回空列表（本地目录直接判 exists，百度接口把
    // errno -9 当作空结果），所以这里**不能**再吞异常：真正的列举失败必须在
    // 恢复前中止，否则会把空集合当成“这类数据不存在”，随后整体替换数据目录。
    final musicFiles = await provider.listTree(
      '${provider.remoteRoot}/music_data',
    );
    final albumFiles = await provider.listTree('${provider.remoteRoot}/album');
    final libraryFiles = await provider.listTree(
      '${provider.remoteRoot}/library',
    );
    final vaultFiles = await provider.listTree(
      '${provider.remoteRoot}/vault_folders',
    );
    final installerFiles = await provider.listTree(
      '${provider.remoteRoot}/apps',
    );
    final rootFiles = await provider.listFiles(provider.remoteRoot);
    RemoteBackupFile? bookmarksFile;
    for (final file in rootFiles) {
      if (!file.isDirectory &&
          file.name == '${AppPaths.webBookmarksFileName}.dbb') {
        bookmarksFile = file;
        break;
      }
    }
    final updated = destinationId == BackupService.baiduDestinationId
        ? config.copyWith(lastSyncAt: databaseFile.modifiedAt)
        : config.copyWith(
            localTargets: [
              for (final target in config.localTargets)
                if (target.id == destinationId)
                  target.copyWith(lastSyncAt: databaseFile.modifiedAt)
                else
                  target,
            ],
          );

    return RestoreSession(
      config: updated,
      destinationId: destinationId,
      databaseFile: databaseFile,
      diaryFiles: diaryFiles,
      musicFiles: musicFiles,
      albumFiles: albumFiles,
      libraryFiles: libraryFiles,
      vaultFiles: vaultFiles,
      installerFiles: installerFiles,
      webBookmarksFile: bookmarksFile,
      provider: provider,
      cipher: BackupCipher(masterPassword),
    );
  }

  Future<RemoteBackupFile?> _findDatabase(BackupProvider provider) async {
    for (final file in await provider.listFiles('${provider.remoteRoot}/db')) {
      if (!file.isDirectory && file.name == BackupService.databaseKey) {
        return file;
      }
    }
    return null;
  }

  void dispose() {
    if (_ownsClient) {
      _client?.close();
    }
  }
}

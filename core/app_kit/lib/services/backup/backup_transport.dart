import 'package:http/http.dart' as http;

import '../../models/backup_models.dart';
import 'backup_provider.dart';
import 'backup_support.dart';
import 'baidu_drive_client.dart';
import 'baidu_oauth.dart';
import 'local_directory_provider.dart';

/// 备份位置的传输层：按配置创建云盘/本地目录 provider，并缓存已建好的目录。
class BackupTransport {
  BackupTransport({
    required this.httpClient,
    required this.oauth,
    required this.providerFactory,
    required this.ownsClient,
  });

  final http.Client httpClient;
  final BaiduOAuth oauth;
  final BackupProvider Function(BackupConfig config)? providerFactory;
  final bool ownsClient;
  final Set<String> _foldersReady = <String>{};

  BackupProvider providerFor(
    BackupDestinationRef ref,
    BackupConfig config, {
    required Future<void> Function(BackupConfig config) onConfigChanged,
  }) {
    if (ref.isLocal) {
      final target = ref.target;
      if (target == null || target.path.trim().isEmpty) {
        throw const BackupException('本地备份目录尚未配置');
      }
      return LocalDirectoryBackupProvider(target.path);
    }
    final factory = providerFactory;
    if (factory != null) {
      return factory(config);
    }
    return createBaiduClient(config, onConfigChanged: onConfigChanged);
  }

  BaiduDriveClient createBaiduClient(
    BackupConfig config, {
    required Future<void> Function(BackupConfig config) onConfigChanged,
  }) {
    return BaiduDriveClient(
      config: config,
      oauth: oauth,
      onConfigChanged: onConfigChanged,
      client: httpClient,
    );
  }

  Future<void> ensureFolders(
    BackupDestinationRef ref,
    BackupProvider client,
  ) async {
    if (_foldersReady.contains(ref.id)) {
      return;
    }
    await client.ensureFolders();
    _foldersReady.add(ref.id);
  }

  void forgetFolders(String id) {
    _foldersReady.remove(id);
  }

  void dispose() {
    if (ownsClient) {
      httpClient.close();
    }
  }
}

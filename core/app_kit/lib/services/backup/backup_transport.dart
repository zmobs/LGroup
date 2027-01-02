import 'package:http/http.dart' as http;

import '../../models/backup_models.dart';
import 'backup_provider.dart';
import 'backup_support.dart';
import 'baidu_oauth.dart';
import 'baidu_drive_client.dart';
import 'baidu_provider_driver.dart';
import 'cstcloud_provider_driver.dart';
import 'local_provider_driver.dart';

/// 备份位置的传输层：通过供应商注册表按 `kind` 创建 provider，并缓存已建好的目录。
class BackupTransport {
  BackupTransport({
    required this.httpClient,
    required this.oauth,
    required this.providerFactory,
    required this.ownsClient,
    BackupProviderRegistry? registry,
  }) : registry =
           registry ??
           BackupProviderRegistry([
             BaiduProviderDriver(
               httpClient: httpClient,
               oauth: oauth,
               legacyProviderFactory: providerFactory,
             ),
             CstCloudProviderDriver(httpClient: httpClient),
             LocalDirectoryProviderDriver(),
           ]);

  final http.Client httpClient;
  final BaiduOAuth oauth;
  final BackupProvider Function(BackupConfig config)? providerFactory;
  final bool ownsClient;
  final BackupProviderRegistry registry;
  final Set<String> _foldersReady = <String>{};

  BackupProviderDescriptor? descriptorFor(String kind) =>
      registry.driverFor(kind)?.descriptor;

  BackupProvider providerFor(
    BackupDestinationRef ref,
    BackupConfig config, {
    required Future<void> Function(BackupConfig config) onConfigChanged,
  }) {
    final destination =
        ref.destination ??
        BackupDestinationConfig(
          id: ref.id,
          kind: ref.kind,
          enabled: ref.enabled,
          config: ref.target == null ? const {} : {'path': ref.target!.path},
        );
    if (!destination.kind.isLocal && providerFactory != null) {
      // 兼容旧行为：显式注入的 providerFactory 覆盖所有远端位置。
      return providerFactory!(config);
    }
    final driver = registry.driverForDestination(destination);
    if (driver == null) {
      throw BackupException('不支持的备份位置类型：${destination.kind.id}');
    }
    if (!driver.isConfigured(destination)) {
      if (destination.kind.isLocal) {
        throw const BackupException('本地备份目录尚未配置');
      }
      throw BackupException('${driver.descriptor.displayName}尚未配置');
    }
    return driver.create(
      BackupProviderContext(
        destination: destination,
        config: config,
        onConfigChanged: onConfigChanged,
      ),
    );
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

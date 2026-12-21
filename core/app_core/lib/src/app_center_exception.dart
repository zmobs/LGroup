import 'app_manifest_sync.dart';
import 'user_manifest.dart';

/// 应用中心的统一失败原因，供安装器与环境注入器共用。
///
/// 故意不把底层异常直接抛给 UI：调用方只需要展示一句可读原因。
class PortableAppInstallException implements Exception {
  const PortableAppInstallException(this.reason);

  final String reason;

  @override
  String toString() => '应用中心操作失败：$reason';
}

/// 公共应用目录拉取 / 验签失败的可读原因。
class AppCatalogException implements Exception {
  const AppCatalogException(this.reason);

  final String reason;

  @override
  String toString() => '公共应用目录不可用：$reason';
}

/// 账号清单读写失败的统一原因（网络、授权、缓存损坏等）。
class AppManifestException implements Exception {
  const AppManifestException(this.reason);

  final String reason;

  @override
  String toString() => '账号应用清单同步失败：$reason';
}

/// 服务端 revision 已前进：绝不静默覆盖，交给 UI 按 [diff] 让用户选。
class AppManifestConflictException implements AppManifestException {
  const AppManifestConflictException({
    required this.local,
    required this.remote,
    required this.remoteRevision,
    required this.diff,
  }) : reason = '清单已被其他设备更新';

  @override
  final String reason;

  /// 本次准备写入但被拒绝的本地清单。
  final UserManifest local;

  /// 服务端当前清单。
  final UserManifest remote;
  final int remoteRevision;
  final ManifestDiff diff;

  @override
  String toString() => '账号应用清单冲突：服务端 revision=$remoteRevision，${diff.summary}';
}

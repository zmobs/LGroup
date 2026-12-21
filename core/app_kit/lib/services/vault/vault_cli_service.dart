import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_vault_access_core/vault_access_core.dart';

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import 'vault_cli_keypass_store.dart';
import 'vault_cli_server.dart';
import 'vault_credential_scope.dart';

/// 本机 CLI 访问服务的进程级生命周期：解锁后启动，锁箱后停止。
///
/// 与 `SiteIdentityService` 同一套接法：设置页改开关后调用 [applySettings]
/// 立即生效；keypass 的增删改只影响下一次校验，不需要重启监听。
class VaultCliService {
  VaultCliService._();

  static final VaultCliService instance = VaultCliService._();

  VaultCliKeypassStore get store => VaultCliKeypassStore.instance;

  Directory? _dataDirectory;
  VaultCliServer? _server;
  String? _lastError;

  bool get isRunning => _server?.isRunning ?? false;

  int? get boundPort => _server?.boundPort;

  String? get lastError => _lastError;

  File? get endpointFile {
    final directory = _dataDirectory;
    return directory == null
        ? null
        : vaultCliEndpointFileForDataDirectory(directory);
  }

  /// 收集当前已开放给本机 CLI 的字段，并为每个字段生成一个临时 shareId。
  ///
  /// 普通 keypass 只收集非密钥项；secret keypass 额外收集密钥项。
  Future<List<VaultShare>> collectShares({required bool allowSecret}) async {
    final repository = VaultCredentialScope.instance.repository;
    if (repository == null) {
      throw const VaultCliKeypassException('保险箱尚未解锁');
    }
    final entries = await repository.list();
    final shares = <VaultShare>[];
    for (final entry in entries) {
      final entryId = entry.id;
      if (entryId == null) {
        continue;
      }
      for (final option in entry.options) {
        if (!option.cliReadable || option.key.trim().isEmpty) {
          continue;
        }
        if (option.secret && !allowSecret) {
          continue;
        }
        shares.add(
          VaultShare(
            id: generateVaultShareId(),
            entryId: entryId,
            key: option.key,
            label: '${entry.title} · ${option.key}',
            secret: option.secret,
          ),
        );
      }
    }
    return shares;
  }

  /// 解锁成功后调用：读取 keypass 配置并按需启动监听。
  Future<String?> attach({required Directory dataDirectory}) async {
    _dataDirectory = dataDirectory;
    await store.init(dataDirectory);
    return applySettings();
  }

  /// 按当前配置重启监听；返回错误提示，成功时返回 null。
  Future<String?> applySettings() async {
    await _stop();
    _lastError = null;
    if (!store.enabled) {
      return null;
    }
    final dataDirectory = _dataDirectory;
    if (dataDirectory == null) {
      return null;
    }
    final server = VaultCliServer(
      keypasses: store,
      repositoryProvider: () => VaultCredentialScope.instance.repository,
    );
    try {
      await server.start();
      _server = server;
      await _writeEndpoint(dataDirectory, server.boundPort ?? 0);
      return null;
    } on Object catch (error, stackTrace) {
      _lastError = '本机 CLI 服务启动失败：$error';
      _server = null;
      await server.stop();
      AppLogger.instance.error(
        'VaultCli',
        _lastError!,
        error: error,
        stackTrace: stackTrace,
      );
      return _lastError;
    }
  }

  /// 锁箱 / 退出时调用：先停监听并删除端点文件。
  Future<void> detach() async {
    await _stop();
    _dataDirectory = null;
  }

  Future<void> _stop() async {
    final server = _server;
    _server = null;
    await server?.stop();
    await _deleteEndpoint();
  }

  Future<void> _writeEndpoint(Directory dataDirectory, int port) async {
    final file = vaultCliEndpointFileForDataDirectory(dataDirectory);
    await file.parent.create(recursive: true);
    await writeStringAtomically(
      file,
      jsonEncode(<String, Object?>{
        'protocol': vaultAccessProtocolVersion,
        'port': port,
        'pid': pid,
        'startedAt': DateTime.now().toIso8601String(),
      }),
    );
    _restrictPermissions(file);
  }

  Future<void> _deleteEndpoint() async {
    final directory = _dataDirectory;
    if (directory == null) {
      return;
    }
    final file = vaultCliEndpointFileForDataDirectory(directory);
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'VaultCli',
        '删除端点文件失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// Unix 上尽量收紧到 0600；Windows 依赖用户目录 ACL。
  static void _restrictPermissions(File file) {
    if (Platform.isWindows) {
      return;
    }
    Process.run('chmod', <String>['600', file.path]).catchError((Object error) {
      AppLogger.instance.warn('VaultCli', '设置端点文件权限失败：$error');
      return ProcessResult(0, 0, '', '');
    });
  }
}

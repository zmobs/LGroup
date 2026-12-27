import 'dart:io';

import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';

import '../../core/app_logger.dart';
import 'ctl_command_registry.dart';
import 'primary_ctl_server.dart';

/// 主终端本机 CLI 控制服务（单例）：生命周期、端点目录与前置条件提供者。
class PrimaryCtlService {
  PrimaryCtlService._();

  static final PrimaryCtlService instance = PrimaryCtlService._();

  final CtlCommandRegistry registry = CtlCommandRegistry();

  PrimaryCtlServer? _server;
  Directory? _dataDirectory;
  String _appVersion = '';
  DateTime? _startedAt;
  bool Function() _vaultUnlocked = () => false;
  bool Function() _accountLoggedIn = () => false;

  bool get isRunning => _server != null;
  int? get port => _server?.port;
  Directory? get dataDirectory => _dataDirectory;
  File? get endpointFile => _dataDirectory == null
      ? null
      : ctlEndpointFileForDataDirectory(_dataDirectory!);

  void setPreconditions({
    bool Function()? vaultUnlocked,
    bool Function()? accountLoggedIn,
  }) {
    if (vaultUnlocked != null) {
      _vaultUnlocked = vaultUnlocked;
    }
    if (accountLoggedIn != null) {
      _accountLoggedIn = accountLoggedIn;
    }
  }

  Future<void> start({
    required Directory dataDirectory,
    required String appVersion,
    bool rotateToken = true,
  }) async {
    await stop();
    _dataDirectory = dataDirectory;
    _appVersion = appVersion;
    _startedAt = DateTime.now();
    final server = PrimaryCtlServer(
      registry: registry,
      dataDirectory: dataDirectory,
      appVersion: appVersion,
      isVaultUnlocked: () => _vaultUnlocked(),
      isAccountLoggedIn: () => _accountLoggedIn(),
      startedAt: _startedAt!,
    );
    try {
      await server.start();
      _server = server;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Ctl',
        '本机控制端点启动失败',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  Future<void> rebind(Directory dataDirectory) async {
    if (_dataDirectory?.path == dataDirectory.path && _server != null) {
      return;
    }
    await start(dataDirectory: dataDirectory, appVersion: _appVersion);
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    await server?.stop();
  }
}

import 'dart:io';

import '../../core/app_logger.dart';
import '../chat/chat_credentials_store.dart';
import 'cloud_server_ops_service.dart';

/// 启动时自动核对服务器主终端。
///
/// 管理员口令只需要在设置页输入一次：之后每次启动读取本机终端凭据与加密
/// 保存的口令，确认服务器 owner 是否为本机；只有服务器明确未认领时才补一次
/// claim，已认领给别的终端时绝不抢占。
///
/// 这是**一次性**服务：内部自建的 [CloudServerOpsService] 在结束后会关闭，
/// 需要再次核对时重新创建实例，避免复用已关闭的 HTTP client。
class OwnerBootstrapService {
  OwnerBootstrapService({
    required Directory dataDirectory,
    CloudServerOpsService? opsService,
  }) : _store = ChatCredentialsStore(dataDirectory),
       _ops = opsService ?? CloudServerOpsService(),
       _ownsOps = opsService == null;

  static const String _tag = 'OwnerBootstrap';

  final ChatCredentialsStore _store;
  final CloudServerOpsService _ops;
  final bool _ownsOps;

  Future<OwnerBootstrapResult?> ensureOwner() async {
    try {
      final credentials = await _store.read();
      if (credentials == null) {
        AppLogger.instance.debug(_tag, '本机还没有终端凭据，跳过主终端核对');
        return null;
      }
      final settings = await _ops.loadSettings();
      final result = await _ops.ensureOwner(
        serverUrl: credentials.serverUrl,
        credentials: credentials,
        adminToken: settings.adminToken,
      );
      _log(result);
      return result;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '启动时核对主终端失败',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    } finally {
      if (_ownsOps) {
        _ops.close();
      }
    }
  }

  void _log(OwnerBootstrapResult result) {
    switch (result.stage) {
      case OwnerBootstrapStage.alreadyOwner:
        AppLogger.instance.debug(_tag, '服务器主终端已是本机');
      case OwnerBootstrapStage.claimed:
        AppLogger.instance.info(_tag, '已自动认领本机为服务器主终端');
      case OwnerBootstrapStage.ownerIsOther:
        AppLogger.instance.info(
          _tag,
          '服务器主终端是其他设备：${result.ownerTerminalId ?? '未知'}',
        );
      case OwnerBootstrapStage.needsAdminToken:
        AppLogger.instance.debug(_tag, '服务器未认领主终端，本机也没有管理员口令');
      case OwnerBootstrapStage.unsupported:
        AppLogger.instance.debug(_tag, '服务器版本不支持主终端信息接口');
      case OwnerBootstrapStage.unreachable:
        AppLogger.instance.debug(_tag, '暂时无法连接服务器，跳过主终端核对');
      case OwnerBootstrapStage.failed:
        AppLogger.instance.warn(_tag, '主终端核对失败：${result.message}');
    }
  }
}

import 'dart:async';
import 'dart:io';

import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';

/// 本机数据工具调用失败的分类。
enum LocalCapabilityFailure {
  /// 桌面 UI 未运行 / 控制端点不可达。
  notRunning,

  /// 桌面 UI 在运行，但保险箱未解锁。
  locked,

  /// 桌面 UI 未登录账号。
  accountRequired,

  /// 该操作需要用户确认。
  confirmationRequired,

  /// 桌面端不认识这个命令。
  unknownCommand,

  /// 其它失败。
  failed,
}

/// [LocalCapabilityBridge] 的明确失败：消息可直接展示给用户，也可作为工具结果回给模型。
class LocalCapabilityException implements Exception {
  const LocalCapabilityException(
    this.failure,
    this.message, {
    this.command = '',
    this.cause,
  });

  final LocalCapabilityFailure failure;
  final String message;
  final String command;
  final Object? cause;

  bool get isNotRunning => failure == LocalCapabilityFailure.notRunning;

  bool get isLocked => failure == LocalCapabilityFailure.locked;

  @override
  String toString() => 'LocalCapabilityException(${failure.name}): $message';
}

/// Hub → 桌面主程序 `PrimaryCtlService` 回环控制端点的桥。
///
/// 依赖用户解锁态 / 桌面数据的工具（日记、资料库、提醒、任务等）走这里；
/// 桌面 UI 未运行或未解锁时抛出带明确文案的 [LocalCapabilityException]，
/// 不阻塞其它对话与任务。目标端点：`<数据目录>/ctl/endpoint.json`。
class LocalCapabilityBridge {
  LocalCapabilityBridge({
    required Directory dataDirectory,
    CtlClient? client,
    Duration timeout = const Duration(seconds: 20),
    Duration healthTimeout = const Duration(seconds: 2),
  }) : _client = client,
       _timeout = timeout,
       _healthTimeout = healthTimeout,
       endpointFile = ctlEndpointFileForDataDirectory(dataDirectory);

  final CtlClient? _client;
  final Duration _timeout;
  final Duration _healthTimeout;

  /// 桌面主程序回环控制端点文件。
  final File endpointFile;

  /// 桌面 UI 是否在运行（只做健康探测，不代表已解锁）。
  Future<bool> isAvailable() async {
    try {
      final health =
          await (_client ??
                  CtlClient(
                    endpointFile: endpointFile,
                    timeout: _healthTimeout,
                  ))
              .health();
      return health['ok'] != false && health.isNotEmpty;
    } on Object {
      return false;
    }
  }

  /// 调用桌面端命令；失败统一映射成 [LocalCapabilityException]。
  Future<Map<String, Object?>> invoke(
    String command, {
    Map<String, Object?> args = const <String, Object?>{},
    bool confirmed = false,
  }) async {
    final cmd = command.trim();
    if (cmd.isEmpty) {
      throw const LocalCapabilityException(
        LocalCapabilityFailure.failed,
        '本机数据工具命令不能为空',
      );
    }
    final client =
        _client ?? CtlClient(endpointFile: endpointFile, timeout: _timeout);
    try {
      return await client.invoke(
        command: cmd,
        args: args,
        confirmed: confirmed,
        timeoutOverride: _timeout,
      );
    } on CtlException catch (error) {
      throw _mapCtlError(cmd, error);
    } on Object catch (error) {
      throw LocalCapabilityException(
        LocalCapabilityFailure.notRunning,
        _notRunningMessage(cmd, error),
        command: cmd,
        cause: error,
      );
    }
  }

  LocalCapabilityException _mapCtlError(String command, CtlException error) {
    switch (error.code) {
      case CtlErrorCodes.appNotRunning:
      case CtlErrorCodes.notReady:
      case CtlErrorCodes.badResponse:
        return LocalCapabilityException(
          LocalCapabilityFailure.notRunning,
          _notRunningMessage(command, error),
          command: command,
          cause: error,
        );
      case CtlErrorCodes.vaultLocked:
        return LocalCapabilityException(
          LocalCapabilityFailure.locked,
          '主终端界面未解锁，无法调用本机数据工具 $command；请在桌面应用解锁保险箱后重试',
          command: command,
          cause: error,
        );
      case CtlErrorCodes.accountRequired:
        return LocalCapabilityException(
          LocalCapabilityFailure.accountRequired,
          '主终端界面未登录账号，无法调用本机数据工具 $command；请在桌面应用登录后重试',
          command: command,
          cause: error,
        );
      case CtlErrorCodes.confirmationRequired:
        return LocalCapabilityException(
          LocalCapabilityFailure.confirmationRequired,
          '本机数据工具 $command 需要确认后才能执行',
          command: command,
          cause: error,
        );
      case CtlErrorCodes.unknownCommand:
        return LocalCapabilityException(
          LocalCapabilityFailure.unknownCommand,
          '本机数据工具不存在：$command',
          command: command,
          cause: error,
        );
      case CtlErrorCodes.authRequired:
      case CtlErrorCodes.authInvalid:
      case CtlErrorCodes.protocolMismatch:
        return LocalCapabilityException(
          LocalCapabilityFailure.failed,
          '无法访问主终端界面控制端点（令牌失效或版本不一致），请重启桌面应用后重试',
          command: command,
          cause: error,
        );
      default:
        return LocalCapabilityException(
          LocalCapabilityFailure.failed,
          '调用本机数据工具 $command 失败：${error.message}',
          command: command,
          cause: error,
        );
    }
  }

  String _notRunningMessage(String command, Object error) {
    return '主终端界面未运行，无法调用本机数据工具 $command；请打开并解锁桌面应用后重试';
  }
}

import 'dart:io';

import 'package:dobuilder_agent_protocol/dobuilder_agent_protocol.dart'
    as agent;

import '../core/app_logger.dart';

/// Windows 通知使用的 AppUserModelID。
///
/// 未打包的 Win32 应用没有快捷方式，Windows 不允许直接弹 toast；只要在
/// `HKCU\Software\Classes\AppUserModelId\<id>` 下登记 DisplayName，就能用
/// 这个 id 创建通知，通知中心里也会显示成应用名而不是 PowerShell。
const String kWindowsNotificationAppId = 'DoBuilder.Reminder';

/// 一条系统通知命令；[executable] 与参数由平台决定，不经过 shell 拼串。
class DesktopNotificationCommand {
  const DesktopNotificationCommand(this.executable, this.arguments);

  final String executable;
  final List<String> arguments;
}

/// 按平台生成系统通知命令。
///
/// macOS 用 `osascript`，Linux 用 `notify-send`，Windows 用 PowerShell 调
/// WinRT toast；其余平台返回 null（调用方降级到托盘提示）。
DesktopNotificationCommand? desktopNotificationCommand({
  required String title,
  required String body,
  String? platform,
}) {
  final key = platform ?? Platform.operatingSystem;
  switch (key) {
    case 'macos':
      return DesktopNotificationCommand('osascript', <String>[
        '-e',
        'display notification ${_appleScriptString(body)} '
            'with title ${_appleScriptString(title)}',
      ]);
    case 'linux':
      return DesktopNotificationCommand('notify-send', <String>[title, body]);
    case 'windows':
      return DesktopNotificationCommand('powershell', <String>[
        '-NoProfile',
        '-NonInteractive',
        '-WindowStyle',
        'Hidden',
        '-Command',
        windowsToastScript(title: title, body: body),
      ]);
    default:
      return null;
  }
}

/// Windows toast 的 PowerShell 脚本。
///
/// 实现放在纯 Dart 的 agent 包里，daemon 与 Flutter 主端共用同一份；
/// 这里只保留同名入口给本文件的调用点与测试。
String windowsToastScript({
  required String title,
  required String body,
  String appId = kWindowsNotificationAppId,
}) => agent.windowsToastScript(title: title, body: body, appId: appId);

/// 后台提醒的系统通知出口。
///
/// 只在应用不在前台时使用：窗口最小化到托盘或被别的应用盖住时，应用内横幅
/// 用户看不到，需要系统通知真正到人。命令失败（没有图形会话、被策略禁用、
/// 超时）只记日志并返回 false，调用方仍保留托盘提示，提醒本身不受影响。
class DesktopNotificationService {
  DesktopNotificationService._();

  static final DesktopNotificationService instance =
      DesktopNotificationService._();

  /// 通知不是关键路径：命令卡住也不能拖住提醒调度。
  static const Duration timeout = Duration(seconds: 8);

  Future<bool> notify(String title, String body) async {
    final command = desktopNotificationCommand(title: title, body: body);
    if (command == null) {
      return false;
    }
    try {
      final result = await Process.run(
        command.executable,
        command.arguments,
        stdoutEncoding: null,
        stderrEncoding: null,
      ).timeout(timeout);
      if (result.exitCode != 0) {
        AppLogger.instance.warn(
          'Notification',
          '系统通知命令失败（exit=${result.exitCode}）：$title',
        );
        return false;
      }
      return true;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Notification',
        '系统通知不可用，已降级为托盘提示：$title',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
  }
}

/// AppleScript 字符串字面量：转义反斜杠与双引号。
String _appleScriptString(String value) {
  final escaped = value.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
  return '"$escaped"';
}

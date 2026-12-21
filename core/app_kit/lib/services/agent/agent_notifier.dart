import 'dart:async';
import 'dart:io';

import '../../core/app_feedback.dart';
import '../../core/app_logger.dart';

/// 分身端的通知出口。
///
/// 分身没有常驻窗口，应用内横幅没人看得见，因此 macOS 上落到系统通知中心
/// （`osascript display notification`）。这条路径不引入新依赖，也不需要
/// 通知权限声明；代价是通知署名显示为「脚本编辑器」，后续可以换成原生
/// UNUserNotificationCenter。其他平台退回应用内提示，方便本机调试。
class AgentNotifier {
  AgentNotifier({this.appName = 'DoBuilder 分身'});

  final String appName;

  /// 任务执行结果、提醒到点都走这里。
  Future<void> notify(String title, String body) async {
    final headline = title.trim().isEmpty ? appName : title.trim();
    final content = body.trim();
    AppLogger.instance.info(
      'Agent',
      '通知：$headline${content.isEmpty ? '' : ' - $content'}',
    );
    if (!Platform.isMacOS) {
      showGlobalAppMessage(content.isEmpty ? headline : '$headline：$content');
      return;
    }
    try {
      final script =
          'display notification ${_quote(content.isEmpty ? headline : content)} '
          'with title ${_quote(appName)} '
          'subtitle ${_quote(headline)}';
      await Process.run('osascript', <String>['-e', script]);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Agent',
        '发送系统通知失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 供 `void Function(String)` 形态的通知器使用（自动化任务、本机通知能力）。
  void message(String text) => unawaited(notify(appName, text));

  /// AppleScript 字符串字面量：反斜杠与双引号需要转义，换行压成空格。
  static String _quote(String value) {
    final escaped = value
        .replaceAll('\\', '\\\\')
        .replaceAll('"', '\\"')
        .replaceAll('\n', ' ')
        .replaceAll('\r', ' ');
    return '"$escaped"';
  }
}

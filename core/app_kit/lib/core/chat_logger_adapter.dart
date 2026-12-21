import 'package:dobuilder_chat_core/dobuilder_chat_core.dart' show ChatLogger;

import 'app_logger.dart';

/// 把 core 的日志出口接到主工程的 `AppLogger.instance`。
///
/// core 不认任何日志库（daemon 用 `AgentLogger`），所以每个宿主各有一份适配；
/// 主工程里共享同一个实例，避免各处重复 new。
class AppLoggerChatLogger implements ChatLogger {
  const AppLoggerChatLogger();

  @override
  void debug(String tag, String message) =>
      AppLogger.instance.debug(tag, message);

  @override
  void info(String tag, String message) =>
      AppLogger.instance.info(tag, message);

  @override
  void warn(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) => AppLogger.instance.warn(
    tag,
    message,
    error: error,
    stackTrace: stackTrace,
  );

  @override
  void error(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) => AppLogger.instance.error(
    tag,
    message,
    error: error,
    stackTrace: stackTrace,
  );
}

/// 主工程共享的日志适配器实例。
const ChatLogger appChatLogger = AppLoggerChatLogger();

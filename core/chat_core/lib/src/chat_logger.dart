/// 聊天内核的日志出口。
///
/// core 不认识任何具体日志库：Flutter 宿主注入 `AppLogger` 的适配，
/// 无头 daemon 注入自己的 `AgentLogger`，测试注入内存实现。
/// 四个方法与主工程 `AppLogger.instance` 一一对应，迁移时不需要改调用点。
abstract interface class ChatLogger {
  void debug(String tag, String message);

  void info(String tag, String message);

  void warn(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  });

  void error(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  });
}

/// 什么都不记的实现：宿主没注入日志时用它，避免 core 出现空判断。
class NoopChatLogger implements ChatLogger {
  const NoopChatLogger();

  @override
  void debug(String tag, String message) {}

  @override
  void info(String tag, String message) {}

  @override
  void warn(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {}

  @override
  void error(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {}
}

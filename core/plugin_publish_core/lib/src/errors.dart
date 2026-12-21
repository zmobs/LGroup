/// 发布内核的错误类型。
///
/// 每类错误都带一个稳定的 [code] 与建议退出码，CLI 只负责把它翻译成
/// JSON 信封/人读文案，不在各处猜状态。
library;

/// 发布编排层错误（参数、顺序、预检、市场冲突等）。
final class PluginPublishException implements Exception {
  const PluginPublishException(
    this.message, {
    this.code = 'error',
    this.exitCode = 1,
  });

  final String message;
  final String code;
  final int exitCode;

  @override
  String toString() => message;
}

/// GitHub API 错误。消息里不会包含令牌。
final class GitHubException implements Exception {
  const GitHubException(
    this.message, {
    this.statusCode,
    this.code = 'github_error',
  });

  final String message;
  final int? statusCode;
  final String code;

  @override
  String toString() => message;
}

/// 市场管理接口错误。消息来自服务端 `{"error": ...}` 时可直接展示。
final class MarketException implements Exception {
  const MarketException(
    this.message, {
    this.statusCode,
    this.code = 'market_error',
  });

  final String message;
  final int? statusCode;
  final String code;

  @override
  String toString() => message;
}

/// 本机 git 命令失败。
final class GitException implements Exception {
  const GitException(this.message, {this.code = 'git_error'});

  final String message;
  final String code;

  @override
  String toString() => message;
}

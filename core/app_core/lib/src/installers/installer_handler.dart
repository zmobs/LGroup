/// 离线安装包的安装器抽象：平台 + 格式 → 一段受控安装动作。
///
/// 应用目录只声明“这个平台支持哪些安装包格式”，具体怎么装由 Handler 决定；
/// UI 的文件过滤器、默认静默参数与执行分支都从 [InstallerRegistry] 取，
/// 不再在页面和服务里各写一份扩展名判断。
library;

/// 一次安装动作的执行结果（不含“装完是否检测到”的复查）。
class InstallerRunResult {
  const InstallerRunResult({
    required this.ok,
    this.exitCode = 0,
    this.stderr = '',
    this.message = '',
  });

  /// 安装动作本身是否成功（进程退出码 / 文件复制结果）。
  final bool ok;

  final int exitCode;

  final String stderr;

  /// Handler 提供的失败提示；为空时由调用方按退出码拼默认文案。
  final String message;

  factory InstallerRunResult.process({
    required int exitCode,
    required String stderr,
  }) {
    return InstallerRunResult(
      ok: exitCode == 0,
      exitCode: exitCode,
      stderr: stderr,
    );
  }

  factory InstallerRunResult.failure(String message) {
    return InstallerRunResult(ok: false, message: message);
  }
}

/// 安装器执行所需的输入。
class InstallerRunRequest {
  const InstallerRunRequest({
    required this.installerPath,
    this.args = const <String>[],
  });

  /// 已归档到数据目录的安装包绝对路径。
  final String installerPath;

  /// 已经拆分好的参数（每个元素是独立参数）。
  final List<String> args;
}

/// 单个平台、单个格式的安装器。
abstract class InstallerHandler {
  const InstallerHandler();

  /// 稳定标识，用于日志与界面（例如 `windows.msi`）。
  String get id;

  /// 所属平台键，取值见 `AppPlatforms`。
  String get platformKey;

  /// 支持的扩展名，小写且不带点（例如 `msi`）。
  Set<String> get extensions;

  /// 未配置应用级默认参数时使用的默认值。
  List<String> get defaultArgs;

  Future<InstallerRunResult> run(InstallerRunRequest request);
}

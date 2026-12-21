import 'dart:io';

import 'package:path/path.dart' as p;

/// 驱动客户端仓的 `ui/geo-client/tool/attach_packaged.ps1`。
///
/// 打包出来的 debug exe 启动时会把 Dart VM service 地址打在 stdout 上；脚本
/// 捕获它并起一个常驻 `flutter attach` 会话，于是「打包产物」也能热重载
/// （Dart 改动 ~3s，而重新打包要 ~2 分钟）。
///
/// 这里不复制脚本的逻辑：路径从产物往上找 `ui/geo-client/tool/attach_packaged.ps1`，
/// 找到就是把 `start` / `reload` / `restart` / `stop` 原样转给它。找不到
/// （产物不在客户端仓里）时界面不显示热重载入口。
class HotReloadTool {
  const HotReloadTool();

  static final String scriptRelativePath = p.join(
    'ui',
    'geo-client',
    'tool',
    'attach_packaged.ps1',
  );

  /// 从 exe 产物往上找客户端仓里的会话脚本；最多 8 层。
  static String? findScript(String artifactPath) {
    var directory = File(artifactPath).parent;
    for (var depth = 0; depth < 8; depth++) {
      final candidate = p.join(directory.path, scriptRelativePath);
      if (File(candidate).existsSync()) {
        return candidate;
      }
      final parent = directory.parent;
      if (parent.path == directory.path) {
        break;
      }
      directory = parent;
    }
    return null;
  }

  /// 产物是否值得走热重载：只有 exe 有 VM service。
  static bool supports(String? artifactPath) {
    if (artifactPath == null || artifactPath.isEmpty) {
      return false;
    }
    if (p.extension(artifactPath).toLowerCase() != '.exe') {
      return false;
    }
    return findScript(artifactPath) != null;
  }

  static Future<ProcessResult> _run(
    String script,
    List<String> arguments, {
    Duration timeout = const Duration(seconds: 180),
  }) {
    return Process.run(
      'powershell',
      [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        script,
        ...arguments,
      ],
      stdoutEncoding: systemEncoding,
      stderrEncoding: systemEncoding,
    ).timeout(
      timeout,
      onTimeout: () =>
          ProcessResult(-1, -1, '', '超时：脚本 ${timeout.inSeconds}s 内没有返回'),
    );
  }

  /// 启动（或复用一个）热重载会话：`-Package` 指定就用这次打包的产物，
  /// 而不是仓库里最新的那个包。
  ///
  /// 客户端若已经从该包运行（比如从快速工具或资源管理器直接拉起），脚本报
  /// 退出码 9：那个进程的 stdout 没被捕获，VM service URL 已丢失，无法
  /// attach。此时结束旧进程并让脚本重启它（重启后的 stdout 被脚本捕获，
  /// 热重载可用）。
  Future<ProcessResult> start(String artifactPath) async {
    final script = findScript(artifactPath);
    if (script == null) {
      throw const HotReloadException('找不到 attach_packaged.ps1');
    }
    final result = await _run(script, [
      'start',
      '-Package',
      File(artifactPath).parent.path,
    ]);
    if (result.exitCode != 9) {
      return result;
    }
    final killed = await _killRunningClients(File(artifactPath).parent.path);
    if (!killed) {
      return result;
    }
    final retry = await _run(script, [
      'start',
      '-Package',
      File(artifactPath).parent.path,
    ], timeout: const Duration(seconds: 240));
    final note =
        '检测到客户端已在该包下运行（VM service URL 已丢失，无法 attach），'
        '已结束旧进程并重新启动：\n';
    return ProcessResult(
      retry.pid,
      retry.exitCode,
      '$note${retry.stdout}',
      retry.stderr,
    );
  }

  /// 结束 packageDir 下正在运行的客户端进程，等它们真正退出后返回。
  static Future<bool> _killRunningClients(String packageDir) async {
    final dir = packageDir.replaceAll("'", "''");
    try {
      final result = await Process.run(
        'powershell',
        [
          '-NoProfile',
          '-ExecutionPolicy',
          'Bypass',
          '-Command',
          "Get-Process -Name geo_client_admin, geo_client_creator "
              "-ErrorAction SilentlyContinue | Where-Object { "
              "\$_.Path -and \$_.Path.StartsWith('$dir', "
              "[StringComparison]::OrdinalIgnoreCase) } | "
              "ForEach-Object { \$_.Id } | ForEach-Object { "
              "Stop-Process -Id \$_ -Force }",
        ],
        stdoutEncoding: systemEncoding,
        stderrEncoding: systemEncoding,
      ).timeout(const Duration(seconds: 15));
      if (result.exitCode != 0) {
        return false;
      }
      // 等进程真正退出（最多 5s），避免脚本重启时又撞上正在退出的旧进程。
      for (var i = 0; i < 25; i++) {
        final check = await Process.run('powershell', [
          '-NoProfile',
          '-Command',
          "Get-Process -Name geo_client_admin, geo_client_creator "
              "-ErrorAction SilentlyContinue | Where-Object { "
              "\$_.Path -and \$_.Path.StartsWith('$dir', "
              "[StringComparison]::OrdinalIgnoreCase) } | "
              "Measure-Object | Select-Object -ExpandProperty Count",
        ], stdoutEncoding: systemEncoding).timeout(const Duration(seconds: 10));
        if ('${check.stdout}'.trim() == '0') {
          return true;
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      return false;
    } on Exception {
      return false;
    }
  }

  Future<ProcessResult> reload(String artifactPath) =>
      _sessionCommand(artifactPath, 'reload');

  Future<ProcessResult> restart(String artifactPath) =>
      _sessionCommand(artifactPath, 'restart');

  Future<ProcessResult> stop(String artifactPath) =>
      _sessionCommand(artifactPath, 'stop');

  Future<ProcessResult> _sessionCommand(
    String artifactPath,
    String action,
  ) async {
    final script = findScript(artifactPath);
    if (script == null) {
      throw const HotReloadException('找不到 attach_packaged.ps1');
    }
    return _run(script, [action]);
  }

  /// 脚本输出拼成一段可读文本，供对话框直接展示。
  static String describe(ProcessResult result, {String action = ''}) {
    final output = [
      if ('${result.stdout}'.trim().isNotEmpty) '${result.stdout}'.trim(),
      if ('${result.stderr}'.trim().isNotEmpty) '${result.stderr}'.trim(),
    ].join('\n');
    final head = action.isEmpty
        ? '退出码 ${result.exitCode}'
        : '[$action] 退出码 ${result.exitCode}';
    return output.isEmpty ? '$head（无输出）' : '$head\n$output';
  }
}

class HotReloadException implements Exception {
  const HotReloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

import 'dart:async';
import 'dart:io';

import '../managed_app.dart';
import 'installer_handler.dart';

/// PowerShell 单引号字符串转义。
String psQuote(String value) => "'${value.replaceAll("'", "''")}'";

Future<InstallerRunResult> _runPowerShell(String script) async {
  final ProcessResult result;
  try {
    result = await Process.run('powershell', <String>[
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-Command',
      script,
    ]).timeout(const Duration(minutes: 5));
  } on TimeoutException {
    rethrow;
  } catch (error) {
    return InstallerRunResult.failure('启动安装程序失败：$error');
  }
  return InstallerRunResult.process(
    exitCode: result.exitCode,
    stderr: '${result.stderr}'.trim(),
  );
}

/// Windows 可执行安装包（exe）：交给系统以管理员身份运行。
class WindowsExeInstaller extends InstallerHandler {
  const WindowsExeInstaller();

  @override
  String get id => 'windows.exe';

  @override
  String get platformKey => AppPlatforms.win64;

  @override
  Set<String> get extensions => const <String>{'exe'};

  @override
  List<String> get defaultArgs => const <String>[];

  @override
  Future<InstallerRunResult> run(InstallerRunRequest request) {
    // 每个参数必须是独立数组元素：整串塞进单个 -ArgumentList 会让多参数
    // 被当成一个参数，含空格的路径也会被错误拆分。
    final argumentList = request.args.isEmpty
        ? ''
        : ' -ArgumentList @(${request.args.map(psQuote).join(',')})';
    final script =
        '\$p = Start-Process -FilePath ${psQuote(request.installerPath)}'
        '$argumentList'
        ' -Verb RunAs -Wait -PassThru;'
        ' if (\$p) { exit \$p.ExitCode } else { exit 1 }';
    return _runPowerShell(script);
  }
}

/// Windows Installer 包（msi）：显式调用 msiexec，不依赖文件关联。
class WindowsMsiInstaller extends InstallerHandler {
  const WindowsMsiInstaller();

  @override
  String get id => 'windows.msi';

  @override
  String get platformKey => AppPlatforms.win64;

  @override
  Set<String> get extensions => const <String>{'msi'};

  @override
  List<String> get defaultArgs => const <String>['/qn', '/norestart'];

  @override
  Future<InstallerRunResult> run(InstallerRunRequest request) {
    final args = <String>['/i', request.installerPath, ...request.args];
    final script =
        '\$p = Start-Process -FilePath ${psQuote('msiexec.exe')}'
        ' -ArgumentList @(${args.map(psQuote).join(',')})'
        ' -Verb RunAs -Wait -PassThru;'
        ' if (\$p) { exit \$p.ExitCode } else { exit 1 }';
    return _runPowerShell(script);
  }
}

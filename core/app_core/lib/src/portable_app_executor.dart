import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'app_catalog.dart';
import 'app_definition.dart';
import 'app_environment.dart';
import 'app_invoker.dart';
import 'app_invoke_spec.dart';
import 'portable_app_installer.dart';

/// 便携应用进程启动替身；单测注入，不真的起外部程序。
typedef PortableProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
  Duration timeout,
  String? workingDirectory,
});

/// 便携应用「打开」替身：只负责拉起进程，不等待它结束；单测注入。
typedef PortableOpenRunner = Future<void> Function(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
});

/// 便携应用的定位与执行：只读安装目录、按定义注入环境，不碰下载与安装。
///
/// 与 [AppInvoker] 的区别：这里面向新的 [AppDefinition]（解压即用），
/// 旧 `app.invoke` 仍走 [AppInvoker] + 旧 catalog，两套并行直到 P5 收敛。
class PortableAppExecutor {
  PortableAppExecutor({
    required AppEnvironmentResolver environmentResolver,
    required PortableAppInstaller installer,
    PortableProcessRunner? runner,
    PortableOpenRunner? openRunner,
  }) : _env = environmentResolver,
       _installer = installer,
       _runner = runner ?? _defaultRunner,
       _openRunner = openRunner ?? _defaultOpenRunner;

  final AppEnvironmentResolver _env;
  final PortableAppInstaller _installer;
  final PortableProcessRunner _runner;
  final PortableOpenRunner _openRunner;

  /// 默认「打开」实现：脱离父进程拉起，不经过 shell。
  ///
  /// 注意参数顺序：`mode` 必须放在位置参数之后，门禁禁止首参即 mode 的写法。
  static Future<void> _defaultOpenRunner(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
  }) async {
    await Process.start(
      executable,
      arguments,
      environment: environment,
      mode: ProcessStartMode.detached,
    );
  }

  static Future<ProcessResult> _defaultRunner(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
    Duration timeout = const Duration(seconds: 120),
    String? workingDirectory,
  }) {
    return Process.run(
      executable,
      arguments,
      environment: environment,
      workingDirectory: workingDirectory,
    ).timeout(timeout);
  }

  /// 解析安装后的可执行文件绝对路径；未安装或入口文件缺失时返回 null。
  String? resolveExecutable(
    AppDefinition definition, {
    String platform = AppArtifactTargets.windows,
    String arch = AppArtifactTargets.x64,
  }) {
    final state = _installer.readState(definition.id, definition.version);
    if (state == null) {
      return null;
    }
    final artifact = definition.artifactFor(platform, arch);
    if (artifact == null) {
      return null;
    }
    final relative = definition.launch.executable.isNotEmpty
        ? definition.launch.executable
        : artifact.executable;
    if (relative.isEmpty) {
      return null;
    }
    final executable = p.join(state.installDir, relative);
    return File(executable).existsSync() ? executable : null;
  }

  /// 启动一个已安装的便携应用：只拉起进程，不等待退出。
  ///
  /// 与 [run] 的区别是这里面向 UI 的「打开」：不收集 stdout / 退出码，
  /// 环境变量仍按定义与依赖闭包注入（例如 jdk21 的 `JAVA_HOME`）。
  Future<AppOpenResult> launch(
    AppDefinition definition, {
    String platform = AppArtifactTargets.windows,
    String arch = AppArtifactTargets.x64,
  }) async {
    if (!definition.launchable) {
      return const AppOpenResult(ok: false, message: '这个应用没有开放启动动作');
    }
    final executable = resolveExecutable(
      definition,
      platform: platform,
      arch: arch,
    );
    if (executable == null) {
      return AppOpenResult(
        ok: false,
        message: '本机未安装 ${definition.name}，请先安装后再试',
      );
    }
    try {
      await _openRunner(
        executable,
        definition.launch.argvTemplate,
        environment: _env.resolve(definition),
      );
      return AppOpenResult(ok: true, message: '已启动 ${definition.name}');
    } catch (error) {
      return AppOpenResult(
        ok: false,
        message: '启动 ${definition.name} 失败：$error',
      );
    }
  }

  /// 运行一条定义里的 argv 模板，环境变量来自定义与依赖闭包。
  Future<AppInvokeResult> run(
    AppDefinition definition, {
    String platform = AppArtifactTargets.windows,
    String arch = AppArtifactTargets.x64,
    Map<String, String> argvValues = const <String, String>{},
    Duration timeout = const Duration(seconds: 120),
    String? workingDirectory,
  }) async {
    final started = DateTime.now();
    AppInvokeResult fail(AppInvokeOutcome outcome, String message) =>
        AppInvokeResult(
          outcome: outcome,
          message: message,
          elapsed: DateTime.now().difference(started),
        );

    final executable = resolveExecutable(
      definition,
      platform: platform,
      arch: arch,
    );
    if (executable == null) {
      return fail(
        AppInvokeOutcome.notInstalled,
        '本机未安装 ${definition.key}，请先安装后再试',
      );
    }

    final pattern = RegExp(r'\{([A-Za-z_][A-Za-z0-9_]*)\}');
    final argv = <String>[
      for (final token in definition.launch.argvTemplate)
        token.replaceAllMapped(
          pattern,
          (match) => argvValues[match.group(1)] ?? match.group(0)!,
        ),
    ];
    // 定义里不允许留未替换的占位符，避免把 {x} 原样传给外部程序。
    if (argv.any((arg) => pattern.hasMatch(arg))) {
      return fail(
        AppInvokeOutcome.invalidArguments,
        '${definition.key} 的调用参数不完整',
      );
    }

    final environment = _env.resolve(definition);
    final ProcessResult process;
    try {
      process = await _runner(
        executable,
        argv,
        environment: environment,
        timeout: timeout,
        workingDirectory: workingDirectory,
      );
    } on TimeoutException {
      return fail(AppInvokeOutcome.timedOut, '${definition.name} 调用超时');
    } catch (error) {
      return fail(AppInvokeOutcome.failed, '启动 ${definition.name} 失败：$error');
    }

    final stdout = '${process.stdout}';
    final stderr = '${process.stderr}';
    if (process.exitCode != 0) {
      return AppInvokeResult(
        outcome: AppInvokeOutcome.failed,
        message:
            '${definition.name} 执行失败（退出码 ${process.exitCode}）'
            '${stderr.isEmpty ? '' : '：$stderr'}',
        elapsed: DateTime.now().difference(started),
        exitCode: process.exitCode,
        stdout: stdout,
        stderr: stderr,
      );
    }
    return AppInvokeResult(
      outcome: AppInvokeOutcome.launched,
      message: '${definition.name} 执行完成',
      elapsed: DateTime.now().difference(started),
      exitCode: process.exitCode,
      stdout: stdout,
      stderr: stderr,
    );
  }
}

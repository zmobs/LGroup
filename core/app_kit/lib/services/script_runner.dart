import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../core/process_tree.dart';

import 'package:lgroup_task_core/lgroup_task_core.dart';

import '../modules/task/models/task_run.dart';
import '../models/task/task_status.dart';

class ScriptException implements Exception {
  const ScriptException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一次脚本运行的实时状态与输出。
///
/// 运行在独立进程里，UI 只读取这里的状态，因此不会阻塞界面。
class ScriptRun extends TaskRun {
  ScriptRun({
    required super.id,
    required this.toolId,
    required super.label,
    required this.scriptPath,
    required super.startedAt,
    super.definition,
    this.onStop,
  }) : super(initialStatus: TaskStatus.starting);

  static const int _maxOutputChars = 400000;

  final String toolId;
  final String scriptPath;

  /// 非进程型运行（如内置静态服务器）的停止回调。
  final Future<void> Function()? onStop;

  /// 已启动子进程或带托管停止回调时可从外部中断。
  @override
  bool get cancelable => onStop != null || _process != null;

  final StringBuffer _output = StringBuffer();
  Process? _process;
  int? _exitCode;
  Object? _error;

  @override
  String get output => _output.toString();
  bool get isRunning => isActive;
  int? get exitCode => _exitCode;
  Object? get error => _error;
  int? get processId => _process?.pid;
  bool get succeeded => status == TaskStatus.succeeded;

  String get statusText {
    if (isActive) {
      return '运行中';
    }
    if (_error != null) {
      return '启动失败';
    }
    return succeeded ? '已完成' : '已结束（退出码 $_exitCode）';
  }

  /// 进程已创建，进入运行中。
  void markRunning() {
    setStatus(TaskStatus.running);
  }

  /// 进程退出，按退出码进入成功/失败终态。
  void markExited(int code) {
    _exitCode = code;
    setStatus(code == 0 ? TaskStatus.succeeded : TaskStatus.failed);
  }

  /// 启动失败（进程没起来）。
  void markStartFailed(Object error) {
    _error = error;
    setStatus(TaskStatus.failed, detail: '$error');
  }

  /// 手动取消。
  void markCancelled() {
    setStatus(TaskStatus.cancelled);
  }

  /// 由托管方在自定义停止完成后调用，标记为已结束。
  void markManagedStopped() {
    _exitCode = 0;
    setStatus(TaskStatus.succeeded);
  }

  /// 托管运行追加一行输出（任务页可见）。
  void appendOutput(String text) => _append(text);

  @override
  Future<void> stop() async {
    final handler = onStop;
    if (handler != null) {
      await handler();
      markManagedStopped();
      return;
    }
    final process = _process;
    if (process != null) {
      await killProcessTree(process);
    }
  }

  void _append(String text) {
    if (text.isEmpty) {
      return;
    }
    if (_output.length >= _maxOutputChars) {
      return;
    }
    final remaining = _maxOutputChars - _output.length;
    if (text.length <= remaining) {
      _output.write(text);
    } else {
      _output.write(text.substring(0, remaining));
    }
  }
}

/// 以独立进程运行本地脚本，并实时收集标准输出和错误输出。
class ScriptRunner {
  const ScriptRunner();

  Future<ScriptRun> start({
    required String toolId,
    required String label,
    required String scriptPath,
    String? runId,
    TaskDefinition? definition,
    List<String> arguments = const [],
    String? workingDirectory,
    String? projectRoot,
    Map<String, String> extraEnvironment = const {},
    void Function()? onChanged,
  }) async {
    final script = File(scriptPath);
    if (!await script.exists()) {
      throw ScriptException('脚本不存在：$scriptPath');
    }

    final directory =
        workingDirectory != null && workingDirectory.trim().isNotEmpty
        ? workingDirectory
        : script.parent.path;
    if (!await Directory(directory).exists()) {
      throw ScriptException('工作目录不存在：$directory');
    }

    final run = ScriptRun(
      id: (runId?.trim().isNotEmpty ?? false)
          ? runId!.trim()
          : '${DateTime.now().microsecondsSinceEpoch}',
      toolId: toolId,
      label: label,
      scriptPath: scriptPath,
      startedAt: DateTime.now(),
      definition: definition,
    );

    final launcher = Platform.isWindows
        ? await _createLauncher(scriptPath, arguments)
        : await _createPosixLauncher(scriptPath, arguments);
    final Process process;
    try {
      process = Platform.isWindows
          ? await Process.start(
              'cmd.exe',
              ['/d', '/s', '/c', '${launcher.path}/run.cmd'],
              workingDirectory: directory,
              // 复制父环境再覆盖，否则 cmd.exe 会丢掉 PATH，找不到 dart。
              environment: projectRoot == null && extraEnvironment.isEmpty
                  ? null
                  : <String, String>{
                      ...Platform.environment,
                      'DOBUILDER_PROJECT_ROOT': ?projectRoot,
                      ...extraEnvironment,
                    },
              runInShell: false,
            )
          : await Process.start(
              '/bin/sh',
              ['${launcher.path}/run.sh'],
              workingDirectory: directory,
              environment: projectRoot == null && extraEnvironment.isEmpty
                  ? null
                  : <String, String>{
                      ...Platform.environment,
                      'DOBUILDER_PROJECT_ROOT': ?projectRoot,
                      ...extraEnvironment,
                    },
              runInShell: false,
            );
    } on ProcessException catch (error) {
      await _deleteLauncher(launcher);
      run.markStartFailed(error);
      onChanged?.call();
      throw ScriptException('无法启动脚本：${error.message}');
    }

    run._process = process;
    run.markRunning();
    onChanged?.call();

    process.stdout
        .transform(systemEncoding.decoder)
        .listen((text) => _handleOutput(run, text, onChanged));
    process.stderr
        .transform(systemEncoding.decoder)
        .listen((text) => _handleOutput(run, text, onChanged));

    unawaited(
      process.exitCode.then((code) async {
        run.markExited(code);
        AppLogger.instance.info('QuickTool', '${run.label} 已结束，退出码 $code');
        onChanged?.call();
        await _deleteLauncher(launcher);
      }),
    );

    return run;
  }

  Future<void> cancel(ScriptRun run) async {
    if (!run.isActive) {
      return;
    }
    final onStop = run.onStop;
    if (onStop != null) {
      await onStop();
      run.markManagedStopped();
      return;
    }
    final process = run._process;
    if (process == null) {
      return;
    }
    try {
      if (Platform.isWindows) {
        await Process.run('taskkill.exe', [
          '/PID',
          '${process.pid}',
          '/T',
          '/F',
        ]);
      } else {
        process.kill(ProcessSignal.sigterm);
      }
    } on ProcessException catch (error) {
      AppLogger.instance.warn('QuickTool', '${run.label} 取消失败', error: error);
    }
  }

  Future<Directory> _createLauncher(
    String scriptPath,
    List<String> arguments,
  ) async {
    final values = [scriptPath, ...arguments];
    for (final value in values) {
      if (value.contains('"') || value.contains('\n') || value.contains('\r')) {
        throw const ScriptException('脚本路径或参数不能包含引号或换行符');
      }
    }

    final directory = await Directory.systemTemp.createTemp(
      'dobuilder-script-',
    );
    // .ps1 不是 cmd 能直接执行的文件类型（PATHEXT 通常不含 .PS1），显式经
    // powershell -File 启动；.dart 交给 dart run（包解析由脚本所在包/工作目录
    // 的 package_config.json 决定）；.bat/.cmd/.exe 仍按原样直接调用。
    final quoted = values.map(_quoteForCmd).join(' ');
    final command = switch (p.extension(scriptPath).toLowerCase()) {
      '.ps1' => 'powershell -NoProfile -ExecutionPolicy Bypass -File $quoted',
      '.dart' => 'dart run $quoted',
      _ => quoted,
    };
    final content = [
      '@echo off',
      'setlocal DisableDelayedExpansion',
      command,
      '',
    ].join('\r\n');
    await File('${directory.path}/run.cmd')
        .writeAsString(content, encoding: systemEncoding);
    return directory;
  }

  static String _quoteForCmd(String value) {
    return '"${value.replaceAll('%', '%%')}"';
  }

  /// macOS / Linux 的启动脚本：统一包一层 `sh`，避免脚本没有执行位时启动失败。
  Future<Directory> _createPosixLauncher(
    String scriptPath,
    List<String> arguments,
  ) async {
    final values = [scriptPath, ...arguments];
    for (final value in values) {
      if (value.contains("'") || value.contains('\n') || value.contains('\r')) {
        throw const ScriptException('脚本路径或参数不能包含单引号或换行符');
      }
    }

    final directory = await Directory.systemTemp.createTemp(
      'dobuilder-script-',
    );
    final quoted = values.map(_quoteForSh).join(' ');
    final command = switch (p.extension(scriptPath).toLowerCase()) {
      '.ps1' => throw const ScriptException(
        '当前系统不支持 PowerShell 脚本，请改用 .sh 或 .dart',
      ),
      '.dart' => 'dart run $quoted',
      '.sh' => 'sh $quoted',
      _ => quoted,
    };
    final content = ['#!/bin/sh', 'set -e', command, ''].join('\n');
    await File('${directory.path}/run.sh').writeAsString(content);
    return directory;
  }

  static String _quoteForSh(String value) => "'$value'";

  Future<void> _deleteLauncher(Directory directory) async {
    try {
      await directory.delete(recursive: true);
    } catch (_) {
      // Windows 可能短暂占用文件句柄，清理失败不影响脚本结果。
    }
  }

  void _handleOutput(ScriptRun run, String text, void Function()? onChanged) {
    run._append(text);
    onChanged?.call();
  }
}

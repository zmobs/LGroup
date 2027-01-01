import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'app_argument_validator.dart';
import 'app_catalog.dart';
import 'app_interaction.dart';
import 'app_invoke_spec.dart';
import 'app_run_event.dart';
import 'managed_app.dart';

/// 进程启动的可注入入口；单测用它替身，不真的起外部程序。
typedef AppProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  Duration timeout,
  String? workingDirectory,
});

/// 流式执行的进程启动入口（§6.1）；单测用它替身，不真的起外部程序。
typedef AppProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
});

/// 可注入环境变量的进程启动入口；只有动作声明了 [AppInvokeSpec.environment]
/// 且没有注入旧式 `runner` 时默认走这里。
typedef AppEnvironmentProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  Duration timeout,
  String? workingDirectory,
  Map<String, String>? environment,
});

/// 可注入环境变量的流式启动入口。
typedef AppEnvironmentProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
});

/// 行式进度回报：`phase` 为归一阶段，`seq` 单调，`note` 是短摘要（≤80 字）。
typedef AppInvokePhaseSink = void Function(String phase, int seq, String note);

/// 取消探针：执行端收到 `bot_task_cancel` 后返回 true，invoker 终止进程树。
typedef AppInvokeCancelProbe = bool Function();

/// 终止进程树的可注入入口（含子进程）；默认 Windows 走 taskkill /T，
/// 其他平台按 pid 强杀。单测用它替身，避免真的操作系统进程。
typedef AppProcessKiller = Future<void> Function(Process process);

/// 流式进程的一次采集结果；与 `ProcessResult` 同形，额外带取消标记。
class _StreamedProcessRun {
  const _StreamedProcessRun({
    required this.stdout,
    required this.stderr,
    required this.exitCode,
    required this.canceled,
    this.interactionExpired = false,
    this.resumeFailure = '',
  });

  final String stdout;
  final String stderr;
  final int? exitCode;
  final bool canceled;
  final bool interactionExpired;

  /// resumeFallback 无法续接时的失败说明；空串表示正常结束。
  final String resumeFailure;
}

/// 可执行文件定位的可注入入口；默认走 [AppCatalog.resolveExecutable]。
typedef AppExecutableResolver = Future<String?> Function(
  ManagedApp app, {
  String? configuredPath,
});

/// 本机运行选项读取入口；daemon 与 Flutter 各自提供自己的持久化实现。
typedef AppRuntimeOptionsLoader = Future<AppRuntimeOptions> Function(
  String appId,
);

/// 本机运行选项保存入口；不注入时只回传 sessionId，不落盘。
typedef AppRuntimeOptionsSaver = Future<void> Function(
  String appId,
  AppRuntimeOptions options,
);

/// 共享执行器的日志出口；level 为 `info` / `warn`。
typedef AppInvokerLog = void Function(
  String level,
  String message, {
  Object? error,
  StackTrace? stackTrace,
});

/// 外部应用的受控调用执行器（纯 Dart）。
///
/// 链路固定：spec 归属 → 平台支持 → 参数校验 → 解析可执行文件 → 渲染 argv
/// → 进程执行 → 结果分类。任何一步失败都返回 [AppInvokeResult]，不抛异常给调用方。
///
/// 这里只负责“怎么调用一个已声明的动作”，不负责安装、不读界面配置：
/// 可执行文件位置、运行选项与日志都由宿主注入。Flutter 与无头 daemon 共用这一份，
/// 避免同一条动作在两套宿主里各写一遍校验与 argv 规则。
class AppInvoker {
  AppInvoker({
    AppExecutableResolver? resolver,
    AppProcessRunner? runner,
    AppEnvironmentProcessRunner? environmentRunner,
    AppRuntimeOptionsLoader? loadRuntimeOptions,
    AppRuntimeOptionsSaver? saveRuntimeOptions,
    AppInvokerLog? log,
    AppProcessStarter? processStarter,
    AppEnvironmentProcessStarter? environmentProcessStarter,
    AppProcessKiller? processKiller,
  }) : _resolver = resolver ?? _defaultResolver,
       _runner = runner ?? _defaultRunner,
       _environmentRunner =
           environmentRunner ??
           (runner == null ? _defaultEnvironmentRunner : null),
       _starter = processStarter ?? _defaultStarter,
       _environmentStarter =
           environmentProcessStarter ??
           (processStarter == null ? _defaultEnvironmentStarter : null),
       _killer = processKiller ?? _defaultKiller,
       _loadRuntimeOptions = loadRuntimeOptions ?? _defaultLoadRuntimeOptions,
       _saveRuntimeOptions = saveRuntimeOptions ?? _defaultSaveRuntimeOptions,
       _log = log ?? _noopLog;

  final AppExecutableResolver _resolver;
  final AppProcessRunner _runner;
  final AppEnvironmentProcessRunner? _environmentRunner;
  final AppProcessStarter _starter;
  final AppEnvironmentProcessStarter? _environmentStarter;
  final AppProcessKiller _killer;
  final AppRuntimeOptionsLoader _loadRuntimeOptions;
  final AppRuntimeOptionsSaver _saveRuntimeOptions;
  final AppInvokerLog _log;

  static Future<String?> _defaultResolver(
    ManagedApp app, {
    String? configuredPath,
  }) => AppCatalog.resolveExecutable(
    app,
    configuredPath: configuredPath,
    forInvoke: true,
  );

  static Future<ProcessResult> _defaultRunner(
    String executable,
    List<String> arguments, {
    Duration timeout = const Duration(seconds: 120),
    String? workingDirectory,
  }) {
    return Process.run(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    ).timeout(timeout);
  }

  static Future<ProcessResult> _defaultEnvironmentRunner(
    String executable,
    List<String> arguments, {
    Duration timeout = const Duration(seconds: 120),
    String? workingDirectory,
    Map<String, String>? environment,
  }) {
    return Process.run(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    ).timeout(timeout);
  }

  static Future<Process> _defaultStarter(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  }) {
    return Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      mode: ProcessStartMode.normal,
    );
  }

  static Future<Process> _defaultEnvironmentStarter(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) {
    return Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      mode: ProcessStartMode.normal,
    );
  }

  static Future<void> _defaultKiller(Process process) async {
    try {
      if (Platform.isWindows) {
        // 不经 shell：taskkill 的 /T 负责连同子进程一起终止。
        await Process.run('taskkill', <String>[
          '/PID',
          '${process.pid}',
          '/T',
          '/F',
        ]).timeout(const Duration(seconds: 5));
      } else {
        Process.killPid(process.pid, ProcessSignal.sigkill);
      }
    } catch (_) {
      // 进程已退出/无权限时忽略：取消仍按本地标记收敛。
    }
  }

  static Future<AppRuntimeOptions> _defaultLoadRuntimeOptions(
    String appId,
  ) async => const AppRuntimeOptions();

  static Future<void> _defaultSaveRuntimeOptions(
    String appId,
    AppRuntimeOptions options,
  ) async {}

  static void _noopLog(
    String level,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {}

  /// 受控调用一条动作。
  ///
  /// [resumeSessionId] 非空表示这次调用要续接指定会话（复杂任务由服务端保管
  /// 会话 id）；[sessionScoped] 表示这次调用属于某个任务，即使会话 id 为空也
  /// 不回落本机「按应用」记住的全局会话（否则第一个复杂任务会续上无关会话，
  /// 且不会覆盖全局会话）。
  Future<AppInvokeResult> invoke(
    ManagedApp app,
    AppInvokeSpec spec,
    Map<String, dynamic> args, {
    String? configuredPath,
    String? workingDirectory,
    String resumeSessionId = '',
    bool sessionScoped = false,
    List<AppInvokeAttachment> attachments = const <AppInvokeAttachment>[],
    AppInvokePhaseSink? onPhase,
    AppRunEventSink? onEvent,
    AppInvokeInputChannel? inputChannel,
    AppInvokeCancelProbe? isCanceled,
  }) async {
    final started = DateTime.now();
    AppInvokeResult fail(AppInvokeOutcome outcome, String message) =>
        _result(outcome, message, started);

    if (isCanceled?.call() ?? false) {
      return fail(AppInvokeOutcome.canceled, '任务已取消');
    }

    // 1. spec 必须属于该应用（防止跨应用调用）。
    if (!identical(app.invokeSpec(spec.id), spec)) {
      return fail(
        AppInvokeOutcome.invalidArguments,
        '动作 ${spec.id} 不属于 ${app.name}',
      );
    }

    // 2. 平台支持。
    final platform = AppCatalog.platformKey;
    if (platform == null || app.specFor(platform) == null) {
      return fail(AppInvokeOutcome.unsupported, '${app.name} 不支持当前系统');
    }

    // 3. 参数校验。先补 schema 声明的默认值：可选参数缺省时不该把 `{x}`
    //    占位符原样送进 argv（复杂任务只传 instruction 就会踩到）。
    final effectiveArgs = _withSchemaDefaults(spec, args);
    final error = validate(spec, effectiveArgs);
    if (error != null) {
      return fail(AppInvokeOutcome.invalidArguments, error);
    }

    // 4. 解析可执行文件：规范失败点，未安装直接返回，不安装、不抛异常。
    //    本机「手动指定的已安装位置」优先于定义路径与 PATH。
    final runtime = await _loadRuntimeOptions(app.id);
    final resolvedPath = (configuredPath ?? '').trim().isNotEmpty
        ? configuredPath
        : (runtime.executablePath.trim().isNotEmpty
              ? runtime.executablePath
              : null);
    String executable;
    try {
      executable = (await _resolver(app, configuredPath: resolvedPath)) ?? '';
    } catch (error, stackTrace) {
      _log('warn', '定位 ${app.name} 失败', error: error, stackTrace: stackTrace);
      return fail(AppInvokeOutcome.notInstalled, '本机未找到 ${app.name}');
    }
    if (executable.isEmpty) {
      return fail(
        AppInvokeOutcome.notInstalled,
        '本机未安装 ${app.name}，请在「应用」页安装后重试',
      );
    }

    // 5. 渲染 argv：每个参数都是独立元素，不经过 shell。
    final attachmentList = <AppInvokeAttachment>[
      for (final item in attachments)
        if (item.path.trim().isNotEmpty) item,
    ];
    final initialResumeId = spec.supportsSessionResume
        ? (resumeSessionId.trim().isNotEmpty
              ? resumeSessionId.trim()
              : (!sessionScoped &&
                        runtime.resumeSession &&
                        runtime.sessionId.isNotEmpty
                    ? runtime.sessionId
                    : ''))
        : '';
    final argv = _renderInvokeArgv(
      spec,
      effectiveArgs,
      attachmentList,
      runtime,
      resumeId: initialResumeId,
    );

    // 工作目录优先级：主题项目目录（执行端解析）> owner 本机设置。
    // 两者都为空时，只有必填工作目录的动作（如 wrangler deploy）才失败。
    String? runDirectory;
    if (spec.supportsWorkingDirectory || spec.supportsProjectDirectory) {
      final projectDirectory = (workingDirectory ?? '').trim();
      final configuredDirectory = runtime.workingDirectory.trim();
      final directory = projectDirectory.isNotEmpty
          ? projectDirectory
          : configuredDirectory;
      if (directory.isEmpty) {
        if (spec.supportsWorkingDirectory) {
          return fail(
            AppInvokeOutcome.invalidArguments,
            '未设置项目目录：请先在「应用」页的运行选项里为 ${app.name} 指定工作目录',
          );
        }
      } else {
        if (!Directory(directory).existsSync()) {
          return fail(AppInvokeOutcome.invalidArguments, '项目目录不存在：$directory');
        }
        runDirectory = directory;
      }
    }

    // 5.1 入口是脚本（如内置 Node CLI）时交给解释器启动，并注入动作声明的
    //     环境变量；原生可执行文件（.exe / .cmd / .bat）仍直接启动。
    final environment = _expandEnvironment(spec.environment);
    final interpreter = spec.interpreter.trim();
    var runExecutable = executable;
    var runArgv = argv;
    if (interpreter.isNotEmpty && _needsInterpreter(executable, interpreter)) {
      runExecutable = interpreter;
      runArgv = <String>[executable, ...argv];
    }

    _log(
      'info',
      '调用 ${spec.id}：${runArgv.length} 个参数，超时 ${spec.timeout.inSeconds}s',
    );

    // 6. 执行。声明了 streaming 且宿主提供了进度入口时走逐行读取；
    // 其余动作保持原 Process.run 行为（无回归）。
    final streaming = spec.streaming && (onPhase != null || onEvent != null);
    late final String rawStdout;
    late final String rawStderr;
    late final int? exitCode;
    if (streaming) {
      List<String> renderContinuationArgv(String instruction, String resumeId) {
        final built = _renderInvokeArgv(
          spec,
          effectiveArgs,
          attachmentList,
          runtime,
          instructionOverride: instruction,
          resumeId: resumeId,
        );
        final wrapInterpreter =
            interpreter.isNotEmpty &&
            _needsInterpreter(executable, interpreter);
        return wrapInterpreter ? <String>[executable, ...built] : built;
      }

      final _StreamedProcessRun run;
      try {
        run = await _runStreamed(
          spec,
          runExecutable,
          runArgv,
          runDirectory,
          environment: environment,
          onPhase: onPhase,
          onEvent: onEvent,
          inputChannel: inputChannel,
          isCanceled: isCanceled,
          renderContinuationArgv: renderContinuationArgv,
          initialSessionId: initialResumeId,
        );
      } on TimeoutException {
        return fail(AppInvokeOutcome.timedOut, '${app.name} 调用超时');
      } catch (error, stackTrace) {
        _log('warn', '启动 ${spec.id} 失败', error: error, stackTrace: stackTrace);
        return fail(AppInvokeOutcome.failed, '启动 ${app.name} 失败：$error');
      }
      if (run.interactionExpired) {
        return fail(AppInvokeOutcome.timedOut, '交互已过期');
      }
      if (run.resumeFailure.isNotEmpty) {
        return fail(AppInvokeOutcome.failed, run.resumeFailure);
      }
      if (run.canceled) {
        return fail(AppInvokeOutcome.canceled, '任务已取消');
      }
      rawStdout = run.stdout;
      rawStderr = run.stderr;
      exitCode = run.exitCode;
    } else {
      final ProcessResult process;
      try {
        if (environment.isNotEmpty && _environmentRunner != null) {
          process = await _environmentRunner(
            runExecutable,
            runArgv,
            timeout: spec.timeout,
            workingDirectory: runDirectory,
            environment: environment,
          );
        } else {
          process = await _runner(
            runExecutable,
            runArgv,
            timeout: spec.timeout,
            workingDirectory: runDirectory,
          );
        }
      } on TimeoutException {
        return fail(AppInvokeOutcome.timedOut, '${app.name} 调用超时');
      } catch (error, stackTrace) {
        _log('warn', '启动 ${spec.id} 失败', error: error, stackTrace: stackTrace);
        return fail(AppInvokeOutcome.failed, '启动 ${app.name} 失败：$error');
      }
      rawStdout = '${process.stdout}';
      rawStderr = '${process.stderr}';
      exitCode = process.exitCode;
    }

    final stdout = spec.captureOutput
        ? _clip(rawStdout, spec.maxOutputBytes)
        : '';
    final stderr = spec.captureOutput
        ? _clip(_sanitizeStderr(rawStderr), spec.maxOutputBytes)
        : '';

    // 有些 CLI 未登录时退出码仍为 0、把提示写到 stderr；这里统一转成明确的
    // 「未登录」失败，避免界面看到空白成功。
    if (spec.captureOutput &&
        _extractReply(spec, rawStdout).isEmpty &&
        (exitCode != 0 || rawStdout.trim().isEmpty) &&
        _authRequiredPattern.hasMatch(rawStderr)) {
      return AppInvokeResult(
        outcome: AppInvokeOutcome.failed,
        message:
            '${app.name} CLI 未登录：请先在本机用 CLI 完成一次登录（交互界面输入 /login），'
            '登录状态由 CLI 自己保存，之后调用会自动复用',
        elapsed: DateTime.now().difference(started),
        exitCode: exitCode,
        stdout: stdout,
        stderr: stderr,
      );
    }

    if (!spec.waitForExit) {
      return AppInvokeResult(
        outcome: AppInvokeOutcome.launched,
        message: '已启动 ${app.name}',
        elapsed: DateTime.now().difference(started),
        exitCode: exitCode,
        stdout: stdout,
        stderr: stderr,
      );
    }

    if (exitCode != 0) {
      return AppInvokeResult(
        outcome: AppInvokeOutcome.failed,
        message:
            '${app.name} 执行失败（退出码 $exitCode）${stderr.isEmpty ? '' : '：$stderr'}',
        elapsed: DateTime.now().difference(started),
        exitCode: exitCode,
        stdout: stdout,
        stderr: stderr,
      );
    }

    final reply = spec.captureOutput ? _extractReply(spec, rawStdout) : '';
    if (spec.outputFormat == AppInvokeOutputFormat.jsonEvents) {
      final eventError = _jsonEventsError(rawStdout);
      if (eventError != null) {
        // 事件流里的未登录同样给明确可操作提示，而不是只暴露 error_during_execution。
        final message = _authRequiredPattern.hasMatch(eventError)
            ? '${app.name} CLI 未登录：请先在本机用 CLI 完成一次登录（交互界面输入 /login），'
                  '登录状态由 CLI 自己保存，之后调用会自动复用'
            : '${app.name} 执行失败：$eventError';
        return AppInvokeResult(
          outcome: AppInvokeOutcome.failed,
          message: message,
          elapsed: DateTime.now().difference(started),
          exitCode: exitCode,
          stdout: stdout,
          stderr: stderr,
        );
      }
    }
    // 声明了结构化输出（jsonObject / opencodeEvents / jsonEvents）的动作必须拿到可解析的回复；
    // 空回复或误拉起桌面端启动器（activation-log）时不能按成功返回，否则界面只
    // 看到「执行完成」却没有内容，轮次还会把无关 JSON 贴回聊天室。
    if (spec.captureOutput &&
        spec.outputFormat != AppInvokeOutputFormat.plain &&
        reply.isEmpty) {
      final activation =
          _launcherActivationPattern.hasMatch(rawStdout) ||
          _launcherActivationPattern.hasMatch(rawStderr);
      final message = activation
          ? '${app.name} 调用到了桌面端启动器而不是命令行入口，任务没有真正执行；'
                '请检查「应用 → 运行选项」里的可执行文件是否指向独立 CLI'
          : rawStdout.trim().isEmpty
          ? '${app.name} 没有返回结果（输出为空）'
          : '${app.name} 没有返回可解析的结果（期望 ${spec.outputFormat.name} 输出）';
      return AppInvokeResult(
        outcome: AppInvokeOutcome.failed,
        message: message,
        elapsed: DateTime.now().difference(started),
        exitCode: exitCode,
        stdout: stdout,
        stderr: stderr,
      );
    }

    var nextSessionId = '';
    if (spec.supportsSessionResume && spec.captureOutput) {
      nextSessionId = _extractSessionId(spec, rawStdout);
      // 远程应用会话的会话由服务端保管（随任务下发、回写主题）：只在「按应用」
      // 的那条路径上落盘，避免把另一个远程应用的会话冲掉。
      if (resumeSessionId.trim().isNotEmpty || sessionScoped) {
        // 任务自带会话：不写本机全局会话，只把新 id 回传给调用方。
      } else if (nextSessionId.isNotEmpty &&
          nextSessionId != runtime.sessionId) {
        await _saveRuntimeOptions(
          app.id,
          runtime.copyWith(sessionId: nextSessionId),
        );
        _log('info', '${spec.id} 已记录续接会话 id');
      }
    }

    _log('info', '${spec.id} 完成：退出码 $exitCode，输出 ${stdout.length} 字');
    return AppInvokeResult(
      outcome: AppInvokeOutcome.launched,
      message: '${app.name} 执行完成',
      elapsed: DateTime.now().difference(started),
      exitCode: exitCode,
      stdout: stdout,
      stderr: stderr,
      sessionId: nextSessionId,
      reply: reply,
    );
  }

  /// §6.1：逐行读 stdout/stderr，把行事件归一成 phase 后节流上报。
  ///
  /// 只在动作声明 `streaming` 且宿主给了 [onPhase] 时走这里；退出码、输出
  /// 截断、sessionId / reply 提取仍与 `Process.run` 路径共用后半段逻辑。
  Future<_StreamedProcessRun> _runStreamed(
    AppInvokeSpec spec,
    String executable,
    List<String> argv,
    String? workingDirectory, {
    Map<String, String> environment = const <String, String>{},
    AppInvokePhaseSink? onPhase,
    AppRunEventSink? onEvent,
    AppInvokeInputChannel? inputChannel,
    AppInvokeCancelProbe? isCanceled,
    List<String> Function(String instruction, String resumeId)?
    renderContinuationArgv,
    String initialSessionId = '',
  }) async {
    // 总超时跨续接轮次共享：从首轮启动起算，续接不会重新获得完整预算，
    // 避免多轮续接把总耗时放大到 N 倍。
    final deadline = DateTime.now().add(spec.timeout);
    final stdout = StringBuffer();
    final stderr = StringBuffer();
    var canceled = false;
    var interactionExpired = false;
    var seq = 0;
    var lastPhase = '';
    var lastAt = DateTime.fromMillisecondsSinceEpoch(0);
    var currentInteractionId = '';
    String? resumeAnswer;
    Process? activeProcess;

    Future<Process> startProcess(List<String> runArgv) async {
      return environment.isNotEmpty && _environmentStarter != null
          ? await _environmentStarter(
              executable,
              runArgv,
              workingDirectory: workingDirectory,
              environment: environment,
            )
          : await _starter(
              executable,
              runArgv,
              workingDirectory: workingDirectory,
            );
    }

    Future<void> killTree() async {
      final process = activeProcess;
      if (process != null) {
        await _killer(process);
      }
    }

    void checkCanceled() {
      if (canceled || !(isCanceled?.call() ?? false)) {
        return;
      }
      canceled = true;
      unawaited(killTree());
    }

    void onLine(String line, {required bool isStdout}) {
      if (isStdout && spec.captureOutput) {
        stdout.writeln(line);
      }
      if (!isStdout && spec.captureOutput) {
        stderr.writeln(line);
      }
      if (canceled || (onPhase == null && onEvent == null)) {
        return;
      }
      checkCanceled();
      if (canceled) {
        return;
      }
      final nextSeq = seq + 1;
      AppRunEvent? event = AppRunEventAdapter.parse(spec, line, nextSeq);
      if (event == null) {
        final fallbackPhase = _phaseFromEventLine(spec, line);
        if (fallbackPhase.isEmpty) {
          return;
        }
        event = AppRunEvent(
          seq: nextSeq,
          kind: 'phase',
          phase: fallbackPhase,
          summary: _noteFromEventLine(spec, line, fallbackPhase),
        );
      } else if (onEvent == null &&
          event.kind != 'phase' &&
          event.kind != 'tool_call') {
        // 只订阅 onPhase 的旧宿主：保持旧 phase 推断口径，不把新增的
        // interaction / artifact / assistant_text / tool_result 当成阶段帧。
        final legacyPhase = _phaseFromEventLine(spec, line);
        if (legacyPhase.isEmpty) {
          return;
        }
        event = AppRunEvent(
          seq: nextSeq,
          kind: 'phase',
          phase: legacyPhase,
          summary: _noteFromEventLine(spec, line, legacyPhase),
        );
      }
      final now = DateTime.now();
      final isPhaseLike = event.kind == 'phase' || event.kind == 'tool_call';
      if (isPhaseLike &&
          event.phase == lastPhase &&
          now.difference(lastAt).inMilliseconds < 500) {
        return;
      }
      if (isPhaseLike) {
        lastPhase = event.phase;
        lastAt = now;
      }
      seq = nextSeq;
      if (event.kind == 'interaction' && event.interaction != null) {
        currentInteractionId = event.interaction!.interactionId;
      }
      if (onEvent != null) {
        onEvent(event);
      } else if (event.phase.isNotEmpty) {
        onPhase?.call(event.phase, seq, event.summary);
      }
    }

    StreamSubscription<AppInteractionAnswer>? inputSub;
    StreamSubscription<AppInteractionExpiry>? expirySub;
    if (inputChannel != null) {
      // 交互回答：按动作声明的投递方式处理。已识别到当前交互时只放行匹配的
      // 回答，避免上一张交互卡的延迟回答串到本轮。
      inputSub = inputChannel.stream.listen((answer) {
        final answering = answer.interactionId.trim();
        if (currentInteractionId.isNotEmpty &&
            answering.isNotEmpty &&
            answering != currentInteractionId) {
          return;
        }
        switch (spec.interactionTransport) {
          case AppInteractionTransport.stdinLine:
            try {
              activeProcess?.stdin.writeln(answer.answer);
            } catch (_) {
              // 进程已退出或 stdin 已关闭：忽略，终态由进程退出码决定。
            }
          case AppInteractionTransport.resumeFallback:
            if (activeProcess == null || canceled || interactionExpired) {
              return;
            }
            // 该 CLI 不能从 stdin 继续：终止本轮，记录回答后走会话续接。
            resumeAnswer = answer.answer;
            unawaited(killTree());
          case AppInteractionTransport.none:
            break;
        }
      });
      // 交互过期：只匹配当前已识别的交互 id；currentInteractionId 为空时忽略。
      expirySub = inputChannel.expirations.listen((expiry) {
        final expiredId = expiry.interactionId.trim();
        if (currentInteractionId.isEmpty ||
            expiredId.isEmpty ||
            expiredId != currentInteractionId ||
            interactionExpired) {
          return;
        }
        interactionExpired = true;
        unawaited(killTree());
      });
    }

    final cancelTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      checkCanceled();
    });

    var roundArgv = argv;
    var continuationCount = 0;
    var sessionIdForResume = initialSessionId.trim();
    try {
      while (true) {
        resumeAnswer = null;
        currentInteractionId = '';
        lastPhase = '';
        lastAt = DateTime.fromMillisecondsSinceEpoch(0);
        final process = await startProcess(roundArgv);
        activeProcess = process;
        final stdoutDone = process.stdout
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter())
            .listen(
              (line) => onLine(line, isStdout: true),
              onError: (Object error) {},
              cancelOnError: true,
            )
            .asFuture<void>();
        final stderrDone = process.stderr
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter())
            .listen(
              (line) => onLine(line, isStdout: false),
              onError: (Object error) {},
              cancelOnError: true,
            )
            .asFuture<void>();
        late final int roundExit;
        try {
          final remaining = deadline.difference(DateTime.now());
          if (remaining <= Duration.zero) {
            unawaited(killTree());
            throw TimeoutException('${spec.id} 执行超时', spec.timeout);
          }
          roundExit = await process.exitCode.timeout(
            remaining,
            onTimeout: () {
              unawaited(killTree());
              throw TimeoutException('${spec.id} 执行超时', spec.timeout);
            },
          );
          await Future.wait<void>(<Future<void>>[stdoutDone, stderrDone]);
        } finally {
          if (canceled || interactionExpired || resumeAnswer != null) {
            await killTree();
          }
          activeProcess = null;
        }
        if (interactionExpired) {
          return _StreamedProcessRun(
            stdout: stdout.toString(),
            stderr: stderr.toString(),
            exitCode: roundExit,
            canceled: canceled,
            interactionExpired: true,
          );
        }
        if (canceled) {
          return _StreamedProcessRun(
            stdout: stdout.toString(),
            stderr: stderr.toString(),
            exitCode: roundExit,
            canceled: true,
          );
        }
        final answer = resumeAnswer;
        if (answer == null) {
          return _StreamedProcessRun(
            stdout: stdout.toString(),
            stderr: stderr.toString(),
            exitCode: roundExit,
            canceled: false,
          );
        }
        // 以下为 resumeFallback 续接：最多续接 2 轮。
        if (continuationCount >= 2) {
          return _StreamedProcessRun(
            stdout: stdout.toString(),
            stderr: stderr.toString(),
            exitCode: roundExit,
            canceled: false,
            resumeFailure: '${spec.id} 已收到用户回答，但续接已达 2 轮上限，无法继续',
          );
        }
        if (!spec.supportsSessionResume) {
          return _StreamedProcessRun(
            stdout: stdout.toString(),
            stderr: stderr.toString(),
            exitCode: roundExit,
            canceled: false,
            resumeFailure: '${spec.id} 不支持会话续接，收到用户回答后无法继续执行',
          );
        }
        if (sessionIdForResume.isEmpty) {
          sessionIdForResume = _extractSessionId(spec, stdout.toString());
        }
        if (sessionIdForResume.isEmpty) {
          return _StreamedProcessRun(
            stdout: stdout.toString(),
            stderr: stderr.toString(),
            exitCode: roundExit,
            canceled: false,
            resumeFailure: '${spec.id} 没有返回会话 id，无法在用户回答后续接',
          );
        }
        if (renderContinuationArgv == null) {
          return _StreamedProcessRun(
            stdout: stdout.toString(),
            stderr: stderr.toString(),
            exitCode: roundExit,
            canceled: false,
            resumeFailure: '${spec.id} 未配置续接参数，无法在用户回答后继续执行',
          );
        }
        continuationCount++;
        roundArgv = renderContinuationArgv(
          '用户回答：$answer\n请基于该回答继续完成原任务',
          sessionIdForResume,
        );
      }
    } finally {
      cancelTimer.cancel();
      await inputSub?.cancel();
      await expirySub?.cancel();
      if (canceled || interactionExpired) {
        await killTree();
      }
    }
  }

  /// CLI 未登录时输出里的固定提示。
  static final RegExp _authRequiredPattern = RegExp(
    r'authentication required|please use /login|not logged in|please log in',
    caseSensitive: false,
  );

  /// 桌面端启动器被误当成 CLI 启动时的激活日志。
  static final RegExp _launcherActivationPattern = RegExp(
    r'activation-log\s+launch',
    caseSensitive: false,
  );

  /// 展开动作声明环境变量里的 `{home}` 占位符，指向当前用户目录（正斜杠）。
  ///
  /// 共享能力契约不能写死某个用户的绝对路径；把认证目录放到 `{home}` 下，
  /// 桌面端与无头分身都能按各自登录用户定位到同一份 CLI 认证文件。
  static Map<String, String> _expandEnvironment(Map<String, String> env) {
    if (env.isEmpty || !env.values.any((value) => value.contains('{home}'))) {
      return env;
    }
    final rawHome = Platform.isWindows
        ? (Platform.environment['USERPROFILE'] ??
              Platform.environment['HOME'] ??
              '')
        : (Platform.environment['HOME'] ?? '');
    final home = rawHome.replaceAll(r'\', '/');
    if (home.isEmpty) {
      return env;
    }
    return <String, String>{
      for (final entry in env.entries)
        entry.key: entry.value.replaceAll('{home}', home),
    };
  }

  /// 入口是否需要用解释器启动；原生可执行文件（.exe / .cmd / .bat）直接运行。
  static bool _needsInterpreter(String executable, String interpreter) {
    final lowerInterpreter = interpreter.toLowerCase();
    if (lowerInterpreter.contains('node')) {
      return AppCatalog.isNodeScript(executable);
    }
    final lower = executable.toLowerCase();
    return !(lower.endsWith('.exe') ||
        lower.endsWith('.cmd') ||
        lower.endsWith('.bat') ||
        lower.endsWith('.com'));
  }

  /// OpenCode / WorkBuddy 事件流的逐行事件 → §4.4 phase。
  ///
  /// 非事件格式不猜阶段，返回空串（调用方不发帧）。
  static String _phaseFromEventLine(AppInvokeSpec spec, String line) {
    if (spec.outputFormat == AppInvokeOutputFormat.opencodeEvents) {
      return _phaseFromOpencodeEvent(line);
    }
    if (spec.outputFormat == AppInvokeOutputFormat.jsonEvents) {
      return _phaseFromJsonEvent(line);
    }
    return '';
  }

  static String _phaseFromOpencodeEvent(String line) {
    try {
      final decoded = jsonDecode(line.trim());
      if (decoded is! Map) {
        return '';
      }
      return switch (decoded['type']) {
        'step_start' || 'message.updated' => 'thinking',
        'tool_use' => 'tool_call',
        'step_finish' || 'session.updated' => 'working',
        'session.idle' => 'done',
        _ => '',
      };
    } catch (_) {
      return '';
    }
  }

  static String _phaseFromJsonEvent(String line) {
    try {
      final decoded = jsonDecode(line.trim());
      if (decoded is! Map) {
        return '';
      }
      switch ('${decoded['type'] ?? ''}') {
        case 'system':
          return 'thinking';
        case 'result':
          return 'done';
        case 'assistant':
          final message = decoded['message'];
          final content = message is Map ? message['content'] : null;
          if (content is List) {
            var hasThinking = false;
            for (final block in content) {
              if (block is! Map) {
                continue;
              }
              final type = '${block['type'] ?? ''}';
              if (type == 'tool_use') {
                return 'tool_call';
              }
              if (type == 'thinking') {
                hasThinking = true;
              }
            }
            if (hasThinking) {
              return 'thinking';
            }
          }
          return 'working';
        case 'user':
          return 'working';
        default:
          return '';
      }
    } catch (_) {
      return '';
    }
  }

  /// 进度摘要只带事件类型与工具名，不回灌原始输出/文件内容。
  static String _noteFromEventLine(
    AppInvokeSpec spec,
    String line,
    String phase,
  ) {
    if (phase != 'tool_call') {
      return '';
    }
    try {
      final decoded = jsonDecode(line.trim());
      if (decoded is! Map) {
        return '';
      }
      final part = decoded['part'];
      final tool = decoded['tool'];
      var name = tool is String
          ? tool
          : part is Map && part['tool'] is String
          ? part['tool'] as String
          : '';
      if (name.trim().isEmpty) {
        final message = decoded['message'];
        final content = message is Map ? message['content'] : null;
        if (content is List) {
          for (final block in content) {
            if (block is Map &&
                '${block['type'] ?? ''}' == 'tool_use' &&
                block['name'] is String) {
              name = '${block['name']}';
              break;
            }
          }
        }
      }
      final short = name.trim();
      return short.isEmpty || short.length > 80 ? '' : short;
    } catch (_) {
      return '';
    }
  }

  /// 把 schema 里声明的 `default` 补进参数。
  ///
  /// 可选参数缺省时，`renderArgv` 会把 `{x}` 占位符原样保留（便于发现漏传），
  /// 但执行前必须给出真实值，否则占位符会被当成普通参数传给外部程序。
  Map<String, dynamic> _withSchemaDefaults(
    AppInvokeSpec spec,
    Map<String, dynamic> args,
  ) {
    final properties = spec.parameters['properties'];
    if (properties is! Map) {
      return args;
    }
    Map<String, dynamic>? merged;
    for (final entry in properties.entries) {
      final schema = entry.value;
      final key = entry.key;
      if (schema is! Map ||
          key is! String ||
          !schema.containsKey('default') ||
          args.containsKey(key)) {
        continue;
      }
      merged ??= Map<String, dynamic>.from(args);
      final value = schema['default'];
      merged[key] = value is List ? List<dynamic>.from(value) : value;
    }
    return merged ?? args;
  }

  /// 校验参数，返回给调用方看的错误；null 表示通过。
  ///
  /// 只接受 schema `properties` 里声明过的键；`enum` / `items.enum` 作为白名单。
  /// 规则统一由 [validateInvokeArgumentsWithRules] 提供，与公共校验函数一致。
  String? validate(AppInvokeSpec spec, Map<String, dynamic> args) {
    return validateInvokeArgumentsWithRules(
      spec.parameters,
      args,
      actionId: spec.id,
      maxArgLength: spec.maxArgLength,
      allowedValuesFor: spec.allowedValuesFor,
    );
  }

  /// 渲染某一轮的 argv（含附件清单、owner 开关与续接参数）。
  ///
  /// [instructionOverride] 非空时替换 `instruction` 参数（resumeFallback
  /// 用它把用户回答带入下一轮）；[resumeId] 非空且动作支持续接时追加开关。
  /// 每个参数都是独立元素，不经过 shell。
  List<String> _renderInvokeArgv(
    AppInvokeSpec spec,
    Map<String, dynamic> effectiveArgs,
    List<AppInvokeAttachment> attachmentList,
    AppRuntimeOptions runtime, {
    String? instructionOverride,
    required String resumeId,
  }) {
    final stringArgs = _stringArgs(spec, effectiveArgs);
    if (instructionOverride != null) {
      stringArgs['instruction'] = instructionOverride;
    }
    // 没有原生附件参数的 CLI：把已下载到工作区的附件清单追加到指令后，
    // 让应用用自己的读文件工具查看（路径只来自执行端下载结果）。
    if (attachmentList.isNotEmpty && spec.attachmentArgv.isEmpty) {
      final existingInstruction = (stringArgs['instruction'] ?? '').trimRight();
      final lines = <String>[
        '附件已下载到本机工作区，请用文件读取工具查看：',
        for (final item in attachmentList)
          '- ${item.path}（${item.name}）'
              '${item.contentType.trim().isEmpty ? '' : ' ${item.contentType.trim()}'}',
      ];
      stringArgs['instruction'] = existingInstruction.isEmpty
          ? lines.join('\n')
          : '$existingInstruction\n\n${lines.join('\n')}';
    }
    final argv = <String>[
      ...spec.renderArgv(stringArgs),
      ...spec.renderOptionalArgv(stringArgs),
      ...spec.renderFlagArgv(effectiveArgs),
      ...spec.renderAttachmentArgv(attachmentList),
    ];
    if (spec.supportsOwnerSkipPermissions &&
        runtime.skipPermissions &&
        !argv.contains('-y')) {
      argv.add('-y');
    }
    if (spec.supportsSessionResume && resumeId.isNotEmpty) {
      argv
        ..add(spec.resumeFlag)
        ..add(resumeId);
    }
    return argv;
  }

  /// 把校验过的参数转成 argv 模板需要的字符串值。
  Map<String, String> _stringArgs(
    AppInvokeSpec spec,
    Map<String, dynamic> args,
  ) {
    final values = <String, String>{};
    for (final entry in args.entries) {
      final value = entry.value;
      if (value is String) {
        values[entry.key] = value;
      } else if (value is num) {
        values[entry.key] = value.toString();
      } else if (value is bool) {
        values[entry.key] = value.toString();
      } else if (value is List) {
        values[entry.key] = value.join(',');
      }
    }
    return values;
  }

  static String _clip(String value, int maxBytes) {
    if (value.length <= maxBytes) {
      return value;
    }
    return '${value.substring(0, maxBytes)}…（已截断）';
  }

  /// stderr 里带 token / 密钥的行不回聊天室，避免无意泄密。
  static String _sanitizeStderr(String value) {
    final sensitive = RegExp(
      r'api[_-]?key|authorization|bearer|token|secret|password',
      caseSensitive: false,
    );
    return value
        .split(RegExp(r'\r?\n'))
        .where((line) => !sensitive.hasMatch(line))
        .join('\n');
  }

  /// 从输出里取 session id；只接受短标识，避免回灌大段文本。
  ///
  /// 非事件格式按单个 JSON 对象解析（旧行为）；[AppInvokeOutputFormat.opencodeEvents]
  /// 按行解析 JSON 事件。会话键同时接受 `sessionID` / `sessionId` / `session_id`。
  static String _extractSessionId(AppInvokeSpec spec, String stdout) {
    if (spec.outputFormat == AppInvokeOutputFormat.opencodeEvents ||
        spec.outputFormat == AppInvokeOutputFormat.jsonEvents) {
      for (final event in _decodeLines(stdout)) {
        final found = _sessionIdIn(event);
        if (found.isNotEmpty) {
          return found;
        }
      }
      return '';
    }
    final decoded = _decodeJsonObject(stdout);
    return decoded == null ? '' : _sessionIdIn(decoded);
  }

  /// 从动作输出里整理面向会话的回复文本；提取不到返回空串，由调用方回退。
  static String _extractReply(AppInvokeSpec spec, String stdout) {
    return switch (spec.outputFormat) {
      AppInvokeOutputFormat.plain => '',
      AppInvokeOutputFormat.jsonObject => _replyFromJsonObject(stdout),
      AppInvokeOutputFormat.opencodeEvents => _replyFromEvents(stdout),
      AppInvokeOutputFormat.jsonEvents => _replyFromJsonEvents(stdout),
    };
  }

  /// WorkBuddy `stream-json` 的终态失败事件：`is_error=true` 或 `subtype` 以
  /// `error` 开头时返回错误文本，供调用方按失败处理而不是当成功回复。
  static String? _jsonEventsError(String stdout) {
    for (final event in _decodeLines(stdout)) {
      if (event is! Map) {
        continue;
      }
      final type = '${event['type'] ?? ''}';
      final subtype = '${event['subtype'] ?? ''}';
      if (type != 'result' && !subtype.startsWith('error')) {
        continue;
      }
      final isError =
          event['is_error'] == true ||
          subtype.toLowerCase().startsWith('error');
      if (!isError) {
        continue;
      }
      final raw = event['result'] ?? event['error'] ?? event['message'];
      var text = raw is String ? raw.trim() : '';
      if (text.isEmpty) {
        // WorkBuddy stream-json 的 result 失败事件把原因放在 errors 数组里。
        final errors = event['errors'];
        if (errors is List) {
          final parts = <String>[
            for (final item in errors)
              if (item is String && item.trim().isNotEmpty) item.trim(),
          ];
          text = parts.join('；');
        }
      }
      return text.isEmpty ? '执行失败（$subtype）' : text;
    }
    return null;
  }

  /// WorkBuddy `stream-json` 事件流：优先取最终 `result`，其次取最后一条
  /// `assistant` 消息的文本内容；`thinking` / `tool_use` 不当作回复。
  static String _replyFromJsonEvents(String stdout) {
    var reply = '';
    for (final event in _decodeLines(stdout)) {
      if (event is! Map) {
        continue;
      }
      final type = '${event['type'] ?? ''}';
      if (type == 'assistant') {
        final message = event['message'];
        if (message is! Map) {
          continue;
        }
        final content = message['content'];
        if (content is List) {
          final parts = <String>[];
          for (final block in content) {
            if (block is Map &&
                '${block['type'] ?? ''}' == 'text' &&
                block['text'] is String) {
              final text = '${block['text']}'.trim();
              if (text.isNotEmpty) {
                parts.add(text);
              }
            }
          }
          if (parts.isNotEmpty) {
            reply = parts.join('\n');
          }
        } else if (content is String && content.trim().isNotEmpty) {
          reply = content.trim();
        }
        continue;
      }
      // `result` 事件（或兼容旧 `json` 输出）直接给出最终回复时以它为准。
      for (final key in const <String>['result', 'reply', 'text']) {
        final value = event[key];
        if (value is String && value.trim().isNotEmpty) {
          reply = value.trim();
          break;
        }
      }
    }
    return reply;
  }

  static String _replyFromJsonObject(String stdout) {
    final decoded = _decodeJsonObject(stdout);
    if (decoded == null) {
      return '';
    }
    for (final key in const <String>['result', 'reply', 'text']) {
      final value = decoded[key];
      if (value is String && value.trim().isNotEmpty) {
        return value.trim();
      }
    }
    return '';
  }

  /// 解析单个 JSON 对象输出：先按整段解析，失败再逐行从后往前找。
  ///
  /// 某些 CLI（如内置 Node CLI）会在结果前打一行启动/警告日志，整段 `jsonDecode`
  /// 会失败；只取最后一个 JSON 对象，避免把普通日志误当结果。
  static Map<String, dynamic>? _decodeJsonObject(String stdout) {
    try {
      final decoded = jsonDecode(stdout);
      if (decoded is Map) {
        return <String, dynamic>{
          for (final entry in decoded.entries) '${entry.key}': entry.value,
        };
      }
    } catch (_) {
      // 整段不是合法 JSON：继续逐行尝试。
    }
    final lines = stdout.split(RegExp(r'\r?\n'));
    for (var index = lines.length - 1; index >= 0; index--) {
      final trimmed = lines[index].trim();
      if (trimmed.isEmpty) {
        continue;
      }
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          return <String, dynamic>{
            for (final entry in decoded.entries) '${entry.key}': entry.value,
          };
        }
      } catch (_) {
        // 不是 JSON 行：继续向前找。
      }
    }
    return null;
  }

  /// OpenCode `--format json` 的事件流：一行一个 JSON 事件。
  ///
  /// 会话 id 递归取 `sessionID` / `sessionId` / `session_id`；回复文本取最后
  /// 一条 `type == text`（或其 `part.type == text`）的文本。无法识别时返回空串，
  /// 由上层回退到原始输出，不猜内容。
  static String _replyFromEvents(String stdout) {
    String reply = '';
    for (final event in _decodeLines(stdout)) {
      final candidates = <String>[];
      _collectTextCandidates(event, candidates);
      if (candidates.isNotEmpty) {
        reply = candidates.last.trim();
      }
    }
    return reply;
  }

  static Iterable<Object?> _decodeLines(String stdout) sync* {
    var parsedAny = false;
    for (final line in stdout.split(RegExp(r'\r?\n'))) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      try {
        parsedAny = true;
        yield jsonDecode(trimmed);
      } catch (_) {
        // 跳过非 JSON 行（例如 CLI 的提示日志）。
      }
    }
    if (!parsedAny) {
      try {
        yield jsonDecode(stdout);
      } catch (_) {
        // 整个输出都不是 JSON。
      }
    }
  }

  static String _sessionIdIn(Object? value) {
    final pattern = RegExp(r'^[A-Za-z0-9_-]{1,200}$');
    if (value is Map) {
      for (final key in const <String>[
        'sessionID',
        'sessionId',
        'session_id',
      ]) {
        final raw = value[key];
        if (raw is String) {
          final id = raw.trim();
          if (pattern.hasMatch(id)) {
            return id;
          }
        }
      }
      for (final child in value.values) {
        final found = _sessionIdIn(child);
        if (found.isNotEmpty) {
          return found;
        }
      }
    } else if (value is List) {
      for (final child in value) {
        final found = _sessionIdIn(child);
        if (found.isNotEmpty) {
          return found;
        }
      }
    }
    return '';
  }

  static void _collectTextCandidates(Object? value, List<String> out) {
    if (value is Map) {
      final type = value['type'];
      final text = value['text'];
      if (type == 'text' && text is String && text.trim().isNotEmpty) {
        out.add(text);
      }
      for (final child in value.values) {
        _collectTextCandidates(child, out);
      }
    } else if (value is List) {
      for (final child in value) {
        _collectTextCandidates(child, out);
      }
    }
  }

  static AppInvokeResult _result(
    AppInvokeOutcome outcome,
    String message,
    DateTime started,
  ) {
    return AppInvokeResult(
      outcome: outcome,
      message: message,
      elapsed: DateTime.now().difference(started),
    );
  }
}

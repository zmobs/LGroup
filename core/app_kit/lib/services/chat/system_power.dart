import 'dart:async';
import 'dart:io';

import 'package:dobuilder_app_core/app_core.dart';

import '../../core/app_logger.dart';

export 'package:dobuilder_app_core/app_core.dart'
    show
        MacOsPowerPermissionProbe,
        MacOsPowerPermissionState,
        buildMacOsPowerHelperInstallScript,
        buildMacOsPowerInstallCommand,
        kMacOsPowerHelperPath,
        SystemPowerAction,
        SystemPowerCommand,
        buildMacOsPowerTriggerCommand,
        buildSystemPowerCommand;

/// 一次电源操作的结果，直接序列化进工具回执。
class SystemPowerResult {
  const SystemPowerResult({
    required this.ok,
    required this.message,
    this.code = '',
    this.command = '',
    this.scheduledAt,
    this.cancellable = false,
    this.exitCode,
  });

  final bool ok;

  /// 稳定错误/结果码：调用方与日志按 code 判断，不匹配中文文案。
  final String code;

  /// 给模型和用户看的一句话结果（失败时带系统返回的错误）。
  final String message;

  /// 实际执行的命令行，用来在日志与回执里对账。
  final String command;

  /// 预计执行时刻；失败或撤销时为 null。
  final DateTime? scheduledAt;

  /// 还能不能用 `cancel` 撤销；macOS 走 AppleScript，无法撤销。
  final bool cancellable;

  final int? exitCode;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'ok': ok,
    'message': message,
    if (code.isNotEmpty) 'code': code,
    if (command.isNotEmpty) 'command': command,
    if (scheduledAt != null) 'scheduledAt': scheduledAt!.toIso8601String(),
    'cancellable': cancellable,
    if (exitCode != null) 'exitCode': exitCode,
  };
}

/// 系统电源控制：关机 / 重启 / 锁屏 / 注销 / 撤销。
///
/// 平台命令由 `packages/app_core` 的 [buildSystemPowerCommand] 统一构造，
/// daemon 与 Flutter 不再各写一份；这里只负责执行、结果归一与 macOS 的
/// 「没有撤销命令」等平台差异文案。
class SystemPowerController {
  SystemPowerController({
    SystemPowerRunner? runner,
    String? platform,
    DateTime Function()? clock,
    this.windowsShutdownPath,
    this.macOsPowerHelperPath = kMacOsPowerHelperPath,
    bool Function(String path)? powerHelperExists,
    Future<void> Function(Duration duration)? delayWaiter,
  }) : _runner = runner ?? _runProcess,
       _platform = platform ?? Platform.operatingSystem,
       _clock = clock ?? DateTime.now,
       _powerHelperExists = powerHelperExists ?? _fileExists,
       _delayWaiter = delayWaiter ?? Future<void>.delayed;

  /// 最短延迟：给回执与排期留出余量；helper 是前台立即返回，5 秒仍来得及撤销。
  static const int minDelaySeconds = kPowerMinDelaySeconds;

  /// 最长延迟：10 分钟；再长用户容易忘掉自己排过什么。
  static const int maxDelaySeconds = kPowerMaxDelaySeconds;

  /// 没传 `delaySeconds` 时的默认延迟。
  static const int defaultDelaySeconds = kPowerDefaultDelaySeconds;

  final SystemPowerRunner _runner;
  final String _platform;
  final DateTime Function() _clock;
  final bool Function(String path) _powerHelperExists;
  final Future<void> Function(Duration duration) _delayWaiter;

  /// 测试或自定义安装时覆盖 `shutdown.exe` 路径；null 表示按 SystemRoot 推导。
  final String? windowsShutdownPath;

  /// macOS 窄权限电源 helper 的安装路径；不存在时回退 AppleScript。
  final String macOsPowerHelperPath;

  String get platform => _platform;

  static Future<ProcessResult> _runProcess(
    String executable,
    List<String> arguments,
  ) => Process.run(executable, arguments);

  static bool _fileExists(String path) => File(path).existsSync();

  /// 执行一次电源/会话操作。
  ///
  /// [shutdown] / [restart] 走系统排期（延迟夹到
  /// [minDelaySeconds] ~ [maxDelaySeconds]）；[lock] / [logout] / [cancel]
  /// 立即执行。
  Future<SystemPowerResult> execute({
    required SystemPowerAction action,
    int delaySeconds = defaultDelaySeconds,
  }) async {
    final seconds = clampPowerDelay(delaySeconds);
    final command = buildSystemPowerCommand(
      action: action,
      platform: _platform,
      delaySeconds: seconds,
      windowsShutdownPath: windowsShutdownPath,
      linuxUser:
          Platform.environment['USER'] ?? Platform.environment['LOGNAME'] ?? '',
    );
    switch (action) {
      case SystemPowerAction.cancel:
        if (command == null) {
          return const SystemPowerResult(
            ok: false,
            code: 'cancel_unsupported',
            message:
                'macOS 走 AppleScript 触发关机/重启，没有撤销命令；'
                '已排期的操作只能等它在倒计时结束后执行',
          );
        }
        return _runImmediate(
          command,
          successMessage: '已撤销这台设备上排期的关机/重启',
          failurePrefix: '撤销失败',
          nothingPendingMessage: '这台设备当前没有已排期的关机或重启',
        );
      case SystemPowerAction.lock:
        if (command == null) {
          return _unsupported('锁屏');
        }
        return _runImmediate(
          command,
          successMessage: '已锁定这台设备的屏幕',
          failurePrefix: '锁屏失败',
        );
      case SystemPowerAction.logout:
        if (command == null) {
          return const SystemPowerResult(
            ok: false,
            code: 'user_unknown',
            message: '读不到当前用户名，无法注销',
          );
        }
        if (_platform == 'macos') {
          final probeFailure = await _probeMacOsSystemEvents();
          if (probeFailure != null) {
            return probeFailure;
          }
        }
        return _runImmediate(
          command,
          successMessage: '已发出注销指令，未保存的内容可能会丢失',
          failurePrefix: '注销失败',
          extraHint: _platform == 'macos'
              ? '（macOS 需要「自动化 / System Events」权限）'
              : '',
        );
      case SystemPowerAction.shutdown:
      case SystemPowerAction.restart:
        if (command == null) {
          return _unsupported('电源控制');
        }
        final shuttingDown = action == SystemPowerAction.shutdown;
        if (_platform == 'macos') {
          // 首选安装时授权的窄权限 helper：sudoers 只放行这一个固定路径，
          // 命令前台执行、退出码可读，不受 AppleScript / TCC 影响。
          if (_powerHelperExists(macOsPowerHelperPath)) {
            final helper = SystemPowerCommand('/usr/bin/sudo', <String>[
              '-n',
              macOsPowerHelperPath,
              action.name,
              '$seconds',
            ]);
            final helperResult = await _runSafely(helper);
            if (helperResult.exitCode != 0) {
              return SystemPowerResult(
                ok: false,
                code: 'power_helper_failed',
                message:
                    '电源 helper 执行失败：${_failureDetail(helperResult)}'
                    '（请在 Mac 上重装 $macOsPowerHelperPath，'
                    '或检查 /etc/sudoers.d/dobuilder-power）',
                command: helper.commandLine,
                exitCode: helperResult.exitCode,
              );
            }
            return SystemPowerResult(
              ok: true,
              code: 'scheduled',
              message:
                  '已安排在 $seconds 秒后${shuttingDown ? '关机' : '重启'}；'
                  'macOS 无法撤销',
              command: helper.commandLine,
              scheduledAt: _clock().add(Duration(seconds: seconds)),
              cancellable: false,
              exitCode: helperResult.exitCode,
            );
          }
          final probeFailure = await _probeMacOsSystemEvents();
          if (probeFailure != null) {
            return probeFailure;
          }
          // 没有 helper 时回退 AppleScript：延迟由分身进程计时，到点再前台
          // 执行一条不带 delay 的 osascript。这样能拿到真实退出码与 stderr，
          // 不会再出现「回执说已安排、实际被 TCC 拒绝却无人知晓」。
          final trigger = buildMacOsPowerTriggerCommand(action)!;
          unawaited(_scheduleMacOs(trigger, seconds));
          return SystemPowerResult(
            ok: true,
            code: 'scheduled_via_applescript',
            message:
                '已安排在 $seconds 秒后${shuttingDown ? '关机' : '重启'}；'
                'macOS 无法撤销。由分身进程计时，分身退出会取消排期；'
                '建议安装 $macOsPowerHelperPath 后不再依赖 AppleScript 授权',
            command: trigger.commandLine,
            scheduledAt: _clock().add(Duration(seconds: seconds)),
            cancellable: false,
          );
        }
        final result = await _runSafely(command);
        if (result.exitCode != 0) {
          return SystemPowerResult(
            ok: false,
            code: 'system_rejected',
            message:
                '系统拒绝了电源操作：${_failureDetail(result)}'
                '${_platform == 'linux' ? '（通常需要 root 或 polkit 授权）' : ''}',
            command: command.commandLine,
            exitCode: result.exitCode,
          );
        }
        return SystemPowerResult(
          ok: true,
          code: 'scheduled',
          message:
              '已安排在 $seconds 秒后${shuttingDown ? '关机' : '重启'}，在此之前可以用 cancel 撤销',
          command: command.commandLine,
          scheduledAt: _clock().add(Duration(seconds: seconds)),
          cancellable: true,
          exitCode: result.exitCode,
        );
    }
  }

  /// 只读探测 macOS 电源权限是否就绪，供设置页引导卡片与
  /// `device.runtime.status` 共用；不执行任何关机/安装动作。
  Future<MacOsPowerPermissionState> probePowerPermission() {
    return MacOsPowerPermissionProbe(
      platform: _platform,
      helperPath: macOsPowerHelperPath,
      fileExists: _powerHelperExists,
      runner: (executable, arguments) =>
          _runSafely(SystemPowerCommand(executable, arguments)),
    ).probe();
  }

  /// 撤销已排期的关机/重启；Windows 与 Linux 有系统级撤销命令。
  Future<SystemPowerResult> cancel() =>
      execute(action: SystemPowerAction.cancel);

  SystemPowerResult _unsupported(String label) => SystemPowerResult(
    ok: false,
    code: 'unsupported_platform',
    message: '当前平台（$_platform）不支持$label',
  );

  Future<SystemPowerResult> _runImmediate(
    SystemPowerCommand command, {
    required String successMessage,
    required String failurePrefix,
    String extraHint = '',
    String nothingPendingMessage = '',
  }) async {
    final result = await _runSafely(command);
    if (result.exitCode != 0) {
      // Windows 1116 = 没有正在进行的关机，等价于「本来就没排期」。
      final nothingPending =
          _platform == 'windows' &&
          result.exitCode == 1116 &&
          nothingPendingMessage.isNotEmpty;
      return SystemPowerResult(
        ok: false,
        code: nothingPending ? 'nothing_pending' : 'command_failed',
        message: nothingPending
            ? nothingPendingMessage
            : '$failurePrefix：${_failureDetail(result)}$extraHint',
        command: command.commandLine,
        exitCode: result.exitCode,
      );
    }
    return SystemPowerResult(
      ok: true,
      code: 'done',
      message: successMessage,
      command: command.commandLine,
      exitCode: result.exitCode,
    );
  }

  /// macOS 关机/重启/注销都靠 Apple Events 通知 `System Events`。
  ///
  /// 先发一条只读探针：首次会立即弹「自动化」授权框，没权限时马上给出
  /// 可操作的错误，而不是等真正的操作超时后还留下半截动作。成功返回 null。
  Future<SystemPowerResult?> _probeMacOsSystemEvents() async {
    final probe = buildSystemPowerProbeCommand(platform: _platform);
    if (probe == null) {
      return null;
    }
    final probeResult = await _runSafely(probe);
    if (probeResult.exitCode == 0) {
      return null;
    }
    final detail = _failureDetail(probeResult);
    final timedOut = detail.contains('命令执行超时');
    return SystemPowerResult(
      ok: false,
      code: 'system_events_denied',
      message:
          '无法控制 System Events：$detail'
          '${timedOut ? '（Mac 上可能正弹着「自动化」授权框，允许后重试）' : ''}。'
          '推荐在分身设置页「电源权限」卡片点「一键安装」装窄权限 helper，'
          '永久免授权；或到 Mac 的「系统设置 → 隐私与安全性 → 自动化」里允许 '
          'DoBuilder 控制「System Events」后重试',
      command: probe.commandLine,
      exitCode: probeResult.exitCode,
    );
  }

  Future<ProcessResult> _runSafely(SystemPowerCommand command) async {
    try {
      return await _runner(
        command.executable,
        command.arguments,
      ).timeout(const Duration(seconds: 15));
    } on ProcessException catch (error) {
      return ProcessResult(0, 1, '', error.message);
    } on Object catch (error) {
      return ProcessResult(0, 1, '', '$error');
    }
  }

  /// macOS 回退路径：等够延迟再前台触发关机/重启，结果写日志。
  ///
  /// 回执在排期时就已返回，这里只负责把真实的失败暴露出来，不再像以前的
  /// 脱离进程那样把 stderr 一起丢掉。
  Future<void> _scheduleMacOs(SystemPowerCommand command, int seconds) async {
    try {
      await _delayWaiter(Duration(seconds: seconds));
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Power',
        'macOS 电源排期被中断，未执行 ${command.commandLine}',
        error: error,
        stackTrace: stackTrace,
      );
      return;
    }
    final result = await _runSafely(command);
    if (result.exitCode == 0) {
      AppLogger.instance.info('Power', 'macOS 电源命令已执行：${command.commandLine}');
      return;
    }
    AppLogger.instance.error(
      'Power',
      'macOS 电源命令失败：${command.commandLine} → ${_failureDetail(result)}',
    );
  }

  /// 系统命令失败时优先给 stderr，其次 stdout；都为空就退回退出码。
  static String _failureDetail(ProcessResult result) {
    final stderr = '${result.stderr}'.trim();
    final stdout = '${result.stdout}'.trim();
    final detail = stderr.isNotEmpty ? stderr : stdout;
    return detail.isEmpty ? '退出码 ${result.exitCode}' : detail;
  }
}

/// 执行一条系统命令；测试注入记录器，不会真的关机。
typedef SystemPowerRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

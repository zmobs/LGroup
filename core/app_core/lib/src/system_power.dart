import 'dart:io';

/// 电源/会话动作；Flutter 与无头 agent 共用同一套枚举与命令构造。
enum SystemPowerAction { shutdown, restart, lock, logout, cancel }

/// 关机/重启的延迟区间（秒）。
const int kPowerMinDelaySeconds = 5;
const int kPowerMaxDelaySeconds = 600;
const int kPowerDefaultDelaySeconds = 5;

/// macOS 窄权限电源 helper 的安装路径。
///
/// 与无头 worker 共用同一份安装脚本（`agent/deploy/power/install_macos.sh`）：
/// 走 sudoers 放行的固定 wrapper，避开 AppleScript / TCC 授权。
const String kMacOsPowerHelperPath = '/usr/local/libexec/dobuilder-power';

/// 一条平台命令（可执行文件 + 参数），由调用方负责执行与错误归一。
class SystemPowerCommand {
  const SystemPowerCommand(this.executable, this.arguments);

  final String executable;
  final List<String> arguments;

  String get commandLine => '$executable ${arguments.join(' ')}';
}

int clampPowerDelay(int seconds) {
  if (seconds < kPowerMinDelaySeconds) {
    return kPowerMinDelaySeconds;
  }
  return seconds > kPowerMaxDelaySeconds ? kPowerMaxDelaySeconds : seconds;
}

/// 按平台构造一条电源/会话命令。
///
/// - [windowsShutdownPath] 覆盖 `shutdown.exe` 路径（测试/非标准安装）；
/// - [linuxUser] 注销时需要（`loginctl terminate-user`）；
/// - macOS 没有系统级撤销命令，`cancel` 返回 null。
SystemPowerCommand? buildSystemPowerCommand({
  required SystemPowerAction action,
  required String platform,
  int delaySeconds = kPowerDefaultDelaySeconds,
  String? windowsShutdownPath,
  String? linuxUser,
}) {
  switch (action) {
    case SystemPowerAction.cancel:
      return switch (platform) {
        'windows' => SystemPowerCommand(
          _windowsShutdownExe(windowsShutdownPath),
          <String>['/a'],
        ),
        'linux' => SystemPowerCommand('shutdown', <String>['-c']),
        _ => null,
      };
    case SystemPowerAction.lock:
      return switch (platform) {
        'windows' => SystemPowerCommand('rundll32.exe', <String>[
          'user32.dll,LockWorkStation',
        ]),
        'macos' => SystemPowerCommand(
          '/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession',
          <String>['-suspend'],
        ),
        'linux' => SystemPowerCommand('loginctl', <String>['lock-session']),
        _ => null,
      };
    case SystemPowerAction.logout:
      return switch (platform) {
        'windows' => SystemPowerCommand(
          _windowsShutdownExe(windowsShutdownPath),
          <String>['/l'],
        ),
        'macos' => SystemPowerCommand('osascript', <String>[
          '-e',
          'tell application "System Events" to log out',
        ]),
        'linux' =>
          (linuxUser ?? '').trim().isEmpty
              ? null
              : SystemPowerCommand('loginctl', <String>[
                  'terminate-user',
                  linuxUser!.trim(),
                ]),
        _ => null,
      };
    case SystemPowerAction.shutdown:
    case SystemPowerAction.restart:
      final seconds = clampPowerDelay(delaySeconds);
      return switch (platform) {
        'windows' => _windowsSchedule(action, seconds, windowsShutdownPath),
        'macos' => _macosSchedule(action, seconds),
        'linux' => _linuxSchedule(action, seconds),
        _ => null,
      };
  }
}

/// macOS 电源操作前的只读权限探针。
///
/// 向 `System Events` 发一条最小 Apple Event：首次使用会触发系统的
/// 「自动化」授权框，没有权限时 `osascript` 以非 0 退出（典型 -1743）。
/// 不真正关机/重启，用来在排期前发现 TCC 权限缺失，避免回执谎报成功。
/// 其他平台不需要探针，返回 null。
SystemPowerCommand? buildSystemPowerProbeCommand({required String platform}) {
  if (platform != 'macos') {
    return null;
  }
  return const SystemPowerCommand('osascript', <String>[
    '-e',
    'tell application "System Events" to get name',
  ]);
}

/// macOS 只触发关机/重启、脚本内不带 `delay` 的命令。
///
/// 延迟由调用方负责（前台等待后再执行），这样命令的退出码与 stderr 都能
/// 拿到真实结果；`buildSystemPowerCommand` 里带 `delay N` 的版本适合
/// 一次性脱离执行、不关心结果的后台调度。
SystemPowerCommand? buildMacOsPowerTriggerCommand(SystemPowerAction action) {
  if (action != SystemPowerAction.shutdown &&
      action != SystemPowerAction.restart) {
    return null;
  }
  final verb = action == SystemPowerAction.shutdown ? 'shut down' : 'restart';
  return SystemPowerCommand('osascript', <String>[
    '-e',
    'tell application "System Events" to $verb',
  ]);
}

SystemPowerCommand _windowsSchedule(
  SystemPowerAction action,
  int seconds,
  String? windowsShutdownPath,
) {
  final shuttingDown = action == SystemPowerAction.shutdown;
  return SystemPowerCommand(_windowsShutdownExe(windowsShutdownPath), <String>[
    shuttingDown ? '/s' : '/r',
    '/t',
    '$seconds',
    '/c',
    shuttingDown ? 'DoBuilder 远程关机' : 'DoBuilder 远程重启',
  ]);
}

SystemPowerCommand _macosSchedule(SystemPowerAction action, int seconds) {
  final verb = action == SystemPowerAction.shutdown ? 'shut down' : 'restart';
  return SystemPowerCommand('osascript', <String>[
    '-e',
    'delay $seconds\ntell application "System Events" to $verb',
  ]);
}

SystemPowerCommand _linuxSchedule(SystemPowerAction action, int seconds) {
  final minutes = (seconds / 60).ceil().clamp(1, 600);
  final shuttingDown = action == SystemPowerAction.shutdown;
  return SystemPowerCommand('shutdown', <String>[
    shuttingDown ? '-h' : '-r',
    '+$minutes',
    shuttingDown ? 'DoBuilder 远程关机' : 'DoBuilder 远程重启',
  ]);
}

String _windowsShutdownExe(String? configured) {
  final explicit = (configured ?? '').trim();
  if (explicit.isNotEmpty) {
    return explicit;
  }
  final root = Platform.environment['SystemRoot'];
  if (root == null || root.trim().isEmpty) {
    return 'shutdown';
  }
  return '$root\\System32\\shutdown.exe';
}

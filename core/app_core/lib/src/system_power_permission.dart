import 'dart:io';

import 'system_power.dart'
    show SystemPowerCommand, kMacOsPowerHelperPath, kPowerMinDelaySeconds;

/// macOS 电源控制权限的就绪状态。
///
/// 分身设置页与 `device.runtime.status` 共用这套状态，主力端据此在下发
/// `system.power` 前就知道目标端是否具备免 TCC 的关机能力。
enum MacOsPowerPermissionState {
  /// helper 已安装且 `sudo -n` 免密链路通，关机/重启不再依赖 TCC 授权。
  ready,

  /// 窄权限 helper 未安装；当前只能走 AppleScript，需要「自动化」TCC 授权。
  helperMissing,

  /// helper 已安装但 `sudo -n` 不通（sudoers 规则缺失/失效或需要密码）。
  sudoDenied,

  /// 非 macOS 平台，无需该权限。
  unsupported,
}

/// 执行一次命令并返回退出码；测试注入记录器，不会真的执行安装/自检。
typedef PowerPermissionRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// 只读探测 macOS 电源权限状态。
///
/// 两步：helper 文件是否存在 → `sudo -n helper --check shutdown 5` 是否免密通过。
/// `--check` 只校验参数与 sudoers 放行，不排期、不关机，可安全反复调用。
class MacOsPowerPermissionProbe {
  MacOsPowerPermissionProbe({
    PowerPermissionRunner? runner,
    String? platform,
    String? helperPath,
    bool Function(String path)? fileExists,
    this.timeout = const Duration(seconds: 15),
  }) : _runner = runner ?? _defaultRunner,
       _platform = platform ?? Platform.operatingSystem,
       _helperPath = helperPath ?? kMacOsPowerHelperPath,
       _fileExists = fileExists ?? _defaultFileExists;

  final PowerPermissionRunner _runner;
  final String _platform;
  final String _helperPath;
  final bool Function(String path) _fileExists;
  final Duration timeout;

  String get helperPath => _helperPath;

  static Future<ProcessResult> _defaultRunner(
    String executable,
    List<String> arguments,
  ) => Process.run(executable, arguments);

  static bool _defaultFileExists(String path) => File(path).existsSync();

  /// helper 自检命令：`sudo -n <helper> --check shutdown 5`。
  SystemPowerCommand get selfCheckCommand =>
      SystemPowerCommand('/usr/bin/sudo', <String>[
        '-n',
        _helperPath,
        '--check',
        'shutdown',
        '${kPowerMinDelaySeconds}',
      ]);

  Future<MacOsPowerPermissionState> probe() async {
    if (_platform != 'macos') {
      return MacOsPowerPermissionState.unsupported;
    }
    if (!_fileExists(_helperPath)) {
      return MacOsPowerPermissionState.helperMissing;
    }
    final command = selfCheckCommand;
    ProcessResult result;
    try {
      result = await _runner(
        command.executable,
        command.arguments,
      ).timeout(timeout);
    } on Object {
      return MacOsPowerPermissionState.sudoDenied;
    }
    return result.exitCode == 0
        ? MacOsPowerPermissionState.ready
        : MacOsPowerPermissionState.sudoDenied;
  }
}

/// 稳定的状态标识，供回执与上报使用，不随文案变化。
extension MacOsPowerPermissionCode on MacOsPowerPermissionState {
  String get code => switch (this) {
    MacOsPowerPermissionState.ready => 'ready',
    MacOsPowerPermissionState.helperMissing => 'helper_missing',
    MacOsPowerPermissionState.sudoDenied => 'sudo_denied',
    MacOsPowerPermissionState.unsupported => 'unsupported',
  };
}

/// 内置 helper 脚本内容。
///
/// 与 `scripts/install_power_helper_macos.sh` 内嵌的 helper 保持一致；改动须同步两处。
/// 只接受 shutdown|restart + 5~600 秒，root:wheel 0755，后台延迟执行，无注入面。
const String kMacOsPowerHelperScript = r'''#!/bin/bash
# DoBuilder 窄权限电源 helper。仅接受 shutdown|restart + 5~600 秒。
# 由 root:wheel 拥有，普通用户不可改写；参数白名单严格校验，无 eval、无注入面。
set -euo pipefail

usage() { echo "usage: dobuilder-power [--check] {shutdown|restart} <seconds:5-600>" >&2; exit 2; }

CHECK=0
if [[ "${1:-}" == "--check" ]]; then CHECK=1; shift; fi

[[ $# -eq 2 ]] || usage
ACTION="$1"
SEC="$2"

case "$ACTION" in
  shutdown) FLAG="-h" ;;
  restart)  FLAG="-r" ;;
  *) usage ;;
esac

[[ "$SEC" =~ ^[0-9]+$ ]] || usage
(( 10#$SEC >= 5 && 10#$SEC <= 600 )) || usage

# 只有 root 能真正排期/自检（正常由 sudo 提权调用）。
[[ "$(id -u)" -eq 0 ]] || { echo "helper 需要 root（由 sudo 调用）" >&2; exit 1; }

# --check：只读自检，校验参数与 root 身份后返回，不排期、不关机。
if [[ "$CHECK" -eq 1 ]]; then
  echo "OK: $ACTION in ${SEC}s (check only)"
  exit 0
fi

/usr/bin/logger -t dobuilder-power "scheduled $ACTION in ${SEC}s"
/usr/bin/nohup /bin/bash -c '
  sleep "$1"
  /sbin/shutdown "$2" now "DoBuilder 远程电源操作"
' dobuilder-power "$SEC" "$FLAG" >/dev/null 2>&1 &
echo "scheduled $ACTION in ${SEC}s"
exit 0
''';

/// 内置 sudoers 规则内容。
///
/// 与 `scripts/install_power_helper_macos.sh` 内嵌的 sudoers 保持一致；改动须同步两处。
const String kMacOsPowerSudoersScript =
    r'''# DoBuilder 电源 helper：仅放行固定脚本 + 固定参数形状，NOPASSWD 只作用于这些命令。
# 由 DoBuilder 分身「电源权限」引导安装，请勿手改。
Cmnd_Alias DOBUILDER_POWER = /usr/local/libexec/dobuilder-power shutdown [0-9]*, \
    /usr/local/libexec/dobuilder-power restart [0-9]*, \
    /usr/local/libexec/dobuilder-power --check shutdown [0-9]*, \
    /usr/local/libexec/dobuilder-power --check restart [0-9]*
ALL ALL=(root) NOPASSWD: DOBUILDER_POWER
''';

/// 构造安装脚本全文，供 UI 写入临时文件后交给 root 执行。
///
/// 脚本内只写死下限自检（5 秒），helper 与 sudoers 内容取自上面的内置常量，
/// 因此分身装在 /Applications 后不依赖源码仓库里的安装脚本。
String buildMacOsPowerHelperInstallScript({
  String helperPath = kMacOsPowerHelperPath,
  String sudoersPath = '/etc/sudoers.d/dobuilder-power',
  String helperScript = kMacOsPowerHelperScript,
  String sudoersScript = kMacOsPowerSudoersScript,
}) {
  // 用普通字符串抄写 shell 片段时，shell 的 `$` 需写成 `\$` 避免被 Dart 插值。
  return <String>[
    '#!/bin/bash',
    'set -euo pipefail',
    'HELPER="$helperPath"',
    'SUDOERS="$sudoersPath"',
    r'/bin/mkdir -p "$(dirname "$HELPER")"',
    "/usr/bin/tee \"\$HELPER\" >/dev/null <<'HELPER_EOF'",
    helperScript,
    'HELPER_EOF',
    r'/usr/sbin/chown root:wheel "$HELPER"',
    r'/bin/chmod 0755 "$HELPER"',
    "/usr/bin/tee \"\$SUDOERS\" >/dev/null <<'SUDOERS_EOF'",
    sudoersScript,
    'SUDOERS_EOF',
    r'/usr/sbin/chown root:wheel "$SUDOERS"',
    r'/bin/chmod 0440 "$SUDOERS"',
    r'/usr/sbin/visudo -cf "$SUDOERS"',
    r'"$HELPER" --check shutdown 5',
    '',
  ].join('\n');
}

/// 用系统原生密码框提权执行安装脚本（Apple 官方机制，不走 System Events，
/// 因此不需要「自动化」TCC 授权；App 本身永远看不到密码）。
///
/// [scriptPath] 是 App 写好的临时脚本路径（建议 0600、随机名）。
SystemPowerCommand buildMacOsPowerInstallCommand(String scriptPath) {
  final escaped = scriptPath.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
  return SystemPowerCommand('/usr/bin/osascript', <String>[
    '-e',
    'do shell script "bash \\"$escaped\\"" with administrator privileges',
  ]);
}

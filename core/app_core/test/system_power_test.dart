import 'dart:io';

import 'package:dobuilder_app_core/app_core.dart';
import 'package:test/test.dart';

void main() {
  test('Windows 关机/重启带 /t 与注释，延迟夹到 5~600 秒', () {
    const exe = r'C:\Windows\System32\shutdown.exe';
    final shutdown = buildSystemPowerCommand(
      action: SystemPowerAction.shutdown,
      platform: 'windows',
      delaySeconds: 90,
      windowsShutdownPath: exe,
    )!;
    expect(shutdown.executable, exe);
    expect(shutdown.arguments, containsAll(<String>['/s', '/t', '90']));

    final restart = buildSystemPowerCommand(
      action: SystemPowerAction.restart,
      platform: 'windows',
      delaySeconds: 9999,
      windowsShutdownPath: exe,
    )!;
    expect(restart.arguments, containsAll(<String>['/r', '600']));

    final tooShort = buildSystemPowerCommand(
      action: SystemPowerAction.shutdown,
      platform: 'windows',
      delaySeconds: 0,
      windowsShutdownPath: exe,
    )!;
    expect(tooShort.arguments, containsAll(<String>['5']));
  });

  test('Linux 按分钟向上取整，macOS 用 AppleScript delay', () {
    final linux = buildSystemPowerCommand(
      action: SystemPowerAction.restart,
      platform: 'linux',
      delaySeconds: 90,
    )!;
    expect(linux.executable, 'shutdown');
    expect(linux.arguments, containsAll(<String>['-r', '+2']));

    final mac = buildSystemPowerCommand(
      action: SystemPowerAction.shutdown,
      platform: 'macos',
      delaySeconds: 45,
    )!;
    expect(mac.executable, 'osascript');
    expect(mac.arguments.join(' '), contains('delay 45'));
    expect(mac.arguments.join(' '), contains('shut down'));
  });

  test('macOS 电源探针只读，其他平台没有探针', () {
    final probe = buildSystemPowerProbeCommand(platform: 'macos');
    expect(probe, isNotNull);
    expect(probe!.executable, 'osascript');
    expect(probe.arguments.join(' '), contains('System Events'));
    expect(probe.arguments.join(' '), contains('get name'));
    expect(probe.arguments.join(' '), isNot(contains('shut down')));
    expect(buildSystemPowerProbeCommand(platform: 'windows'), isNull);
    expect(buildSystemPowerProbeCommand(platform: 'linux'), isNull);
  });

  test('锁屏/注销按平台返回，Linux 注销需要用户名', () {
    expect(
      buildSystemPowerCommand(
        action: SystemPowerAction.lock,
        platform: 'windows',
      )!.arguments,
      contains('user32.dll,LockWorkStation'),
    );
    expect(
      buildSystemPowerCommand(
        action: SystemPowerAction.lock,
        platform: 'macos',
      )!.arguments,
      contains('-suspend'),
    );
    expect(
      buildSystemPowerCommand(
        action: SystemPowerAction.lock,
        platform: 'linux',
      )!.arguments,
      contains('lock-session'),
    );
    expect(
      buildSystemPowerCommand(
        action: SystemPowerAction.logout,
        platform: 'linux',
        linuxUser: '',
      ),
      isNull,
    );
    expect(
      buildSystemPowerCommand(
        action: SystemPowerAction.logout,
        platform: 'linux',
        linuxUser: 'alice',
      )!.arguments,
      containsAll(<String>['terminate-user', 'alice']),
    );
  });

  test('取消：Windows / Linux 有命令，macOS 返回 null', () {
    final windows = buildSystemPowerCommand(
      action: SystemPowerAction.cancel,
      platform: 'windows',
      windowsShutdownPath: r'C:\Windows\System32\shutdown.exe',
    )!;
    expect(windows.arguments, contains('/a'));

    final linux = buildSystemPowerCommand(
      action: SystemPowerAction.cancel,
      platform: 'linux',
    )!;
    expect(linux.arguments, contains('-c'));

    expect(
      buildSystemPowerCommand(
        action: SystemPowerAction.cancel,
        platform: 'macos',
      ),
      isNull,
    );
  });

  test('未知平台返回 null', () {
    expect(
      buildSystemPowerCommand(
        action: SystemPowerAction.shutdown,
        platform: 'freebsd',
      ),
      isNull,
    );
    expect(
      buildSystemPowerCommand(
        action: SystemPowerAction.lock,
        platform: 'freebsd',
      ),
      isNull,
    );
  });

  group('MacOsPowerPermissionProbe 状态机', () {
    test('非 macOS 恒为 unsupported，且不执行命令', () async {
      var called = false;
      final probe = MacOsPowerPermissionProbe(
        platform: 'linux',
        runner: (_, __) async {
          called = true;
          return ProcessResult(0, 0, '', '');
        },
      );
      expect(await probe.probe(), MacOsPowerPermissionState.unsupported);
      expect(called, isFalse);
    });

    test('helper 不存在 → helperMissing，不执行 sudo', () async {
      var called = false;
      final probe = MacOsPowerPermissionProbe(
        platform: 'macos',
        fileExists: (_) => false,
        runner: (_, __) async {
          called = true;
          return ProcessResult(0, 0, '', '');
        },
      );
      expect(await probe.probe(), MacOsPowerPermissionState.helperMissing);
      expect(called, isFalse);
    });

    test('helper 存在 + sudo -n 自检通过 → ready', () async {
      final probe = MacOsPowerPermissionProbe(
        platform: 'macos',
        fileExists: (_) => true,
        runner: (exe, args) async {
          expect(exe, '/usr/bin/sudo');
          expect(args, <String>[
            '-n',
            kMacOsPowerHelperPath,
            '--check',
            'shutdown',
            '5',
          ]);
          return ProcessResult(0, 0, 'OK: shutdown in 5s (check only)', '');
        },
      );
      expect(await probe.probe(), MacOsPowerPermissionState.ready);
      expect((await probe.probe()).code, 'ready');
    });

    test('helper 存在但 sudo -n 失败 → sudoDenied；命令抛错也归 sudoDenied', () async {
      final denied = MacOsPowerPermissionProbe(
        platform: 'macos',
        fileExists: (_) => true,
        runner: (_, __) async =>
            ProcessResult(0, 1, '', 'a password is required'),
      );
      final deniedState = await denied.probe();
      expect(deniedState, MacOsPowerPermissionState.sudoDenied);
      expect(deniedState.code, 'sudo_denied');

      final thrown = MacOsPowerPermissionProbe(
        platform: 'macos',
        fileExists: (_) => true,
        runner: (_, __) => throw ProcessException('sudo', <String>[]),
      );
      expect(await thrown.probe(), MacOsPowerPermissionState.sudoDenied);
    });
  });

  test('内置安装脚本含 helper 与 sudoers heredoc，形状正确', () {
    final script = buildMacOsPowerHelperInstallScript();
    expect(script, contains("<<'HELPER_EOF'"));
    expect(script, contains("<<'SUDOERS_EOF'"));
    expect(script, contains('visudo -cf'));
    expect(script, contains('NOPASSWD: DOBUILDER_POWER'));
    expect(script, contains('--check shutdown 5'));
  });

  test('安装命令用 osascript 提权，带 administrator privileges', () {
    final cmd = buildMacOsPowerInstallCommand('/tmp/x.sh');
    expect(cmd.executable, '/usr/bin/osascript');
    expect(cmd.arguments.first, '-e');
    expect(cmd.arguments.last, contains('with administrator privileges'));
    expect(cmd.arguments.last, contains('"bash \\"/tmp/x.sh\\""'));
  });
}

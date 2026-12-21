import 'dart:io';

import 'package:dobuilder_app_kit/services/chat/system_power.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<String> calls;
  late ProcessResult next;

  Future<ProcessResult> runner(
    String executable,
    List<String> arguments,
  ) async {
    calls.add('$executable ${arguments.join(' ')}');
    return next;
  }

  setUp(() {
    calls = <String>[];
    next = ProcessResult(0, 0, '', '');
  });

  SystemPowerController build({
    String platform = 'windows',
    String? windowsShutdownPath = r'C:\Windows\System32\shutdown.exe',
    bool powerHelper = false,
    Future<void> Function(Duration duration)? delayWaiter,
  }) => SystemPowerController(
    runner: runner,
    platform: platform,
    windowsShutdownPath: windowsShutdownPath,
    clock: () => DateTime(2026, 12, 13, 21, 0, 0),
    powerHelperExists: (_) => powerHelper,
    delayWaiter: delayWaiter,
  );

  test('Windows 关机带 /s /t 与注释，回执给出可撤销的预计时刻', () async {
    final result = await build().execute(
      action: SystemPowerAction.shutdown,
      delaySeconds: 90,
    );

    expect(result.ok, isTrue);
    expect(result.cancellable, isTrue);
    expect(result.scheduledAt, DateTime(2026, 12, 13, 21, 1, 30));
    expect(calls.single, contains(r'C:\Windows\System32\shutdown.exe'));
    expect(calls.single, contains('/s'));
    expect(calls.single, contains('/t 90'));
    expect(result.toJson()['ok'], isTrue);
  });

  test('Windows 重启用 /r；延迟夹到 5~600 秒', () async {
    final restart = await build().execute(
      action: SystemPowerAction.restart,
      delaySeconds: 9999,
    );
    expect(restart.ok, isTrue);
    expect(calls.single, contains('/r'));
    expect(calls.single, contains('/t 600'));

    final tooShort = await build().execute(
      action: SystemPowerAction.shutdown,
      delaySeconds: 0,
    );
    expect(tooShort.ok, isTrue);
    expect(calls.last, contains('/t 5'));
  });

  test('Windows 撤销走 shutdown /a，没有排期时给出人话', () async {
    final cancelled = await build().cancel();
    expect(cancelled.ok, isTrue);
    expect(calls.single, contains('/a'));

    next = ProcessResult(0, 1116, '', '无法中止系统关机，因为没有进行中的关机操作。');
    final nothing = await build().cancel();
    expect(nothing.ok, isFalse);
    expect(nothing.message, contains('没有已排期'));
  });

  test('系统拒绝时把 stderr 带回回执', () async {
    next = ProcessResult(0, 5, '', '拒绝访问。');
    final result = await build().execute(
      action: SystemPowerAction.shutdown,
      delaySeconds: 30,
    );

    expect(result.ok, isFalse);
    expect(result.exitCode, 5);
    expect(result.message, contains('拒绝访问'));
  });

  test('Linux 按分钟向上取整，撤销走 shutdown -c', () async {
    final power = build(platform: 'linux');
    final result = await power.execute(
      action: SystemPowerAction.shutdown,
      delaySeconds: 90,
    );
    expect(result.ok, isTrue);
    expect(calls.single, contains('-h +2'));

    await power.cancel();
    expect(calls.last, contains('shutdown -c'));

    next = ProcessResult(
      0,
      1,
      '',
      'Failed to power off system via logind: 交互式认证',
    );
    final denied = await build(platform: 'linux')
        .execute(action: SystemPowerAction.restart, delaySeconds: 10);
    expect(denied.ok, isFalse);
    expect(denied.message, contains('root'));
  });

  test('macOS 没有电源 helper 时先探 System Events 权限，再由分身计时后前台触发', () async {
    final power = build(platform: 'macos', delayWaiter: (Duration _) async {});
    final result = await power.execute(
      action: SystemPowerAction.restart,
      delaySeconds: 45,
    );

    expect(result.ok, isTrue);
    expect(result.cancellable, isFalse);
    expect(result.scheduledAt, DateTime(2026, 12, 13, 21, 0, 45));
    expect(calls.first, contains('get name'));
    // 排期到点后才执行，且脚本里不带 delay（延迟由进程计时）。
    await Future<void>.delayed(Duration.zero);
    expect(calls.last, contains('osascript'));
    expect(calls.last, contains('restart'));
    expect(calls.last, isNot(contains('delay 45')));

    final cancel = await power.cancel();
    expect(cancel.ok, isFalse);
    expect(cancel.message, contains('macOS'));
  });

  test('macOS 已装电源 helper 时走 sudo -n，不依赖 AppleScript', () async {
    final power = build(platform: 'macos', powerHelper: true);
    final result = await power.execute(
      action: SystemPowerAction.shutdown,
      delaySeconds: 30,
    );

    expect(result.ok, isTrue);
    expect(result.cancellable, isFalse);
    expect(calls.single, contains('/usr/bin/sudo -n'));
    expect(calls.single, contains('dobuilder-power shutdown 30'));
    expect(calls.any((call) => call.contains('get name')), isFalse);
  });

  test('macOS 电源 helper 失败时把 sudo 错误如实带回回执', () async {
    next = ProcessResult(0, 1, '', 'sudo: a password is required');
    final power = build(platform: 'macos', powerHelper: true);
    final result = await power.execute(
      action: SystemPowerAction.shutdown,
      delaySeconds: 15,
    );

    expect(result.ok, isFalse);
    expect(result.message, contains('helper'));
    expect(result.message, contains('a password is required'));
    expect(result.scheduledAt, isNull);
  });

  test('macOS 自动化权限被拒时不排期，并提示去授权', () async {
    next = ProcessResult(
      0,
      1,
      '',
      'execution error: Not authorized to send Apple events to System Events. (-1743)',
    );
    final power = build(platform: 'macos', delayWaiter: (Duration _) async {});
    final result = await power.execute(
      action: SystemPowerAction.shutdown,
      delaySeconds: 60,
    );

    expect(result.ok, isFalse);
    expect(result.message, contains('自动化'));
    expect(result.message, contains('System Events'));
    expect(result.scheduledAt, isNull);
    expect(calls.single, contains('get name'));
  });

  test('锁屏走各平台的系统命令，不参与延迟与撤销', () async {
    final windows = await build().execute(action: SystemPowerAction.lock);
    expect(windows.ok, isTrue);
    expect(calls.single, contains('LockWorkStation'));

    final mac = await build(platform: 'macos')
        .execute(action: SystemPowerAction.lock);
    expect(mac.ok, isTrue);
    expect(calls.last, contains('CGSession -suspend'));

    final linux = await build(platform: 'linux')
        .execute(action: SystemPowerAction.lock);
    expect(linux.ok, isTrue);
    expect(calls.last, contains('loginctl lock-session'));
  });

  test('macOS 注销先探 System Events 权限，失败时带回系统错误与平台提示', () async {
    var call = 0;
    final power = SystemPowerController(
      platform: 'macos',
      clock: () => DateTime(2026, 12, 13, 21, 0, 0),
      powerHelperExists: (_) => false,
      runner: (executable, arguments) async {
        calls.add('$executable ${arguments.join(' ')}');
        call += 1;
        if (call == 1) {
          return ProcessResult(0, 0, 'System Events', '');
        }
        return ProcessResult(0, 1, '', 'not authorized');
      },
    );
    final result = await power.execute(action: SystemPowerAction.logout);

    expect(result.ok, isFalse);
    expect(result.message, contains('自动化'));
    expect(calls.length, 2);
    expect(calls.last, contains('log out'));
  });

  test('未知平台直接拒绝，不执行任何命令', () async {
    final result = await build(platform: 'freebsd')
        .execute(action: SystemPowerAction.shutdown);
    expect(result.ok, isFalse);
    expect(result.code, 'unsupported_platform');
    expect(result.message, contains('不支持'));
    expect(calls, isEmpty);
  });

  test('结果码随回执下发，调用方不必匹配中文文案', () {
    const scheduled = SystemPowerResult(
      ok: true,
      code: 'scheduled',
      message: '已安排',
    );
    expect(scheduled.toJson()['code'], 'scheduled');
    const legacy = SystemPowerResult(ok: true, message: '已安排');
    expect(legacy.toJson().containsKey('code'), isFalse);
  });
}

import 'package:dobuilder_app_kit/services/desktop_notification_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('macOS 用 osascript，正文与标题都做 AppleScript 转义', () {
    final command = desktopNotificationCommand(
      title: '日记提醒',
      body: '他说 "该写日记了"',
      platform: 'macos',
    );
    expect(command, isNotNull);
    expect(command!.executable, 'osascript');
    expect(command.arguments.first, '-e');
    expect(
      command.arguments.last,
      'display notification "他说 \\"该写日记了\\"" with title "日记提醒"',
    );
  });

  test('Linux 用 notify-send，标题与正文分成两个参数', () {
    final command = desktopNotificationCommand(
      title: '构建失败',
      body: '#57 未通过',
      platform: 'linux',
    );
    expect(command!.executable, 'notify-send');
    expect(command.arguments, ['构建失败', '#57 未通过']);
  });

  test('Windows 用 PowerShell 弹 toast，并先登记 AppUserModelID', () {
    final command = desktopNotificationCommand(
      title: '日记提醒',
      body: "该写日记了 'quoted'",
      platform: 'windows',
    );
    expect(command!.executable, 'powershell');
    expect(command.arguments, contains('-NoProfile'));
    final script = command.arguments.last;
    expect(script, contains(kWindowsNotificationAppId));
    expect(script, contains('AppUserModelId'));
    expect(script, contains('ToastNotificationManager'));
    // 单引号按 PowerShell 规则转义成两个单引号，脚本不会被正文截断。
    expect(script, contains("'该写日记了 ''quoted'''"));
  });

  test('不支持的平台返回 null，调用方降级到托盘提示', () {
    expect(
      desktopNotificationCommand(title: 't', body: 'b', platform: 'fuchsia'),
      isNull,
    );
  });
}

import 'dart:async';
import 'dart:io';

import '../managed_app.dart';
import 'installer_handler.dart';

/// POSIX shell 单引号字符串，供 AppleScript 里的 shell 命令使用。
String shQuote(String value) => "'${value.replaceAll("'", "'\\''")}'";

/// AppleScript 双引号字符串转义。
String asQuote(String value) =>
    '"${value.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';

/// macOS 磁盘镜像（dmg）：挂载后把 .app 复制到 /Applications。
class MacDmgInstaller extends InstallerHandler {
  const MacDmgInstaller();

  @override
  String get id => 'macos.dmg';

  @override
  String get platformKey => AppPlatforms.mac64;

  @override
  Set<String> get extensions => const <String>{'dmg'};

  @override
  List<String> get defaultArgs => const <String>[];

  @override
  Future<InstallerRunResult> run(InstallerRunRequest request) async {
    final mountDir = await Directory.systemTemp.createTemp('dobuilder_dmg_');
    final attachCommand =
        'yes | hdiutil attach'
        ' -nobrowse -readonly'
        ' -mountpoint ${shQuote(mountDir.path)}'
        ' ${shQuote(request.installerPath)}';
    try {
      // 部分官方 dmg 内嵌许可协议（SLA）：无 GUI 会话时无法弹出「Agree」，
      // hdiutil 会直接报 `attach canceled`。用 yes 持续向 stdin 喂 Y 自动应答；
      // hdiutil 退出后 yes 收到 SIGPIPE 结束，管线退出码即 hdiutil 的退出码。
      final attach = await Process.run('/bin/sh', <String>[
        '-c',
        attachCommand,
      ]).timeout(const Duration(minutes: 1));
      if (attach.exitCode != 0) {
        final stderr = '${attach.stderr}'.trim();
        final error = stderr.isNotEmpty
            ? stderr
            : '${attach.stdout}'.trim(); // hdiutil 有时只往 stdout 写原因
        return InstallerRunResult.failure(
          '挂载 dmg 失败（退出码 ${attach.exitCode}）：$error',
        );
      }
      final appDir = Directory(mountDir.path)
          .listSync()
          .whereType<Directory>()
          .where((dir) => dir.path.toLowerCase().endsWith('.app'))
          .firstOrNull;
      if (appDir == null) {
        return InstallerRunResult.failure('安装包里没有找到 .app，请改用安装向导');
      }
      var copy = await Process.run('cp', <String>[
        '-R',
        appDir.path,
        '/Applications/',
      ]);
      if (copy.exitCode != 0) {
        // /Applications 需要管理员权限时走一次系统授权。
        final command = 'cp -R ${shQuote(appDir.path)} /Applications/';
        final script =
            'do shell script ${asQuote(command)} with administrator privileges';
        copy = await Process.run('osascript', <String>['-e', script]);
      }
      if (copy.exitCode != 0) {
        final error = '${copy.stderr}'.trim();
        return InstallerRunResult.failure('复制到「应用程序」失败：$error');
      }
      return const InstallerRunResult(ok: true);
    } finally {
      await Process.run('hdiutil', <String>['detach', mountDir.path, '-force']);
      try {
        await mountDir.delete(recursive: true);
      } catch (_) {
        // 临时目录删不掉不影响安装结果。
      }
    }
  }
}

/// macOS 系统安装包（pkg）：交给 installer 并提权。
class MacPkgInstaller extends InstallerHandler {
  const MacPkgInstaller();

  @override
  String get id => 'macos.pkg';

  @override
  String get platformKey => AppPlatforms.mac64;

  @override
  Set<String> get extensions => const <String>{'pkg'};

  @override
  List<String> get defaultArgs => const <String>[];

  @override
  Future<InstallerRunResult> run(InstallerRunRequest request) async {
    final command =
        '/usr/sbin/installer -pkg ${shQuote(request.installerPath)} -target /';
    final script =
        'do shell script ${asQuote(command)} with administrator privileges';
    final ProcessResult result;
    try {
      result = await Process.run('osascript', <String>[
        '-e',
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
}

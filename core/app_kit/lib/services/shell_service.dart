import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

class ShellException implements Exception {
  const ShellException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 调用系统外壳（文件管理器、终端）打开本地目录。
///
/// 不内置终端，而是交给系统：Windows 优先使用 Windows Terminal，未安装时
/// 回退到 cmd；macOS 交给 Finder 与 Terminal。
class ShellService {
  const ShellService();

  /// 在文件管理器中打开目录。
  Future<void> openDirectory(String path) async {
    await _ensureDirectory(path);
    if (Platform.isMacOS) {
      await _start('open', [path], workingDirectory: path);
      return;
    }
    await _start('explorer.exe', [path], workingDirectory: path);
  }

  /// 在文件管理器中定位并选中文件。
  Future<void> revealFile(String path) async {
    final normalized = p.normalize(p.absolute(path));
    if (!await File(normalized).exists()) {
      throw ShellException('文件不存在或已被移动：$normalized');
    }
    if (Platform.isMacOS) {
      await _start('open', [
        '-R',
        normalized,
      ], workingDirectory: File(normalized).parent.path);
      return;
    }
    await _start('explorer.exe', [
      '/select,',
      normalized,
    ], workingDirectory: File(normalized).parent.path);
  }

  /// 在工程目录位置打开一个命令行窗口。
  Future<void> openTerminal(String path) async {
    await _ensureDirectory(path);

    if (Platform.isMacOS) {
      // `open -a Terminal <目录>` 会让终端直接落在该目录。
      await _start('open', ['-a', 'Terminal', path], workingDirectory: path);
      return;
    }

    final windowsTerminal = _windowsTerminalPath();
    if (windowsTerminal != null) {
      try {
        await _start(windowsTerminal, ['-d', path], workingDirectory: path);
        return;
      } on ShellException {
        // Windows Terminal 启动失败时回退到 cmd。
      }
    }

    // start 会新开一个控制台窗口；workingDirectory 让新窗口直接停在工程目录。
    await _start('cmd.exe', [
      '/c',
      'start',
      '',
      'cmd.exe',
    ], workingDirectory: path);
  }

  /// 打开一个路径：目录交给文件管理器，可执行文件直接启动，
  /// 其他文件交给系统默认关联程序。
  Future<void> openPath(String path) async {
    final normalized = p.normalize(p.absolute(path));
    if (await Directory(normalized).exists()) {
      await openDirectory(normalized);
      return;
    }
    final file = File(normalized);
    if (!await file.exists()) {
      throw ShellException('文件不存在或已被移动：$normalized');
    }
    if (Platform.isMacOS) {
      await _start('open', [normalized], workingDirectory: file.parent.path);
      return;
    }
    if (p.extension(normalized).toLowerCase() == '.exe') {
      try {
        await Process.start(
          normalized,
          const [],
          workingDirectory: file.parent.path,
          mode: ProcessStartMode.detached,
        );
        return;
      } on ProcessException catch (error) {
        throw ShellException('无法启动：${error.message}');
      }
    }
    await _start('explorer.exe', [
      normalized,
    ], workingDirectory: file.parent.path);
  }

  /// 用系统默认浏览器打开网址（供「访问本地网页」等能力使用）。
  Future<void> openUrl(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.scheme.isEmpty) {
      throw ShellException('无效网址：$url');
    }
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched) {
      throw ShellException('无法打开网址：$url');
    }
  }

  Future<void> _ensureDirectory(String path) async {
    if (!await Directory(path).exists()) {
      throw const ShellException('目录不存在或已被移动');
    }
  }

  String? _windowsTerminalPath() {
    final localAppData = Platform.environment['LOCALAPPDATA'];
    if (localAppData == null || localAppData.isEmpty) {
      return null;
    }
    final candidate = File(
      p.join(localAppData, 'Microsoft', 'WindowsApps', 'wt.exe'),
    );
    return candidate.existsSync() ? candidate.path : null;
  }

  Future<void> _start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  }) async {
    try {
      await Process.start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        mode: ProcessStartMode.detached,
      );
    } on ProcessException catch (error) {
      throw ShellException('无法启动命令行：${error.message}');
    }
  }
}

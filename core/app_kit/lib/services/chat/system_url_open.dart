import 'dart:io';

/// 打开一条网址的结果，直接序列化进 `system.open_url` 的工具回执。
class SystemUrlOpenResult {
  const SystemUrlOpenResult({
    required this.ok,
    required this.message,
    this.command = '',
    this.exitCode,
  });

  final bool ok;
  final String message;
  final String command;
  final int? exitCode;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'ok': ok,
    'message': message,
    if (command.isNotEmpty) 'command': command,
    if (exitCode != null) 'exitCode': exitCode,
  };
}

/// 用默认浏览器打开网址。
///
/// 只允许 `http` / `https` / `mailto`：不接受 `file:`（读本地文件）、
/// `javascript:` / `data:`（在浏览器里执行脚本）或其他自定义 scheme。
/// 命令与平台分支集中在这里，[runner] 与 [platform] 可注入，测试不会真开浏览器。
class SystemUrlOpener {
  SystemUrlOpener({
    Future<ProcessResult> Function(String executable, List<String> arguments)?
    runner,
    String? platform,
  }) : _runner = runner ?? _runProcess,
       _platform = platform ?? Platform.operatingSystem;

  static const int maxUrlLength = 2048;

  /// 允许的协议白名单；新增协议要同时评估它能触发的本机行为。
  static const Set<String> allowedSchemes = <String>{'http', 'https', 'mailto'};

  final Future<ProcessResult> Function(
    String executable,
    List<String> arguments,
  )
  _runner;
  final String _platform;

  static Future<ProcessResult> _runProcess(
    String executable,
    List<String> arguments,
  ) => Process.run(executable, arguments);

  /// 校验网址；返回给用户看的错误，null 表示通过。
  static String? validate(String raw) {
    final url = raw.trim();
    if (url.isEmpty) {
      return '请提供要打开的网址';
    }
    if (url.length > maxUrlLength) {
      return '网址最多 $maxUrlLength 个字符';
    }
    if (RegExp(r'\s').hasMatch(url)) {
      return '网址不能包含空白字符';
    }
    final uri = Uri.tryParse(url);
    if (uri == null) {
      return '不是有效的网址';
    }
    final scheme = uri.scheme.toLowerCase();
    if (!allowedSchemes.contains(scheme)) {
      return '只支持 http / https / mailto 链接，不能打开本地文件或执行命令';
    }
    if ((scheme == 'http' || scheme == 'https') && uri.host.isEmpty) {
      return '网址缺少域名';
    }
    if (scheme == 'mailto' && uri.path.isEmpty) {
      return 'mailto 链接缺少收件人';
    }
    return null;
  }

  Future<SystemUrlOpenResult> open(String raw) async {
    final error = validate(raw);
    if (error != null) {
      return SystemUrlOpenResult(ok: false, message: error);
    }
    final url = raw.trim();
    final (executable, arguments) = switch (_platform) {
      'windows' => (
        'rundll32.exe',
        <String>['url.dll,FileProtocolHandler', url],
      ),
      'macos' => ('open', <String>[url]),
      'linux' => ('xdg-open', <String>[url]),
      _ => ('', const <String>[]),
    };
    if (executable.isEmpty) {
      return SystemUrlOpenResult(ok: false, message: '当前平台（$_platform）不支持打开网址');
    }
    final commandText = '$executable ${arguments.join(' ')}';
    try {
      final result = await _runner(
        executable,
        arguments,
      ).timeout(const Duration(seconds: 15));
      if (result.exitCode != 0) {
        final detail = '${result.stderr}'.trim().isEmpty
            ? '${result.stdout}'.trim()
            : '${result.stderr}'.trim();
        return SystemUrlOpenResult(
          ok: false,
          message:
              '系统拒绝了打开网址${detail.isEmpty ? '（退出码 ${result.exitCode}）' : '：$detail'}',
          command: commandText,
          exitCode: result.exitCode,
        );
      }
      return SystemUrlOpenResult(
        ok: true,
        message: '已交给默认浏览器打开',
        command: commandText,
        exitCode: result.exitCode,
      );
    } catch (error) {
      return SystemUrlOpenResult(
        ok: false,
        message: '打开网址失败：$error',
        command: commandText,
      );
    }
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 桌面主终端 / 分身模式的 `runtime.shell` 执行器。
///
/// 与 worker daemon 的 `runtime.shell` 保持同一口径：脚本在 daemon 所在系统
/// 用户身份下执行，不提供提权；`cwd` 必须落在允许的根目录内；输出各 64 KB
/// 截断；解释器按平台默认（Windows pwsh→powershell→cmd，macOS zsh，Linux bash）。
const int kBotShellMaxScriptBytes = 64 * 1024;
const int kBotShellMaxOutputChars = 64 * 1024;
const int kBotShellDefaultTimeoutMs = 180 * 1000;
const int kBotShellMaxTimeoutMs = 30 * 60 * 1000;

/// 执行一段 shell 脚本，返回与 daemon 一致的 JSON 文本。
///
/// 校验失败不抛异常：返回 `{ok:false, reason, message}`，让聊天回执能直接展示。
Future<String> runBotShell({
  required String script,
  required String defaultCwd,
  required List<String> allowedRoots,
  String requestedCwd = '',
  String requestedInterpreter = '',
  int? timeoutMs,
}) async {
  final source = script.trim();
  if (source.isEmpty) {
    return _error('invalid_argument', 'script 不能为空');
  }
  if (utf8.encode(source).length > kBotShellMaxScriptBytes) {
    return _error('invalid_argument', '脚本超过上限（$kBotShellMaxScriptBytes 字节）');
  }

  final roots = _normalizeRoots(<String>[...allowedRoots, defaultCwd]);
  if (roots.isEmpty) {
    return _error('policy_denied', '没有可用的工作目录');
  }
  final rawCwd = requestedCwd.trim();
  final cwd = _resolvePath(
    rawCwd.isEmpty ? defaultCwd : rawCwd,
    base: defaultCwd,
  );
  if (cwd == null || !_withinAny(cwd, roots)) {
    return _error(
      'policy_denied',
      'cwd 不在允许的目录内：${rawCwd.isEmpty ? defaultCwd : rawCwd}',
    );
  }

  final candidates = _resolveInterpreters(requestedInterpreter);
  if (candidates.isEmpty) {
    return _error('invalid_argument', '解释器不在本机白名单内：$requestedInterpreter');
  }

  final effectiveTimeout = (timeoutMs ?? kBotShellDefaultTimeoutMs).clamp(
    1000,
    kBotShellMaxTimeoutMs,
  );

  final startedAt = DateTime.now();
  Process? process;
  var interpreter = candidates.first;
  Object? lastError;
  for (final candidate in candidates) {
    try {
      process = await Process.start(
        candidate,
        _commandArgs(candidate, source),
        workingDirectory: cwd,
        runInShell: false,
        environment: _sanitizedEnvironment(),
      );
      interpreter = candidate;
      break;
    } catch (error) {
      lastError = error;
    }
  }
  if (process == null) {
    return _error('unavailable', '启动 shell 失败：$lastError');
  }

  final stdoutBuffer = StringBuffer();
  final stderrBuffer = StringBuffer();
  var truncated = false;

  void append(StringBuffer buffer, String chunk) {
    final remaining = kBotShellMaxOutputChars - buffer.length;
    if (remaining <= 0) {
      truncated = true;
      return;
    }
    if (chunk.length <= remaining) {
      buffer.write(chunk);
      return;
    }
    buffer.write(chunk.substring(0, remaining));
    truncated = true;
  }

  final outDone = process.stdout
      .transform(utf8.decoder)
      .listen((chunk) => append(stdoutBuffer, chunk))
      .asFuture<void>();
  final errDone = process.stderr
      .transform(utf8.decoder)
      .listen((chunk) => append(stderrBuffer, chunk))
      .asFuture<void>();

  try {
    final exitCode = await process.exitCode.timeout(
      Duration(milliseconds: effectiveTimeout),
    );
    await Future.wait(<Future<void>>[outDone, errDone]);
    final durationMs = DateTime.now().difference(startedAt).inMilliseconds;
    return jsonEncode(<String, Object?>{
      'ok': exitCode == 0,
      'exitCode': exitCode,
      'stdout': stdoutBuffer.toString(),
      'stderr': stderrBuffer.toString(),
      if (truncated) 'truncated': true,
      'cwd': cwd,
      'interpreter': interpreter,
      'durationMs': durationMs,
    });
  } on TimeoutException {
    process.kill(ProcessSignal.sigkill);
    return _error('timeout', 'shell 命令超时（${effectiveTimeout}ms）');
  } finally {
    process.kill();
  }
}

List<String> _resolveInterpreters(String requested) {
  final defaults = _platformInterpreters();
  final raw = requested.trim();
  if (raw.isEmpty) {
    return defaults;
  }
  return defaults.contains(raw) ? <String>[raw] : const <String>[];
}

List<String> _platformInterpreters() {
  if (Platform.isWindows) {
    return const <String>['pwsh', 'powershell', 'cmd'];
  }
  if (Platform.isMacOS) {
    return const <String>['zsh', 'bash', 'sh'];
  }
  return const <String>['bash', 'sh'];
}

List<String> _commandArgs(String interpreter, String script) {
  final name = interpreter.toLowerCase();
  if (name == 'cmd' || name == 'cmd.exe') {
    return <String>['/c', script];
  }
  if (name == 'powershell' ||
      name == 'powershell.exe' ||
      name == 'pwsh' ||
      name == 'pwsh.exe') {
    return <String>['-NoProfile', '-NonInteractive', '-Command', script];
  }
  return <String>['-c', script];
}

Map<String, String> _sanitizedEnvironment() {
  final names = Platform.isWindows
      ? const <String>[
          'PATH',
          'PATHEXT',
          'SYSTEMROOT',
          'SYSTEMDRIVE',
          'WINDIR',
          'COMSPEC',
          'TEMP',
          'TMP',
          'USERPROFILE',
          'HOMEDRIVE',
          'HOMEPATH',
          'LOCALAPPDATA',
          'APPDATA',
          'NUMBER_OF_PROCESSORS',
        ]
      : const <String>['PATH', 'HOME', 'LANG', 'LC_ALL', 'TERM', 'TMPDIR'];
  final env = <String, String>{};
  for (final name in names) {
    final value = Platform.environment[name];
    if (value != null && value.isNotEmpty) {
      env[name] = value;
    }
  }
  return env;
}

List<String> _normalizeRoots(Iterable<String> values) {
  final roots = <String>[];
  for (final value in values) {
    final root = _resolvePath(value, base: value);
    if (root == null) {
      continue;
    }
    if (!roots.contains(root)) {
      roots.add(root);
    }
  }
  return roots;
}

String? _resolvePath(String raw, {required String base}) {
  final value = raw.trim();
  if (value.isEmpty) {
    return null;
  }
  try {
    final absolute = p.isAbsolute(value)
        ? p.normalize(value)
        : p.normalize(p.join(p.absolute(base), value));
    return p.normalize(p.absolute(absolute));
  } on ArgumentError {
    return null;
  }
}

bool _withinAny(String path, List<String> roots) {
  for (final root in roots) {
    if (p.equals(root, path) || p.isWithin(root, path)) {
      return true;
    }
  }
  return false;
}

String _error(String reason, String message) => jsonEncode(<String, Object?>{
  'ok': false,
  'reason': reason,
  'message': message,
});

import 'dart:io';

import 'package:path/path.dart' as p;

/// Hub daemon 日志：文件按大小轮转（默认 2 MB，只保留一份 `.previous`），可选同时写控制台。
///
/// 写入失败（磁盘满/权限）不抛异常，避免日志故障拖垮 daemon。
class HubLogger {
  HubLogger({
    File? file,
    this.console = false,
    this.maxBytes = 2 * 1024 * 1024,
    DateTime Function()? clock,
  }) : file = file,
       _clock = clock ?? DateTime.now;

  final File? file;
  final bool console;
  final int maxBytes;
  final DateTime Function() _clock;
  bool _closed = false;

  File get _previousFile {
    final current = file!;
    return File(p.join(current.parent.path, 'hub.previous.log'));
  }

  void debug(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    _log('DEBUG', tag, message, error: error, stackTrace: stackTrace);
  }

  void info(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    _log('INFO', tag, message, error: error, stackTrace: stackTrace);
  }

  void warn(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    _log('WARN', tag, message, error: error, stackTrace: stackTrace);
  }

  void error(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    _log('ERROR', tag, message, error: error, stackTrace: stackTrace);
  }

  void _log(
    String level,
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    if (_closed) {
      return;
    }
    final now = _clock();
    final line = '${_formatTimestamp(now)} [$level] [$tag] $message';
    final buffer = StringBuffer(line);
    if (error != null) {
      buffer.write('\n    error: $error');
    }
    if (stackTrace != null) {
      final lines = stackTrace.toString().trimRight().split('\n');
      for (final entry in lines.take(16)) {
        buffer.write('\n    $entry');
      }
    }
    final text = '${buffer.toString()}\n';
    if (console) {
      try {
        if (level == 'ERROR' || level == 'WARN') {
          stderr.write(text);
        } else {
          stdout.write(text);
        }
      } catch (_) {
        // 控制台不可用时忽略。
      }
    }
    final target = file;
    if (target == null) {
      return;
    }
    try {
      target.parent.createSync(recursive: true);
      _rotateIfNeeded(target, text.length);
      target.writeAsStringSync(text, mode: FileMode.append, flush: true);
    } catch (_) {
      // 日志写失败不影响 daemon 主流程。
    }
  }

  void _rotateIfNeeded(File target, int incomingBytes) {
    if (!target.existsSync()) {
      return;
    }
    final length = target.lengthSync();
    if (length == 0 || length + incomingBytes <= maxBytes) {
      return;
    }
    final previous = _previousFile;
    try {
      if (previous.existsSync()) {
        previous.deleteSync();
      }
      target.renameSync(previous.path);
    } catch (_) {
      // 轮转失败（例如 Windows 文件被占用）时继续追加当前文件。
    }
  }

  void close() {
    _closed = true;
  }

  static String _formatTimestamp(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    String three(int value) => value.toString().padLeft(3, '0');
    return '${time.year.toString().padLeft(4, '0')}-${two(time.month)}-'
        '${two(time.day)} ${two(time.hour)}:${two(time.minute)}:'
        '${two(time.second)}.${three(time.millisecond)}';
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

class AppLogger {
  AppLogger._();

  static final AppLogger instance = AppLogger._();

  static const int _maxRecentLines = 800;
  static const int _maxFileBytes = 2 * 1024 * 1024;

  File? _file;
  final List<String> _recent = [];
  bool _writeFailureReported = false;

  /// 轮转历史保留份数：`dobuilder.log` 之外再留 [值] 份 `.N.log`。
  static const int _maxRotatedFiles = 3;

  bool get isReady => _file != null;

  String? get filePath => _file?.path;

  String? get directoryPath => _file?.parent.path;

  Future<void> init(Directory dataDirectory) async {
    try {
      final directory = Directory(p.join(dataDirectory.path, 'logs'));
      await directory.create(recursive: true);
      var file = File(p.join(directory.path, 'dobuilder.log'));
      if (await file.exists() && await file.length() > _maxFileBytes) {
        await _rotateLogs(directory);
        file = File(p.join(directory.path, 'dobuilder.log'));
      }
      _writeFailureReported = false;
      _file = file;
      await file.create(recursive: true);
      // init 之前（单实例检测、次实例转发等）的记录只留在内存里，补写进
      // 文件，避免排查启动问题时丢掉最关键的几行。
      if (_recent.isNotEmpty) {
        try {
          final buffered = _recent.join('\n');
          await file.writeAsString(
            '$buffered\n',
            mode: FileMode.append,
            flush: true,
          );
        } catch (_) {
          // 补写失败不影响后续日志写入。
        }
      }
      info('AppLogger', '日志已启动：${file.path}');
    } catch (error, stackTrace) {
      _file = null;
      _write(
        'WARN',
        'AppLogger',
        '日志文件初始化失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void debug(String tag, String message) {
    _write('DEBUG', tag, message);
  }

  void info(String tag, String message) {
    _write('INFO', tag, message);
  }

  void warn(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    _write('WARN', tag, message, error: error, stackTrace: stackTrace);
  }

  void error(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    _write('ERROR', tag, message, error: error, stackTrace: stackTrace);
  }

  String recentText({int maxLines = 500}) {
    if (_recent.isEmpty) {
      return '(本次运行暂无日志)';
    }
    final start = _recent.length > maxLines ? _recent.length - maxLines : 0;
    return _recent.skip(start).join('\n');
  }

  Future<String> readTail({int maxChars = 40000}) async {
    final file = _file;
    if (file == null || !await file.exists()) {
      return recentText();
    }
    try {
      final length = await file.length();
      final reader = await file.open();
      try {
        final start = length > maxChars ? length - maxChars : 0;
        await reader.setPosition(start);
        final bytes = await reader.read(length - start);
        final text = utf8.decode(bytes, allowMalformed: true);
        return start > 0 ? '…（仅显示最近部分）\n$text' : text;
      } finally {
        await reader.close();
      }
    } catch (error) {
      return '${recentText()}\n\n读取日志文件失败：$error';
    }
  }

  void _write(
    String level,
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    final now = DateTime.now();
    final buffer = StringBuffer()
      ..write('${_stamp(now)} [$level] [$tag] $message');

    if (error != null) {
      buffer
        ..writeln()
        ..write('    error: $error');
    }
    if (stackTrace != null) {
      for (final line in stackTrace.toString().split('\n').take(16)) {
        if (line.trim().isEmpty) {
          continue;
        }
        buffer
          ..writeln()
          ..write('    $line');
      }
    }

    final line = buffer.toString();
    _recent.add(line);
    if (_recent.length > _maxRecentLines) {
      _recent.removeRange(0, _recent.length - _maxRecentLines);
    }

    final file = _file;
    if (file != null) {
      try {
        file.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
      } catch (error) {
        // 写入失败时仍保留内存日志、不影响主流程，但必须在 stderr 留痕：
        // 否则磁盘满 / 权限变化时用户以为在记日志，实际一个字都没落盘。
        // _writeFailureReported 防止刷屏：每条日志都失败时只报一次。
        if (!_writeFailureReported) {
          _writeFailureReported = true;
          stderr.writeln('[DoBuilder][AppLogger] 日志写入失败，本次运行仅保留内存日志：$error');
        }
      }
    }

    if (kDebugMode) {
      debugPrint(line);
    }
  }

  /// 轮转日志：`dobuilder.log` → `dobuilder.previous.log` → `.2.log` → `.3.log`。
  ///
  /// 保留 [_maxRotatedFiles] 份历史（含 previous），最旧的一份被覆盖。
  /// 第一份沿用旧名 `dobuilder.previous.log`，兼容已有排查习惯与外部工具；
  /// 之后递增编号。任一步失败都中止轮转，宁可继续写当前文件也不丢日志。
  Future<void> _rotateLogs(Directory directory) async {
    final base = 'dobuilder';
    File logPath(int index) => File(
      p.join(
        directory.path,
        index == 1 ? '$base.previous.log' : '$base.$index.log',
      ),
    );
    try {
      // 先清掉超出保留份数的历史，避免上次保留数更大时留下 `dobuilder.4.log`
      // 这类永久残留（备份排查时会被误当成“当前历史”）。
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File) {
          continue;
        }
        final match = RegExp(r'^dobuilder\.(\d+)\.log$')
            .firstMatch(p.basename(entity.path));
        if (match == null) {
          continue;
        }
        final index = int.tryParse(match.group(1) ?? '');
        if (index != null && index > _maxRotatedFiles) {
          await entity.delete();
        }
      }
      // 从最旧往新挪，先删掉将被覆盖的最旧一份。
      final oldest = logPath(_maxRotatedFiles);
      if (await oldest.exists()) {
        await oldest.delete();
      }
      for (var i = _maxRotatedFiles - 1; i >= 1; i--) {
        final current = logPath(i);
        if (await current.exists()) {
          await current.rename(logPath(i + 1).path);
        }
      }
      await File(p.join(directory.path, '$base.log')).rename(logPath(1).path);
    } catch (error) {
      stderr.writeln('[DoBuilder][AppLogger] 日志轮转失败：$error');
    }
  }

  String _stamp(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    String three(int value) => value.toString().padLeft(3, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}:${two(time.second)}.'
        '${three(time.millisecond)}';
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'app_logger.dart';

/// 快捷入口脚本的运行日志。
///
/// 后台运行的脚本（打包）只在内存里留一份输出，进程一关就没了；打包失败的
/// 真实原因（Dart 编译错误、MSBuild 报错）又往往在输出末尾，用户点完入口
/// 只看得到一个退出码。这里每次运行落一个日志文件，任务记录里存路径，
/// 事后（含重启后）都能翻到完整输出。
class QuickToolLogs {
  const QuickToolLogs();

  /// 保留最近多少个日志文件；更旧的自动清理。
  static const int maxKept = 60;

  /// 单个日志最多保留的字符数，超出时保留末尾（报错在最后）。
  static const int maxChars = 4 * 1024 * 1024;

  static Directory directoryFor(Directory rootDirectory) =>
      Directory(p.join(rootDirectory.path, 'logs', 'quick-tools'));

  /// 写入一次运行的输出，返回日志路径；失败时返回 null（不影响任务状态）。
  static Future<String?> write({
    required Directory rootDirectory,
    required String label,
    required String output,
    required DateTime startedAt,
  }) async {
    try {
      final directory = directoryFor(rootDirectory);
      await directory.create(recursive: true);
      final file = File(
        p.join(directory.path, '${_stamp(startedAt)}-${_slug(label)}.log'),
      );
      final text = output.length > maxChars
          ? '…（前 ${output.length - maxChars} 个字符已截断）\n'
                '${output.substring(output.length - maxChars)}'
          : output;
      await file.writeAsString(text, encoding: utf8, flush: true);
      await _prune(directory);
      return file.path;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'QuickToolLogs',
        '写入快捷工具运行日志失败：$label',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  /// 读取日志末尾 [maxChars] 个字符，供界面展示；读不到时返回提示文本。
  static Future<String> read(String path, {int maxChars = 400000}) async {
    try {
      final raw = await File(path).readAsString(encoding: utf8);
      if (raw.length <= maxChars) {
        return raw;
      }
      return '…（前 ${raw.length - maxChars} 个字符已省略）\n'
          '${raw.substring(raw.length - maxChars)}';
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'QuickToolLogs',
        '读取快捷工具运行日志失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
      return '无法读取日志：$path\n$error';
    }
  }

  static Future<void> _prune(Directory directory) async {
    try {
      final files = await directory
          .list()
          .where((entity) => entity is File && entity.path.endsWith('.log'))
          .cast<File>()
          .toList();
      if (files.length <= maxKept) {
        return;
      }
      files.sort((a, b) => a.path.compareTo(b.path));
      for (final file in files.take(files.length - maxKept)) {
        await file.delete();
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'QuickToolLogs',
        '清理旧的快捷工具运行日志失败',
        error: error,
        stackTrace: stackTrace,
      );
      // 清理失败不影响正在写的日志。
    }
  }

  static String _stamp(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}${two(time.month)}${two(time.day)}-'
        '${two(time.hour)}${two(time.minute)}${two(time.second)}';
  }

  static String _slug(String label) {
    final trimmed = label.trim();
    if (trimmed.isEmpty) {
      return 'run';
    }
    final sanitized = trimmed.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
    return sanitized.length <= 40 ? sanitized : sanitized.substring(0, 40);
  }
}

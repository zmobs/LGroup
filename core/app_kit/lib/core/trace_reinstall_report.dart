import 'formatters.dart';

String buildReinstallFailureReport(
  String command, {
  required Map<String, Object?> result,
  required int removed,
  required int failed,
  required int freed,
}) {
  final buffer = StringBuffer()
    ..writeln('重装命令执行失败。')
    ..writeln()
    ..writeln('命令：')
    ..writeln(command)
    ..writeln()
    ..writeln('错误：${result['error'] ?? '未知错误'}');
  final exitCode = result['exitCode'];
  if (exitCode != null) {
    buffer.writeln('退出码：$exitCode');
  }
  buffer
    ..writeln()
    ..writeln(
      '清理结果：已删除 $removed 项，释放 ${formatBytes(freed)}，'
      '失败 $failed 项。',
    );

  final results = result['results'];
  if (results is List && results.isNotEmpty) {
    buffer
      ..writeln()
      ..writeln('执行记录：');
    for (final item in results) {
      if (item is! Map) {
        continue;
      }
      buffer
        ..writeln('> ${item['command'] ?? ''}')
        ..writeln('退出码：${item['exitCode'] ?? '-'}');
      final stdout = (item['stdout'] as String? ?? '').trim();
      final stderr = (item['stderr'] as String? ?? '').trim();
      if (stdout.isNotEmpty) {
        buffer
          ..writeln('标准输出：')
          ..writeln(stdout);
      }
      if (stderr.isNotEmpty) {
        buffer
          ..writeln('错误输出：')
          ..writeln(stderr);
      }
      buffer.writeln();
    }
  }

  return buffer.toString().trim();
}

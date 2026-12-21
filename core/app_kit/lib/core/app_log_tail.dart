import 'dart:io';

import 'app_logger.dart';

/// 读取本机应用运行日志的尾部。
///
/// 日志文件超过 2 MB 会轮转为 `dobuilder.previous.log`；这里只读当前文件，
/// 保持与设置「运行日志」页一致的排查入口。整文件按行读：2 MB 上限内可接受，
/// 也避免随机定位打断多字节字符。
Future<Map<String, Object?>> readAppLogTail({int lines = 80}) async {
  final requested = lines.clamp(1, 500);
  final path = AppLogger.instance.filePath;
  if (path == null) {
    return <String, Object?>{
      'ok': false,
      'reason': 'unavailable',
      'message': '日志文件尚未初始化',
    };
  }
  final file = File(path);
  if (!await file.exists()) {
    return <String, Object?>{
      'ok': false,
      'reason': 'missing',
      'message': '日志文件不存在：$path',
    };
  }
  final all = await file.readAsLines();
  final start = all.length > requested ? all.length - requested : 0;
  return <String, Object?>{
    'ok': true,
    'file': path,
    'totalLines': all.length,
    'lines': all.sublist(start),
  };
}

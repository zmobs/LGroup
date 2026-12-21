import 'dart:io';

int _tempCounter = 0;

File _temporaryFor(File file) {
  final suffix = '${DateTime.now().microsecondsSinceEpoch}-${_tempCounter++}';
  return File('${file.path}.$suffix.tmp');
}

Future<void> writeStringAtomically(File file, String content) async {
  await file.parent.create(recursive: true);
  final temp = _temporaryFor(file);
  try {
    await temp.writeAsString(content, flush: true);
    await _renameWithRetry(temp, file);
  } catch (_) {
    await _deleteQuietly(temp);
    rethrow;
  }
}

Future<void> writeBytesAtomically(File file, List<int> bytes) async {
  await file.parent.create(recursive: true);
  final temp = _temporaryFor(file);
  try {
    await temp.writeAsBytes(bytes, flush: true);
    await _renameWithRetry(temp, file);
  } catch (_) {
    await _deleteQuietly(temp);
    rethrow;
  }
}

/// Windows 上目标文件可能正被另一个进程短暂打开（读方与写方是两个进程时
/// 尤其常见，管理台 + 主程序就是这种结构），rename 会抛共享冲突。
///
/// 这里按退避重试；仍失败则退回原地覆盖，保证不丢内容（牺牲一次原子性）。
Future<void> _renameWithRetry(File temp, File target) async {
  Object? lastError;
  for (var attempt = 0; attempt < 6; attempt++) {
    try {
      await temp.rename(target.path);
      return;
    } on FileSystemException catch (error) {
      lastError = error;
      await Future<void>.delayed(Duration(milliseconds: 30 * (attempt + 1)));
    }
  }
  try {
    final bytes = await temp.readAsBytes();
    await target.writeAsBytes(bytes, flush: true);
    await _deleteQuietly(temp);
  } on FileSystemException {
    throw lastError!;
  }
}

Future<void> _deleteQuietly(File file) async {
  try {
    if (await file.exists()) {
      await file.delete();
    }
  } catch (_) {}
}

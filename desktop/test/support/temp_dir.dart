import 'dart:io';

import 'package:flutter/foundation.dart';

/// 删除测试用临时目录，失败时重试，最终仍删不掉只告警、不让用例失败。
///
/// Windows 上刚关闭的文件句柄、杀毒软件的实时扫描、以及应用后台任务（任务中心的
/// `tasks.db`、`config.json` 的原子写临时文件）都可能让
/// `Directory.delete(recursive: true)` 返回 `ERROR_SHARING_VIOLATION`（errno 32）。
/// 这类占用通常是毫秒级的：重试几次就能过去。
///
/// 但重试预算不能只给 1 秒，也不能指望「重试够了就一定删得掉」：
/// - GitHub 的 Windows runner 上 Defender 实时扫描刚写出来的 `.db` / `.json`，
///   会把句柄压住几百毫秒到数秒，6 次 / 约 1 秒的旧预算顶不住，`app_flow` 的一批
///   用例在 CI 上随机失败、本机却全绿；
/// - 放宽到约 10 秒后仍会偶发：残留项里能看到 `tasks.db`，即界面后台的任务中心
///   读写还没收尾。用例结束时应用往往没被卸载，这类后台动作本来就不受测试控制。
///
/// 所以这里的分工是：**清理尽力而为，删不掉就打印残留项**，把「随机清理争用」
/// 挡在门禁之外；临时目录在系统 temp 下，OS 会回收。真·句柄泄漏看这行日志
/// （`[temp_dir]` 开头，带残留文件名）即可定位，不必让整个 CI 变红。
///
/// 预算刻意压到约 1.5 秒：清理失败不会让用例失败，但每次多等 10 秒会直接拖慢
/// 整个测试套件（app_flow 每个用例都走这里，Windows 上常见句柄延迟释放）。
///
/// 只用于测试清理；业务代码删用户目录必须让失败显形，不能重试掩盖。
Future<void> deleteTempDirectory(
  Directory directory, {
  int attempts = 8,
  Duration wait = const Duration(milliseconds: 50),
}) async {
  const maxWait = Duration(milliseconds: 250);
  Object? lastError;
  for (var attempt = 0; attempt < attempts; attempt++) {
    if (!await directory.exists()) {
      return;
    }
    try {
      await directory.delete(recursive: true);
      return;
    } on FileSystemException catch (error) {
      lastError = error;
      final delay = wait * (attempt + 1);
      await Future<void>.delayed(delay > maxWait ? maxWait : delay);
    }
  }
  final leftovers = await _remainingEntries(directory);
  debugPrint(
    '[temp_dir] 临时目录未能删除（已重试 $attempts 次）：${directory.path}\n'
    '  残留项：${leftovers.join(', ')}\n'
    '  最后一次错误：$lastError',
  );
}

/// 列出目录里还剩下什么；目录本身都读不了时返回占位符，别让诊断再抛一次。
Future<List<String>> _remainingEntries(Directory directory) async {
  try {
    final entries = <String>[];
    await for (final entity in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      entries.add(entity.path.substring(directory.path.length + 1));
    }
    return entries.isEmpty ? const ['<空>'] : entries;
  } on FileSystemException {
    return const ['<无法列出>'];
  }
}

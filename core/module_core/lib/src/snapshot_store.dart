import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 模块快照文件存储：`<data>/<module>/snapshot.json`。
///
/// 只做小 JSON 文档的原子读写；没有跨进程锁，因为写入方只有主力端 Flutter，
/// CLI 只读。读失败（不存在 / 半写 / 格式坏）一律返回 null，由调用方给出可读错误。
class ModuleSnapshotStore {
  ModuleSnapshotStore(this.dataDirectory);

  final Directory dataDirectory;

  Future<void> _queue = Future<void>.value();

  File fileFor(String module) =>
      File(p.join(dataDirectory.path, module, 'snapshot.json'));

  /// 原子写入：先写同目录临时文件，再 rename 覆盖目标。
  Future<void> write(String module, Map<String, Object?> data) {
    final completer = Completer<void>();
    _queue = _queue.then((_) async {
      try {
        final file = fileFor(module);
        await file.parent.create(recursive: true);
        final temp = File('${file.path}.tmp');
        await temp.writeAsString(jsonEncode(data), flush: true);
        await temp.rename(file.path);
        completer.complete();
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  /// 读取并解析；文件不存在或格式错误返回 null。
  Future<Map<String, dynamic>?> read(String module) async {
    final file = fileFor(module);
    if (!await file.exists()) {
      return null;
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return null;
      }
      return <String, dynamic>{
        for (final entry in decoded.entries) '${entry.key}': entry.value,
      };
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  /// 快照文件最后修改时间；不存在返回 null。
  Future<DateTime?> modifiedAt(String module) async {
    final file = fileFor(module);
    if (!await file.exists()) {
      return null;
    }
    try {
      return (await file.stat()).modified;
    } on FileSystemException {
      return null;
    }
  }
}

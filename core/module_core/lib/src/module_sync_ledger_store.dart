import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'config_sync.dart';

/// 同步账本落盘：`<账号模块根目录>/sync/<module>.json`。
///
/// 账本只是同步元数据（revision、内容摘要、墓碑），不进加密备份；丢了最多
/// 下一次同步把本地记录当作新变更重推一遍（LWW 幂等），不会丢数据。
class ModuleSyncLedgerStore {
  const ModuleSyncLedgerStore();

  File fileAt(Directory moduleRoot, String module) =>
      File(p.join(moduleRoot.path, 'sync', '$module.json'));

  Future<SyncLedger> load(Directory moduleRoot, String module) async {
    final file = fileAt(moduleRoot, module);
    try {
      if (!await file.exists()) {
        return const SyncLedger();
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        return const SyncLedger();
      }
      return SyncLedger.fromJson(jsonDecode(raw));
    } on Object {
      // 账本损坏按空账本处理：下次同步把本地记录重推一次即可自愈。
      return const SyncLedger();
    }
  }

  Future<void> save(
    Directory moduleRoot,
    String module,
    SyncLedger ledger,
  ) async {
    final file = fileAt(moduleRoot, module);
    await file.parent.create(recursive: true);
    final temp = File(
      '${file.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      await temp.writeAsString(jsonEncode(ledger.toJson()), flush: true);
      try {
        await temp.rename(file.path);
      } on FileSystemException {
        if (await file.exists()) {
          await file.delete();
        }
        await temp.rename(file.path);
      }
    } finally {
      if (await temp.exists()) {
        try {
          await temp.delete();
        } on FileSystemException {
          // 残留临时文件不影响读取，文件名带 pid 不会冲突。
        }
      }
    }
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'module_data_root.dart';
import 'reminder.dart';

/// 存储层错误：文件损坏、被占用、读写失败。CLI 统一映射成退出码 3。
class ReminderStoreException implements Exception {
  const ReminderStoreException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 文件存储：一个 JSON 文档 + 一个跨进程锁。
///
/// 为什么不用 SQLite：CLI 要能 `dart compile exe` 成单文件分发，不背原生
/// sqlite/sqlcipher 依赖；提醒是低频小数据，整份读写足够，且人可以直接看文件。
///
/// 并发约定：
/// - 所有读写都在 `<file>.lock` 的排他锁里做，跨进程串行；
/// - 写入走「临时文件 + rename」，读者不会看到半截 JSON；
/// - 文档格式 `{"schemaVersion":1,"reminders":[...]}`，无文件视为空。
class ReminderStore {
  ReminderStore(
    this.file, {
    this.lockTimeout = const Duration(seconds: 3),
    this.schemaVersion = 1,
  });

  final File file;
  final Duration lockTimeout;
  final int schemaVersion;

  /// 进程内串行队列：POSIX 的文件锁是"按进程"的，同一进程里两个并发
  /// mutate 都能拿到锁，靠它避免读-改-写互相覆盖。
  Future<void> _tail = Future<void>.value();

  File get _lockFile => File('${file.path}.lock');

  /// 读全部提醒（不存在视为空）。
  Future<List<Reminder>> load() =>
      _serialized(() => _withFileLock(_readUnlocked));

  /// 读-改-写。`change` 直接改传入的列表，返回值原样透传。
  ///
  /// 即使 `change` 没有改动也会落盘一次——简单优先，提醒数据量很小。
  Future<T> mutate<T>(FutureOr<T> Function(List<Reminder> items) change) {
    return _serialized(
      () => _withFileLock(() async {
        final items = await _readUnlocked();
        final result = await change(items);
        await _writeUnlocked(items);
        return result;
      }),
    );
  }

  Future<T> _serialized<T>(Future<T> Function() body) {
    final result = _tail.then((_) => body());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<T> _withFileLock<T>(Future<T> Function() body) async {
    await file.parent.create(recursive: true);
    final handle = await _lockFile.open(mode: FileMode.append);
    var locked = false;
    try {
      final deadline = DateTime.now().add(lockTimeout);
      while (!locked) {
        try {
          await handle.lock(FileLock.exclusive);
          locked = true;
        } on FileSystemException {
          if (DateTime.now().isAfter(deadline)) {
            throw ReminderStoreException('提醒存储被占用：${_lockFile.path}');
          }
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
      }
      return await body();
    } finally {
      if (locked) {
        try {
          await handle.unlock();
        } on FileSystemException {
          // 解锁失败没有补救手段；文件句柄关闭时系统会释放锁。
        }
      }
      try {
        await handle.close();
      } on FileSystemException {
        // 同上：关不掉句柄不影响本次调用结果。
      }
    }
  }

  Future<List<Reminder>> _readUnlocked() async {
    if (!await file.exists()) {
      return <Reminder>[];
    }
    String raw;
    try {
      raw = await file.readAsString();
    } on FileSystemException catch (error) {
      throw ReminderStoreException('读取提醒存储失败：${file.path}（$error）');
    }
    if (raw.trim().isEmpty) {
      return <Reminder>[];
    }
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException catch (error) {
      throw ReminderStoreException(
        '提醒存储不是合法 JSON：${file.path}（${error.message}）',
      );
    }
    if (decoded is! Map) {
      throw ReminderStoreException('提醒存储格式不对（顶层不是对象）：${file.path}');
    }
    final rawItems = decoded['reminders'];
    if (rawItems is! List) {
      throw ReminderStoreException('提醒存储缺少 reminders 数组：${file.path}');
    }
    final items = <Reminder>[];
    for (final rawItem in rawItems) {
      final reminder = Reminder.fromJson(rawItem);
      if (reminder != null) {
        items.add(reminder);
      }
    }
    return items;
  }

  Future<void> _writeUnlocked(List<Reminder> items) async {
    final payload = <String, Object?>{
      'schemaVersion': schemaVersion,
      'reminders': <Object?>[for (final item in items) item.toJson()],
    };
    final text = const JsonEncoder.withIndent('  ').convert(payload);
    final temp = File(
      '${file.path}.${pid}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      await temp.writeAsString(text, flush: true);
      try {
        await temp.rename(file.path);
      } on FileSystemException {
        // Windows 上目标存在时个别环境会拒绝直接改名：换成「先删再改名」。
        // 期间持锁，其他进程读不到中间状态。
        if (await file.exists()) {
          await file.delete();
        }
        await temp.rename(file.path);
      }
    } on FileSystemException catch (error) {
      throw ReminderStoreException('写入提醒存储失败：${file.path}（$error）');
    } finally {
      if (await temp.exists()) {
        try {
          await temp.delete();
        } on FileSystemException {
          // 残留下次 rename 会覆盖不到它：删不掉就留着，文件名带 pid 不会冲突。
        }
      }
    }
  }

  /// 默认存储位置：账号级模块根目录下的 `reminders/reminders.json`。
  ///
  /// 未登录时模块根目录就是数据目录本身（兼容旧路径）；登录后为
  /// `<dataDir>/modules/<accountId>/reminders/reminders.json`，与 CLI / daemon 一致。
  static File defaultFile(String dataDirectory) {
    final root = moduleDataRoot(Directory(dataDirectory));
    return File(p.join(root.path, 'reminders', 'reminders.json'));
  }
}
